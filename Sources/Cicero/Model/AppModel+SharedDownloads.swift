import AppKit
import CiceroCore

extension AppModel {
    func fetchSharedFonts(manual: [String]? = nil, retry: Bool = false) {
        guard syncOn, syncReady, let root = data.fontLibrary?.url else { return }
        if retry { heldFonts.removeAll() }
        guard sharedTask == nil else { return }
        if manual != nil {
            sharedDownloads.stopped = false
            heldFonts.removeAll()
        } else if sharedDownloads.stopped || !normalNetwork { return }
        let paths = manual ?? unreadFonts.subtracting(heldFonts).sorted()
        guard !paths.isEmpty else { return }
        sharedManual = manual != nil
        sharedTask = Task { [weak self] in
            guard let self else { return }
            defer {
                sharedTask = nil
                sharedManual = false
                fetchSharedFonts()
            }
            let online = await Task.detached { Reachability.onlineOnly(among: paths) }.value
            guard !Task.isCancelled, syncOn, data.fontLibrary?.url == root else { return }
            heldFonts.formUnion(paths)
            guard !online.paths.isEmpty else {
                rescanQuietly()
                return
            }
            sharedFailure = nil
            let free = Self.availableSpace(root)
            if SharedDownloads.needsPermission(bytes: online.bytes, free: free) {
                let size = ByteCountFormatter.string(fromByteCount: online.bytes, countStyle: .file)
                let left = ByteCountFormatter.string(fromByteCount: free, countStyle: .file)
                let alert = NSAlert()
                alert.messageText = String(localized: "Download shared fonts?")
                alert.informativeText = String(localized: "The fonts need \(size). This disk has \(left) free.")
                alert.addButton(withTitle: String(localized: "Download"))
                alert.addButton(withTitle: String(localized: "Not Now"))
                let response = if let window = NSApp.keyWindow { await alert.beginSheetModal(for: window) } else { alert.runModal() }
                guard !Task.isCancelled else { return }
                guard response == .alertFirstButtonReturn else {
                    sharedDownloads.stopped = true
                    return
                }
            }
            guard !Task.isCancelled, syncOn, data.fontLibrary?.url == root else { return }
            let scope = DownloadScope(folder: WatchedFolder.fontLibraryID)
            downloads[scope] = WorkProgress(done: 0, total: online.paths.count)
            var last = SuspendingClock.now
            let result = await trackedDownload(online.paths, holding: false, automatic: !sharedManual) { [weak self] state in
                guard let self else { return }
                downloads[scope]?.done = state.files
                if SuspendingClock.now - last >= .seconds(2) {
                    last = .now
                    if Self.availableSpace(root) < 100_000_000 {
                        sharedFailure = String(localized: "The disk is almost full. Free up space, then click Download.")
                        sharedDownloads.stopped = true
                        sharedTask?.cancel()
                    }
                    rescanQuietly()
                }
            }
            downloads[scope] = nil
            guard syncOn, data.fontLibrary?.url == root else { return }
            if !result.stopped && !result.failed.isEmpty {
                let service = SyncPlace.providerName(for: root.path) ?? root.lastPathComponent
                sharedFailure = String(localized: "Some fonts couldn’t be downloaded from \(service). Check your connection or click Download to try again.")
            }
            await waitForScan(rescanQuietly())
        }
    }

    private static func availableSpace(_ root: URL) -> Int64 {
        #if CICERO_DEV
        if let free = UserDefaults.standard.object(forKey: "testFreeSpace") as? NSNumber { return free.int64Value }
        #endif
        return (try? root.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage) ?? 0
    }
}
