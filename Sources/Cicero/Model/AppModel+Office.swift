import AppKit
import CiceroCore

extension AppModel {
    static var officeInstalled: Bool {
        ["Word", "Excel", "Powerpoint", "Outlook"].contains {
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.microsoft." + $0) != nil
        }
    }

    func officeWishes(_ paths: Set<String>) async -> [String: UnsettledEntry] {
        let on = paths.intersection(data.records.inPlace)
        var wishes = await UnsettledEntry.capture(on, wantOn: true)
        wishes.merge(await UnsettledEntry.capture(paths.subtracting(on), wantOn: false)) { first, _ in first }
        return wishes
    }

    func setOffice(_ on: Bool, in folder: WatchedFolder) {
        guard officeAvailable, !syncBusy, let index = data.folders.firstIndex(where: { $0.id == folder.id }), startJob(.movingFonts) else { return }
        data.folders[index].inOffice = on
        officeFolder = folder.id
        updateOffice(removing: !on) { model in
            let engine = model.engine
            guard on else { return (engine.copiesToEnd(in: model.library, records: model.data.records), []) }
            let own = { (path: String) in path.hasPrefix(folder.path + "/") }
            let found = await engine.officeCandidates(in: model.library, records: model.data.records)
            return (found.paths.filter(own), found.mixed.filter(own))
        }
    }

    func makeAvailable(_ paths: Set<String>, mixed: Set<String>) {
        guard officeAvailable, !syncBusy, !paths.isEmpty, startJob(.movingFonts) else { return }
        updateOffice { _ in (paths, mixed) }
    }

    func endCopies(in new: Library, first: Bool, returned: Set<String>) {
        guard officeAvailable, !sync.removing, data.folders.contains(where: { $0.inOffice != nil }) else { return }
        let ended = engine.copiesToEnd(in: new, records: data.records)
        if ended.isEmpty { if first { endOfficeChoices() } }
        else if first || !returned.isDisjoint(with: ended), job == nil, startJob(.movingFonts) { updateOffice(removing: true) { _ in (ended, []) } }
        let away = data.folders.filter { new.unavailableFolders[$0.id] != nil }.map { $0.path + "/" }, engine = engine
        let missing = new.missingOfficeSources.filter { path in engine.officeChoice(path) != nil && !away.contains(where: path.hasPrefix) }
        let deleted = officeWait.confirmed(missing)
        officeRecheck?.cancel()
        officeRecheck = officeWait.nextCheck(excluding: deleted).map { next in
            Task { [weak self] in
                try? await Task.sleep(until: next, clock: .suspending)
                if !Task.isCancelled { self?.rescanQuietly() }
            }
        }
        guard !deleted.isEmpty else { return }
        enqueue { model in
            let records = await model.engine.dropCopies(deleted, records: model.data.records, onlyDeleted: true)
            guard records != model.data.records else { return }
            model.data.records = records
            model.rescanQuietly()
        }
    }

    func endOfficeChoices() {
        let engine = engine, copied = data.records.office.keys.filter { engine.officeChoice($0) == false }
        for index in data.folders.indices where data.folders[index].inOffice == false && !copied.contains(where: { $0.hasPrefix(data.folders[index].path + "/") }) {
            data.folders[index].inOffice = nil
        }
    }

    private func updateOffice(removing: Bool = false, _ find: @escaping (AppModel) async -> (paths: Set<String>, mixed: Set<String>)) {
        officeCancelled = false
        officeProgress = WorkProgress(done: 0, total: 0)
        enqueue { model in
            defer {
                model.officeProgress = nil
                model.officeFolder = nil
                model.endOfficeChoices()
                model.endJob(.movingFonts)
                model.rescanQuietly()
            }
            let (paths, mixed) = await find(model)
            model.officeProgress = WorkProgress(done: 0, total: paths.count)
            let outcome = await ActivationRunner.makeAvailable(paths, removing: removing, store: model.store, engine: model.engine,
                library: { model.library }, current: { model.data }, publish: model.publishActivation,
                cancelled: { model.officeCancelled }, progress: { model.officeProgress = WorkProgress(done: $0, total: paths.count) })
            var messages = [String]()
            if !outcome.saved {
                messages.append(model.store.isReadOnly ? model.store.readOnlyMessage : String(localized: "Couldn’t back up the setup. Check disk space and permissions."))
            } else if !outcome.failed.isEmpty {
                messages.append(String(localized: "Some fonts couldn’t be updated for Office. Check your Fonts folder and try again."))
            }
            let count = mixed.union(outcome.mixed).count
            if count > 0 {
                messages.append(count == 1 ? String(localized: "1 partially active collection was left unchanged.")
                    : String(localized: "\(count.plain) partially active collections were left unchanged."))
            }
            if !messages.isEmpty { model.showToast(messages.joined(separator: " ")) }
        }
    }

    // macOS can turn a renewed copy off again a moment after its old one went.
    func checkRenewedCopies(since old: ActivationRecords) {
        let renewed = data.records.office.filter { path, copy in old.office[path].map { $0.path != copy.path } == true }
        guard !renewed.isEmpty else { return }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            self?.enqueue { model in
                guard !model.sync.removing else { return }
                let records = model.data.records
                let current = renewed.filter { records.inPlace.contains($0.key) && records.unsettled[$0.key] == nil && records.office[$0.key]?.path == $0.value.path }
                await model.engine.turnOnCopies(current.map(\.value))
            }
        }
    }

    func reconcileOffice(only paths: Set<String>) async -> Set<String> {
        guard officeAvailable else { return paths }
        let candidates = paths.intersection(data.records.office.keys)
        let wishes = await officeWishes(candidates)
        guard !wishes.isEmpty else { return [] }
        guard let outcome = await applyWanted(wishes) else { return candidates }
        if !outcome.result.failed.isEmpty {
            showToast(String(localized: "Some fonts couldn’t be updated for Office. Check your Fonts folder and try again."))
        }
        rescanQuietly()
        return outcome.result.failed
    }

    func settlePendingOnLaunch() async -> Bool {
        await syncOpening?.value
        guard !sync.removing, let outcome = await applyWanted([:], recovering: true, intent: activeIntent) else { return false }
        if !outcome.result.message.isEmpty { showToast(outcome.result.message) }
        return true
    }
}
