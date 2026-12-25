import AppKit
import CiceroCore

struct EarlierImportPrompt: Identifiable {
    let id = UUID()
    let folder: WatchedFolder
    let name: String
    let files: [String]
    let copying: Int
    let countedForFontLibrary: Bool
    let onCount: Int
    let styleCount: Int
    let smartSets: [String]
}

extension AppModel {
    static let declinedEarlierImportsKey = "earlierImport.declinedLocations"

    static func declinedEarlierImport(_ folder: WatchedFolder) -> Bool {
        UserDefaults.standard.stringArray(forKey: declinedEarlierImportsKey)?.contains(folder.id.uuidString) == true
    }

    func declineEarlierImport(_ prompt: EarlierImportPrompt) {
        let declined = UserDefaults.standard.stringArray(forKey: Self.declinedEarlierImportsKey) ?? []
        UserDefaults.standard.set(declined + [prompt.folder.id.uuidString], forKey: Self.declinedEarlierImportsKey)
    }

    func offerEarlierImportCopy() {
        guard job == nil, importing == nil,
              let folder = FontExplorerImport.earlierImportLocation(in: data), !Self.declinedEarlierImport(folder)
        else { return }
        let candidates = earlierImportCandidates(in: folder)
        guard !candidates.isEmpty else { return }
        let smartSets = data.smartSets.filter { $0.leafRules.contains { $0.field == .folder && $0.value == folder.id.uuidString } }.map(\.name)
        let engine = importEngine
        let intoFontLibrary = data.installsIntoFontLibrary
        Task {
            let (files, copying) = await Task.detached(priority: .userInitiated) {
                let existing = candidates.filter { FileManager.default.fileExists(atPath: $0) }
                let copying = existing.isEmpty ? 0 : engine.copyPlan(existing).toCopy.count
                return (existing, copying)
            }.value
            guard !files.isEmpty, job == nil, importing == nil, FontExplorerImport.earlierImportLocation(in: data)?.id == folder.id else { return }
            let styles = library.faces(inFiles: Set(files))
            let prompt = EarlierImportPrompt(folder: folder, name: data.folderNames[folder.id.uuidString] ?? folder.localizedDisplayName,
                                             files: files, copying: copying, countedForFontLibrary: intoFontLibrary,
                                             onCount: styles.count { isOnWhereItIs($0) }, styleCount: styles.count, smartSets: smartSets)
            ask { model in
                guard model.job == nil else { return }
                model.earlierImportPrompt = prompt
            }
        }
    }

    private func earlierImportCandidates(in folder: WatchedFolder) -> [String] {
        let prefixes = FolderPath.prefixes(of: folder)
        return Set(library.families.flatMap(\.faces).flatMap { [$0.face.path] + $0.otherCopies })
            .filter { prefixes.contains(where: $0.hasPrefix) }.sorted()
    }

    private func earlierImportFiles(in folder: WatchedFolder) -> [String] {
        earlierImportCandidates(in: folder).filter { FileManager.default.fileExists(atPath: $0) }
    }

    func isOnWhereItIs(_ face: LibraryFace) -> Bool {
        data.records.inPlace.contains(face.face.path) || face.state.source == .otherApp
    }

    func copyEarlierImport(_ prompt: EarlierImportPrompt, stage: @escaping @Sendable (ImportStage) -> Void) async -> (count: Int, warnings: [String])? {
        guard startJob(.copyingEarlierImport) else { return nil }
        defer { endJob(.copyingEarlierImport) }
        guard await saveSetupSnapshot(named: "Before Copying FontExplorer X’s Fonts", nothingWas: "copied") else { return nil }
        // Copied outside the queue, so only after what's in it: the launch's tidying trashes what it finds in Staging, where the copies wait.
        stage(.waiting)
        var files: [String] = []
        var unlisted: [String] = []
        await enqueued { model in
            files = model.earlierImportFiles(in: prompt.folder)
            unlisted = model.library.onlineOnlyFiles[prompt.folder.id] ?? []
        }
        if Task.isCancelled { return nil }
        guard await downloadFirst(files + unlisted, to: .importing, asking: { stage(.downloading) }), !Task.isCancelled else { return nil }
        if !unlisted.isEmpty {
            guard await waitForScan(rescanQuietly([prompt.folder.id])) else {
                if !Task.isCancelled { showToast(String(localized: "Couldn’t read the downloaded font files, so nothing changed")) }
                return nil
            }
        }
        var onFiles = Set<String>()
        await enqueued { model in
            files = model.earlierImportFiles(in: prompt.folder)
            unlisted = model.library.onlineOnlyFiles[prompt.folder.id] ?? []
            onFiles = Set(model.library.faces(inFiles: Set(files)).filter { model.isOnWhereItIs($0) }.map(\.face.path))
        }
        if Task.isCancelled { return nil }
        // Forgetting the location while a file of it is online only would drop that font from the library.
        let stillOnline = await Task.detached { [files] in Set(Reachability.onlineOnly(among: files).paths) }.value.union(unlisted).count
        guard stillOnline == 0 else {
            showToast(stillOnline == 1 ? String(localized: "A font file is online only again, so nothing changed")
                : String(localized: "\(stillOnline.plain) font files are online only again, so nothing changed"))
            return nil
        }
        holdScans()
        defer { releaseScans() }
        let installed = await importEngine.installOff(files, on: onFiles) { done, total in stage(.copying(done: done, total: total)) }
        if Task.isCancelled {
            if !installed.new.isEmpty { showToast(Self.stoppedCopying(installed.new.count, again: String(localized: "Cicero will offer the rest on the next launch"))) }
            return nil
        }
        // Every file has to be in: a location whose fonts aren't all copied would lose some as it goes.
        let missing = files.filter { installed.placed[$0] == nil }
        guard missing.isEmpty else {
            for path in installed.new { try? FileManager.default.removeItem(atPath: path) }
            showToast(missing.count == 1 ? String(localized: "Couldn’t copy “\((missing[0] as NSString).lastPathComponent)”, so nothing changed")
                : String(localized: "Couldn’t copy \(missing.count.plain) font files, so nothing changed"))
            return nil
        }
        stage(.starting)
        let folder = prompt.folder
        let copied = Set(files)
        var warnings: [String] = []
        await enqueued { model in
            let on = model.library.faces(inFiles: copied).filter { model.isOnWhereItIs($0) }
            if !on.isEmpty {
                let result = await model.engine.deactivate(on, records: model.data.records)
                model.data.records = result.records
                if !result.failed.isEmpty { warnings.append(result.message) }
            }
            model.forgetFolders([folder.id])
            let input = model.scanInput
            let scanned = try? await model.scanner.scan(input) { progress in
                switch progress {
                case .identifying(let done, let total), .updating(let done, let total): stage(.reading(done: done, total: total))
                case .finding: break
                }
            }
            let wanted = Set(on.compactMap { installed.placed[$0.face.path] })
            let copies = (scanned ?? model.library).faces(inFiles: wanted).filter(\.canActivate)
            if !copies.isEmpty {
                let result = await model.engine.activate(copies, method: .inPlace, records: model.data.records)
                model.data.records = result.records
                if !result.failed.isEmpty { warnings.append(result.message) }
            }
            if scanned == nil, !wanted.isEmpty { warnings.append(String(localized: "Couldn’t check which fonts were active")) }
            model.rescan()
        }
        return (installed.new.count, warnings)
    }
}
