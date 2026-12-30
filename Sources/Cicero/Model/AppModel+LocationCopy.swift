import AppKit
import CiceroCore

struct LocationCopy {
    let folder: WatchedFolder
    let name: String
    let root: String?
    let former: URL?
    let files: [String: [Int64]]
    let library: [String: [Int64]]
    let readable: [String]
    let leftOut: Set<String>
    let leftOutNames: [String]
    let unreadable: Int
    let identical: [String: String]
    let bytes: Int64
    var holdsAdobeFonts = false
    let moves: Bool
    var removes = false
    var updates = false
    var drives: TrashDrives?
}

extension AppModel {
    func requestLocationCopy(_ id: UUID, moving: Bool = false) {
        guard !refusesWhileReading(), canCopyLocation else { return }
        afterSharingCheck { model in
            guard !model.refusesWhileReading(), model.canCopyLocation, !model.foldersLeaving.contains(id),
                  let folder = model.data.folders.first(where: { $0.id == id }) else { return }
            model.copiedLocation = folder
            model.locationCopy = Task {
                let read = await model.readLocation(id, moving: moving), cancelled = Task.isCancelled
                model.locationCopy = nil
                guard let copy = read, !cancelled else { return }
                model.askLocationCopy(copy)
            }
        }
    }

    private func askLocationCopy(_ asked: LocationCopy) {
        let sharing = [syncOn, libraryShared]
        locationCopy = Task {
            let answer: LocationCopy? = await Self.outsideTasks {
                var copy = asked
                return self.confirmLocationCopy(&copy) ? copy : nil
            }
            let cancelled = Task.isCancelled
            locationCopy = nil
            guard let copy = answer, !cancelled else { return }
            guard data.fontLibrary?.path == copy.root, [syncOn, libraryShared] == sharing else { return sharingChanged() }
            guard !foldersLeaving.contains(copy.folder.id), data.folders.contains(where: { $0.id == copy.folder.id && $0.path == copy.folder.path }) else {
                return showToast(String(localized: "“\(copy.name)” changed. Try again."))
            }
            guard syncReady, !syncBusy, job != nil || canCopyLocation else { return showToast(String(localized: "Cicero is still changing fonts. Try again when it’s done.")) }
            startLocationCopy(copy)
        }
    }

    // Not from a task: while an alert is open, no other main-actor task would run and requests from the CLI would fail.
    static func outsideTasks<T: Sendable>(_ ask: @escaping @MainActor () -> T) async -> T {
        await withCheckedContinuation { continuation in
            RunLoop.main.perform { MainActor.assumeIsolated { continuation.resume(returning: ask()) } }
        }
    }

    var canCopyLocation: Bool { job == nil && locationCopy == nil && switchingCopies.isEmpty && currentFileStage == nil }

    func refusesRemoval(of ids: Set<UUID>) -> Bool {
        guard locationCopy != nil, let copied = copiedLocation?.path,
              data.folders.contains(where: { ids.contains($0.id) && (copied + "/").hasPrefix($0.path + "/") }) else { return false }
        showToast(String(localized: "Cicero is still changing fonts. Try again when it’s done."))
        return true
    }

    func isSwitchingCopies(of faces: [LibraryFace]) -> Bool {
        !switchingCopies.isEmpty && faces.contains { switchingCopies.contains($0.face.path) }
    }

    private func readLocation(_ id: UUID, moving: Bool) async -> LocationCopy? {
        guard let folder = data.folders.first(where: { $0.id == id }), data.fontLibraryLocation?.id != id else { return nil }
        checkingAdditions += 1
        defer { checkingAdditions -= 1 }
        let name = folderName(id), root = data.fontLibrary?.path
        if let drive = silentDrive(ofFolder: id) {
            showToast(String(localized: "“\(drive)” isn’t answering"))
            return nil
        }
        guard availability(ofFolder: id) == nil else {
            showToast(String(localized: "“\(name)” isn’t available, so nothing was copied"))
            return nil
        }
        let former = await usableFormerLibrary()
        var engine = engine
        if root == nil { engine.fontLibrary = former }
        let list = await locationFiles(in: folder, engine: engine)
        guard !Task.isCancelled else { return nil }
        guard var files = list?.files else {
            showToast(String(localized: "No access to “\(name)”"))
            return nil
        }
        var inLibrary: [String: [Int64]] = [:], check: [String] = []
        if let folder = engine.fontLibrary {
            let list = await ActivationEngine.everyFontFile(in: folder)
            guard !Task.isCancelled else { return nil }
            guard let list else {
                showToast(String(localized: "No access to “\(SyncPlace.displayPath(folder.path))”"))
                return nil
            }
            inLibrary = list.filter { engine.isInFontLibrary($0.key) }
            check = await engine.unlistedFiles(inLibrary.keys.sorted(), in: library)
        }
        guard await downloadFirst(files.keys.sorted(), to: .copy) else { return nil }
        files.merge(await ActivationEngine.versions(of: Array(files.keys))) { $1 }
        let faces = await engine.readFonts(files.keys.sorted())
        guard !Task.isCancelled else { return nil }
        guard !faces.isEmpty else {
            showToast(String(localized: "There are no fonts Cicero can read in “\(name)”"))
            return nil
        }
        check += library.filesToCheck(for: Set(faces.values.joined().map(\.familyName))).filter { inLibrary[$0] != nil }
        guard await downloadFirst(check, to: .checkAdded) else { return nil }
        inLibrary.merge(await ActivationEngine.versions(of: check)) { $1 }
        let others = await engine.readFonts(check)
        guard !Task.isCancelled else { return nil }
        if let path = await engine.firstUnreadable(check.filter { others[$0] == nil }) {
            showToast(String(localized: "No access to “\(SyncPlace.displayPath(path))”"))
            return nil
        }
        let identical = await engine.identicalFiles(to: faces.keys.sorted(), in: inLibrary.keys.sorted(), records: data.records)
        guard !Task.isCancelled else { return nil }
        var leftOut = await engine.filesWithOtherVersions(faces.filter { identical[$0.key] == nil }, library: library, unlisted: others)
        guard !Task.isCancelled else { return nil }
        leftOut.formUnion(identical.filter { leftOut.contains($0.value) }.keys)
        let names = Set(leftOut.flatMap { faces[$0]?.map(\.familyName) ?? [] }).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        let unreadable = Set(files.keys).subtracting(faces.keys)
        leftOut.formUnion(unreadable)
        let readable = faces.keys.filter { !leftOut.contains($0) }.sorted(), records = data.records
        guard readable.contains(where: { moving || identical[$0] == nil || records.inPlace.contains($0) && records.temporary[$0] == nil }) else {
            await follow(identical.filter { inLibrary[$0.value] != nil && !leftOut.contains($0.key) }, in: folder)
            await leaveOut(leftOut, of: folder)
            showToast(names.isEmpty ? readable.count == 1 ? String(localized: "This font is already in Cicero’s Library") : String(localized: "These fonts are already in Cicero’s Library")
                : moving ? String(localized: "Nothing to move. Cicero’s Library has another version of \(Self.fewNames(names))")
                : String(localized: "Nothing to copy. Cicero’s Library has another version of \(Self.fewNames(names))"))
            return nil
        }
        let bytes = await Task.detached { readable.reduce(Int64(0)) { $0 + ((try? FileManager.default.attributesOfItem(atPath: $1)[.size] as? Int64) ?? 0) } }.value
        let drives = moving ? await trashDrives(of: readable, wait: .seconds(30)) : nil
        guard !Task.isCancelled else { return nil }
        return LocationCopy(folder: folder, name: name, root: root, former: former, files: files, library: inLibrary, readable: readable, leftOut: leftOut,
                            leftOutNames: names, unreadable: unreadable.count, identical: identical, bytes: bytes,
                            holdsAdobeFonts: list?.holdsAdobeFonts == true, moves: moving, drives: drives)
    }

    private func usableFormerLibrary() async -> URL? {
        guard data.fontLibrary == nil, let former = data.formerFontLibrary, await data.canResumeFontLibrary(at: former, locations: locations) else { return nil }
        return former
    }

    static func fewNames(_ names: [String]) -> String {
        (names.count > 4 ? names.prefix(3) + [String(localized: "\((names.count - 3).plain) more")] : names).listed()
    }

    func fontFiles(in folder: WatchedFolder, engine: ActivationEngine) async -> [String: [Int64]]? {
        await locationFiles(in: folder, engine: engine)?.files
    }

    private func locationFiles(in folder: WatchedFolder, engine: ActivationEngine) async -> (files: [String: [Int64]], holdsAdobeFonts: Bool)? {
        let own = ([locations.userFonts, locations.allUsersFonts] + locations.allInactiveFolders + [engine.fontLibrary].compactMap(\.self)).map { $0.path + "/" }
        guard let files = await ActivationEngine.everyFontFile(in: folder.url) else { return nil }
        let adobes = await ActivationEngine.adobeFiles(among: Array(files.keys), in: folder.url)
        return (files.filter { file in !adobes.contains(file.key) && !own.contains(where: file.key.hasPrefix) }, !adobes.isEmpty)
    }

    private func change(since copy: LocationCopy, engine: ActivationEngine, besides new: Set<String>) async -> String? {
        guard await fontFiles(in: copy.folder, engine: engine) == copy.files else { return String(localized: "“\(copy.name)” changed. Try again.") }
        guard let folder = engine.fontLibrary, let now = await ActivationEngine.everyFontFile(in: folder),
              now.filter({ engine.isInFontLibrary($0.key) && !new.contains($0.key) }) == copy.library else { return String(localized: "The font library changed. Try again.") }
        return nil
    }

    private func confirmLocationCopy(_ copy: inout LocationCopy) -> Bool {
        let count = copy.readable.count, size = copy.bytes.formatted(.byteCount(style: .file))
        let inLibrary = copy.readable.count { copy.identical[$0].map { copy.library[$0] != nil } == true }
        var detail = [count == 1 ? String(localized: "1 font, \(size).") : String(localized: "\(count.plain) fonts, \(size).")]
        if inLibrary > 0 {
            detail.append(count == 1 ? String(localized: "It’s already in the Library and won’t be copied again.")
                : inLibrary == 1 ? String(localized: "1 is already in the Library and won’t be copied again.")
                : String(localized: "\(inLibrary.plain) are already in the Library and won’t be copied again."))
        }
        if let drives = copy.drives, drives.changesTrash {
            detail += drives.notes(for: count) + [String(localized: "Their folders stay.")]
        } else {
            detail.append(copy.moves ? String(localized: "The original files go to the Trash. Their folders stay.") : String(localized: "The originals stay where they are."))
        }
        if let former = copy.former {
            detail.append(String(localized: "The folder “\(SyncPlace.displayPath(former.path))” becomes Cicero’s Library again."))
        }
        if syncOn, inLibrary < count {
            detail.append(String(localized: "The copies are off on your other Macs at first."))
        } else if !syncOn, libraryShared, inLibrary < count {
            detail.append(String(localized: "Sync is off on this Mac. Other Macs using this folder will still get the files."))
        }
        let alert = NSAlert()
        alert.messageText = copy.moves ? String(localized: "Move the fonts in “\(copy.name)” to Cicero’s Library?") : String(localized: "Copy “\(copy.name)” to Cicero’s Library?")
        alert.informativeText = detail.joined(separator: " ")
        if copy.leftOut.isEmpty, !copy.holdsAdobeFonts {
            alert.showCheckbox()
            alert.suppressionButton?.title = String(localized: "Remove the location from Cicero afterwards")
        } else {
            var leftOut: [String] = []
            if !copy.leftOutNames.isEmpty {
                leftOut.append(String(localized: "Left out, because the Library has another version: \(Self.fewNames(copy.leftOutNames))."))
            }
            if copy.unreadable > 0 {
                leftOut.append(copy.unreadable == 1 ? String(localized: "1 file Cicero can’t read is left out.")
                    : String(localized: "\(copy.unreadable.plain) files Cicero can’t read are left out."))
            }
            if copy.holdsAdobeFonts { leftOut.append(String(localized: "Adobe’s own fonts are left out.")) }
            leftOut.append(String(localized: "The location stays in Cicero."))
            alert.informativeText += "\n\n" + leftOut.joined(separator: " ")
        }
        alert.addButton(withTitle: copy.moves ? String(localized: "Move") : String(localized: "Copy"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        guard alert.runModal() == .alertFirstButtonReturn else { return false }
        copy.removes = copy.leftOut.isEmpty && !copy.holdsAdobeFonts && alert.suppressionButton?.state == .on
        return true
    }

    private func startLocationCopy(_ copy: LocationCopy) {
        guard locationCopy == nil, startJob(.movingFonts) else { return }
        holdScans()
        fileStage = .preparing
        locationCopy = Task {
            let operation = await copyLocation(copy)
            locationCopy = nil
            fileStage = nil
            endJob(.movingFonts)
            releaseScans()
            let scan = rescan()
            guard let operation else { return }
            settle(operation, after: scan)
            await waitForScan(scan)
            switchingCopies = []
        }
    }

    func copyLocation(_ copy: LocationCopy) async -> Int? {
        let files = copy.readable.filter { copy.identical[$0] == nil }, given = files.isEmpty ? copy.readable : files
        var prepared: ImportStart?
        await enqueued { model in
            guard model.locationCopy?.isCancelled == false else { return }
            guard !model.awaitingPrivateLibrary, model.data.fontLibrary?.path == copy.root else { return model.sharingChanged() }
            guard await model.usableFormerLibrary() == copy.former else { return model.showToast(String(localized: "The font library changed. Try again.")) }
            prepared = await model.prepareLibraryForImport(given, intoLibrary: true)
        }
        guard let start = prepared else {
            if Task.isCancelled { showToast(String(localized: "Stopped. No fonts were copied")) }
            return nil
        }
        var engine = start.engine
        engine.comparesOnlyLibrary = true
        var made: [String: String] = [:]
        if let first = start.first { made[first] = given.first }
        if let change = await change(since: copy, engine: engine, besides: Set(made.keys)), !Task.isCancelled {
            _ = await engine.removeCopies(made)
            if copy.updates { updateIsStale = true } else { showToast(change) }
            return nil
        }
        fileStage = .copying(0, files.count)
        let installed = await engine.installOff(files, importID: start.id) { done, total in
            Task { @MainActor in
                if case .copying = self.fileStage { self.fileStage = .copying(done, total) }
            }
        }
        let new = Set(installed.new)
        let listed = if let library = engine.fontLibrary { await ActivationEngine.listedPaths(of: Array(installed.placed.values), in: library) } else { [String: String]() }
        made.merge(installed.placed.filter { new.contains($0.value) }.map { (listed[$0.value] ?? $0.value, $0.key) }) { first, _ in first }
        var copies = installed.placed.compactMapValues { listed[$0] }
        for (path, same) in copy.identical where !copy.leftOut.contains(path) { copies[path] = installed.placed[same].map { listed[$0] } ?? same }
        let checked = await engine.checkCopies(copies)
        if Task.isCancelled {
            fileStage = .removing(0, made.count)
            let left = await engine.removeCopies(made) { done, total in
                Task { @MainActor in
                    if case .removing = self.fileStage { self.fileStage = .removing(done, total) }
                }
            }
            showToast(left == 0 ? String(localized: "Stopped. No fonts were copied") : Self.stoppedCopying(left, again: "").trimmingCharacters(in: .whitespaces))
            return nil
        }
        fileStage = .activating
        let arrived = Set(checked.copies.values)
        switchingCopies = arrived.union(checked.copies.keys)
        let operation = expect(library.faces(inFiles: data.records.inPlace.intersection(checked.copies.keys)), at: .on)
        let unchecked = await engine.removeCopies(made.filter { !arrived.contains($0.key) })
        if syncOn { await noteOrigins(arrived.intersection(made.keys)) }
        await enqueued { model in
            guard !model.awaitingPrivateLibrary, model.data.fontLibrary?.path == engine.fontLibrary?.path else { return model.sharingChanged() }
            await model.useCopies(checked, of: copy, new: arrived.intersection(made.keys), unchecked: unchecked)
        }
        return operation
    }

    private func useCopies(_ checked: CheckedCopies, of copy: LocationCopy, new: Set<String>, unchecked: Int) async {
        if copy.moves { await finishRenames(only: Set(checked.copies.keys)) }
        let unsettled = unfinishedRenames.subtracting(data.records.inPlace)
        let before = data.records, engine = engine, kept = await engine.unchangedCopies(checked)
        let found = await Task.detached(priority: .userInitiated) {
            Set(kept.keys.filter { path in
                before.inPlace.contains(path) && before.temporary[path] == nil && WatchedFolder.detectAppName(forPath: path) == nil
                    && engine.isOn(before.office[path]?.path ?? path)
            })
        }.value
        let partlyOff = await engine.partlyOff(found.union(found.compactMap { kept[$0] }), records: before)
        let on = found.filter { !partlyOff.contains($0) && !partlyOff.contains(kept[$0] ?? $0) }
        var links = data.records.installedCopies
        for (original, path) in kept.sorted(by: { $0.key < $1.key }) where links[path] == nil { links[path] = original }
        data.records.installedCopies = links
        let plan = await ActivationRunner.importPlan(targets: Set(on.compactMap { kept[$0] }), outgoing: on, placed: kept)
        guard let result = await applyWanted(plan.wishes)?.result else { return }
        let stillOn = await engine.stillOn(on.subtracting(result.confirmedOff), in: checked, records: data.records)
        let back = Set(stillOn.compactMap { kept[$0] }).subtracting(on.subtracting(stillOn).compactMap { kept[$0] })
            .filter { result.confirmedOn.contains($0) && !before.inPlace.contains($0) }
        guard let turnedBack = back.isEmpty ? back : await applyWanted(UnsettledEntry.capture(back, wantOn: false))?.result.confirmedOff else { return }
        let left = Set(copy.files.keys).subtracting(kept.keys).subtracting(copy.leftOut).count, copied = new.intersection(kept.values).count
        let fromBoth = on.filter { !result.confirmedOff.contains($0) && kept[$0].map { result.confirmedOn.contains($0) && !turnedBack.contains($0) } == true }
        let switched = result.failed.isEmpty && on == found, originalsKept = !found.subtracting(fromBoth).isSubset(of: result.confirmedOff)
        if !copy.moves {
            await follow(kept, in: copy.folder, new: new)
            if !copy.updates { await leaveOut(copy.leftOut, of: copy.folder) }
        }
        let moved = copy.moves ? await trashOriginals(Set(kept.keys).subtracting(unsettled), in: checked, of: copy.folder.id, drives: copy.drives) : [], stayed = copy.moves ? kept.count - moved.count : 0
        var messages: [String] = []
        if copy.updates {
            (updatedFromLocation, failedFromLocation) = (copied, left)
        } else if !moved.isEmpty {
            messages.append(moved.count == 1 ? String(localized: "Moved 1 font to Cicero’s Library") : String(localized: "Moved \(moved.count.plain) fonts to Cicero’s Library"))
        } else if copied > 0 {
            messages.append(copied == 1 ? String(localized: "Copied 1 font to Cicero’s Library") : String(localized: "Copied \(copied.plain) fonts to Cicero’s Library"))
        } else if left == 0 {
            messages.append(copy.readable.count == 1 ? String(localized: "This font was already in Cicero’s Library")
                : String(localized: "These fonts were already in Cicero’s Library"))
        }
        if left > 0, !copy.updates { messages.append(left == 1 ? String(localized: "1 font wasn’t copied") : String(localized: "\(left.plain) fonts weren’t copied")) }
        if stayed > 0 {
            messages.append(stayed == 1 ? String(localized: "1 original wasn’t moved to the Trash")
                : String(localized: "\(stayed.plain) originals weren’t moved to the Trash"))
        }
        if unchecked > 0 {
            messages.append(unchecked == 1 ? String(localized: "1 file couldn’t be checked and stays in Cicero’s Library")
                : String(localized: "\(unchecked.plain) files couldn’t be checked and stay in Cicero’s Library"))
        }
        if switched, !copy.updates { messages.append(result.message) }
        if originalsKept { messages.append(String(localized: "Some fonts couldn’t be switched to the new copies. Their originals were kept.")) }
        if !fromBoth.isEmpty { messages.append(String(localized: "Some fonts are active from Cicero’s Library now, but their originals may be active too")) }
        func message() -> String { messages.filter { !$0.isEmpty }.map(\.withFullStop).joined(separator: " ") }
        if copy.removes {
            if left == 0, switched, copy.moves ? await isEmptied(copy, moved: moved) : await isUnused(copy, checked, new: new) { return await removeLocations([copy.folder.id], after: message()) }
            messages.append(copy.moves ? String(localized: "“\(copy.name)” stays in Cicero, because not all its fonts were moved")
                : String(localized: "“\(copy.name)” stays in Cicero, because not all its fonts were copied or switched"))
        }
        if copy.updates { updateNotes = messages } else { showToast(message()) }
    }

    private func trashOriginals(_ originals: Set<String>, in checked: CheckedCopies, of id: UUID, drives: TrashDrives?) async -> Set<String> {
        fileStage = .trashing
        let engine = engine, unused = originals.subtracting(renames.values.map(\.path)), records = data.records
        let moved = await Trash.$asked.withValue(drives) { await engine.trashOriginals(unused, in: checked, records: records) }
        guard !moved.isEmpty else { return [] }
        forgetFollowed(moved)
        if followedLocations[id]?.isEmpty == true { setFollowed(id, nil) }
        data.records.installedCopies = data.records.installedCopies.filter { !moved.contains($0.key) && !moved.contains($0.value) }
        data.fontFiles.removeAll(where: moved.contains)
        setTemporaryHistory { $0.move { moved.contains($0) ? checked.copies[$0] ?? $0 : $0 } }
        return moved
    }

    private func isEmptied(_ copy: LocationCopy, moved: Set<String>) async -> Bool {
        let prefixes = FolderPath.prefixes(of: copy.folder)
        guard moved == Set(copy.files.keys),
              !data.records.inPlace.union(data.records.temporary.keys).contains(where: { path in prefixes.contains(where: path.hasPrefix) }) else { return false }
        return await fontFiles(in: copy.folder, engine: engine)?.isEmpty == true
    }

    private func isUnused(_ copy: LocationCopy, _ checked: CheckedCopies, new: Set<String>) async -> Bool {
        let prefixes = FolderPath.prefixes(of: copy.folder), engine = engine
        guard !data.records.inPlace.union(data.records.temporary.keys).contains(where: { path in prefixes.contains(where: path.hasPrefix) }),
              await change(since: copy, engine: engine, besides: new) == nil,
              !(await Task.detached { copy.files.keys.contains(where: engine.isOn) }.value) else { return false }
        return Set(await engine.unchangedCopies(checked).keys) == Set(copy.files.keys)
    }
}
