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
            versionDevice = await service.deviceID
            (decisions, versionsExchanged, versionUpload) = await service.versionStatus
        } else {
            decisions = FontDecisions()
            versionsExchanged = false
        }
        if before != decisions.choices || ready != versionsExchanged && !library.missingOfficeSources.isEmpty { rescanQuietly() }
    }

    func sourceMac(_ item: SharedVersions.Item) -> String {
        guard let device = decisions.origins[item.digest] else { return String(localized: "Unknown") }
        if device == versionDevice { return String(localized: "\(Self.computer) (this Mac)") }
        return sync.macs.first { $0.id == device + ".cicerosync" }?.name ?? String(localized: "Unknown")
    }

    func chooseVersions(_ answers: [String: String], expected: [SharedVersions.Group], all: Bool = false) {
        let click = Date(), before = decisions.choices
        guard syncOn, let root = sharedRoot, let service = sync.service else { return }
        enqueue { model in
            let valid = await Task.detached(priority: .utility) { expected.allSatisfy { $0.items.allSatisfy(\.verified) } }.value
            let current = Dictionary(uniqueKeysWithValues: model.versions.groups.map { ($0.id, $0.items.map(\.digest)) })
            let edits = Dictionary(uniqueKeysWithValues: expected.compactMap { group in answers[group.id].map { (group.id, group.answer($0)) } })
            guard valid, !all || model.versions.groups.count(where: { $0.chosen == nil }) == expected.count, model.syncOn, model.sharedRoot == root, model.decisions.choices == before,
                  expected.allSatisfy({ current[$0.id] == $0.items.map(\.digest) }),
                  await service.decide(edits, at: click, in: root) else {
                model.showToast(String(localized: "Couldn’t save the choice. Check the files and try again."))
                model.rescanQuietly()
                return
            }
            await model.loadDecisions()
            model.scheduleSync()
        }
    }

    func trashUnused(_ items: [SharedVersions.Item]) {
        guard canTrashVersions, let root = sharedRoot, !items.isEmpty else { return }
        let before = decisions.choices
        enqueue { model in
            var winnersByPath = [String: [SharedVersions.Item]]()
            for group in model.versions.groups {
                guard let winner = group.chosen else { continue }
                for item in group.items { winnersByPath[item.path, default: []].append(winner) }
            }
            var seen = Set<String>()
            var failed = false
            let engine = model.engine
            for item in items where seen.insert(item.path).inserted {
                let path = item.path
                guard model.canTrashVersions, model.sharedRoot == root, model.decisions.choices == before,
                      model.versions.hidden.contains(path), path.hasPrefix(root + "/"),
                      !model.library.activePaths.contains(path), model.data.records.office[path] == nil,
                      model.data.records.temporary[path] == nil, !model.data.records.inPlace.contains(path) else { failed = true; continue }
                let winners = winnersByPath[path] ?? []
                let moved = await Task.detached(priority: .utility) {
                    let directory = URL(fileURLWithPath: root).resolvingSymlinksInPath().path
                    guard URL(fileURLWithPath: path).resolvingSymlinksInPath().path.hasPrefix(directory + "/"),
                          !winners.isEmpty, winners.allSatisfy(\.verified), item.verified, !engine.isOn(path) else { return false }
                    do { try Trash.move(URL(fileURLWithPath: path)); return true } catch { return false }
                }.value
                if !moved { failed = true }
            }
            if failed { model.showToast(String(localized: "Some versions couldn’t be moved to the Trash. Check the files and try again.")) }
            model.rescanQuietly()
        }
    }
}

struct WaitingVersion: Identifiable {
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

    private static func runningApps() -> [String: String] {
        var names = [String: String]()
        for app in NSWorkspace.shared.runningApplications {
            if let id = app.bundleIdentifier { names[id] = app.localizedName ?? id }
        }
        return names
    }

    private func versionBlocker(_ faces: [LibraryFace], apps: [String: String]) -> String? {
        var ids = Self.documentApps
        for set in data.sets where !set.apps.isEmpty {
            let members = data.members(ofSet: set.id)
            if faces.contains(where: { members.families.contains($0.face.familyName) || members.styles[$0.face.familyName]?.contains($0.face.postScriptName) == true }) {
                ids.formUnion(set.apps.map(\.bundleID))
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
        guard versionBlocks[waiting.id]?.item.digest == waiting.item.digest else { return }
        if !waiting.failed { versionOverrides[waiting.id] = waiting.item.digest }
        versionRetries[waiting.id] = nil
        failedRegistrations.remove(waiting.item.path)
        rescanQuietly()
    }

    private func waitForVersion(_ id: String, _ item: SharedVersions.Item, faces: [LibraryFace], apps: [String: String]) -> Bool {
        if versionOverrides[id] == item.digest { return false }
        let failed = versionRetries[id] == item.digest
        let detail = failed ? String(localized: "Couldn’t update") : versionBlocker(faces, apps: apps)
        guard let detail else { return false }
        versionBlocks[id] = WaitingVersion(id: id, item: item, detail: detail, failed: failed)
        return true
    }

    func blockedReplacements(_ paths: Set<String>, in new: Library) -> Set<String> {
        guard !paths.isEmpty else { return [] }
        let apps = Self.runningApps()
        var blocked = Set<String>()
        for item in new.versionItems(at: paths) {
            if waitForVersion(item.path, item, faces: item.faces, apps: apps) { blocked.insert(item.path) }
            else { versionOverrides[item.path] = nil; versionBlocks[item.path] = nil }
        }
        return blocked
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
        let ids = Set(pending.map(\.id)).union(deferredReplacements)
        versionBlocks = versionBlocks.filter { ids.contains($0.key) }
        versionOverrides = versionOverrides.filter { ids.contains($0.key) }
        versionRetries = versionRetries.filter { ids.contains($0.key) }
        guard !pending.isEmpty else { return }
        let apps = Self.runningApps()
        let scan = sharedScan, choices = decisions.choices
        let ready = pending.filter { !waitForVersion($0.id, $0.chosen!, faces: $0.pending.flatMap(\.faces), apps: apps) }
        guard !ready.isEmpty else { return }
        enqueue { model in
            let apps = Self.runningApps()
            for group in ready {
                guard let target = group.chosen, model.syncOn, model.sharedScan == scan, model.sharedRoot == root, model.decisions.choices == choices else { break }
                if model.waitForVersion(group.id, target, faces: group.pending.flatMap(\.faces), apps: apps) { continue }
                if target.active && target.faces[0].state.temporaryScope == nil {
                    let valid = await Task.detached { target.verified }.value
                    guard valid, model.sharedScan == scan, model.decisions.choices == choices else { model.versionRetries[group.id] = target.digest; break }
                }
                model.versionOverrides[group.id] = nil
                let result = await model.runWantedSwitch(group.switches, trashingCopies: false)
                if !result.failed.isEmpty { model.versionRetries[group.id] = target.digest; model.showToast(result.message) }
            }
            model.rescanQuietly()
        }
    }
}
