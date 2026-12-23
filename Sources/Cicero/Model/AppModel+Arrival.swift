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
                let arrival = await Task.detached(priority: .utility) { ActivationEngine.libraryArrival(in: url, fetch: true) }.value
                guard !Task.isCancelled, let self, waitingForLibrary == url.path else { return }
                if case .problem(let issue) = arrival, attempts >= 3, issue != .notDownloaded {
                    stopWaitingForLibrary()
                    sync.status = .problem(issue)
                    return showToast(syncMessage(for: issue))
                }
                if arrival == .ambiguous || arrival == .problem(.newerVersion) {
                    stopWaitingForLibrary()
                    return showToast(arrival == .ambiguous ? String(localized: "Choose one shared library inside this folder.") : syncMessage(for: .newerVersion))
                }
                if case .ready(let shared) = arrival, syncReady, !syncBusy, !syncOn, job == nil, !isWorking {
                    if joining {
                        libraryWait = nil
                        stopWaitingForLibrary()
                        await runSync(.join(shared))
                        if !syncOn && sync.question == nil && syncMessage == nil {
                            sync.status = .problem(.needsJoin)
                            showToast(syncMessage(for: .needsJoin))
                        }
                    } else { useLibraryFolder(shared, waiting: url.path) }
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
            ? String(localized: "Wait for It opens the shared library when it arrives. Start Here makes this Mac’s setup the shared version. Cancel leaves sync off.")
            : String(localized: "Wait for It opens the shared library when it arrives. Move Library Here puts this Mac’s library in the selected folder. Cancel leaves everything where it is.")
        alert.addButton(withTitle: String(localized: "Wait for It"))
        alert.addButton(withTitle: starting ? String(localized: "Start Here") : String(localized: "Move Library Here"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        switch alert.runModal() {
        case .alertFirstButtonReturn: waitForLibrary(url)
        case .alertSecondButtonReturn: return true
        default: break
        }
        return false
    }
}
