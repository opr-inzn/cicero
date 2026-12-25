import AppKit
import CiceroCore

extension AppModel {
    var activeIntent: ActiveIntent? {
        guard syncOn, activeSync, let service = sync.service, let root = sharedRoot else { return nil }
        return ActiveIntent { [weak self] edits, date in
            guard let self, syncOn, activeSync, sharedRoot == root else { return }
            sync.versionEdited()
            guard await service.publishActive(edits, at: date, root: root, current: data) else {
                showToast(String(localized: "Couldn’t save the sync record. Check your disk space."))
                return
            }
            scheduleSync()
        }
    }

    func changeActiveSync(_ enabled: Bool) {
        enqueue { model in
            guard model.syncOn, model.activeSync != enabled, let root = model.sharedRoot else { return }
            guard await model.sync.service?.setActiveSync(enabled, root: root) == true else {
                model.showToast(String(localized: "Couldn’t save the sync record. Check your disk space."))
                return
            }
            model.activeSync = enabled
            model.activePrompt = []
            model.heldActive = []
            model.scheduleSync()
        }
    }

    func activeSender(_ changes: [ActiveFont]) -> String {
        let devices = Set(changes.map(\.stamp.device))
        if devices.count == 1, let id = devices.first, let mac = sync.macs.first(where: { $0.id == id + ".cicerosync" }) { return mac.name }
        return String(localized: "another Mac")
    }

    func followActive(approved: Bool = false, dismiss: Bool = false) {
        guard syncOn, activeSync, scannedShared, !checkingActive, let root = sharedRoot, let service = sync.service else { return }
        let answer = activePrompt
        checkingActive = enqueue { model in
            defer { model.checkingActive = false }
            let changes = await service.activeChanges
            guard model.syncOn, model.activeSync, model.sharedRoot == root else { return }
            if dismiss {
                if await service.consumeActive(answer, root: root) { model.activePrompt = [] }
                return
            }
            model.heldActive.formIntersection(changes)
            let pending = changes.filter { !model.heldActive.contains($0) }
            guard !pending.isEmpty else {
                model.hasActiveChanges = false
                model.activePrompt = []
                return
            }
            let scan = model.sharedScan, records = model.data.records
            let matches = await ActiveFont.matches(pending, library: model.library, versions: model.versions, records: records, engine: model.engine)
            guard model.sharedScan == scan, model.data.records == records, model.syncOn, model.activeSync, model.sharedRoot == root else { return }
            let apps = Self.runningApps(), links = model.linkedStyles
            var on = matches.filter { $0.action == .turnOn }
            let off = matches.filter { $0.action == .turnOff && model.versionBlocker($0.faces, apps: apps, links: links) == nil }
            let families = Set(on.flatMap(\.faces).map(\.face.familyName))
            let requests = on.flatMap(\.edits)
            if ActiveFont.asks(families.count, preference: model.data.asksBeforeActivatingMany),
               !approved || Set(answer) != Set(requests) {
                model.activePrompt = requests
                on = []
            } else { model.activePrompt = [] }
            var done = matches.filter { $0.action == .done }.flatMap(\.edits)
            let actions = on + off
            if !actions.isEmpty {
                var wishes = await UnsettledEntry.capture(Set(on.map(\.path)), wantOn: true)
                for path in wishes.keys { wishes[path]?.useCopy = true }
                wishes.merge(await UnsettledEntry.capture(Set(off.map(\.path)), wantOn: false)) { first, _ in first }
                guard Set(await service.activeChanges) == Set(changes), model.sharedScan == scan, model.data.records == records,
                      model.syncOn, model.activeSync, model.sharedRoot == root else { return }
                let running = Self.runningApps()
                guard off.allSatisfy({ model.versionBlocker($0.faces, apps: running, links: model.linkedStyles) == nil }) else { return }
                model.heldActive.formUnion(actions.flatMap(\.edits))
                guard let outcome = await model.applyWanted(wishes) else { return }
                let result = outcome.result
                let applied = actions.filter { ($0.action == .turnOn ? result.confirmedOn : result.confirmedOff).contains($0.path) }
                done += applied.flatMap(\.edits)
                model.rescanQuietly()
                if NSApp.isActive, !applied.isEmpty {
                    let faces = applied.flatMap(\.faces)
                    let messages = [true, false].compactMap { on -> String? in
                        let items = applied.filter { ($0.action == .turnOn) == on }
                        guard !items.isEmpty else { return nil }
                        let sender = model.activeSender(items.flatMap(\.edits))
                        let name = items[0].faces[0].face.familyName
                        if items.count == 1 { return on ? String(localized: "\(name) turned on from \(sender).") : String(localized: "\(name) turned off from \(sender).") }
                        return on ? String(localized: "\(items.count.plain) fonts turned on from \(sender).") : String(localized: "\(items.count.plain) fonts turned off from \(sender).")
                    }
                    model.showToast(messages.joined(separator: " ")) { [weak model] in model?.restore(faces, records: records, syncActive: true) }
                }
            }
            if !done.isEmpty {
                if await service.consumeActive(done, root: root) { model.heldActive.subtract(done) }
                else { model.heldActive.formUnion(done) }
            }
        }
    }
}
