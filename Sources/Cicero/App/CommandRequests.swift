import AppKit
import CiceroCommands
import CiceroCore
import Foundation

final class CommandRequests {
    static let readOnly = CommandError(.failed, "Cicero can’t save changes to its data, so nothing changed. It may be from a newer Cicero, or the disk can’t be read.")

    private let support: URL
    private weak var model: AppModel?
    private var source: DispatchSourceFileSystemObject?
    private(set) var isAnswering = false { didSet { model?.updateWorking() } }

    init(model: AppModel) {
        self.model = model
        support = model.locations.support
        Requests.tidy(support: support)
    }

    func start() {
        guard source == nil else { return }
        let folder = Requests.folder(support: support)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let descriptor = open(folder.path, O_EVTONLY)
        guard descriptor >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: .write, queue: .main)
        source.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.look() } }
        source.setCancelHandler { close(descriptor) }
        source.resume()
        self.source = source
        look()
    }

    func stop() {
        source?.cancel()
        source = nil
    }

    private func look() {
        guard source != nil, !isAnswering, let taken = Requests.take(support: support) else { return }
        isAnswering = true
        let support = support
        let answering = Task { await answer(taken) }
        let beat = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: Requests.beat)
                guard !Task.isCancelled else { break }
                if taken.request?.sender?.isRunning == false { answering.cancel() }
                Requests.stillAnswering(taken.id, support: support)
            }
        }
        Task {
            await answering.value
            beat.cancel()
            isAnswering = false
            look()
        }
    }

    private func answer(_ taken: Requests.Taken) async {
        guard let model else { return }
        let answer: JSON
        if let request = taken.request {
            if request.command.needsLibrary {
                let deadline = ContinuousClock.now + .seconds(300)
                if case .trash = request.command {
                    await model.syncOpening?.value
                    await model.waitForSharing()
                }
                while !model.hasScanned, model.lastEndedScan == 0, ContinuousClock.now < deadline, source != nil,
                      request.sender?.isRunning != false {
                    try? await Task.sleep(for: .milliseconds(100))
                }
            }
            let environment = ToolEnvironment(locations: model.locations, defaults: .standard, resources: nil, registrar: CoreTextRegistrar())
            func refuseIfNotWanted() throws {
                if let sender = request.sender, !sender.isRunning { throw CommandError(.failed, "The command stopped, so nothing changed.") }
                guard !model.store.isReadOnly || request.command == .rescan else { throw Self.readOnly }
                // A restore replaces the setup with the backup's when it ends, and a change made meanwhile would be lost.
                guard model.job != .restoring || request.command == .rescan else {
                    throw CommandError(.busy, "Cicero is restoring a backup. Nothing changed. Try again when it’s done.")
                }
                guard model.hasScanned || !request.command.needsLibrary else {
                    throw model.lastEndedScan == 0 ? CommandError(.busy, "Cicero is still reading the library. Nothing changed. Try again in a moment.")
                        : CommandError(.failed, "Cicero couldn’t read the library. Try again in a moment.")
                }
            }
            do {
                try refuseIfNotWanted()
                let proofing = request.command.needsLibrary ? try await model.scanForProofing(shown: request.shown, environment: environment) : nil
                let context = LibraryContext(library: proofing ?? model.library, data: model.data, shown: request.shown, environment: environment)
                // Asked again after the proofing scan: a change the user cancelled meanwhile must never be made.
                try refuseIfNotWanted()
                answer = try await WriteRunner.run(request, in: context, writer: AppRequestWriter(model: model, environment: environment))
            } catch let error as CommandError {
                answer = error.json
            } catch {
                answer = CommandError(.failed, error.localizedDescription).json
            }
        } else {
            answer = Requests.unreadable
        }
        let saved = model.store.flush()
        let failed = CommandError(answer: answer) != nil
        Requests.reply(saved || failed ? answer : CommandError(.failed, "Cicero made the change but couldn’t save it. Check that the disk has space and can be written to.").json,
                       to: taken.id, support: support)
    }
}

private extension AppModel {
    func scanForProofing(shown: ShownFonts, environment: ToolEnvironment) async throws -> Library? {
        try await LibraryContext.scanForProofing(data, shown: shown, environment: environment, syncing: libraryShared,
                                                 decisions: syncOn ? decisions : FontDecisions())
    }
}

final class AppRequestWriter: Writer {
    let model: AppModel
    let environment: ToolEnvironment

    init(model: AppModel, environment: ToolEnvironment) {
        self.model = model
        self.environment = environment
    }

    var data: UserData { model.data }
    var isApp: Bool { true }

    func renameTag(_ old: String, to new: String) { model.renameTag(old, to: new) }
    func deleteTags(_ names: Set<String>) { model.deleteTags(names) }
    func renameFolder(_ id: UUID, to name: String) { model.renameSet(id, to: name) }
    func deleteFolders(_ ids: Set<UUID>) { model.deleteSets(ids) }
    func deleteSmartFolders(_ ids: Set<UUID>) { model.deleteSmartSets(ids) }
    func moveFolder(_ item: SidebarItem, to parent: UUID?) { model.moveFolderItems([item], to: parent) }

    func addLocation(_ url: URL) async throws -> [JSON] {
        let inOffice = await model.officePaths(among: [url]), relations = await model.folderRelations(of: [url])
        guard !Task.isCancelled else { throw WriteRunner.stopped }
        guard !model.store.isReadOnly else { throw CommandRequests.readOnly }
        guard model.job != .restoring else { throw CommandError(.busy, "Cicero is restoring a backup. Nothing changed. Try again when it’s done.") }
        model.addFolders([url], inOffice: inOffice, relations: relations)
        await waitForScan(model.scanCount)
        return []
    }

    func askToTrash(_ families: [Family]) throws {
        guard !model.isShowingPart else { throw CommandError(.busy, "Cicero is still reading the library. Nothing changed. Try again in a moment.") }
        let shown = Dictionary(families.compactMap { model.library.family($0.id) }.filter(model.data.lists).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let hidden = families.filter { family in
            let paths = Set(shown[family.id]?.faces.flatMap { [$0.face.path] + $0.otherCopies } ?? [])
            return !paths.isSuperset(of: family.faces.flatMap { [$0.face.path] + $0.otherCopies }) || paths.isEmpty
        }
        guard hidden.isEmpty else {
            throw CommandError(.failed, "Cicero’s settings hide fonts of \(hidden.map(\.id).joined(separator: ", ")), so nothing was asked. Show those fonts in Cicero’s settings, then try again.")
        }
        let families = families.compactMap { shown[$0.id] }
        guard model.engine.trashPlan(for: families.flatMap(\.faces).filter { !$0.isMissingFile }, onlineOnly: model.onlineOnlyStylePaths(of: families, in: []).sorted(),
                                     removing: families.map(\.id), in: model.library, title: "") != nil else {
            throw CommandError(.failed, "Fonts that come with macOS or an app can’t be moved to the Trash.")
        }
        model.requestTrash(families, in: [])
        model.showLibraryWindow()
    }

    func showConflicts() throws {
        model.selectSidebarItems([.problems])
        model.showLibraryWindow()
    }

    func startImport(from app: ImportApp) throws {
        guard model.job == nil else { throw CommandError(.busy, "Cicero is busy with an import, a backup or another long task. Nothing changed. Try again when it’s done.") }
        guard !model.isShowingPrompt, !model.isStartingImport, NSApp.modalWindow == nil else { throw CommandError(.busy, "Cicero is asking something already. Answer it in Cicero, then try again.") }
        model.showLibraryWindow()
        model.isStartingImport = true
        // From the run loop, after the answer: the panel for choosing a library is modal, and would keep the command and every later one waiting.
        RunLoop.main.perform { [model] in
            MainActor.assumeIsolated {
                model.isStartingImport = false
                guard model.job == nil, !model.isShowingPrompt, NSApp.modalWindow == nil else { return }
                switch app {
                case .fontExplorer: model.importFromFontExplorer()
                case .fontBase: model.importFromFontBase()
                case .fontBook: model.importFromFontBook()
                }
            }
        }
    }

    func update(_ change: (inout UserData) -> Void) {
        var data = model.data
        change(&data)
        model.data = data
    }

    func versionsToTurnOn(_ faces: [LibraryFace]) async -> [LibraryFace] {
        await model.activationEngine(for: faces, in: []).lastActiveVersions(of: faces)
    }

    func activate(_ rows: [LibraryFace], untilQuit: Bool, checked: Set<String>) async throws -> ActivationResult {
        let faces = rows.map { $0.first() }
        let (result, scan): (ActivationResult, Int) = try await withCheckedThrowingContinuation { continuation in
            let queued = model.enqueue { model in
                let operation = model.expect(faces, at: .on)
                let chooses = model.engine.choosesVersions(of: faces) || !checked.isSuperset(of: faces.map(\.face.path))
                let (kept, used, online, changed) = await model.versionsToTurnOn(faces, in: [], checked: chooses ? checked : nil, copies: !untilQuit)
                guard online.isEmpty else {
                    model.releaseUndo(operation)
                    var result = ActivationResult(records: model.data.records, succeeded: 0, failed: [], message: "")
                    result.onlineOnly = online
                    continuation.resume(returning: (result, 0))
                    return
                }
                if changed { model.expect(only: kept + used, in: operation) }
                let records = model.data.records
                var result = used.isEmpty ? ActivationResult(records: records, succeeded: 0, failed: [], message: "") : untilQuit
                    ? await model.engine.activateTemporarily(used, records: records)
                    : await model.runWantedActivation(used, intent: model.activeIntent)
                let undo = model.undo(restoring: used, result: result, records: records, syncActive: !untilQuit)
                if kept.count < faces.count {
                    let keptIDs = Set(kept.map(\.id))
                    result.failed += faces.filter { !keptIDs.contains($0.id) }.map(\.face.path)
                }
                let scan = model.finish(result, operation: operation, undo: undo)
                result.follow(kept, as: used)
                result.follow(rows, as: faces)
                continuation.resume(returning: (result, scan))
            }
            if !queued { continuation.resume(throwing: CommandRequests.readOnly) }
        }
        await waitForScan(scan)
        return result
    }

    func download(_ paths: [String]) async throws -> [String] {
        guard let (failed, stopped) = await model.downloadForCommand(paths) else {
            throw CommandError(.busy, "Cicero is downloading these font files already. Nothing changed. Try again when it’s done.")
        }
        if stopped, !Task.isCancelled { throw CommandError(.failed, "The download was stopped in Cicero, so nothing changed.") }
        return failed
    }

    @discardableResult func rescan(shown: ShownFonts) async -> Library? {
        let id = model.rescanQuietly()
        while model.lastEndedScan < id, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(100)) }
        if Task.isCancelled { return nil }
        let scanner = model.scanner
        await Task.detached(priority: .utility) { scanner.flush() }.value
        if Task.isCancelled { return nil }
        guard let proofing = try? await model.scanForProofing(shown: shown, environment: environment) else { return model.library }
        return Task.isCancelled ? nil : proofing
    }

    func deactivate(_ faces: [LibraryFace]) async throws -> ActivationResult {
        guard !model.isSwitchingCopies(of: faces) else { throw CommandError(.busy, "Cicero is copying these fonts to its library. Nothing changed. Try again when it’s done.") }
        let (result, scan): (ActivationResult, Int) = try await withCheckedThrowingContinuation { continuation in
            let queued = model.enqueue { model in
                let (operation, changing) = model.expectDeactivated(faces)
                let records = model.data.records
                let result = await model.runWantedDeactivation(faces, intent: model.activeIntent)
                let scan = model.finish(result, operation: operation, undo: model.undo(restoring: changing, result: result, records: records, syncActive: true))
                continuation.resume(returning: (result, scan))
            }
            if !queued { continuation.resume(throwing: CommandRequests.readOnly) }
        }
        await waitForScan(scan)
        return result
    }

    private func waitForScan(_ id: Int) async {
        _ = await model.waitForScan(id, timeout: .seconds(30))
        let scanner = model.scanner
        await Task.detached(priority: .utility) { scanner.flush() }.value
    }
}
