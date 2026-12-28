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

    func makeAvailable(_ paths: Set<String>, mixed: Set<String>) {
        guard officeAvailable, !syncBusy, !paths.isEmpty, startJob(.movingFonts) else { return }
        officeCancelled = false
        officeProgress = WorkProgress(done: 0, total: paths.count)
        enqueue { model in
            defer {
                model.officeProgress = nil
                model.endJob(.movingFonts)
                model.rescanQuietly()
            }
            let outcome = await ActivationRunner.makeAvailable(paths, store: model.store, engine: model.engine,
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
                let records = model.data.records, engine = model.engine
                let current = renewed.filter { records.inPlace.contains($0.key) && records.office[$0.key]?.path == $0.value.path }
                let off = await Task.detached { Set(current.filter { !engine.isOn($0.value.path) }.keys) }.value
                guard !model.sync.removing, !off.isEmpty else { return }
                _ = await model.applyWanted(await model.officeWishes(off))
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
