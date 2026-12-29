import AppKit
import CiceroCore

struct LocationCopy {
    let folder: WatchedFolder
    let name: String
    let root: String?
    let former: URL?
    let sharedRoot: String?
    let files: [String]
    let readable: Set<String>
    let duplicates: [AddedDuplicate]
    let inLibrary: Int
    let bytes: Int64
    var removes = false
    var left: Set<String> = []
    var replacements: [FileReplacement] = []
}

extension AppModel {
    func requestLocationCopy(_ id: UUID) {
        guard !refusesWhileReading(), job == nil, currentFileStage == nil, locationCopy == nil else { return }
        afterSharingCheck { model in
            model.locationCopy = Task {
                let read = await model.readLocation(id), cancelled = Task.isCancelled
                model.locationCopy = nil
                guard var copy = read, !cancelled, model.confirmLocationCopy(&copy) else { return }
                guard model.data.fontLibrary?.path == copy.root else { return model.sharingChanged() }
                model.resolveVersions(copy)
            }
        }
    }

    private func engine(copyingInto former: URL?) -> ActivationEngine {
        var engine = incomingEngine(intoLibrary: true)
        if data.fontLibrary == nil { engine.fontLibrary = former }
        engine.comparesOnlyLibrary = true
        return engine
    }

    private func readLocation(_ id: UUID) async -> LocationCopy? {
        guard let folder = data.folders.first(where: { $0.id == id }), data.fontLibraryLocation?.id != id else { return nil }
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
        var former = data.formerFontLibrary
        if let url = former, !(await data.canResumeFontLibrary(at: url, locations: locations)) { former = nil }
        let engine = engine(copyingInto: former)
        let list = await Self.fontFiles(in: folder.url, without: ownFontFolders(engine))
        guard !Task.isCancelled else { return nil }
        guard let files = list else {
            showToast(String(localized: "No access to “\(name)”"))
            return nil
        }
        guard await downloadFirst(files, to: .copy) else { return nil }
        let faces = await engine.readFonts(files)
        guard !Task.isCancelled else { return nil }
        guard !faces.isEmpty else {
            showToast(String(localized: "There are no fonts Cicero can read in “\(name)”"))
            return nil
        }
        let offline = library.filesToCheck(for: Set(faces.values.joined().map(\.familyName))).filter(engine.isInFontLibrary)
        if !offline.isEmpty {
            guard await downloadFirst(offline, to: .checkAdded) else { return nil }
            await waitForScan(rescanQuietly())
        }
        let identical = await engine.identicalFiles(to: faces.keys.sorted(), records: data.records)
        let duplicates = await engine.otherVersions(of: faces.filter { identical[$0.key] == nil }, library: library, sharedRoot: sharedRoot)
        let bytes = await Task.detached { faces.keys.reduce(Int64(0)) { $0 + ((try? FileManager.default.attributesOfItem(atPath: $1)[.size] as? Int64) ?? 0) } }.value
        return LocationCopy(folder: folder, name: name, root: root, former: former, sharedRoot: sharedRoot, files: files, readable: Set(faces.keys),
                            duplicates: duplicates, inLibrary: identical.values.count(where: engine.isInFontLibrary), bytes: bytes)
    }

    private func ownFontFolders(_ engine: ActivationEngine) -> [String] {
        ([locations.userFonts, locations.allUsersFonts] + locations.allInactiveFolders + [engine.fontLibrary].compactMap(\.self)).map { $0.path + "/" }
    }

    @concurrent
    private nonisolated static func fontFiles(in folder: URL, without own: [String]) async -> [String]? {
        let list = LibraryScanner.list(folder)
        return list.isWhole && LibraryScanner.opensEveryFolder(in: folder) ? list.paths.filter { path in !own.contains(where: path.hasPrefix) }.sorted() : nil
    }

    private func confirmLocationCopy(_ copy: inout LocationCopy) -> Bool {
        let count = copy.readable.count, size = copy.bytes.formatted(.byteCount(style: .file))
        var detail = [count == 1 ? String(localized: "1 font, \(size).") : String(localized: "\(count.plain) fonts, \(size).")]
        if copy.inLibrary > 0 {
            detail.append(copy.inLibrary == 1 ? String(localized: "1 is already in the Library and won’t be copied again.")
                : String(localized: "\(copy.inLibrary.plain) are already in the Library and won’t be copied again."))
        }
        detail.append(String(localized: "The originals stay where they are."))
        if let former = copy.former {
            detail.append(String(localized: "The folder “\(SyncPlace.displayPath(former.path))” becomes Cicero’s Library again."))
        }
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
        var copy = copy
        guard handling != .skip else {
            copy.left = Set(copy.duplicates.flatMap(\.paths))
            return startLocationCopy(copy)
        }
        let prompt = DuplicatePrompt(destination: installDestination, libraryRoot: copy.root, paths: copy.files, duplicates: copy.duplicates, handling: handling,
                                     then: { _, _, _ in }, sharedRoot: copy.sharedRoot) { [copy] model, choices in
            var copy = copy
            copy.replacements = copy.duplicates.filter { choices[$0.id] == .replace && $0.canReplace }.flatMap(\.replacements)
            copy.left = Set(copy.duplicates.filter { choices[$0.id] == .skip }.flatMap(\.paths))
                .subtracting(copy.duplicates.filter { choices[$0.id] != .skip }.flatMap(\.paths)).union(copy.replacements.map(\.added))
            let apps = copy.replacements.isEmpty ? [] : model.openAppsKeepingFonts
            guard !apps.isEmpty else { return model.startLocationCopy(copy) }
            let question = OpenAppsReplacePrompt(apps: apps) { [copy] in $0.startLocationCopy(copy) }
            model.ask(next: true) { $0.openAppsReplacePrompt = question }
        }
        ask { $0.duplicatePrompt = prompt }
    }

    private func startLocationCopy(_ copy: LocationCopy) {
        guard locationCopy == nil, startJob(.movingFonts) else { return }
        holdScans()
        fileStage = .preparing
        locationCopy = Task {
            await copyLocation(copy)
            locationCopy = nil
            fileStage = nil
            endJob(.movingFonts)
            releaseScans()
            rescan()
        }
    }

    private func copyLocation(_ copy: LocationCopy) async {
        let identical = await engine(copyingInto: copy.former).identicalFiles(to: copy.readable.sorted(), records: data.records)
        let files = copy.readable.filter { identical[$0] == nil && !copy.left.contains($0) }.sorted()
        var prepared: ImportStart?, before = data, after = data
        await enqueued { model in
            guard model.locationCopy?.isCancelled == false else { return }
            guard !model.awaitingPrivateLibrary, model.data.fontLibrary?.path == copy.root else { return model.sharingChanged() }
            before = model.data
            prepared = await model.prepareLibraryForImport(files.isEmpty && copy.root == nil ? copy.readable.sorted() : files, intoLibrary: true)
            after = model.data
        }
        guard let start = prepared else {
            if Task.isCancelled { showToast(String(localized: "Stopped. No fonts were copied")) }
            return
        }
        var engine = start.engine
        engine.comparesOnlyLibrary = true
        fileStage = .copying(0, files.count)
        let installed = await engine.installOff(files, importID: start.id) { done, total in
            Task { @MainActor in
                if case .copying = self.fileStage { self.fileStage = .copying(done, total) }
            }
        }
        var made = Dictionary(installed.placed.map { ($0.value, $0.key) }) { first, _ in first }.filter { installed.new.contains($0.key) }
        if let first = start.first { made[first] = files.first ?? copy.readable.min() }
        var kept = await engine.identicalCopies(installed.placed.merging(identical.filter { engine.isInFontLibrary($0.value) }) { first, _ in first })
        if Task.isCancelled || copy.former.map({ $0.path != engine.fontLibrary?.path }) == true {
            fileStage = .removing(0, made.count)
            let left = await engine.removeCopies(made) { done, total in
                Task { @MainActor in
                    if case .removing = self.fileStage { self.fileStage = .removing(done, total) }
                }
            }
            fileStage = .finishing
            await enqueued { $0.leaveStartedLibrary(before, after: after, empty: left == 0) }
            return showToast(left == 0 ? String(localized: "Stopped. No fonts were copied")
                : Self.stoppedCopying(left, again: "").trimmingCharacters(in: .whitespaces))
        }
        fileStage = .activating
        let new = Set(made.keys).intersection(kept.values)
        let unchecked = await engine.removeCopies(made.filter { !new.contains($0.key) })
        if syncOn { await noteOrigins(new) }
        await enqueued { model in
            guard !model.awaitingPrivateLibrary, model.data.fontLibrary?.path == engine.fontLibrary?.path else { return model.sharingChanged() }
            let replaced = await model.replaceVersions(copy)
            kept = await engine.unchangedCopies(kept)
            kept.merge(await engine.identicalCopies(replaced.placed)) { first, _ in first }
            for (path, same) in identical where kept[path] == nil { kept[path] = kept[same] }
            await model.useCopies(kept, of: copy, new: new.intersection(kept.values).count, unchecked: unchecked, replaced: replaced)
        }
    }

    private func leaveStartedLibrary(_ before: UserData, after: UserData, empty: Bool) {
        guard before.fontLibrary == nil, let started = after.fontLibrary, data.fontLibrary?.path == started.path, !syncOn,
              before.formerFontLibrary == started.url || empty && !ActivationEngine.hasFontFiles(in: started.url) else { return }
        var changed = data
        changed.undoChange(from: before, to: after)
        changed.fontLibraryPath = before.fontLibraryPath
        changed.installsIntoFontLibrary = before.installsIntoFontLibrary
        data = changed
        watchSync()
    }

    private func replaceVersions(_ copy: LocationCopy) async -> (placed: [String: String], wereOn: [String], message: String) {
        guard !copy.replacements.isEmpty, await sharingStillMatches(copy.sharedRoot), await prepareActivation() else { return ([:], [], "") }
        fileStage = .replacing
        let records = data.records, engine = engine, olds = Set(copy.replacements.map(\.old))
        let wereOn = await Task.detached { olds.filter { records.inPlace.contains($0) && engine.isOn(records.office[$0]?.path ?? $0) } }.value
        let result = await engine.replace(copy.replacements, moving: false, records: records)
        let done = olds.subtracting(result.failed)
        finishReplacing(done, records: result.records, placed: result.placed)
        if !result.failed.isEmpty { ask { $0.replacementFailure = result.message } }
        if syncOn { await noteOrigins(Set(done.map { result.placed[$0] ?? $0 })) }
        fileStage = .activating
        let placed = copy.replacements.filter { done.contains($0.old) }.map { ($0.added, result.placed[$0.old] ?? $0.old) }
        return (Dictionary(placed) { first, _ in first }, wereOn.map { result.placed[$0] ?? $0 }, result.failed.isEmpty ? result.message : "")
    }

    private func useCopies(_ kept: [String: String], of copy: LocationCopy, new: Int, unchecked: Int,
                           replaced: (placed: [String: String], wereOn: [String], message: String)) async {
        let before = data.records, engine = engine
        let found = await Task.detached(priority: .userInitiated) {
            Set(kept.keys.filter { path in
                before.inPlace.contains(path) && before.temporary[path] == nil && WatchedFolder.detectAppName(forPath: path) == nil
                    && engine.isOn(before.office[path]?.path ?? path)
            })
        }.value
        let partlyOff = await engine.partlyOffCollections(found.union(found.compactMap { kept[$0] }))
        let on = found.filter { !partlyOff.contains($0) && !partlyOff.contains(kept[$0] ?? $0) }
        var links = data.records.installedCopies
        for (original, path) in kept.sorted(by: { $0.key < $1.key }) where links[path] == nil { links[path] = original }
        data.records.installedCopies = links
        let plan = await ActivationRunner.importPlan(targets: Set(on.compactMap { kept[$0] }), outgoing: on, placed: kept)
        guard let outcome = await applyWanted(plan.wishes) else { return }
        let result = outcome.result, stillOn = data.records.inPlace
        let back = Set(on.filter(stillOn.contains).compactMap { kept[$0] })
            .subtracting(on.filter { !stillOn.contains($0) }.compactMap { kept[$0] })
            .filter { result.confirmedOn.contains($0) && !before.inPlace.contains($0) }
        if !back.isEmpty { _ = await applyWanted(UnsettledEntry.capture(back, wantOn: false)) }
        let left = Set(copy.files).subtracting(kept.keys).count, switched = result.failed.isEmpty && on == found
        var messages = [replaced.message]
        if new > 0 {
            messages.append(new == 1 ? String(localized: "Copied 1 font to Cicero’s Library") : String(localized: "Copied \(new.plain) fonts to Cicero’s Library"))
        } else if left == 0, replaced.placed.isEmpty {
            messages.append(String(localized: "These fonts were already in Cicero’s Library"))
        }
        if left > 0 { messages.append(left == 1 ? String(localized: "1 font wasn’t copied") : String(localized: "\(left.plain) fonts weren’t copied")) }
        if unchecked > 0 {
            messages.append(unchecked == 1 ? String(localized: "1 file couldn’t be checked and stays in Cicero’s Library")
                : String(localized: "\(unchecked.plain) files couldn’t be checked and stay in Cicero’s Library"))
        }
        messages.append(switched ? result.message : String(localized: "Some fonts couldn’t be switched to the new copies. Their originals were kept."))
        func message() -> String { messages.filter { !$0.isEmpty }.map(\.withFullStop).joined(separator: " ") }
        if copy.removes {
            if left == 0, switched, await isUnused(copy, replaced: replaced.wereOn) { return await removeLocations([copy.folder.id], after: message()) }
            messages.append(String(localized: "“\(copy.name)” stays in Cicero, because not all its fonts were copied or switched"))
        }
        showToast(message())
    }

    private func isUnused(_ copy: LocationCopy, replaced: [String]) async -> Bool {
        let prefixes = FolderPath.prefixes(of: copy.folder), engine = engine, records = data.records
        guard !records.inPlace.union(records.temporary.keys).contains(where: { path in prefixes.contains(where: path.hasPrefix) }),
              await Self.fontFiles(in: copy.folder.url, without: ownFontFolders(engine)) == copy.files else { return false }
        return await Task.detached {
            !copy.files.contains(where: engine.isOn) && replaced.allSatisfy { engine.isOn(records.office[$0]?.path ?? $0) }
        }.value
    }
}
