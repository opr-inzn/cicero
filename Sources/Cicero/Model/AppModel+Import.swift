import AppKit
import CiceroCore
import UniformTypeIdentifiers

struct ImportPrompt: Identifiable {
    let id = UUID()
    let library: ImportedLibrary
    let origin: String
    var urls: [URL] = []
    var waitsForQuit = false

    var source: ImportedLibrary.Source { library.source }
}

struct ImportCopyPlan: Sendable {
    let sources: Set<String>
    let plan: ActivationEngine.CopyPlan
    let installsIntoFontLibrary: Bool
}

enum ImportStage: Equatable {
    case preparing
    case waiting
    case downloading
    case copying(done: Int, total: Int)
    case stopping
    case reading(done: Int, total: Int)
    case starting

    var canStop: Bool {
        switch self {
        case .preparing, .copying, .waiting, .downloading: true
        default: false
        }
    }
}

extension AppModel {
    // MARK: Finding a library

    func importFromFontExplorer() {
        guard let database = FontExplorerImport.database() else { return chooseImportFile(for: .fontExplorer) }
        readImport([database], source: .fontExplorer, origin: String(localized: "FontExplorer X’s library on this Mac"))
    }

    func importFromFontBook() {
        let collections = FontBookImport.collections()
        guard !collections.isEmpty else { return chooseImportFile(for: .fontBook) }
        readImport(collections, source: .fontBook, origin: String(localized: "Font Book’s collections on this Mac"))
    }

    func importFromFontBase() {
        guard let folder = FontBaseImport.folder() else { return chooseImportFile(for: .fontBase) }
        readImport([folder], source: .fontBase, origin: String(localized: "FontBase’s library on this Mac"))
    }

    func chooseImportFile(for source: ImportedLibrary.Source) {
        let panel = NSOpenPanel()
        panel.prompt = String(localized: "Import")
        switch source {
        case .fontExplorer:
            // With FontExplorer X installed, a .fexconfig is a package rather than a file.
            panel.allowedContentTypes = FontExplorerImport.fileExtensions.sorted().flatMap { ext in
                [UTType(filenameExtension: ext), UTType(filenameExtension: ext, conformingTo: .package)].compactMap { $0 }
            }
            panel.canChooseDirectories = true
            panel.allowsMultipleSelection = false
            panel.message = String(localized: "Choose FontExplorer X’s library (FontExplorer X.fexdb), or a backup made with File → Local Backup (.fexconfig or .fexbackup).")
        case .fontBook:
            panel.allowedContentTypes = [UTType(filenameExtension: FontBookImport.fileExtension)].compactMap { $0 }
            panel.allowsMultipleSelection = true
            panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/FontCollections", isDirectory: true)
            panel.message = String(localized: "Choose Font Book collections (.collection files), like those in Library/FontCollections in a home folder.")
        case .fontBase:
            panel.canChooseFiles = false
            panel.canChooseDirectories = true
            panel.allowsMultipleSelection = false
            panel.message = String(localized: "Choose FontBase’s library (the FontBase folder in Library/Application Support).")
        }
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        let origin = panel.urls.count == 1 ? String(localized: "“\(panel.urls[0].lastPathComponent)”") : String(localized: "\(panel.urls.count.plain) collections")
        readImport(panel.urls, source: source, origin: origin)
    }

    func importFiles(among urls: [URL]) -> Set<URL> {
        let fontExplorer = urls.filter { FontExplorerImport.fileExtensions.contains($0.pathExtension.lowercased()) }
        let fontBook = urls.filter { $0.pathExtension.lowercased() == FontBookImport.fileExtension }
        if let file = fontExplorer.first {
            readImport([file], source: .fontExplorer, origin: String(localized: "“\(file.lastPathComponent)”"))
        } else if !fontBook.isEmpty {
            readImport(fontBook, source: .fontBook, origin: fontBook.count == 1 ? String(localized: "“\(fontBook[0].lastPathComponent)”") : String(localized: "\(fontBook.count.plain) collections"))
        }
        return Set(fontExplorer + fontBook)
    }

    private func readImport(_ urls: [URL], source: ImportedLibrary.Source, origin: String) {
        isStartingImport = true
        Task {
            defer { isStartingImport = false }
            let files = await Task.detached(priority: .userInitiated) { Self.filesRead(for: urls, source: source) }.value
            guard await downloadFirst(files, files: .files, to: .importing) else { return }
            let read = await Self.read(urls, source: source)
            switch read {
            case .success(let library) where job != nil:
                library.discard()
                showToast(job?.waitMessage ?? "")
            case .success(let library) where library.isEmpty:
                library.discard()
                showToast(source == .fontBook ? String(localized: "No collections Cicero can import") : String(localized: "Nothing found to import"))
            case .success(let library):
                let waits = source == .fontBase && urls.count == 1 && FontBaseImport.isThisMacs(urls[0])
                let prompt = ImportPrompt(library: library, origin: origin, urls: urls, waitsForQuit: waits)
                ask { model in
                    if let job = model.job {
                        prompt.library.discard()
                        return model.showToast(job.waitMessage)
                    }
                    model.importing = prompt
                }
            case .failure:
                switch source {
                case .fontExplorer: showToast(String(localized: "That isn’t a FontExplorer X library or backup"))
                case .fontBook: showToast(String(localized: "Couldn’t read the collections"))
                case .fontBase: showToast(String(localized: "That isn’t FontBase’s folder"))
                }
            }
        }
    }

    private nonisolated static func filesRead(for urls: [URL], source: ImportedLibrary.Source) -> [String] {
        var paths: [String] = []
        var folders: [String] = []
        var info = stat()
        for url in urls {
            let path = url.path(percentEncoded: false)
            switch source {
            case .fontBook:
                paths.append(path)
            case .fontBase:
                guard let leveldb = Reachability.listing({ FontBaseImport.leveldb(in: url) }) else { continue }
                let blobs = leveldb.lastPathComponent.replacingOccurrences(of: ".leveldb", with: ".blob")
                folders += [leveldb.path(percentEncoded: false), leveldb.deletingLastPathComponent().appendingPathComponent(blobs).path(percentEncoded: false)]
            case .fontExplorer:
                if url.pathExtension.lowercased() == "fexbackup" {
                    paths.append(path)
                } else if stat(path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR {
                    let database = url.appendingPathComponent(FontExplorerImport.backupDatabase).path(percentEncoded: false)
                    guard Reachability.listing({ FileManager.default.fileExists(atPath: database) }) else { continue }
                    paths += [database, database + "-wal", database + "-journal",
                              url.appendingPathComponent(FontExplorerImport.backupPreferences).path(percentEncoded: false)]
                } else {
                    paths += [path, path + "-wal", path + "-journal",
                              url.deletingLastPathComponent().appendingPathComponent(FontExplorerImport.backupPreferences).path(percentEncoded: false)]
                }
            }
        }
        Reachability.listing {
            for folder in folders {
                guard let walker = FileManager.default.enumerator(atPath: folder) else { continue }
                while let next = walker.nextObject() as? String { paths.append(folder + "/" + next) }
            }
        }
        return paths
    }

    func reread(_ prompt: ImportPrompt) async -> ImportPrompt? {
        guard case .success(let library) = await Self.read(prompt.urls, source: prompt.source) else { return nil }
        return ImportPrompt(library: library, origin: prompt.origin, urls: prompt.urls, waitsForQuit: prompt.waitsForQuit)
    }

    private nonisolated static func read(_ urls: [URL], source: ImportedLibrary.Source) async -> Result<ImportedLibrary, Error> {
        await Task.detached(priority: .userInitiated) { () async -> Result<ImportedLibrary, Error> in
            switch source {
            case .fontExplorer:
                do { return .success(try await FontExplorerImport.read(urls[0])) } catch { return .failure(error) }
            case .fontBook:
                return .success(FontBookImport.read(urls))
            case .fontBase:
                do { return .success(try FontBaseImport.read(urls[0])) } catch { return .failure(error) }
            }
        }.value
    }

    // MARK: Importing

    static func stoppedCopying(_ count: Int, on: Int = 0, appName: String = "", again: String) -> String {
        if count == 1 {
            guard on > 0 else { return String(localized: "Stopped. The font file copied so far stays inactive. \(again)") }
            return String(localized: "Stopped. The font file copied so far stays active, as in \(appName). \(again)")
        }
        guard on > 0 else { return String(localized: "Stopped. The \(count.plain) font files copied so far stay inactive. \(again)") }
        return String(localized: "Stopped. The \(count.plain) font files copied so far stay in your library (\(on.plain) active, as in \(appName)). \(again)")
    }

    func performImport(_ prompt: ImportPrompt, choices: ImportChoices, precomputedPlan: ImportCopyPlan? = nil,
                       stage: @escaping @Sendable (ImportStage) -> Void) async -> ImportSummary? {
        let imported = prompt.library
        guard startJob(.importing) else { return nil }
        defer { endJob(.importing) }
        stage(.preparing)
        let baseData = data
        let locations = locations
        let prepared = await Task.detached(priority: .userInitiated) { () -> (
            files: [(path: String, source: String)], sources: [String], read: [String], showAdobe: Bool, on: Set<String>, reusePlan: ActivationEngine.CopyPlan?
        ) in
            var data = baseData
            let files = LibraryImport.fontFiles(imported, choices: choices, data: &data, locations: locations)
            let sources = files.map(\.source)
            let read = LibraryImport.filesAlreadyRead(imported, choices: choices, data: data, locations: locations)
            let activePaths = choices.activate ? Set(imported.active.compactMap(\.path)) : []
            let on = Set(files.filter { activePaths.contains($0.path) }.map(\.source))
            let reuse: ActivationEngine.CopyPlan?
            if let precomputedPlan, precomputedPlan.installsIntoFontLibrary == data.installsIntoFontLibrary,
               Set(sources) == precomputedPlan.sources {
                reuse = precomputedPlan.plan
            } else {
                reuse = nil
            }
            return (files, sources, read, data.showAdobeAppFolders, on, reuse)
        }.value
        guard !Task.isCancelled else { return nil }
        var downloaded = false
        guard await downloadFirst(prepared.sources + prepared.read, to: .importing, asking: {
            downloaded = true
            stage(.downloading)
        }), !Task.isCancelled else { return nil }
        guard await saveSetupSnapshot(named: "Before Import", nothingWas: "imported") else { return nil }
        if prepared.showAdobe { data.showAdobeAppFolders = true }
        // Copied outside the queue, so only after what's in it: the launch's tidying trashes what it finds in Staging, where the copies wait.
        stage(.waiting)
        let (ready, barrier) = AsyncStream<Void>.makeStream()
        guard enqueue({ _ in barrier.finish() }) else { return nil }
        for await _ in ready {}
        guard !Task.isCancelled else { return nil }
        stage(.preparing)
        holdScans()
        defer { releaseScans() }
        let files = prepared.files, on = prepared.on
        let engine = importEngine
        let keepOn = imported.source == .fontBase
        let planToUse = downloaded ? nil : prepared.reusePlan
        let installed = await engine.installOff(prepared.sources, on: on, keepOnWhenCancelled: keepOn, plan: planToUse) { done, total in
            stage(.copying(done: done, total: total))
        }
        if Task.isCancelled {
            let onCount = keepOn ? await Task.detached {
                Set(on.compactMap { installed.placed[$0] }).intersection(installed.new).count { engine.isOn($0) }
            }.value : 0
            if !installed.new.isEmpty {
                showToast(Self.stoppedCopying(installed.new.count, on: onCount, appName: imported.source.appName, again: String(localized: "Import again to finish")))
            }
            return nil
        }
        stage(.starting)
        var summary: ImportSummary?
        await enqueued { model in
            let stale = prepared.sources.filter { model.data.records.inPlace.contains($0) && installed.placed[$0] != nil }
            if !stale.isEmpty { model.data.records = await model.engine.forgetInPlace(stale, records: model.data.records) }
            let copiedFrom = Set(prepared.sources.filter { installed.placed[$0] != nil })
            let onFromApp = choices.activate ? model.library.faces(inFiles: copiedFrom).filter { $0.state.source == .otherApp } : []
            if !onFromApp.isEmpty { model.data.records = await model.engine.deactivate(onFromApp, records: model.data.records).records }
            model.clearHeldScanScope()
            let input = model.scanInput
            let scanned = try? await model.scanner.scan(input) { progress in
                switch progress {
                case .identifying(let done, let total), .updating(let done, let total): stage(.reading(done: done, total: total))
                case .finding: break
                }
            }
            let found = scanned ?? model.library
            let baseData = model.data
            let placed = installed.placed
            let newPaths = installed.new
            let applied = await Task.detached(priority: .userInitiated) {
                var copiedPaths: [String: String] = [:]
                copiedPaths.reserveCapacity(placed.count)
                for file in files { if let copy = placed[file.source] { copiedPaths[file.path] = copy } }
                let copiedInOn = Set(on.compactMap { placed[$0] })
                var updated = baseData
                let (result, rawFaces) = LibraryImport.apply(imported, choices: choices, to: &updated, library: found,
                                                             paths: copiedPaths, copiedInOn: copiedInOn)
                let copies = Set(placed.values)
                let faces = rawFaces.map { $0.copy(among: copies) }
                let copiedInOnNow = copiedInOn.intersection(newPaths)
                let turnedOn = faces.filter { $0.canActivate || copiedInOnNow.contains($0.face.path) }
                let takingOver = Set(stale.compactMap { placed[$0] }).subtracting(faces.map(\.face.path))
                let more = takingOver.isEmpty ? []
                    : found.families.flatMap(\.faces).filter { takingOver.contains($0.face.path) && $0.canActivate }
                return (updated: updated, result: result, faces: faces, turnedOn: turnedOn, more: more)
            }.value
            var updated = applied.updated
            var result = applied.result
            let faces = applied.faces, turnedOn = applied.turnedOn, more = applied.more
            result.fonts = installed.new.count
            result.notCopied = installed.failed.count
            if result.sets + result.applicationSets + result.smartSets > 0 { updated.sidebar.hidden.remove(SidebarSection.sets.key) }
            if result.tags > 0 { updated.sidebar.hidden.remove(SidebarSection.tags.key) }
            if result.classifiedFamilies > 0 { updated.sidebar.hidden.remove(SidebarSection.classifications.key) }
            model.data = updated
            if let scanned {
                let previous = model.library
                let locations = model.locations
                let rows = await model.prepare(scanned)
                let changes = await Task.detached(priority: .userInitiated) {
                    scanned.activationChanges(since: previous, locations: locations)
                }.value
                model.adoptScanned(scanned, rows: rows, changes: changes)
            } else {
                model.rescan()
            }
            if !faces.isEmpty || !more.isEmpty { model.performActivation(faces + more, named: turnedOn + more) }
            result.activated = turnedOn.count
            if choices.removeCopies, !imported.leftoverCopies.isEmpty {
                result.removedCopies = await Task.detached(priority: .userInitiated) {
                    var knownPaths = Set<String>()
                    for family in found.families {
                        for face in family.faces {
                            knownPaths.insert(face.face.path)
                            knownPaths.formUnion(face.otherCopies)
                        }
                    }
                    return LibraryImport.removeCopies(imported) { origin in
                        placed[origin] != nil || knownPaths.contains(origin)
                    }
                }.value
            }
            summary = result
        }
        return summary
    }
}

extension Library {
    var appFontFolders: [URL] {
        var folders = Set<String>()
        for face in families.lazy.flatMap(\.faces) {
            for (path, app) in [(face.face.path, face.app)] + face.copies.map({ ($0.face.path, $0.app) })
            where app != nil && !ActiveSource.isAdobeFonts(path) {
                folders.insert((path as NSString).deletingLastPathComponent)
            }
        }
        return folders.sorted().map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    func faces(inFiles paths: Set<String>) -> [LibraryFace] {
        families.flatMap(\.faces).flatMap { face in
            (paths.contains(face.face.path) ? [face] : []) + face.copies.filter { paths.contains($0.face.path) }.map(\.libraryFace)
        }
    }
}

extension LibraryFace {
    nonisolated func copy(among paths: Set<String>) -> LibraryFace {
        guard !paths.contains(face.path) else { return self }
        return copies.first { paths.contains($0.face.path) && !$0.state.isActive }?.libraryFace ?? self
    }
}

extension ImportedLibrary {
    var isEmpty: Bool {
        fontFolder == nil && otherFiles.isEmpty && sets.isEmpty && smartSets.isEmpty && tags.isEmpty && classifications.isEmpty && ratings.isEmpty
            && history.isEmpty && active.isEmpty
    }
}
