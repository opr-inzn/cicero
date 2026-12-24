import AppKit
import CiceroCore

extension AppModel {
    static let officeInstalled = ["Word", "Excel", "Powerpoint", "Outlook"].contains {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.microsoft." + $0) != nil
    }

    func approveOfficeCopies(adding count: Int) -> Bool {
        guard count >= 500, !UserDefaults.standard.bool(forKey: "office.warned") else { return true }
        let alert = NSAlert()
        alert.messageText = String(localized: "Use \(count.plain) active fonts in Microsoft Office?")
        alert.informativeText = String(localized: "Keeping this many fonts in your Fonts folder can slow down macOS.")
        alert.addButton(withTitle: String(localized: "Continue"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        guard alert.runModal() == .alertFirstButtonReturn else { return false }
        UserDefaults.standard.set(true, forKey: "office.warned")
        return true
    }

    var activeLibraryCount: Int {
        let prefix = data.fontLibraryPath + "/"
        return data.records.inPlace.count { $0.hasPrefix(prefix) && data.records.temporary[$0] == nil }
    }

    func setOffice(_ enabled: Bool) {
        if enabled && !approveOfficeCopies(adding: activeLibraryCount) { return }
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
            let engine = model.engine, records = model.data.records
            let task = Task {
                await engine.updateOffice(enabled, records: records) { done, total in
                    Task { @MainActor in
                        if model.officeProgress != nil { model.officeProgress = WorkProgress(done: done, total: total) }
                    }
                }
            }
            model.officeTask = task
            var result = await task.value
            model.officeTask = nil
            if model.officeCancelled {
                let local = result.usingLocalFonts
                result = await engine.updateOffice(model.officeEnabled, records: result.records) { _, _ in }
                result.usingLocalFonts.formUnion(local)
            } else {
                model.officeEnabled = enabled
                UserDefaults.standard.set(enabled, forKey: "office.enabled")
                UserDefaults.standard.removeObject(forKey: "office.paused")
            }
            await model.applyOffice(result)
        }
    }

    func cancelOffice() {
        guard officeProgress != nil else { return }
        officeCancelled = true
        officeTask?.cancel()
    }

    @discardableResult func reconcileOffice(only: Set<String>? = nil) async -> Set<String> {
        guard officeAvailable else { return only ?? [] }
        var only = only
        let enabled = officeEnabled && data.installsIntoFontLibrary
        if enabled && OfficeCopy.pauseIfNeeded(.standard, count: activeLibraryCount) {
            officeEnabled = false
            only = nil
        }
        let result = await engine.updateOffice(officeEnabled && data.installsIntoFontLibrary, records: data.records, only: only) { _, _ in }
        await applyOffice(result, only: only)
        return Set(result.failed)
    }

    func updateOfficeConflicts(_ result: ActivationResult, only: Set<String>?) {
        var conflicts = officeConflicts.filter { only?.contains($0.key) == false && result.records.inPlace.contains($0.key) }
        conflicts.merge(result.officeConflicts) { _, new in new }
        if conflicts != officeConflicts {
            officeConflicts = conflicts
            updateProblems()
        }
    }

    private func applyOffice(_ result: ActivationResult, only: Set<String>? = nil) async {
        updateOfficeConflicts(result, only: only)
        if !result.usingLocalFonts.isEmpty { data.records.inPlace.subtract(result.usingLocalFonts) }
        if result.records.office != data.records.office {
            data.records.office = result.records.office
            rescanQuietly()
        }
        if !result.failed.isEmpty {
            showToast(String(localized: "Some fonts couldn’t be updated for Office. Check your Fonts folder and try again."))
        }
        if result.failed.isEmpty, await saveSync() { engine.settleSavedOffice(data.records) }
    }
}
