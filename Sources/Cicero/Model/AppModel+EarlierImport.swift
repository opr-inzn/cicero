import AppKit
import CiceroCore

struct EarlierImportPrompt: Identifiable {
    let id = UUID()
    let folder: WatchedFolder
    let name: String
    let files: [String]
    let copying: Int
    let intoLibrary: Bool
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
        Task {
            let (files, copying) = await Task.detached(priority: .userInitiated) {
                let existing = candidates.filter { FileManager.default.fileExists(atPath: $0) }
                let copying = existing.isEmpty ? 0 : engine.copyPlan(existing).toCopy.count
                return (existing, copying)
            }.value
            guard !files.isEmpty, job == nil, importing == nil, FontExplorerImport.earlierImportLocation(in: data)?.id == folder.id else { return }
            let styles = library.faces(inFiles: Set(files))
            let prompt = EarlierImportPrompt(folder: folder, name: data.folderNames[folder.id.uuidString] ?? folder.localizedDisplayName,
                                             files: files, copying: copying, intoLibrary: engine.importsIntoLibrary,
                                             onCount: styles.count { isOnWhereItIs($0) }, styleCount: styles.count, smartSets: smartSets)
            ask { model in
                guard model.job == nil else { return }
                guard model.importsIntoLibrary == prompt.intoLibrary else { return model.offerEarlierImportCopy() }
                model.earlierImportPrompt = prompt
            }
        }
    }

    private func earlierImportCandidates(in folder: WatchedFolder) -> [String] {
        let prefixes = FolderPath.prefixes(of: folder)
        return Set(library.families.flatMap(\.faces).flatMap { [$0.face.path] + $0.otherCopies })
            .filter { prefixes.contains(where: $0.hasPrefix) }.sorted()
    }

    private func earlierImportFiles(in folder: WatchedFolder) async -> [String] {
        let candidates = earlierImportCandidates(in: folder)
        return await Task.detached(priority: .userInitiated) {
            candidates.filter { FileManager.default.fileExists(atPath: $0) }
        }.value
    }

    func isOnWhereItIs(_ face: LibraryFace) -> Bool {
        data.records.inPlace.contains(face.face.path) || face.state.source == .otherApp
    }

    func copyEarlierImport(_ prompt: EarlierImportPrompt, stage: @escaping @Sendable (ImportStage) -> Void) async -> (count: Int, warnings: [String])? {
        let intent = activeIntent
        guard startJob(.copyingEarlierImport) else { return nil }
        defer { endJob(.copyingEarlierImport) }
        guard await saveSetupSnapshot(named: "Before Copying FontExplorer X’s Fonts", nothingWas: "copied") else { return nil }
        // Copied outside the queue, so only after what's in it: the launch's tidying trashes what it finds in Staging, where the copies wait.
        stage(.waiting)
        var files: [String] = []
        var unlisted: [String] = []
        await enqueued { model in
            files = await model.earlierImportFiles(in: prompt.folder)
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
        guard await prepareActivation() else { return nil }
        await enqueued { model in
            files = await model.earlierImportFiles(in: prompt.folder)
            unlisted = model.library.onlineOnlyFiles[prompt.folder.id] ?? []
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
        guard importsIntoLibrary == prompt.intoLibrary else { sharingChanged(); return nil }
        guard let start = await prepareLibraryForImport(files, bulk: true) else { return nil }
        let installed = await start.engine.installOff(files, plan: start.plan, first: start.first, importID: start.id,
                                                       recheck: { await self.recheckImport() }) { done, total in
            stage(.copying(done: done, total: total))
        }
        var settled = false
        defer { if !settled { finishInterruptedImport(start) } }
        if syncOn { await noteOrigins(Set(installed.new)) }
        if Task.isCancelled {
            if !installed.new.isEmpty { showToast(Self.stoppedCopying(installed.new.count, again: String(localized: "Cicero will offer the rest on the next launch"))) }
            return nil
        }
        // Every file has to be in: a location whose fonts aren't all copied would lose some as it goes.
        let missing = files.filter { installed.placed[$0] == nil }
        guard missing.isEmpty else {
            let sourceByDest = Dictionary(installed.placed.map { ($0.value, $0.key) }, uniquingKeysWith: { first, _ in first })
            await Task.detached {
                for path in installed.new {
                    if let origin = sourceByDest[path] { _ = ActivationEngine.removeVerifiedDuplicate(path, keeping: origin) }
                }
            }.value
            showToast(missing.count == 1 ? String(localized: "Couldn’t copy “\((missing[0] as NSString).lastPathComponent)”, so nothing changed")
                : String(localized: "Couldn’t copy \(missing.count.plain) font files, so nothing changed"))
            return nil
        }
        stage(.starting)
        let folder = prompt.folder
        var reportCount = false
        let copied = Set(files)
        var warnings: [String] = []
        await enqueued { model in
            let on = model.library.faces(inFiles: copied).filter { model.isOnWhereItIs($0) }
            let input = model.scanInput
            guard let scanned = try? await model.scanner.scan(input, progress: { progress in
                switch progress {
                case .identifying(let done, let total), .updating(let done, let total): stage(.reading(done: done, total: total))
                case .finding: break
                }
            }) else {
                model.showToast(String(localized: "Cicero couldn’t read the copied fonts, so it kept the previous location."))
                return
            }
            let outgoing = Set(on.map(\.face.path)).union(copied.intersection(model.data.records.inPlace))
            let wantedOn = Set(outgoing.compactMap { installed.placed[$0] })
            let foundPaths = Set(scanned.families.flatMap(\.faces).flatMap { [$0.face.path] + $0.otherCopies })
            guard Set(installed.placed.values).isSubset(of: foundPaths) else {
                model.showToast(String(localized: "Cicero couldn’t verify some copies, so it kept the previous location."))
                return
            }
            let off = prompt.intoLibrary ? [] : await model.engine.importedOffPaths(start.id, records: model.data.records)
            let plan = await ActivationRunner.importPlan(targets: wantedOn, outgoing: outgoing, placed: installed.placed,
                                                         installedOff: off)
            let outcome = await model.applyWanted(plan.wishes, cleanup: plan.cleanup, intent: intent)
            settled = await model.finishImport(start, wishes: plan.wishes, outcome: outcome)
            let allVerified = await model.engine.verifiedImport(installed.placed, active: outgoing, outcome: outcome)
            var note = outcome?.result.message ?? ""
            if plan.skipped.isEmpty && allVerified {
                model.forgetFolders([folder.id])
                reportCount = true
            } else if outcome != nil {
                let kept = String(localized: "Cicero couldn’t switch to some new copies, so it kept the previous location.")
                note = [kept, note].filter { !$0.isEmpty }.joined(separator: " ")
            }
            if !note.isEmpty {
                if reportCount { warnings.append(note) }
                else { model.showToast(note) }
            }
            model.rescan()
        }
        return reportCount ? (installed.new.count, warnings) : nil
    }
}
