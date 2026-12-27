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

    func reconcileOffice(only paths: Set<String>) async -> Set<String> {
        guard officeAvailable else { return paths }
        let candidates = paths.intersection(data.records.office.keys)
        let wishes = await officeWishes(candidates)
        guard !wishes.isEmpty else { return [] }
        guard let outcome = await applyWanted(wishes, knownTargets: true) else { return candidates }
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
