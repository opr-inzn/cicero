import AppKit
import CiceroCore
import SystemConfiguration

extension AppModel {
    func noteOrigins(_ paths: Set<String>) async {
        guard let root = data.fontLibrary?.path, !paths.isEmpty else { return }
        let hashes = await Task.detached(priority: .utility) {
            Set(paths.filter { $0.hasPrefix(root + "/") }.compactMap(SharedVersions.Item.digest))
        }.value
        guard data.fontLibrary?.path == root, !hashes.isEmpty else { return }
        pendingOrigins[root, default: []].formUnion(hashes)
        publishOrigins()
    }

    func publishOrigins() {
        guard libraryShared, let root = sharedRoot, let device = versionDevice,
              let hashes = pendingOrigins.removeValue(forKey: root) else { return }
        var origins = data.fontOrigins
        for hash in hashes where origins[hash] == nil { origins[hash] = device }
        if origins != data.fontOrigins { data.fontOrigins = origins }
    }

    func sourceMac(_ item: SharedVersions.Item) -> String {
        guard let device = data.fontOrigins[item.digest] else { return String(localized: "Unknown") }
        if device == versionDevice {
            let name = SCDynamicStoreCopyComputerName(nil, nil) as String? ?? ProcessInfo.processInfo.hostName
            return String(localized: "\(name) (this Mac)")
        }
        return sync.macs.first { $0.id == device + ".cicerosync" }?.name ?? String(localized: "Unknown")
    }

    func chooseVersions(_ answers: [String: String]) {
        let snapshot = versions.groups.filter { answers[$0.id] != nil }
        let before = data.fontChoices
        guard let root = sharedRoot, !snapshot.isEmpty else { return }
        enqueue { model in
            let verified = await Task.detached(priority: .utility) {
                snapshot.filter { $0.items.allSatisfy(\.verified) }
            }.value
            guard model.sharedRoot == root else { return }
            let current = Set(model.versions.groups.map(\.id))
            var choices = model.data.fontChoices
            var count = 0
            for group in verified where before[group.id] == choices[group.id] && current.contains(group.id) {
                guard let answer = answers[group.id], answer == "both" || group.items.contains(where: { $0.digest == answer }) else { continue }
                choices[group.id] = answer
                count += 1
            }
            if choices != model.data.fontChoices { model.data.fontChoices = choices }
            if count != snapshot.count {
                model.showToast(String(localized: "Some fonts changed. Check their versions again."))
                model.rescanQuietly()
            }
        }
    }

    func trashUnused(_ items: [SharedVersions.Item]) {
        guard let root = sharedRoot, !items.isEmpty else { return }
        let before = data.fontChoices
        enqueue { model in
            var winnersByPath = [String: [SharedVersions.Item]]()
            for group in model.versions.groups {
                guard let winner = group.chosen else { continue }
                for item in group.items { winnersByPath[item.path, default: []].append(winner) }
            }
            var deleted = [String: String]()
            var seen = Set<String>()
            var failed = false
            let engine = model.engine
            for item in items where seen.insert(item.path).inserted {
                let path = item.path
                guard model.sharedRoot == root, model.data.fontChoices == before,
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
                if moved { deleted["deleted/" + item.digest] = item.digest }
                else { failed = true }
            }
            if !deleted.isEmpty { model.data.fontChoices.merge(deleted) { _, digest in digest } }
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

    private func versionBlocker(_ faces: [LibraryFace]) async -> String? {
        var ids = Self.documentApps
        for set in data.sets where !set.apps.isEmpty {
            if faces.contains(where: { set.families.contains($0.face.familyName) || set.styles[$0.face.familyName]?.contains($0.face.postScriptName) == true }) {
                ids.formUnion(set.apps.map(\.bundleID))
            }
        }
        for folder in data.folders where faces.contains(where: { $0.face.path.hasPrefix(folder.path + "/") }) {
            ids.formUnion(folder.apps.map(\.bundleID))
        }
        var names = Set<String>()
        for app in NSWorkspace.shared.runningApplications {
            guard let id = app.bundleIdentifier, ids.contains(id) else { continue }
            if DocumentFontWatcher.bundleIDs.contains(id), await openDocumentFonts.canUpdate(app, faces: faces) { continue }
            names.insert(app.localizedName ?? id)
        }
        guard let name = names.first else { return nil }
        return names.count == 1 ? String(localized: "Close \(name) to update") : String(localized: "Close the open apps to update")
    }

    func updateVersion(_ waiting: WaitingVersion) {
        guard versionBlocks[waiting.id]?.item.digest == waiting.item.digest else { return }
        versionOverrides[waiting.id] = waiting.item.digest
        versionRetries[waiting.id] = nil
        failedRegistrations.remove(waiting.item.path)
        rescanQuietly()
    }

    private func waitForVersion(_ id: String, _ item: SharedVersions.Item, faces: [LibraryFace]) async -> Bool {
        if versionOverrides[id] == item.digest { return false }
        let failed = versionRetries[id] == item.digest
        let detail = failed ? String(localized: "Couldn’t update") : await versionBlocker(faces)
        guard let detail else { return false }
        versionBlocks[id] = WaitingVersion(id: id, item: item, detail: detail, failed: failed)
        if !failed && versionCheck == nil {
            versionCheck = Task { [weak self] in
                try? await Task.sleep(for: .seconds(10))
                guard !Task.isCancelled, let self else { return }
                versionCheck = nil
                if !versionBlocks.isEmpty { rescanQuietly() }
            }
        }
        return true
    }

    func blockedReplacements(_ paths: Set<String>, in new: Library) async -> Set<String> {
        var blocked = Set<String>()
        guard !paths.isEmpty else { return [] }
        let items = await Task.detached(priority: .utility) { new.versionItems(at: paths) }.value
        for item in items {
            if await waitForVersion(item.path, item, faces: item.faces) { blocked.insert(item.path) }
            else {
                versionOverrides[item.path] = nil
                versionBlocks[item.path] = nil
            }
        }
        return blocked
    }

    func checkVersions() {
        let pending = versions.groups.filter { !$0.pending.isEmpty }
        let ids = Set(pending.map(\.id)).union(deferredReplacements)
        versionBlocks = versionBlocks.filter { ids.contains($0.key) }
        versionOverrides = versionOverrides.filter { ids.contains($0.key) }
        versionRetries = versionRetries.filter { ids.contains($0.key) }
        guard !pending.isEmpty, let root = sharedRoot else { return }
        let scan = sharedScan
        enqueue { model in
            var refresh = false
            defer { if refresh { model.rescanQuietly() } }
            for group in pending {
                guard let target = group.chosen, model.sharedScan == scan, model.sharedRoot == root,
                      model.data.fontChoices[group.id] == target.digest else { return }
                let records = model.data.records
                let outgoing = group.pending.flatMap(\.faces)
                let safe = await Task.detached(priority: .utility) { group.items.allSatisfy(\.verified) }.value
                if await model.waitForVersion(group.id, target, faces: outgoing) { continue }
                guard safe else { continue }
                guard model.sharedScan == scan, model.data.records == records,
                      model.sharedRoot == root, model.data.fontChoices[group.id] == target.digest else { return }
                model.versionOverrides[group.id] = nil
                let result = await model.runWantedSwitch(group.switches, trashingCopies: false, temporarily: true)
                if !result.failed.isEmpty {
                    model.versionRetries[group.id] = target.digest
                    model.showToast(result.message)
                }
                refresh = true
            }
        }
    }
}
