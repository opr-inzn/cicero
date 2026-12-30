import AppKit
import CiceroCore

extension AppModel {
    private enum Answer { case yes, no }

    func canKeepLibraryCurrent(_ id: UUID) -> Bool { data.fontLibrary != nil && followedLocations[id] != nil }

    func keepsLibraryCurrent(_ id: UUID) -> Bool { followed(id)?.updates == true }

    private func followed(_ id: UUID) -> FollowedLocation? {
        guard let root = data.fontLibrary?.path else { return followedLocations[id] }
        return followedLocations[id]?.counting(in: root)
    }

    func moveFollowed(from old: String?, to new: String) {
        guard let old else { return }
        for (id, var followed) in followedLocations where followed.library == old {
            followed.library = new
            setFollowed(id, followed)
        }
    }

    func forgetFollowedAnswers() {
        guard let root = data.fontLibrary?.path else { return }
        for (id, var followed) in followedLocations {
            followed.library = nil
            setFollowed(id, followed.counting(in: root))
        }
    }

    func setKeepsLibraryCurrent(_ id: UUID, _ keeps: Bool) {
        guard var followed = followed(id) else { return }
        followed.updates = keeps ? true : nil
        if !keeps { followed.deletes = nil }
        followed.forgetDeclined()
        failedDeletions = []
        setFollowed(id, followed)
        checkFollowedLocations()
    }

    func setFollowed(_ id: UUID, _ followed: FollowedLocation?) {
        guard !store.isReadOnly, followedLocations[id] != followed else { return }
        followedLocations[id] = followed
        followedLocationsFile.save(followedLocations)
    }

    func follow(_ copies: [String: String], in folder: WatchedFolder, new: Set<String> = []) async {
        guard !copies.isEmpty, let root = data.fontLibrary?.path else { return }
        var followed = await engine.following(copies, in: folder.path, new: new, adding: followed(folder.id))
        let current = self.followed(folder.id)
        (followed.updates, followed.deletes, followed.library) = (current?.updates, current?.deletes, root)
        setFollowed(folder.id, followed)
    }

    func leaveOut(_ paths: Set<String>, of folder: WatchedFolder) async {
        guard !paths.isEmpty, let followed = followedLocations[folder.id] else { return }
        let noted = await engine.leavingOut(paths, of: folder.path, in: followed)
        guard followedLocations[folder.id] == followed else { return }
        setFollowed(folder.id, noted)
    }

    func forgetFollowed(_ originals: Set<String>) {
        for folder in data.folders {
            guard var followed = followedLocations[folder.id] else { continue }
            followed.forget(originals, in: folder.path)
            setFollowed(folder.id, followed)
        }
    }

    func checkFollowedLocations() {
        guard !store.isReadOnly, data.folders.contains(where: { followedLocations[$0.id] != nil }) else { return }
        guard !isFollowing else { return followsAgain = true }
        followCheck?.cancel()
        followCheck = Task {
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            isFollowing = true
            for folder in data.folders where followedLocations[folder.id] != nil {
                await checkFollowed(folder)
            }
            isFollowing = false
            guard followsAgain else { return }
            followsAgain = false
            checkFollowedLocations()
        }
    }

    private var canFollow: Bool {
        canCopyLocation && !isWorking && lastEndedScan == scanCount && syncReady && !syncBusy && !awaitingPrivateLibrary
            && !isShowingPart && !isShowingPrompt && NSApp.modalWindow == nil
    }

    private func readyToFollow() async -> Bool {
        for _ in 0..<150 {
            if canFollow { return true }
            try? await Task.sleep(for: .seconds(2))
        }
        return false
    }

    private func checkFollowed(_ folder: WatchedFolder) async {
        guard await readyToFollow() else { return }
        setFollowed(folder.id, followed(folder.id))
        guard var changes = await changes(in: folder) else { return }
        let root = data.fontLibrary
        let id = folder.id, name = folderName(id), sharing = [syncOn, libraryShared]
        let isOff = changes.followed.updates == false
        func nameLeftOut(_ names: [String]) {
            guard !names.isEmpty else { return }
            showToast(String(localized: "Not copied from “\(name)”, because Cicero’s Library has another version: \(Self.fewNames(names))"))
        }
        if !isOff { nameLeftOut(changes.leftOut) }
        func isListed(_ model: AppModel) -> Bool {
            model.data.fontLibrary == root && model.syncStatus != .problem(.otherLibrary) && model.data.folders.contains { $0.id == id && $0.path == folder.path } && !model.foldersLeaving.contains(id)
                && model.availability(ofFolder: id) == nil && model.silentDrive(ofFolder: id) == nil
        }
        func isCurrent() async -> Bool { await readyToFollow() && [syncOn, libraryShared] == sharing && isListed(self) }
        func ask(_ question: @escaping @MainActor () -> (Answer, always: Bool)) async -> (Answer, always: Bool)? {
            guard NSApp.isActive else { return nil }
            let answer = await Self.outsideTasks(question)
            return await isCurrent() ? answer : nil
        }

        if !isOff, changes.hasUpdates, !changes.isDeclined {
            var updates = changes.followed.updates == true
            if !updates {
                let asked = changes
                guard let (answer, always) = await ask({ self.askToUpdate(asked, from: name) }) else { return }
                updates = answer == .yes
                if always { changes.followed.updates = updates }
                if !updates { changes.decline() }
                setFollowed(id, changes.followed)
                if updates {
                    guard let now = await self.changes(in: folder) else { return }
                    nameLeftOut(now.leftOut)
                    if !always, now.replacesMore(than: asked) {
                        followsAgain = true
                        return
                    }
                    changes = now
                }
            }
            if updates { return await update(changes.changed, new: changes.new, of: changes, in: folder, named: name) }
        }
        if changes.followed.updates != false, !changes.conflicts.isEmpty {
            let asked = changes
            guard let (answer, _) = await ask({ self.askAboutVersions(asked, in: name) }) else { return }
            if answer == .yes { return await update(changes.conflicts, new: [], of: changes, in: folder, named: name) }
            changes.keepLibraryVersions()
            setFollowed(id, changes.followed)
        }
        changes.skipDeleted(failedDeletions)
        guard !changes.deleted.isEmpty else {
            if let followed = followedLocations[id] { settledLocations[id] = (changes.files, library.fingerprint, followed) }
            return
        }
        var deletes = changes.followed.deletes, drives: TrashDrives?
        if deletes != false {
            let asked = changes, answered = followedLocations[id]
            let checked = await trashDrives(of: asked.deleted.map(\.copy))
            guard await isCurrent() else { return }
            // Data loss: the choice can change while a drive takes its time to answer.
            guard followedLocations[id] == answered else { return followsAgain = true }
            drives = checked
            if deletes == nil || asked.asksAboutDeletions || checked.changesTrash {
                guard let (answer, always) = await ask({ self.askToDelete(asked, from: name, drives: checked) }) else { return }
                deletes = answer == .yes
                if always { changes.followed.deletes = deletes }
                setFollowed(id, changes.followed)
            }
        }
        guard deletes == true else {
            changes.keepDeleted()
            return setFollowed(id, changes.followed)
        }
        let checked = changes, gone = changes.deleted, files = changes.files, before = followedLocations[id]
        let families = Self.fewNames(Set(gone.flatMap(\.families)).sorted { $0.localizedStandardCompare($1) == .orderedAscending })
        trashSharedRoot = sharedRoot
        var plan = engine.trashPlan(for: gone, title: families, in: library, office: data.records.office)
        plan.drives = drives
        func isUnchanged(_ model: AppModel, listing: Bool = true) async -> Bool {
            guard model.followedLocations[id] == before, isListed(model) else { return false }
            guard listing else { return true }
            return await model.fontFiles(in: folder, engine: model.engine) == files
        }
        moveToTrash(plan,
                    note: String(localized: "Deleted from “\(name)”: \(families)"), when: { model in
            // Data loss: the original can be back since the question, or its drive gone.
            let copies = gone.map(\.copy), isSame = await isUnchanged(model), asked = ContinuousClock.now
            guard isSame, await Reachability.answer(within: .seconds(30), { copies.allSatisfy { FileManager.default.fileExists(atPath: $0) } }) == true,
                  await isUnchanged(model, listing: asked.duration(to: .now) > .seconds(1)) else {
                model.checkFollowedLocations()
                return false
            }
            return true
        }, then: { model, failed in
            if let current = model.followedLocations[id] {
                var done = checked
                done.followed = current
                done.keepDeleted(except: failed)
                model.setFollowed(id, done.followed)
            }
            model.failedDeletions.formUnion(failed)
        })
    }

    private func changes(in folder: WatchedFolder) async -> LocationChanges? {
        let id = folder.id, engine = engine
        guard syncStatus != .problem(.otherLibrary), let root = data.fontLibrary, let followed = followedLocations[id], data.folders.contains(where: { $0.id == id && $0.path == folder.path }), !foldersLeaving.contains(id),
              silentDrive(ofFolder: id) == nil, availability(ofFolder: id) == nil,
              library.unavailableFolders[WatchedFolder.fontLibraryID] == nil,
              let first = await fontFiles(in: folder, engine: engine), !followed.matches(first, in: folder.path) else { return nil }
        if let settled = settledLocations[id], settled.files == first, settled.library == library.fingerprint, settled.followed == followed { return nil }
        try? await Task.sleep(for: .seconds(2))
        guard let files = await fontFiles(in: folder, engine: engine) else { return nil }
        guard files == first else {
            followsAgain = true
            return nil
        }
        guard let inLibrary = await ActivationEngine.everyFontFile(in: root.url) else { return nil }
        let elsewhere = Set(data.folders.filter { $0.id != id }.compactMap { followedLocations[$0.id] }.flatMap(\.copies))
        let changes = await engine.changes(in: folder.path, files: files, inLibrary: inLibrary, since: followed,
                                           usedElsewhere: elsewhere, locations: data.folders.map(\.path), library: library)
        guard let changes, followedLocations[id] == followed, data.fontLibrary == root, syncStatus != .problem(.otherLibrary), canFollow else {
            followsAgain = true
            return nil
        }
        setFollowed(id, changes.followed)
        return changes
    }

    private func update(_ changed: [LocationChanges.Update], new: [String], of changes: LocationChanges, in folder: WatchedFolder, named name: String) async {
        guard !changed.isEmpty || !new.isEmpty, let root = data.fontLibrary?.path, startJob(.movingFonts) else { return }
        let shared = sharedRoot
        holdScans()
        fileStage = .preparing
        (updatedFromLocation, failedFromLocation, updateNotes, updateIsStale) = (0, new.count, [], false)
        copiedLocation = folder
        var replaced = 0, failed = 0, switched = false, operation: Int?
        let task = Task {
            if !new.isEmpty {
                let files = new + changes.twins.keys
                let copy = LocationCopy(folder: folder, name: name, root: root, former: nil, files: changes.files, library: changes.inLibrary, readable: files.sorted(),
                                        leftOut: Set(changes.files.keys).subtracting(files), leftOutNames: [], unreadable: 0, identical: changes.twins, bytes: 0,
                                        moves: false, updates: true)
                operation = await copyLocation(copy)
            }
            guard !changed.isEmpty else { return }
            guard !Task.isCancelled else { return failed = changed.count }
            await enqueued { model in
                guard !model.awaitingPrivateLibrary, model.data.fontLibrary?.path == root, model.data.folders.contains(where: { $0.id == folder.id }),
                      model.locationCopy?.isCancelled == false, await model.sharingStillMatches(shared), await model.prepareActivation() else { return failed = changed.count }
                guard await model.fontFiles(in: folder, engine: model.engine) == changes.files else { return model.updateIsStale = true }
                guard model.locationCopy?.isCancelled == false else { return failed = changed.count }
                model.fileStage = .replacing
                let olds = Set(changed.map(\.replacement.old))
                let active = model.library.activePaths
                let result = await model.engine.replace(changed.map(\.replacement), moving: false, records: model.data.records)
                model.fileStage = .finishing
                let done = olds.subtracting(result.failed)
                switched = !active.isDisjoint(with: done)
                model.finishReplacing(done, records: result.records, placed: result.placed)
                if model.syncOn { await model.noteOrigins(Set(done.map { result.placed[$0] ?? $0 })) }
                if var followed = model.followedLocations[folder.id] {
                    followed.follow(changed.filter { done.contains($0.replacement.old) }, placed: result.placed, in: root)
                    model.setFollowed(folder.id, followed)
                }
                (replaced, failed) = (done.count, changed.count - done.count)
            }
        }
        locationCopy = task
        await task.value
        locationCopy = nil
        fileStage = nil
        endJob(.movingFonts)
        let left = updateIsStale ? 0 : failed + failedFromLocation
        if updateIsStale { followsAgain = true }
        if var followed = followedLocations[folder.id], left > 0 {
            followed.decline(changes)
            followed.keepLibraryVersions(of: changes.conflicts.filter { conflict in changed.contains { $0.original == conflict.original } })
            setFollowed(folder.id, followed)
        }
        releaseScans()
        let scan = rescan(), count = replaced + updatedFromLocation
        if let operation { settle(operation, after: scan) }
        var messages: [String] = []
        if count > 0 { messages.append(count == 1 ? String(localized: "Updated 1 font from “\(name)”") : String(localized: "Updated \(count.plain) fonts from “\(name)”")) }
        if left > 0 {
            messages.append(left == 1 ? String(localized: "1 font from “\(name)” couldn’t be updated in Cicero’s Library")
                : String(localized: "\(left.plain) fonts from “\(name)” couldn’t be updated in Cicero’s Library"))
        }
        if switched, replaced > 0, case let apps = openAppsKeepingFonts, !apps.isEmpty { messages.append(Self.keepsOldVersion(apps)) }
        if !messages.isEmpty, count > 0 || !task.isCancelled { showToast((messages + updateNotes).map(\.withFullStop).joined(separator: " ")) }
        await waitForScan(scan)
        switchingCopies = []
    }

    private static func keepsOldVersion(_ apps: [String]) -> String {
        apps.count == 1 ? String(localized: "\(apps[0]) keeps using the old version until it restarts")
            : String(localized: "\(apps.listed()) keep using the old version until they restart")
    }

    private func askToUpdate(_ changes: LocationChanges, from name: String) -> (Answer, always: Bool) {
        var parts: [String] = [], detail: [String] = []
        if case let n = changes.new.count, n > 0 { parts.append(n == 1 ? String(localized: "1 new font") : String(localized: "\(n.plain) new fonts")) }
        if case let n = changes.changed.count, n > 0 { parts.append(n == 1 ? String(localized: "1 changed font") : String(localized: "\(n.plain) changed fonts")) }
        detail.append(parts.listed().withFullStop)
        if !changes.changed.isEmpty { detail.append(String(localized: "Replaced versions go to the Trash.")) }
        if syncOn || libraryShared { detail.append(String(localized: "Your other Macs get the changes too.")) }
        return answer(String(localized: "Update Cicero’s Library from “\(name)”?"), detail, yes: String(localized: "Update"), no: String(localized: "Not Now"), always: name)
    }

    private func askAboutVersions(_ changes: LocationChanges, in name: String) -> (Answer, always: Bool) {
        let families = Self.fewNames(Set(changes.conflicts.flatMap(\.families)).sorted { $0.localizedStandardCompare($1) == .orderedAscending })
        return answer(String(localized: "Which version of \(families) do you want to keep in Cicero’s Library?"),
                      [Set(changes.conflicts.flatMap(\.families)).count == 1 ? String(localized: "It changed in “\(name)” and in the Library. The replaced version goes to the Trash.")
                          : String(localized: "They changed in “\(name)” and in the Library. The replaced versions go to the Trash.")],
                      yes: String(localized: "Use Version from “\(name)”"), no: String(localized: "Keep Library Version"), always: nil)
    }

    private func askToDelete(_ changes: LocationChanges, from name: String, drives: TrashDrives) -> (Answer, always: Bool) {
        let count = changes.deleted.count
        let families = Self.fewNames(Set(changes.deleted.flatMap(\.families)).sorted { $0.localizedStandardCompare($1) == .orderedAscending })
        var detail = [String(localized: "No longer in “\(name)”: \(families).")]
        if drives.changesTrash {
            if syncOn || libraryShared {
                detail.append(count == 1 ? String(localized: "The font disappears from all your Macs.") : String(localized: "The fonts disappear from all your Macs."))
            }
            detail += drives.notes(for: Set(changes.deleted.map(\.copy)).count)
        } else {
            detail.append(syncOn || libraryShared ? count == 1 ? String(localized: "The font goes to the Trash and disappears from all your Macs.")
                    : String(localized: "The fonts go to the Trash and disappear from all your Macs.")
                : count == 1 ? String(localized: "The font goes to the Trash.") : String(localized: "The fonts go to the Trash."))
        }
        return answer(count == 1 ? String(localized: "Delete 1 font from Cicero’s Library too?") : String(localized: "Delete \(count.plain) fonts from Cicero’s Library too?"),
                      detail, yes: String(localized: "Move to Trash"), no: String(localized: "Keep"), always: changes.asksAboutDeletions || drives.changesTrash ? nil : name)
    }

    private func answer(_ title: String, _ detail: [String], yes: String, no: String, always name: String?) -> (Answer, always: Bool) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail.joined(separator: " ")
        if let name {
            alert.showCheckbox()
            alert.suppressionButton?.title = String(localized: "Always do this for “\(name)”")
        }
        alert.addButton(withTitle: yes)
        alert.addButton(withTitle: no).keyEquivalent = "\u{1b}"
        let isYes = alert.runModal() == .alertFirstButtonReturn
        return (isYes ? .yes : .no, name != nil && alert.suppressionButton?.state == .on)
    }
}
