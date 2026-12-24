import AppKit
import CiceroCore
import UniformTypeIdentifiers

struct ImportDisplay: Sendable {
    let plainSets: [ImportedSet]
    let plainSetIDs: [String]
    let applicationSets: [ImportedSet]
    let applicationSetIDs: [String]
    let selectableSmartSetIDs: [String]
    let setDetails: [String: String]
    let smartSetDetails: [String: String]
    let tagsDetail: String
    let classificationsDetail: String
    let leftoverFolder: String
    let estimatedRows: Int

    nonisolated init(library: ImportedLibrary) {
        let plain = library.sets.filter { !$0.isApplicationSet && !$0.isFolder }
        let appSets = library.sets.filter { $0.isApplicationSet && !$0.isFolder }
        plainSets = plain
        plainSetIDs = plain.map(\.id)
        applicationSets = appSets
        applicationSetIDs = appSets.map(\.id)
        selectableSmartSetIDs = library.smartSets.filter(\.unsupported.isEmpty).map(\.id)

        var details: [String: String] = [:]
        details.reserveCapacity(plain.count + appSets.count)
        for set in plain + appSets {
            var parts: [String] = []
            if !set.families.isEmpty {
                parts.append(set.families.count == 1 ? String(localized: "1 family") : String(localized: "\(set.families.count.plain) families"))
            }
            if !set.fonts.isEmpty {
                parts.append(set.fonts.count == 1 ? String(localized: "1 style") : String(localized: "\(set.fonts.count.plain) styles"))
            }
            let contents = parts.isEmpty ? String(localized: "Empty") : parts.listed()
            if set.apps.isEmpty {
                details[set.id] = contents
            } else {
                let apps = set.apps.map { (($0 as NSString).lastPathComponent as NSString).deletingPathExtension }
                details[set.id] = String(localized: "For \(apps.listed()) · \(contents)")
            }
        }
        setDetails = details

        var smartDetails: [String: String] = [:]
        smartDetails.reserveCapacity(library.smartSets.count)
        for smart in library.smartSets {
            if smart.unsupported.isEmpty {
                smartDetails[smart.id] = switch smart.rules.count {
                case 0: String(localized: "No rules")
                case 1: String(localized: "1 rule")
                default: smart.matchAll ? String(localized: "\(smart.rules.count.plain) rules, all of them") : String(localized: "\(smart.rules.count.plain) rules, any of them")
                }
            } else {
                smartDetails[smart.id] = String(localized: "Cicero has no rule for \(smart.unsupported.listed()).")
            }
        }
        smartSetDetails = smartDetails

        if library.tags.isEmpty {
            tagsDetail = ""
        } else if library.source == .fontBase {
            tagsDetail = String(localized: "\(library.tags.map(\.name).listed()), given to each family whose styles have the tag.")
        } else {
            tagsDetail = String(localized: "\(library.tags.map(\.name).listed()), given to each family whose styles have the label.")
        }

        if library.classifications.isEmpty {
            classificationsDetail = ""
        } else {
            var ownNames = Set<String>()
            for item in library.classifications where item.builtIn == nil { ownNames.insert(item.name) }
            let own = ownNames.sorted()
            let count = library.classifications.count
            let first = count == 1
                ? String(localized: "1 classified style. A family goes in the classification most of its styles have, unless you’ve chosen one for it.")
                : String(localized: "\(count.plain) classified styles. A family goes in the classification most of its styles have, unless you’ve chosen one for it.")
            classificationsDetail = own.isEmpty ? first : first + " " + String(localized: "Your own, \(own.map { String(localized: "“\($0)”") }.listed()), come along.")
        }

        let folder = ((library.leftoverCopies.first ?? "") as NSString).deletingLastPathComponent
        leftoverFolder = (folder as NSString).abbreviatingWithTildeInPath

        var rows = 0
        if library.fontFolder != nil { rows += 1 }
        if !library.otherFiles.isEmpty { rows += 1 }
        rows += plain.count + appSets.count + library.smartSets.count
        if !library.tags.isEmpty { rows += 1 }
        if !library.classifications.isEmpty { rows += 1 }
        if !library.ratings.isEmpty { rows += 1 }
        if !library.comments.isEmpty { rows += 1 }
        if !library.history.isEmpty { rows += 1 }
        if !library.active.isEmpty { rows += 1 }
        if !library.leftoverCopies.isEmpty { rows += 1 }
        rows += library.notes.count
        estimatedRows = rows
    }
}

struct ImportPrompt: Identifiable, Sendable {
    let id = UUID()
    let library: ImportedLibrary
    let display: ImportDisplay
    let origin: String
    var urls: [URL] = []
    var waitsForQuit = false

    var source: ImportedLibrary.Source { library.source }
}

struct ImportCopyPlan: Sendable {
    let sources: Set<String>
    let plan: ActivationEngine.CopyPlan
    let installsIntoFontLibrary: Bool
    let destinationRoot: String
    let destinationVolume: String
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
            case .success(let read) where job != nil:
                read.library.discard()
                showToast(job?.waitMessage ?? "")
            case .success(let read) where read.library.isEmpty:
                read.library.discard()
                showToast(source == .fontBook ? String(localized: "No collections Cicero can import") : String(localized: "Nothing found to import"))
            case .success(let read):
                let waits = source == .fontBase && urls.count == 1 && FontBaseImport.isThisMacs(urls[0])
                let prompt = ImportPrompt(library: read.library, display: read.display, origin: origin, urls: urls, waitsForQuit: waits)
                ask { model in
                    if let job = model.job {
                        prompt.library.discard()
                        return model.showToast(job.waitMessage)
                    }
                    #if CICERO_MEASURE
                    let opening = Measurements.begin("import.open")
                    #endif
                    model.importing = prompt
                    #if CICERO_MEASURE
                    opening.end(detail: "\(prompt.display.estimatedRows) rows")
                    let openFrame = Measurements.begin("import.open.frame")
                    DispatchQueue.main.async {
                        openFrame.end(detail: "\(prompt.display.estimatedRows) rows")
                        Measurements.flush()
                    }
                    #endif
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
        guard case .success(let read) = await Self.read(prompt.urls, source: prompt.source) else { return nil }
        return ImportPrompt(library: read.library, display: read.display, origin: prompt.origin, urls: prompt.urls, waitsForQuit: prompt.waitsForQuit)
    }

    private nonisolated static func read(_ urls: [URL], source: ImportedLibrary.Source) async -> Result<(library: ImportedLibrary, display: ImportDisplay), Error> {
        await Task.detached(priority: .userInitiated) { () async -> Result<(library: ImportedLibrary, display: ImportDisplay), Error> in
            let library: ImportedLibrary
            switch source {
            case .fontExplorer:
                do { library = try await FontExplorerImport.read(urls[0]) } catch { return .failure(error) }
            case .fontBook:
                library = FontBookImport.read(urls)
            case .fontBase:
                do { library = try FontBaseImport.read(urls[0]) } catch { return .failure(error) }
            }
            return .success((library, ImportDisplay(library: library)))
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
            let currentRoot = data.installsIntoFontLibrary
                ? (data.fontLibrary?.url ?? locations.defaultFontLibrary)
                : locations.userFonts
            let currentDest = ActivationEngine.destinationIdentity(for: currentRoot)
            if let precomputedPlan, precomputedPlan.installsIntoFontLibrary == data.installsIntoFontLibrary,
               precomputedPlan.destinationRoot == currentDest.root,
               precomputedPlan.destinationVolume == currentDest.volume,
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
        let baseEngine = engine, currentLibrary = library
        let engine = await Task.detached(priority: .userInitiated) {
            var copy = baseEngine
            copy.appFontFolders = currentLibrary.appFontFolders
            return copy
        }.value
        guard !Task.isCancelled else { return nil }
        let keepOn = imported.source == .fontBase
        let planToUse = downloaded ? nil : prepared.reusePlan
        #if CICERO_MEASURE
        let copyMeasure = Measurements.begin("import.copy")
        #endif
        let installed = await engine.installOff(prepared.sources, on: on, keepOnWhenCancelled: keepOn, plan: planToUse) { done, total in
            stage(.copying(done: done, total: total))
        }
        #if CICERO_MEASURE
        copyMeasure.end(detail: "\(installed.new.count) copied")
        #endif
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
            let copiedFrom = Set(prepared.sources.filter { installed.placed[$0] != nil })
            let onFromApp = choices.activate ? model.library.faces(inFiles: copiedFrom).filter { $0.state.source == .otherApp } : []
            let activeOutgoing = Set(onFromApp.map(\.face.path)).union(stale)
            model.clearHeldScanScope()
            let input = model.scanInput
            #if CICERO_MEASURE
            let scanMeasure = Measurements.begin("import.scan")
            #endif
            let scanned = try? await model.scanner.scan(input) { progress in
                switch progress {
                case .identifying(let done, let total), .updating(let done, let total): stage(.reading(done: done, total: total))
                case .finding: break
                }
            }
            #if CICERO_MEASURE
            scanMeasure.end(detail: "\(scanned?.families.count ?? 0) families")
            #endif
            let found = scanned ?? model.library
            let previousLibrary = model.library
            let baseData = model.data
            let locations = model.locations
            let placed = installed.placed
            let newPaths = installed.new
            let currentGroupRevision = model.groupRevision
            let setsKey = SidebarSection.sets.key
            let tagsKey = SidebarSection.tags.key
            let classificationsKey = SidebarSection.classifications.key
            #if CICERO_MEASURE
            let applyMeasure = Measurements.begin("import.apply")
            #endif
            let applied = await Task.detached(priority: .userInitiated) {
                var copiedPaths: [String: String] = [:]
                copiedPaths.reserveCapacity(placed.count)
                for file in files { if let copy = placed[file.source] { copiedPaths[file.path] = copy } }
                let copiedInOn = Set(on.compactMap { placed[$0] })
                var updated = baseData
                var (result, rawFaces) = LibraryImport.apply(imported, choices: choices, to: &updated, library: found,
                                                             paths: copiedPaths, copiedInOn: copiedInOn)
                result.fonts = newPaths.count
                result.notCopied = installed.failed.count
                if result.sets + result.applicationSets + result.smartSets > 0 { updated.sidebar.hidden.remove(setsKey) }
                if result.tags > 0 { updated.sidebar.hidden.remove(tagsKey) }
                if result.classifiedFamilies > 0 { updated.sidebar.hidden.remove(classificationsKey) }
                let copies = Set(placed.values)
                let faces = rawFaces.map { $0.copy(among: copies) }
                let copiedInOnNow = copiedInOn.intersection(newPaths)
                let turnedOn = faces.filter { $0.canActivate || copiedInOnNow.contains($0.face.path) }
                let takingOver = Set(stale.compactMap { placed[$0] }).subtracting(faces.map(\.face.path))
                let more = takingOver.isEmpty ? []
                    : found.families.flatMap(\.faces).filter { takingOver.contains($0.face.path) && $0.canActivate }
                let hasGroupChange = updated.foundryOverrides != baseData.foundryOverrides
                    || updated.foundryRenames != baseData.foundryRenames
                    || updated.classifications != baseData.classifications
                    || updated.classificationOverrides != baseData.classificationOverrides
                    || updated.classificationRenames != baseData.classificationRenames
                    || updated.showSystemFonts != baseData.showSystemFonts
                    || updated.showCreativeCloudFonts != baseData.showCreativeCloudFonts
                let tagDots = AppModel.computeTagDots(for: updated)
                let changes = scanned.map { $0.activationChanges(since: previousLibrary, locations: locations) }
                return (updated: updated, result: result, faces: faces, turnedOn: turnedOn, more: more,
                        hasGroupChange: hasGroupChange, tagDots: tagDots, changes: changes)
            }.value
            #if CICERO_MEASURE
            applyMeasure.end(detail: "\(applied.result.sets) sets")
            #endif
            let nextGroupRevision = applied.hasGroupChange ? currentGroupRevision &+ 1 : currentGroupRevision
            let preparedScan = if let scanned {
                await model.prepare(scanned, data: applied.updated, nextGroupRevision: nextGroupRevision)
            } else {
                nil as AppModel.PreparedScan?
            }
            var result = applied.result
            let faces = applied.faces, turnedOn = applied.turnedOn, more = applied.more
            #if CICERO_MEASURE
            let publishMeasure = Measurements.begin("import.publish")
            #endif
            model.applyImported(data: applied.updated, scanned: scanned, prepared: preparedScan,
                                changes: applied.changes, tagDots: applied.tagDots, hasGroupChange: applied.hasGroupChange)
            var wishes: [String: UnsettledEntry] = [:]
            var incomingForOrigin: [String: String] = [:]
            for (origin, dest) in placed { incomingForOrigin[origin] = dest }
            for face in faces + more {
                wishes[face.face.path] = UnsettledEntry.capture(face.face.path, wantOn: true)
            }
            for outgoing in activeOutgoing where wishes[outgoing]?.wantOn != true {
                if let dest = incomingForOrigin[outgoing], dest != outgoing, wishes[dest] != nil {
                    wishes[outgoing] = UnsettledEntry.capture(outgoing, wantOn: false, after: [dest])
                } else if stale.contains(outgoing) {
                    wishes[outgoing] = UnsettledEntry.capture(outgoing, wantOn: false)
                }
            }
            let settledOutcome = wishes.isEmpty ? nil : await model.applyWanted(wishes)
            if let outcome = settledOutcome {
                model.updateOfficeConflicts(outcome.result.officeConflicts, records: model.data.records, only: Set(wishes.keys))
                if !outcome.result.failed.isEmpty, !outcome.result.message.isEmpty {
                    model.showToast(outcome.result.message)
                }
                model.rescanQuietly()
            }
            #if CICERO_MEASURE
            publishMeasure.end(detail: "\(found.families.count) families")
            let publishFrame = Measurements.begin("import.publish.frame")
            DispatchQueue.main.async {
                publishFrame.end(detail: "\(found.families.count) families")
                Measurements.flush()
            }
            #endif
            result.activated = settledOutcome?.result.confirmedOn.count ?? turnedOn.count
            let persisted: Bool
            if wishes.isEmpty { persisted = await model.store.flushDurably() }
            else { persisted = settledOutcome?.saved == true }
            if scanned != nil, persisted, choices.removeCopies, !imported.leftoverCopies.isEmpty {
                let confirmedOn = settledOutcome?.result.confirmedOn ?? []
                let confirmedOff = settledOutcome?.result.confirmedOff ?? []
                let requiredOn = Set(wishes.filter { $0.value.wantOn }.keys)
                let requiredOff = Set(wishes.filter { !$0.value.wantOn }.keys)
                let sessionActive = Set(model.data.records.temporary.keys)
                result.removedCopies = await Task.detached(priority: .userInitiated) {
                    var knownPaths = Set<String>()
                    for family in found.families {
                        for face in family.faces {
                            knownPaths.insert(face.face.path)
                            knownPaths.formUnion(face.otherCopies)
                        }
                    }
                    return LibraryImport.removeCopies(imported) { origin in
                        if requiredOff.contains(origin), !confirmedOff.contains(origin) { return [] }
                        if sessionActive.contains(origin) { return [] }
                        var kept: [String] = []
                        if let dest = placed[origin] {
                            if requiredOn.contains(dest), !confirmedOn.contains(dest) { return [] }
                            kept.append(dest)
                        }
                        if knownPaths.contains(origin) { kept.append(origin) }
                        return kept
                    }
                }.value
            }
            summary = result
        }
        return summary
    }
}

extension Library {
    nonisolated var appFontFolders: [URL] {
        var folders = Set<String>()
        for family in families {
            for face in family.faces {
                if face.app != nil, !ActiveSource.isAdobeFonts(face.face.path) {
                    folders.insert((face.face.path as NSString).deletingLastPathComponent)
                }
                for copy in face.copies where copy.app != nil && !ActiveSource.isAdobeFonts(copy.face.path) {
                    folders.insert((copy.face.path as NSString).deletingLastPathComponent)
                }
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
