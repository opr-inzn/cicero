import AppKit
import CiceroCore

extension AppModel {
    static let officeInstalled = ["Word", "Excel", "Powerpoint", "Outlook"].contains {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.microsoft." + $0) != nil
    }

    var activeLibraryCount: Int {
        let prefix = data.fontLibraryPath + "/"
        return data.records.inPlace.count { $0.hasPrefix(prefix) && data.records.temporary[$0] == nil }
    }

    func officeWishes(_ paths: Set<String>) async -> [String: UnsettledEntry] {
        let on = paths.intersection(data.records.inPlace)
        var wishes = await UnsettledEntry.capture(on, wantOn: true)
        wishes.merge(await UnsettledEntry.capture(paths.subtracting(on), wantOn: false)) { first, _ in first }
        return wishes
    }

    func setOffice(_ enabled: Bool) {
        guard officeAvailable, data.installsIntoFontLibrary, !syncBusy, enabled != officeEnabled, startJob(.movingFonts) else { return }
        officeCancelled = false
        officeProgress = WorkProgress(done: 0, total: 1)
        enqueue { model in
            defer {
                model.officeProgress = nil
                model.endJob(.movingFonts)
            }
            guard !model.officeCancelled else { return }
            let previous = model.officeEnabled
            let records = model.data.records
            let prefix = model.data.fontLibraryPath + "/"
            let sources = model.data.records.inPlace.filter { $0.hasPrefix(prefix) && model.data.records.temporary[$0] == nil }
                .union(model.data.records.office.keys)
            let wishes = await model.officeWishes(sources)
            guard !model.officeCancelled else { return }
            model.officeEnabled = enabled
            let task = Task {
                await model.applyWanted(wishes, office: enabled) { done, total in
                    Task { @MainActor in
                        if model.officeProgress != nil { model.officeProgress = WorkProgress(done: done, total: total) }
                    }
                }
            }
            model.officeTask = task
            let outcome = await task.value
            model.officeTask = nil
            if model.officeCancelled {
                model.officeEnabled = previous
                let on = Set(wishes.filter { $0.value.wantOn }.keys)
                var restore = await UnsettledEntry.capture(on, wantOn: true, restoring: records)
                restore.merge(await UnsettledEntry.capture(sources.subtracting(on), wantOn: false)) { first, _ in first }
                if let restored = await model.applyWanted(restore, office: previous), !restored.result.failed.isEmpty {
                    model.showToast(String(localized: "Some fonts couldn’t be updated for Office. Check your Fonts folder and try again."))
                }
                model.rescanQuietly()
            } else if let outcome {
                if !outcome.result.failed.isEmpty {
                    model.showToast(String(localized: "Some fonts couldn’t be updated for Office. Check your Fonts folder and try again."))
                }
                model.rescanQuietly()
            } else {
                model.officeEnabled = previous
            }
        }
    }

    func cancelOffice() {
        guard officeProgress != nil else { return }
        officeCancelled = true
        officeTask?.cancel()
    }

    @discardableResult func reconcileOffice(only: Set<String>? = nil) async -> Set<String> {
        guard officeAvailable else { return only ?? [] }
        let prefix = data.fontLibraryPath + "/"
        let candidates = only ?? data.records.inPlace.filter { $0.hasPrefix(prefix) && data.records.temporary[$0] == nil }
            .union(data.records.office.keys)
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
        let preference = data.records.pendingOffice ?? data.records.officePreference
        guard let outcome = await applyWanted([:], recovering: true) else { return false }
        if let preference { officeEnabled = preference }
        if !outcome.result.message.isEmpty { showToast(outcome.result.message) }
        return true
    }
}
