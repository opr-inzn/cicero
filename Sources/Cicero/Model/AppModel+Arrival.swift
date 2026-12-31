import AppKit
import CiceroCore

extension AppModel {
    func waitForLibrary(_ url: URL, joining: Bool = false) {
        UserDefaults.standard.set(joining, forKey: "sync.joinWaiting")
        libraryWait?.cancel()
        waitingForLibrary = url.path
        UserDefaults.standard.set(url.path, forKey: "sync.waiting")
        libraryWait = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            var attempts = 0
            while !Task.isCancelled {
                attempts += 1
                let arrival = await SyncPlace.arriving(in: url, search: joining)
                guard !Task.isCancelled, let self, waitingForLibrary == url.path else { return }
                if arrival == .downloadFolder && (!joining || attempts >= 3) {
                    stopWaitingForLibrary()
                    return showToast(String(localized: "Download this folder in Finder, then try again."))
                }
                if case .problem(let issue) = arrival, issue != .notDownloaded, attempts >= 3 {
                    stopWaitingForLibrary()
                    (sync.groupFolder, sync.damaged) = (url, [:])
                    sync.status = .problem(issue)
                    return showToast(syncMessage(for: issue))
                }
                if arrival == .ambiguous || arrival == .problem(.newerVersion) {
                    stopWaitingForLibrary()
                    return showToast(arrival == .ambiguous ? String(localized: "Choose one of the libraries inside this folder.") : syncMessage(for: .newerVersion))
                }
                if case .ready(let shared) = arrival, syncReady, !syncBusy, !syncOn || joining, !joining || canApplySync, job == nil, !isWorking {
                    if joining {
                        let current = data.fontLibrary?.url
                        let same = await Task.detached { current.map { SyncPlace.sameFolder($0, shared) } == true }.value
                        guard !Task.isCancelled, waitingForLibrary == url.path, current == data.fontLibrary?.url,
                              canApplySync, !syncBusy, !isWorking else { continue }
                        if syncOn && same { stopWaitingForLibrary(); return }
                        let resume = same && (sync.pending || UserDefaults.standard.bool(forKey: "sync.hasRecord"))
                        let target = same ? current ?? shared : shared
                        syncOptions.shareDeferred = false
                        await runSync(resume ? .start : .join(target))
                        guard !Task.isCancelled, waitingForLibrary == url.path else { return }
                        if syncOptions.shareDeferred || (!syncOn || data.fontLibrary?.path != target.path) && sync.question == nil && syncMessage == nil {
                            try? await Task.sleep(for: .seconds(2))
                            continue
                        }
                        if sync.question != nil { showToast(String(localized: "Open Preferences → Sync to finish joining Cicero’s Library.")) }
                        libraryWait = nil
                        stopWaitingForLibrary()
                    } else { await useLibraryFolder(shared, waiting: url.path) }
                    return
                }
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    func stopWaitingForLibrary() {
        libraryWait?.cancel()
        libraryWait = nil
        waitingForLibrary = nil
        UserDefaults.standard.removeObject(forKey: "sync.waiting")
        UserDefaults.standard.removeObject(forKey: "sync.joinWaiting")
    }

    func confirmLibraryDestination(_ url: URL, starting: Bool = false) -> Bool {
        let alert = NSAlert()
        alert.messageText = String(localized: "Is a library from another Mac still arriving?")
        alert.informativeText = starting
            ? String(localized: "Wait for It opens Cicero’s Library when it arrives. Start Here makes this Mac’s setup the shared version. Cancel leaves sync off.")
            : String(localized: "Wait for It opens Cicero’s Library when it arrives. Move Library Here puts this Mac’s library in the selected folder. Cancel leaves everything where it is.")
        alert.addButton(withTitle: String(localized: "Wait for It"))
        alert.addButton(withTitle: starting ? String(localized: "Start Here") : String(localized: "Move Library Here"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        switch syncOptions.click.confirm({ alert.runModal() }) {
        case .alertFirstButtonReturn: waitForLibrary(url, joining: starting)
        case .alertSecondButtonReturn: return true
        default: break
        }
        return false
    }
}
