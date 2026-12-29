import AppKit
import CiceroCore

struct LocationCopy {
    let folder: WatchedFolder
    let name: String
    let root: String?
    let sharedRoot: String?
    let files: [String]
    let readable: Set<String>
    let duplicates: [AddedDuplicate]
    let inLibrary: Int
    let bytes: Int64
    var removes = false
}

extension AppModel {
    func requestLocationCopy(_ id: UUID) {
        guard !refusesWhileReading(), job == nil, currentFileStage == nil else { return }
        afterSharingCheck { model in
            Task {
                guard var copy = await model.readLocation(id), model.confirmLocationCopy(&copy) else { return }
                guard model.data.fontLibrary?.path == copy.root else { return model.sharingChanged() }
                model.resolveVersions(copy)
            }
        }
    }

    private func readLocation(_ id: UUID) async -> LocationCopy? {
        guard let folder = data.folders.first(where: { $0.id == id }) else { return nil }
        checkingAdditions += 1
        defer { checkingAdditions -= 1 }
        let name = folderName(id), root = data.fontLibrary?.path, sharedRoot = sharedRoot
        if let drive = silentDrive(ofFolder: id) {
            showToast(String(localized: "“\(drive)” isn’t answering"))
            return nil
        }
        guard availability(ofFolder: id) == nil else {
            showToast(String(localized: "“\(name)” isn’t available, so nothing was added"))
            return nil
        }
        guard let files = await fontFiles(in: folder) else {
            showToast(String(localized: "No access to “\(name)”"))
            return nil
        }
        guard await downloadFirst(files, to: .copy) else { return nil }
        let faces = await Task.detached(priority: .userInitiated) { AddedDuplicates.faces(of: files).filter { !$0.value.isEmpty } }.value
        guard !faces.isEmpty else {
            showToast(String(localized: "There are no fonts Cicero can read in “\(name)”"))
            return nil
        }
        let offline = library.filesToCheck(for: Set(faces.values.joined().map(\.familyName))).filter(engine.isInFontLibrary)
        if !offline.isEmpty {
            guard await downloadFirst(offline, to: .checkAdded) else { return nil }
            await waitForScan(rescanQuietly())
        }
        let engine = engine, library = library
        let identical = await engine.identicalFiles(to: faces.keys.sorted(), records: data.records)
        let duplicates = await engine.otherVersions(of: faces.filter { identical[$0.key] == nil }, library: library, sharedRoot: sharedRoot)
        let bytes = await Task.detached { faces.keys.reduce(Int64(0)) { $0 + ((try? FileManager.default.attributesOfItem(atPath: $1)[.size] as? Int64) ?? 0) } }.value
        return LocationCopy(folder: folder, name: name, root: root, sharedRoot: sharedRoot, files: files, readable: Set(faces.keys), duplicates: duplicates,
                            inLibrary: identical.values.count(where: engine.isInFontLibrary), bytes: bytes)
    }

    private func fontFiles(in folder: WatchedFolder) async -> [String]? {
        let own = ([locations.userFonts, locations.allUsersFonts] + locations.allInactiveFolders + [data.fontLibrary?.url].compactMap(\.self)).map { $0.path + "/" }
        return await Task.detached(priority: .userInitiated) {
            let list = LibraryScanner.list(folder.url)
            return list.isWhole && LibraryScanner.opensEveryFolder(in: folder.url) ? list.paths.filter { path in !own.contains(where: path.hasPrefix) }.sorted() : nil
        }.value
    }

    private func confirmLocationCopy(_ copy: inout LocationCopy) -> Bool {
        let count = copy.readable.count, size = copy.bytes.formatted(.byteCount(style: .file))
        var detail = [count == 1 ? String(localized: "1 font, \(size).") : String(localized: "\(count.plain) fonts, \(size).")]
        if copy.inLibrary > 0 {
            detail.append(copy.inLibrary == 1 ? String(localized: "1 is already in the Library and won’t be copied again.")
                : String(localized: "\(copy.inLibrary.plain) are already in the Library and won’t be copied again."))
        }
        detail.append(String(localized: "The originals stay where they are."))
        if syncOn {
            detail.append(String(localized: "The copies are off on your other Macs at first."))
        } else if copy.sharedRoot != nil {
            detail.append(String(localized: "Sync is off on this Mac. Other Macs using this folder will still get the files."))
        }
        let alert = NSAlert()
        alert.messageText = String(localized: "Copy “\(copy.name)” to Cicero’s Library?")
        alert.informativeText = detail.joined(separator: " ")
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = String(localized: "Remove the location from Cicero afterwards")
        alert.addButton(withTitle: String(localized: "Copy"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        guard alert.runModal() == .alertFirstButtonReturn else { return false }
        copy.removes = alert.suppressionButton?.state == .on
        return true
    }

    private func resolveVersions(_ copy: LocationCopy) {
        let handling = data.duplicateHandling
        guard !copy.duplicates.isEmpty, handling != .addCopy else { return startLocationCopy(copy) }
        guard handling != .skip else { return startLocationCopy(copy, without: Set(copy.duplicates.flatMap(\.paths))) }
        let prompt = DuplicatePrompt(destination: installDestination, libraryRoot: copy.root, paths: copy.files, duplicates: copy.duplicates, handling: handling,
                                     then: { _, _, _ in }, sharedRoot: copy.sharedRoot) { model, choices in
            let replacing = copy.duplicates.filter { choices[$0.id] == .replace && $0.canReplace }
            let replaced = Set(replacing.flatMap(\.replacements).map(\.added))
            let skipped = Set(copy.duplicates.filter { choices[$0.id] == .skip }.flatMap(\.paths))
                .subtracting(copy.duplicates.filter { choices[$0.id] != .skip }.flatMap(\.paths))
            guard !replaced.isEmpty else { return model.startLocationCopy(copy, without: skipped) }
            model.addFontFiles(replaced.sorted(), resolving: replacing, choices: choices, method: .copy, then: { model, _, note in
                model.startLocationCopy(copy, without: skipped.union(replaced), note: note.message)
            }, approvedRoot: copy.sharedRoot)
        }
        ask { $0.duplicatePrompt = prompt }
    }

    private func startLocationCopy(_ copy: LocationCopy, without left: Set<String> = [], note: String = "") {
        guard startJob(.movingFonts) else {
            rescan()
            return
        }
        holdScans()
        locationCopy = Task {
            await copyLocation(copy, without: left, note: note)
            locationCopy = nil
            fileStage = nil
            endJob(.movingFonts)
            releaseScans()
            rescan()
        }
    }

    private func copyLocation(_ copy: LocationCopy, without left: Set<String>, note: String) async {
        fileStage = .preparing
        var prepared: ImportStart?, identical: [String: String] = [:], files: [String] = []
        await enqueued { model in
            guard !model.awaitingPrivateLibrary, model.data.fontLibrary?.path == copy.root else { return model.sharingChanged() }
            identical = await model.engine.identicalFiles(to: copy.readable.sorted(), records: model.data.records)
            files = copy.readable.filter { identical[$0] == nil && !left.contains($0) }.sorted()
            prepared = await model.prepareLibraryForImport(files, intoLibrary: true)
        }
        guard let start = prepared else { return }
        var engine = start.engine
        engine.comparesOnlyLibrary = true
        fileStage = .copying(0, files.count)
        let installed = await engine.installOff(files, first: start.first, importID: start.id) { done, total in
            Task { @MainActor in
                if case .copying = self.fileStage { self.fileStage = .copying(done, total) }
            }
        }
        if Task.isCancelled {
            await engine.discardCopies(Set(installed.new))
            return showToast([note, String(localized: "Stopped. No fonts were copied")].filter { !$0.isEmpty }.map(\.withFullStop).joined(separator: " "))
        }
        fileStage = .activating
        let placed = installed.placed.merging(identical.mapValues { installed.placed[$0] ?? $0 }) { first, _ in first }
        let kept = await engine.identicalCopies(placed, new: installed.new), new = Set(installed.new).intersection(kept.values)
        if syncOn { await noteOrigins(new) }
        await enqueued { model in
            guard !model.awaitingPrivateLibrary, model.data.fontLibrary?.path == engine.fontLibrary?.path else { return model.sharingChanged() }
            await model.useCopies(kept, of: copy, new: new.count, note: note)
        }
    }

    private func useCopies(_ kept: [String: String], of copy: LocationCopy, new: Int, note: String) async {
        var records = data.records
        let before = records, engine = engine
        let on = await Task.detached(priority: .userInitiated) {
            Set(kept.keys.filter { path in
                before.inPlace.contains(path) && before.temporary[path] == nil && WatchedFolder.detectAppName(forPath: path) == nil
                    && engine.isOn(before.office[path]?.path ?? path)
            })
        }.value
        for (original, path) in kept.sorted(by: { $0.key < $1.key }) where records.installedCopies[path] == nil { records.installedCopies[path] = original }
        data.records.installedCopies = records.installedCopies
        let plan = await ActivationRunner.importPlan(targets: Set(on.compactMap { kept[$0] }), outgoing: on, placed: kept)
        var wishes = plan.wishes
        for path in on { wishes[path]?.handoff = false }
        guard let outcome = await applyWanted(wishes) else { return }
        let left = copy.files.count - kept.count
        var messages = [note]
        if new > 0 {
            messages.append(new == 1 ? String(localized: "Copied 1 font to Cicero’s Library") : String(localized: "Copied \(new.plain) fonts to Cicero’s Library"))
        } else if left == 0, note.isEmpty {
            messages.append(String(localized: "These fonts were already in Cicero’s Library"))
        }
        if left > 0 { messages.append(left == 1 ? String(localized: "1 font wasn’t copied") : String(localized: "\(left.plain) fonts weren’t copied")) }
        messages.append(outcome.result.failed.isEmpty ? outcome.result.message
            : String(localized: "Some fonts couldn’t be switched to the new copies. Their originals were kept."))
        func message() -> String { messages.filter { !$0.isEmpty }.map(\.withFullStop).joined(separator: " ") }
        if copy.removes {
            if left == 0, outcome.result.failed.isEmpty, await isUnused(copy) { return await removeLocations([copy.folder.id], after: message()) }
            messages.append(String(localized: "“\(copy.name)” stays in Cicero, because not all its fonts were copied or switched"))
        }
        showToast(message())
    }

    private func isUnused(_ copy: LocationCopy) async -> Bool {
        let prefixes = FolderPath.prefixes(of: copy.folder), engine = engine
        guard !data.records.inPlace.union(data.records.temporary.keys).contains(where: { path in prefixes.contains(where: path.hasPrefix) }),
              await fontFiles(in: copy.folder) == copy.files else { return false }
        return await Task.detached { !copy.files.contains(where: engine.isOn) }.value
    }
}
