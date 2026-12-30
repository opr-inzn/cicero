import AppKit
import CiceroCore
import SystemConfiguration

extension AppModel {
    static let computer = SCDynamicStoreCopyComputerName(nil, nil) as String? ?? ProcessInfo.processInfo.hostName

    func noteOrigins(_ paths: Set<String>) async {
        guard syncOn, let root = sharedRoot else { return }
        await sync.service?.addedFonts(paths.filter { $0.hasPrefix(root + "/") }, in: root)
    }

    func loadDecisions() async {
        let before = decisions.choices, ready = versionsExchanged
        if syncOn, let service = sync.service {
            activeSync = await service.activeEnabled
            let changes = await service.activeChanges
            pendingActiveEdits = Set(changes)
            pendingOffStyles = Set(changes.filter { !$0.on }.map(\.style))
            if !hasActiveChanges {
                activePrompt = []
                checkedActive = []
                heldActive = []
                blockedActiveOff = false
            }
            versionDevice = await service.deviceID
            (decisions, versionsExchanged, versionUpload) = await service.versionStatus
        } else {
            pendingActiveEdits = []
            pendingOffStyles = []
            blockedActiveOff = false
            checkedActive = []
            activePrompt = []
            heldActive = []
            decisions = FontDecisions()
            versionsExchanged = false
        }
        if before != decisions.choices || !ready && versionsExchanged && scannedShared { rescanQuietly() }
    }

    func sourceMac(_ item: SharedVersions.Item) -> String {
        guard let device = decisions.origins[item.digest] else { return String(localized: "Unknown") }
        if device == versionDevice { return String(localized: "\(Self.computer) (this Mac)") }
        return sync.macs.first { $0.device == device }?.name ?? String(localized: "Unknown")
    }

    func chooseVersions(_ answers: [String: String], expected: [SharedVersions.Group], all: Bool = false) {
        conflictAction(Set(expected.map(\.id)), waitForRefresh: true) {
            saveVersions(answers, expected: expected, all: all)
            return nil
        }
    }

    private func saveVersions(_ answers: [String: String], expected: [SharedVersions.Group], all: Bool) {
        let click = Date()
        let before = Dictionary(uniqueKeysWithValues: expected.compactMap { group in group.previousAnswer.map { (group.id, $0) } })
        guard syncOn, let root = sharedRoot, let service = sync.service else { return }
        enqueue { model in
            let valid = await Task.detached(priority: .utility) { expected.allSatisfy { $0.items.allSatisfy(\.verified) } }.value
            let open = model.versions.groups.filter { $0.chosen == nil }
            let ids = Set(expected.map(\.id))
            let both = answers.values.allSatisfy { $0 == "both" }
            let current = all ? open : both ? open.filter { $0.family == expected.first?.family } : model.versions.groups.filter { ids.contains($0.id) }
            let edits = Dictionary(uniqueKeysWithValues: expected.compactMap { group in answers[group.id].map { (group.id, group.answer($0)) } })
            guard valid, !edits.isEmpty, edits.count == answers.count, model.syncOn, model.sharedRoot == root,
                  Set(current.map(\.id)) == ids, expected.allSatisfy({ answers[$0.id] != "both" || $0.canKeepBoth }),
                  ids.allSatisfy({ model.decisions.choices[$0] == before[$0] }),
                  Dictionary(uniqueKeysWithValues: current.map { ($0.id, $0) }) == Dictionary(uniqueKeysWithValues: expected.map { ($0.id, $0) }),
                  await service.decide(edits, at: click, in: root, expected: before) else {
                model.showToast(String(localized: "Couldn’t save the choice. Check the files and try again."))
                model.rescanQuietly()
                return
            }
            model.sync.versionEdited()
            await model.loadDecisions()
            model.scheduleSync()
        }
    }

    private var trashBlock: LibrarySync.DiscardFailure? {
        if !syncOn { return .choice }
        if !versionsExchanged { return .exchange }
        return canTrashVersions ? nil : .upload
    }

    func trashUnused(_ items: [SharedVersions.Item], before: [String: String], drives: TrashDrives) {
        conflictAction(["trashVersions"]) {
            discardUnused(items, before: before, drives: drives)
            return nil
        }
    }

    private func discardUnused(_ items: [SharedVersions.Item], before: [String: String], drives: TrashDrives) {
        guard let root = sharedRoot, let service = sync.service, before == decisions.choices else {
            LibrarySync.DiscardFailure.choice.report()
            return showToast(LibrarySync.DiscardFailure.choice.message)
        }
        if let trashBlock {
            trashBlock.report()
            return showToast(trashBlock.message)
        }
        enqueue { model in
            var groups = [String: SharedVersions.Group]()
            for group in model.versions.groups {
                guard group.chosen != nil else { continue }
                for item in group.items { groups[item.path] = group }
            }
            let paths = Set(items.map(\.path))
            let recovery = model.versions.groups.filter { group in
                group.chosen != nil && group.items.contains { paths.contains($0.path) && model.data.records.office[$0.path] != nil }
            }
            if !recovery.isEmpty {
                guard await service.versionStatus.0.choices == before, model.sharedRoot == root,
                      model.canTrashVersions, model.decisions.choices == before else {
                    LibrarySync.DiscardFailure.exchange.report()
                    return model.showToast(LibrarySync.DiscardFailure.exchange.message)
                }
                let records = model.data.records
                let updated = await model.engine.recoverVersions(recovery, records: records, only: paths)
                guard model.data.records == records, model.sharedRoot == root else {
                    LibrarySync.DiscardFailure.revision.report()
                    return model.showToast(LibrarySync.DiscardFailure.revision.message)
                }
                if updated != records {
                    model.data.records = updated
                    guard await model.saveSync() else {
                        LibrarySync.DiscardFailure.save.report()
                        return model.showToast(LibrarySync.DiscardFailure.save.message)
                    }
                }
            }
            var seen = Set<String>()
            var messages = [String]()
            func failed(_ step: LibrarySync.DiscardFailure) {
                step.report()
                if !messages.contains(step.message) { messages.append(step.message) }
            }
            let engine = model.engine
            for item in items where seen.insert(item.path).inserted {
                let path = item.path
                if let block = model.trashBlock { failed(block); break }
                guard model.sharedRoot == root, model.decisions.choices == before else { failed(.choice); break }
                guard model.data.records.office[path] == nil else { failed(.records); continue }
                guard !model.library.activePaths.contains(path), !item.active, model.data.records.temporary[path] == nil,
                      !model.data.records.inPlace.contains(path) else { failed(.active); continue }
                guard path.hasPrefix(root + "/"), let group = groups[path], item.available,
                      group.items.contains(where: { $0.path == path && $0.digest == item.digest }) else { failed(.file); continue }
                guard model.versions.hidden.contains(path), let answer = before[group.id] else { failed(.choice); continue }
                if let step = await service.discardVersion(item, group: group, root: root, answer: answer,
                                                           accepted: model.sync.acceptedUpload, engine: engine, drives: drives) { failed(step) }
            }
            if !messages.isEmpty { model.showToast(messages.joined(separator: " ")) }
            model.rescanQuietly()
        }
    }
}

struct WaitingVersion: Equatable, Identifiable {
    let id: String
    let item: SharedVersions.Item
    let detail: String
    let failed: Bool
}

extension AppModel {
    private static let documentApps = Set(AppFontCaches.App.allCases.flatMap(\.bundleIDs)).union([
        "com.adobe.InCopy", "com.adobe.AfterEffects", "com.adobe.PremierePro", "com.adobe.xd",
        "com.figma.Desktop", "com.bohemiancoding.sketch3", "com.framer.studio", "com.framer.desktop",
        "com.apple.iWork.Pages", "com.apple.iWork.Numbers", "com.apple.iWork.Keynote",
        "com.apple.FinalCut", "com.apple.motionapp", "com.corel.CorelDRAW", "com.quark.QuarkXPress",
        "com.seriflabs.affinity", "com.seriflabs.affinitydesigner2", "com.seriflabs.affinityphoto2",
        "com.seriflabs.affinitypublisher2", "com.seriflabs.affinitydesigner", "com.seriflabs.affinityphoto",
        "com.seriflabs.affinitypublisher", "com.GeorgSeifert.Glyphs3", "com.GeorgSeifert.Glyphs2",
        "com.fontlab.FontLab8", "com.fontlab.FontLab7", "com.typemytype.robofont"
    ])

    static func runningApps() -> [String: String] {
        var names = [String: String]()
        for app in NSWorkspace.shared.runningApplications {
            if let id = app.bundleIdentifier { names[id] = app.localizedName ?? id }
        }
        return names
    }

    var linkedStyles: [(FontSet.Lookup, [String])] {
        data.sets.filter { !$0.apps.isEmpty }.map { (data.lookup(ofSetSubtree: $0.id), $0.apps.map(\.bundleID)) }
    }

    func versionBlocker(_ faces: [LibraryFace], apps: [String: String], links: [(FontSet.Lookup, [String])]) -> String? {
        var ids = Self.documentApps
        for (members, idsForSet) in links {
            if faces.contains(where: { members.contains(style: $0.face.postScriptName, of: $0.face.familyName) }) {
                ids.formUnion(idsForSet)
            }
        }
        for folder in data.folders where faces.contains(where: { $0.face.path.hasPrefix(folder.path + "/") }) {
            ids.formUnion(folder.apps.map(\.bundleID))
        }
        let names = Set(ids.compactMap { apps[$0] })
        guard let name = names.first else { return nil }
        return names.count == 1 ? String(localized: "Close \(name) to update") : String(localized: "Close the open apps to update")
    }

    func updateVersion(_ waiting: WaitingVersion) {
        guard versionBlocks[waiting.id] == waiting else { return }
        conflictAction([waiting.id]) {
            if !waiting.failed { versionOverrides[waiting.id] = waiting.item.digest }
            versionRetries[waiting.id] = nil
            failedRegistrations.remove(waiting.item.path)
            return rescanQuietly()
        }
    }

    private func waitForVersion(_ id: String, _ item: SharedVersions.Item, faces: [LibraryFace], apps: [String: String], links: [(FontSet.Lookup, [String])]) -> Bool {
        if versionOverrides[id] == item.digest { return false }
        let failed = versionRetries[id] == item.digest
        let detail = failed ? String(localized: "Couldn’t update") : versionBlocker(faces, apps: apps, links: links)
        guard let detail else { return false }
        let waiting = WaitingVersion(id: id, item: item, detail: detail, failed: failed)
        if versionBlocks[id] != waiting { versionBlocks[id] = waiting }
        return true
    }

    func blockedReplacements(_ paths: Set<String>, in new: Library, linked: [(FontSet.Lookup, [String])]? = nil) async -> Set<String> {
        guard !paths.isEmpty else { return [] }
        let items = await Task.detached { new.versionItems(at: paths) }.value
        let apps = Self.runningApps(), links = linked ?? linkedStyles
        var blocked = Set<String>()
        for item in items {
            if waitForVersion(item.path, item, faces: item.faces, apps: apps, links: links) { blocked.insert(item.path) }
            else { versionOverrides[item.path] = nil; versionBlocks[item.path] = nil }
        }
        return blocked
    }

    func recoverVersions(root: String, scan: Int) {
        let choices = decisions.choices
        let groups = versions.groups.filter { group in
            guard let target = group.chosen, choices[group.id]?.components(separatedBy: ",").first == target.digest else { return false }
            guard group.items.allSatisfy({ versions.renamed[$0.path] == nil && $0.path.hasPrefix(root + "/") }) else { return false }
            return group.items.contains { $0.digest != target.digest && data.records.office[$0.path] != nil }
        }
        guard !groups.isEmpty else { return }
        enqueue { model in
            guard await model.prepareActivation(), await model.sync.service?.versionStatus.0.choices == choices,
                  model.sharedScan == scan, model.syncOn, model.sharedRoot == root, model.decisions.choices == choices else { return }
            let records = model.data.records
            let updated = await model.engine.recoverVersions(groups, records: records)
            guard updated != records,
                  model.sharedScan == scan, model.syncOn, model.sharedRoot == root,
                  model.decisions.choices == choices, model.data.records == records else { return }
            model.data.records = updated
            _ = await model.saveSync()
            model.rescanQuietly()
        }
    }

    func checkVersions() {
        guard syncOn, let root = sharedRoot else { versionBlocks = [:]; return }
        let unknown = Set(versions.groups.flatMap(\.items).map(\.digest)).subtracting(decisions.origins.keys)
        if !unknown.isEmpty {
            Task {
                if await sync.service?.decide([:], at: Date(), in: root, candidates: unknown) == true {
                    await loadDecisions()
                    scheduleSync()
                }
            }
        }
        let pending = versions.groups.filter { !$0.pending.isEmpty }
        let ids = Set(pending.map(\.id)).union(deferredReplacements).union(data.records.sharedActivations.values.compactMap(\.waitingPath))
        if !ids.isSuperset(of: versionBlocks.keys) { versionBlocks = versionBlocks.filter { ids.contains($0.key) } }
        versionOverrides = versionOverrides.filter { ids.contains($0.key) }
        versionRetries = versionRetries.filter { ids.contains($0.key) }
        guard !pending.isEmpty else { return }
        let apps = Self.runningApps(), links = linkedStyles
        let scan = sharedScan, choices = decisions.choices
        let ready = pending.filter { !waitForVersion($0.id, $0.chosen!, faces: $0.pending.flatMap(\.faces), apps: apps, links: links) }
        guard !ready.isEmpty else { return }
        enqueue { model in
            guard await model.prepareActivation() else { return }
            var changed = false
            for group in ready {
                guard let target = group.chosen, model.syncOn, model.sharedScan == scan, model.sharedRoot == root,
                      model.decisions.choices == choices, choices[group.id]?.components(separatedBy: ",").first == target.digest else { break }
                for releasing in [false, true] {
                    guard let answer = choices[group.id],
                          await model.sync.service?.hasChoice(group.id, answer: answer, root: root) == true,
                          model.syncOn, model.sharedScan == scan, model.sharedRoot == root, model.decisions.choices == choices else { break }
                    let faces = group.pending.flatMap(\.faces)
                    if model.waitForVersion(group.id, target, faces: faces, apps: Self.runningApps(), links: links) { break }
                    let records = model.data.records
                    let result = await model.engine.applyVersion(group, records: records, releasing: releasing)
                    guard model.data.records == records else { return }
                    if result.records != records {
                        model.data.records = result.records
                        changed = true
                        guard await model.saveSync() else { model.versionRetries[group.id] = target.digest; break }
                    }
                    if !result.failed.isEmpty {
                        model.versionRetries[group.id] = target.digest
                        changed = true
                        break
                    }
                }
                model.versionOverrides[group.id] = nil
            }
            if changed { model.rescanQuietly() }
        }
    }
}

private extension LibrarySync.DiscardFailure {
    nonisolated var message: String {
        switch self {
        case .choice, .eligibility: String(localized: "The choices changed. Check the versions again.")
        case .exchange, .revision: String(localized: "Wait for Cicero to sync and try again.")
        case .upload: String(localized: "The choice is still uploading. Try again shortly.")
        case .file, .attributes: String(localized: "The file changed or hasn’t downloaded. Check it in Finder.")
        case .records: String(localized: "A copy of this font is still in your Fonts folder. Check it in Finder.")
        case .active: String(localized: "Cicero couldn’t confirm the font is off. Check it in All Fonts.")
        case .save: String(localized: "Cicero couldn’t save the change. Check your disk space and try again.")
        case .move: String(localized: "macOS couldn’t move the file to the Trash. Check its permissions in Finder.")
        }
    }
}
