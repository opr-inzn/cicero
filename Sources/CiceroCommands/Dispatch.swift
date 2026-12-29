import AppKit
import CiceroCore
import Foundation

@MainActor
public enum WriteDispatcher {
    static let startingCicero: TimeInterval = 15
    static let otherCommand: Duration = .seconds(60)

    public static func perform(_ request: WriteRequest, environment: ToolEnvironment) async throws -> JSON {
        if request.command.needsApp { try await openCicero(environment) }
        return try await coordinate(
            request: request, environment: environment,
            closed: {
                if request.command.needsApp { throw WriteRunner.needsApp }
                return try await closed(request, environment: environment)
            },
            app: { $0 }
        )
    }

    public static func loadRescanned(environment: ToolEnvironment, shown: ShownFonts) async throws -> LibraryContext {
        try await coordinate(
            request: WriteRequest(.rescan), environment: environment,
            closed: {
                let saved = try LibraryContext.loadUserData(environment)
                if saved.isFromNewerVersion { throw CommandError(.failed, UserData.newerVersionMessage) }
                try await repairIfNeeded(environment)
                if LibraryContext.proofingDiffers(shown.applied(to: saved), from: saved, environment: environment) {
                    _ = try? await LibraryContext.load(environment, rescan: true, shown: ShownFonts(), savesScan: true)
                    return try await LibraryContext.load(environment, rescan: false, shown: shown, savesScan: false)
                }
                return try await LibraryContext.load(environment, rescan: true, shown: shown, savesScan: true)
            },
            app: { _ in try await LibraryContext.load(environment, rescan: false, shown: shown, savesScan: false) }
        )
    }

    private static func openCicero(_ environment: ToolEnvironment) async throws {
        guard runningApp(environment) == nil else { return }
        // Never with a library of its own from the environment: the app this opens would use the real one.
        let variables = ProcessInfo.processInfo.environment
        guard !["CICERO_SUPPORT_DIR", "CICERO_CACHES_DIR", "CICERO_DEFAULTS_DOMAIN"].contains(where: { variables[$0]?.isEmpty == false }) else { throw WriteRunner.needsApp }
        let around = Bundle.main.executableURL?.resolvingSymlinksInPath().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let own = around.flatMap { $0.pathExtension == "app" && Bundle(url: $0)?.bundleIdentifier == environment.appBundleID ? $0 : nil }
        guard let app = own ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: environment.appBundleID),
              (try? await NSWorkspace.shared.openApplication(at: app, configuration: NSWorkspace.OpenConfiguration())) != nil else {
            throw CommandError(.appNotOpen, "Cicero couldn’t be opened. Open it, then try again.")
        }
        let deadline = ContinuousClock.now + .seconds(30)
        while runningApp(environment) == nil {
            guard ContinuousClock.now < deadline else { throw WriteRunner.needsApp }
            try await Task.sleep(for: .milliseconds(100))
        }
    }

    private static func coordinate<T>(request: WriteRequest, environment: ToolEnvironment,
                                      closed: () async throws -> T, app: (JSON) async throws -> T) async throws -> T {
        let support = environment.locations.support
        var freeSince: Date?
        var commandSince: ContinuousClock.Instant?
        while true {
            switch AppLock.attempt(support: support) {
            case .taken(let lock):
                guard runningApp(environment) != nil else {
                    defer { lock.release() }
                    return try await closed()
                }
                lock.release()
                let since = freeSince ?? .now
                if Date.now.timeIntervalSince(since) > startingCicero {
                    throw CommandError(.failed, "This version of Cicero doesn’t take changes from the Cicero CLI. Update Cicero, or quit it to make the change from here.")
                }
                freeSince = since
                try await Task.sleep(for: .milliseconds(200))
                continue
            case .unavailable:
                throw CommandError(.failed, "Couldn’t lock \(AppLock.url(support: support).path). Check that the folder can be written to.")
            case .held:
                break
            }
            freeSince = nil
            if runningApp(environment) != nil, AppLock.holder(support: support) != .command {
                commandSince = nil
                guard let answer = try await Requests.send(request, support: support) else { continue }
                if let error = CommandError(answer: answer) { throw error }
                return try await app(answer)
            }
            let since = commandSince ?? .now
            if ContinuousClock.now - since > otherCommand {
                throw CommandError(.busy, "The Cicero CLI is making another change. Nothing changed. Try again in a moment.")
            }
            commandSince = since
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    nonisolated static func runningApp(_ environment: ToolEnvironment) -> NSRunningApplication? {
        NSRunningApplication.runningApplications(withBundleIdentifier: environment.appBundleID).first {
            // Asked of the process too: without a run loop, the command's list of running apps isn't told when one quits.
            !$0.isTerminated && kill($0.processIdentifier, 0) == 0
        }
    }

    private static func closed(_ request: WriteRequest, environment: ToolEnvironment) async throws -> JSON {
        if try LibraryContext.loadUserData(environment).isFromNewerVersion { throw CommandError(.failed, UserData.newerVersionMessage) }
        try await repairIfNeeded(environment)
        let context = request.command.needsLibrary
            ? try await LibraryContext.load(environment, rescan: request.command.activates, shown: request.shown)
            : LibraryContext(library: .empty, data: try LibraryContext.loadUserData(environment), shown: request.shown, environment: environment)
        let writer = ClosedAppWriter(environment: environment, data: context.savedData, library: context.library)
        let answer = try await WriteRunner.run(request, in: context, writer: writer)
        if writer.activated { _ = try? await LibraryContext.load(environment, rescan: true) }
        if writer.saveFailed {
            throw CommandError(.failed, "The change couldn’t be saved in \(environment.userDataURL.path). Check that the disk has space and can be written to.")
        }
        return answer
    }
}

extension WriteDispatcher {
    static func repairIfNeeded(_ environment: ToolEnvironment) async throws {
        let support = environment.locations.support
        guard !SyncStore.removalPending(support: support) else { throw CommandError(.failed, String(localized: "This Mac was removed from sync.")) }
        let journal = ActivationJournal.read(support: support)
        let hasMoves = AppFolderMoves.exists(support: support)
        var engine = ActivationEngine(locations: environment.locations, registrar: environment.registrar)
        var data = try LibraryContext.loadUserData(environment)
        engine.configureLibrary(data)
        guard await engine.finishTransfer(records: data.records) else {
            throw CommandError(.failed, String(localized: "Reconnect both folders and open Cicero to finish moving fonts."))
        }
        var changed = engine.clearTransfer(&data.records)
        if let journal {
            data.records = journal.repair(data.records, registrar: environment.registrar, locations: environment.locations)
            changed = true
        }
        if hasMoves {
            let recovered = AppFolderMoves.recover(data.records, support: support)
            if recovered != data.records {
                data.records = recovered
                changed = true
            }
        }
        let store = UserDataStore(locations: environment.locations)
        if changed {
            store.save(data)
            guard store.flush(durably: true) else {
                throw CommandError(.failed, String(localized: "Couldn’t save recovered changes. Check the disk and try again."))
            }
        }
        if journal != nil { ActivationJournal.remove(support: support) }
        if hasMoves { AppFolderMoves.remove(recorded: data.records.appFolderOrigins, support: support) }
        if data.records.needsActivationRecovery {
            let snapshot = data
            let intent = ActiveIntent(data: data, support: support) { edits, date, stamp in
                SyncStore.publishActive(edits, at: date, stamp: stamp, data: snapshot, support: support)
            }
            let outcome = await ActivationRunner.run([:], store: store, engine: engine, current: { data }, publish: { data = $0 },
                                                     defaults: environment.defaults, recovering: true, intent: intent)
            guard outcome.saved, outcome.result.failed.isEmpty else { throw CommandError(.failed, outcome.result.message) }
        }
    }
}

@MainActor
final class ClosedAppWriter: Writer {
    let environment: ToolEnvironment
    private let store: UserDataStore
    private(set) var data: UserData
    private(set) var activated = false
    private(set) var saveFailed = false
    private let baseEngine: ActivationEngine
    private lazy var versionChoices = SyncStore.versionChoices(for: data, support: environment.locations.support)

    init(environment: ToolEnvironment, data: UserData, library: Library = .empty) {
        var engine = ActivationEngine(locations: environment.locations, registrar: environment.registrar, versionDefaults: environment.defaults)
        engine.configureVersions(library)
        baseEngine = engine
        self.environment = environment
        self.data = data
        store = UserDataStore(locations: environment.locations)
    }

    var isApp: Bool { false }

    func renameTag(_ old: String, to new: String) {
        let recording = SyncStore.hasRecord(support: environment.locations.support)
        update { $0.renameTag(old, to: new, recording: recording) }
    }

    func update(_ change: (inout UserData) -> Void) {
        let before = data
        let modified = try? environment.locations.support.appendingPathComponent("user-data.json").resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        change(&data)
        if !store.hasSavedData, environment.defaults.object(forKey: ClassificationGuesses.guessingKey) == nil {
            environment.defaults.set(true, forKey: ClassificationGuesses.askingKey)
        }
        store.save(data)
        if store.flush(durably: true) {
            SyncStore.record(data, before: before, modified: modified, support: environment.locations.support)
        } else {
            saveFailed = true
        }
    }

    private var engine: ActivationEngine {
        var engine = baseEngine
        engine.configureLibrary(data)
        if SyncStore.isOn(support: environment.locations.support, data: data) { engine.importsIntoLibrary = true }
        return engine
    }

    func versionsToTurnOn(_ faces: [LibraryFace]) async -> [LibraryFace] {
        var engine = engine
        if faces.contains(where: { !$0.copies.isEmpty }) {
            engine.versionChoices = versionChoices
        }
        return await engine.lastActiveVersions(of: faces)
    }

    func activate(_ faces: [LibraryFace], untilQuit: Bool, checked: Set<String> = []) async throws -> ActivationResult {
        if untilQuit {
            let result = await engine.activateTemporarily(faces, records: data.records)
            return await finish(result)
        }
        let versions = await versionsToTurnOn(faces)
        let online = await Reachability.onlineOnly(among: versions, except: checked, copies: data.records.office, in: environment.locations.userFonts)
        guard online.isEmpty else {
            var result = ActivationResult(records: data.records, succeeded: 0, failed: [], message: "")
            result.onlineOnly = online
            return result
        }
        var result = try await change(versions, on: true)
        result.follow(faces, as: versions)
        return result
    }

    func deactivate(_ faces: [LibraryFace]) async throws -> ActivationResult {
        try await change(faces, on: false)
    }

    private func change(_ faces: [LibraryFace], on: Bool) async throws -> ActivationResult {
        let support = environment.locations.support
        let intent = SyncStore.isOn(support: support, data: data) ? ActiveIntent(data: data, support: support) { edits, date, stamp in
            let saved = SyncStore.publishActive(edits, at: date, stamp: stamp, data: self.data, support: support)
            if !saved { self.saveFailed = true }
            return saved
        } : nil
        let result = await ActivationRunner.change(faces, on: on, intent: intent, store: store, engine: engine, current: { self.data },
                                                   publish: { self.data = $0 })
        guard !store.isReadOnly else { throw CommandError(.failed, store.readOnlyMessage) }
        activated = true
        if data.records != result.records { return await finish(result) }
        return result
    }

    func addLocation(_ url: URL) async throws -> [JSON] {
        var folder = WatchedFolder(path: url.standardizedFileURL.path)
        let holdsLocation = data.folders.contains { [folder, library = data.fontLibraryLocation?.id] in
            $0.id != library && $0.isSwitched(like: folder) && FolderPath.relationship(between: folder.url, and: $0.url) == .contains
        }
        if !holdsLocation, OfficeApps.isInstalled, await engine.takesOffice(folder) { folder.inOffice = true }
        var known = Set<String>()
        if data.activatesLocationFonts {
            let previous: Library
            do { previous = try await LibraryContext.load(environment, savesScan: false).library }
            catch { previous = try await LibraryContext.load(environment, rescan: true, savesScan: false).library }
            known = Set(previous.families.flatMap(\.faces).flatMap { [$0.face.path] + $0.otherCopies })
        }
        update { [folder] data in
            data.folders.append(folder)
            data.absorbNestedFolders()
            data.sidebar.hidden.remove("section.folders")
            data.sidebar.expanded.insert("folder.\(folder.id)")
        }
        func failure(_ path: String, _ reason: String) -> JSON {
            var object = JSONObject()
            object.set("path", path)
            object.set("reason", reason)
            return object.json
        }
        guard !saveFailed else { return [] }
        guard let library = await rescan(shown: ShownFonts()) else {
            return [failure(folder.path, "Cicero couldn’t scan the location.")]
        }
        guard data.activatesLocationFonts else { return [] }
        let prefixes = FolderPath.prefixes(of: folder)
        let linked = data.folders.filter { $0.appName != nil || !$0.apps.isEmpty }.flatMap { FolderPath.prefixes(of: $0) }
        let faces = library.families.flatMap(\.faces).map { $0.first() }.filter { face in
            let path = face.face.path
            return face.canActivate && !known.contains(path) && prefixes.contains(where: path.hasPrefix) && !linked.contains(where: path.hasPrefix)
                && WatchedFolder.detectAppName(forPath: path) == nil
        }
        guard !faces.isEmpty else { return [] }
        let result = try await change(faces, on: true)
        return result.failed.map { failure($0, "macOS didn’t turn it on.") }
    }

    @discardableResult func rescan(shown: ShownFonts) async -> Library? {
        try? await LibraryContext.load(environment, rescan: true, shown: shown).library
    }

    private func finish(_ change: ActivationResult) async -> ActivationResult {
        let result = change
        activated = true
        let hadMoves = result.records.appFolderOrigins != data.records.appFolderOrigins
        if ProcessInfo.processInfo.environment["CICERO_STOP_BEFORE_RECORDS"] == "1" { exit(9) }
        update { data in
            data.records = result.records
            data.forgetInstalledAddedFiles()
        }
        if !saveFailed, hadMoves {
            AppFolderMoves.remove(recorded: data.records.appFolderOrigins, support: environment.locations.support)
        }
        return result
    }
}
