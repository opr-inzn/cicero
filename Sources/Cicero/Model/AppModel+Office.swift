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

    func setOffice(_ enabled: Bool) {
        guard officeAvailable, data.installsIntoFontLibrary, !syncBusy, enabled != officeEnabled, startJob(.movingFonts) else { return }
        officeCancelled = false
        officeProgress = WorkProgress(done: 0, total: 1)
        enqueue { model in
            defer {
                model.officeTask = nil
                model.officeProgress = nil
                model.endJob(.movingFonts)
            }
            guard !model.officeCancelled else { return }
            let previous = model.officeEnabled
            model.officeEnabled = enabled
            let prefix = model.data.fontLibraryPath + "/"
            let sources = model.data.records.inPlace.filter { $0.hasPrefix(prefix) && model.data.records.temporary[$0] == nil }
                .union(model.data.records.office.keys)
            var wishes: [String: UnsettledEntry] = [:]
            for path in sources {
                let wantOn = model.data.records.inPlace.contains(path)
                wishes[path] = UnsettledEntry.capture(path, wantOn: wantOn)
            }
            let outcome = await model.applyWanted(wishes) { done, total in
                Task { @MainActor in
                    if model.officeProgress != nil { model.officeProgress = WorkProgress(done: done, total: total) }
                }
            }
            if model.officeCancelled {
                model.officeEnabled = previous
                _ = await model.applyWanted(wishes)
            } else if let outcome {
                UserDefaults.standard.set(enabled, forKey: "office.enabled")
                model.updateOfficeConflicts(outcome.result.officeConflicts, records: model.data.records, only: nil)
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
        var wishes: [String: UnsettledEntry] = [:]
        for path in candidates {
            let wantOn = data.records.inPlace.contains(path)
            wishes[path] = UnsettledEntry.capture(path, wantOn: wantOn)
        }
        guard !wishes.isEmpty else { return [] }
        guard let outcome = await applyWanted(wishes) else { return candidates }
        updateOfficeConflicts(outcome.result.officeConflicts, records: data.records, only: only)
        if !outcome.result.failed.isEmpty {
            showToast(String(localized: "Some fonts couldn’t be updated for Office. Check your Fonts folder and try again."))
        }
        rescanQuietly()
        return outcome.result.failed
    }

    func settlePendingOnLaunch() async -> Bool {
        guard !store.isReadOnly, !data.records.unsettled.isEmpty else { return false }
        let pending = data.records.unsettled
        let result = await engine.settle(records: data.records)
        var merged = data
        merged.records.inPlace = result.records.inPlace
        merged.records.office = result.records.office
        merged.records.temporary = result.records.temporary
        for (key, entry) in pending where merged.records.unsettled[key] == entry {
            merged.records.unsettled.removeValue(forKey: key)
        }
        data = merged
        _ = await store.flushDurably()
        updateOfficeConflicts(result.officeConflicts, records: data.records, only: Set(pending.keys))
        if !result.failed.isEmpty, !result.message.isEmpty { showToast(result.message) }
        return true
    }

    func updateOfficeConflicts(_ result: ActivationResult, only: Set<String>?) {
        updateOfficeConflicts(result.officeConflicts, records: result.records, only: only)
    }

    func updateOfficeConflicts(_ incoming: [String: String], records: ActivationRecords, only: Set<String>?) {
        var conflicts = officeConflicts.filter { only?.contains($0.key) == false && records.inPlace.contains($0.key) }
        conflicts.merge(incoming) { _, new in new }
        if conflicts != officeConflicts {
            officeConflicts = conflicts
            updateProblems()
        }
    }
}
