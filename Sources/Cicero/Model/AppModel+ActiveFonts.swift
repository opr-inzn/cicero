import AppKit
import CiceroCore

extension AppModel {
    var activeIntent: ActiveIntent? {
        guard syncOn, activeSync, let service = sync.service, let root = sharedRoot else { return nil }
        return ActiveIntent(service: service, library: library) { [weak self] edits, date, stamp in
            guard let self, syncOn, activeSync, sharedRoot == root else { return false }
            sync.versionEdited()
            guard await service.publishActive(edits, at: date, stamp: stamp, root: root, current: data) else {
                showToast(String(localized: "Couldn’t save the sync record. Check your disk space."))
                return false
            }
            scheduleSync()
            return true
        }
    }

    func changeActiveSync(_ enabled: Bool) async {
        await enqueued { model in
            guard model.syncOn, model.activeSync != enabled, let root = model.sharedRoot else { return }
            guard await model.sync.service?.setActiveSync(enabled, root: root) == true else {
                model.showToast(String(localized: "Couldn’t save the sync record. Check your disk space."))
                return
            }
            model.activeSync = enabled
            model.pendingActiveEdits = []
            model.activePrompt = []
            model.heldActive = []
            model.checkedActive = []
            model.blockedActiveOff = false
            model.pendingOffStyles = []
            model.scheduleSync()
        }
    }

    func activeSender(_ changes: [ActiveFont]) -> String {
        let devices = Set(changes.map(\.stamp.device))
        if devices.count == 1, let id = devices.first, let mac = sync.macs.first(where: { $0.device == id }) { return mac.name }
        return String(localized: "another Mac")
    }

    func followActive(approved: Bool = false, dismiss: Bool = false, retryOff: Bool = false) {
        guard syncOn, activeSync, scannedShared, let root = sharedRoot, let service = sync.service else { return }
        if !dismiss && !approved && !retryOff && activeScan == sharedScan && checkedActive == pendingActiveEdits.subtracting(heldActive) { return }
        if activeChecks > 0 && !dismiss && !approved {
            activeCheckAgain = true
            activeRetryOff = activeRetryOff || retryOff
            return
        }
        let answer = activePrompt
        let queued = enqueue { model in
            defer {
                model.activeChecks -= 1
                if model.activeChecks == 0 && model.activeCheckAgain {
                    let retry = model.activeRetryOff
                    model.activeCheckAgain = false
                    model.activeRetryOff = false
                    model.followActive(retryOff: retry)
                }
            }
            let changes = await service.activeChanges
            guard model.syncOn, model.activeSync, model.sharedRoot == root else { return }
            if dismiss {
                guard await service.consumeActive(answer, root: root) else {
                    model.showToast(String(localized: "Couldn’t save the sync record. Check your disk space."))
                    return
                }
                model.activePrompt = []
                model.pendingActiveEdits.subtract(answer)
                model.checkedActive = []
                model.scheduleSync()
                return
            }
            if approved, !(await service.approveActive(answer, root: root)) { return }
            model.heldActive.formIntersection(changes)
            let pending = changes.filter { !model.heldActive.contains($0) }
            let scan = model.sharedScan
            if !approved && !retryOff && model.activeScan == scan && model.checkedActive == Set(pending) { return }
            model.blockedActiveOff = false
            let requests = await service.unapprovedActive
            let ask = await service.requiresActiveAnswer || ActiveFont.asks(ActiveFont.families(requests), preference: model.data.asksBeforeActivatingMany)
            model.activePrompt = ask ? requests : []
            let excluded = Set(model.activePrompt)
            let ready = pending.filter { !excluded.contains($0) }
            guard await service.currentActive(ready, root: root), model.syncOn, model.activeSync, model.sharedRoot == root else { return }
            let styles = Set(ready.filter { !$0.on }.map(\.style))
            model.pendingOffStyles = styles
            if !styles.isEmpty, !model.data.records.sharedActivations.isEmpty {
                let previous = model.data.records
                let waiting = model.data.records.cancelRestorations(styles)
                for path in waiting {
                    model.versionBlocks[path] = nil
                    model.versionRetries[path] = nil
                    model.versionOverrides[path] = nil
                }
                if previous != model.data.records, !(await model.saveSync()) { return }
            }
            let records = model.data.records
            let matches = await ActiveFont.matches(ready, library: model.library, versions: model.versions, records: records, engine: model.engine)
            guard model.sharedScan == scan, model.data.records == records, model.syncOn, model.activeSync, model.sharedRoot == root else { return }
            let matched = Set(matches.flatMap(\.edits))
            let downloads = model.library.downloadsForActivation(ready.filter { !matched.contains($0) })
            if !downloads.isEmpty {
                model.unreadFonts.formUnion(downloads)
                model.fetchSharedFonts()
            }
            let on = matches.filter { $0.action == .turnOn }
            let off = matches.filter { $0.action == .turnOff }.sorted { $0.path < $1.path }
            var done = matches.filter { $0.action == .done }.flatMap(\.edits)
            var applied = [ActiveFont.Match]()
            if !on.isEmpty {
                var wishes = await UnsettledEntry.capture(Set(on.map(\.path)), wantOn: true)
                for path in wishes.keys { wishes[path]?.useCopy = true }
                let edits = on.flatMap(\.edits)
                guard await service.currentActive(edits, root: root), model.sharedScan == scan, model.data.records == records,
                      model.syncOn, model.activeSync, model.sharedRoot == root else { return }
                model.heldActive.formUnion(edits)
                guard let outcome = await model.applyWanted(wishes) else { return }
                applied = on.filter { outcome.result.confirmedOn.contains($0.path) }
            }
            if !off.isEmpty, await model.prepareActivation() {
                let links = model.linkedStyles
                let beforeOff = await model.engine.captureVersions(off.flatMap(\.faces), records: model.data.records)
                var blocked = Set<ActiveFont>()
                for start in stride(from: 0, to: off.count, by: 100) {
                    let group = off[start..<min(start + 100, off.count)]
                    guard await service.currentActive(group.flatMap(\.edits), root: root), model.sharedScan == scan,
                          model.syncOn, model.activeSync, model.sharedRoot == root else { break }
                    let apps = Self.runningApps()
                    let (ready, waiting) = group.reduce(into: ([ActiveFont.Match](), [ActiveFont.Match]())) { lists, item in
                        if model.versionBlocker(item.faces, apps: apps, links: links) == nil { lists.0.append(item) } else { lists.1.append(item) }
                    }
                    if !waiting.isEmpty {
                        model.blockedActiveOff = true
                        blocked.formUnion(waiting.flatMap(\.edits))
                        model.heldActive.subtract(blocked)
                    }
                    guard !ready.isEmpty else { continue }
                    let before = model.data.records
                    let result = await model.engine.releaseActive(Set(ready.map(\.path)), records: before)
                    guard model.data.records == before else {
                        model.checkedActive = []
                        model.activeCheckAgain = true
                        break
                    }
                    model.data.records = result.records
                    if result.records != before, !(await model.saveSync()) { return }
                    for item in ready {
                        if result.confirmedOff.contains(item.path), !result.failed.contains(item.path) { applied.append(item) }
                        else { model.heldActive.formUnion(Set(item.edits).subtracting(blocked)) }
                    }
                }
                let released = Set(applied.filter { $0.action == .turnOff }.map(\.path))
                await model.engine.rememberVersions(beforeOff, confirmed: released)
            }
            model.activeScan = scan
            model.checkedActive = model.activeCheckAgain ? [] : Set(pending)
            if !applied.isEmpty {
                done += applied.flatMap(\.edits)
                model.rescanQuietly()
                if let id = await service.libraryID { model.reportActive(applied, root: root, library: id) }
            }
            let released = Set(applied.filter { $0.action == .turnOff }.map(\.path))
            let incomplete = Set(off.filter { !released.contains($0.path) }.flatMap(\.edits))
            done.removeAll { incomplete.contains($0) }
            if !done.isEmpty {
                if await service.consumeActive(done, root: root) {
                    model.pendingActiveEdits.subtract(done)
                    model.checkedActive.subtract(done)
                    model.heldActive.subtract(done)
                    model.pendingOffStyles.subtract(done.map(\.style))
                }
                else { model.heldActive.formUnion(done) }
            }
        }
        if queued { activeChecks += 1 }
    }
}
