import AppKit
import CiceroCore

extension AppModel {
    func cancelSharedDownload() {
        sharedTask?.cancel()
        if let sheet = spaceSheet { sheet.sheetParent?.endSheet(sheet, returnCode: .cancel) }
    }

    func fetchSharedFonts(manual: [String]? = nil, retry: Bool = false) {
        guard !sharedPaused, syncOn, syncReady, scannedShared, let root = data.fontLibrary?.url else { return }
        if retry { heldFonts.removeAll() }
        if let manual { pendingDownload = manual }
        guard sharedTask == nil else { return }
        let manual = pendingDownload
        pendingDownload = nil
        waitingForWindow = false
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
                sharedBatch = nil
                sharedTask = nil
                sharedManual = false
                if !waitingForWindow { fetchSharedFonts() }
            }
            let online = await Task.detached { Reachability.onlineOnly(among: paths) }.value
            guard !Task.isCancelled, syncOn, data.fontLibrary?.url == root else { return }

            guard !online.paths.isEmpty else {
                heldFonts.formUnion(paths)
                scanArrivals(Set(paths))
                return
            }
            sharedFailure = nil
            let free = await Task.detached { SharedDownload.freeSpace(root) }.value
            guard !Task.isCancelled else { return }
            if free >= 10_000_000_000 { spaceApproved = false }
            if !spaceApproved && SharedDownloads.needsPermission(bytes: online.bytes, free: free) {
                let size = ByteCountFormatter.string(fromByteCount: online.bytes, countStyle: .file)
                let left = ByteCountFormatter.string(fromByteCount: free, countStyle: .file)
                let alert = NSAlert()
                alert.messageText = String(localized: "Download shared fonts?")
                alert.informativeText = String(localized: "The fonts need \(size). This disk has \(left) free.")
                alert.addButton(withTitle: String(localized: "Download"))
                alert.addButton(withTitle: String(localized: "Not Now"))
                guard !isAskingToDownload, var front = NSApp.keyWindow ?? NSApp.mainWindow, front.isVisible, !front.isMiniaturized else {
                    pendingDownload = manual
                    waitingForWindow = true
                    return
                }
                while let sheet = front.attachedSheet { front = sheet }
                isAskingToDownload = true
                spaceSheet = alert.window
                let response = await alert.beginSheetModal(for: front)
                spaceSheet = nil
                isAskingToDownload = false
                guard !Task.isCancelled else { return }
                guard response == .alertFirstButtonReturn else {
                    pendingDownload = nil
                    sharedDownloads.stopped = true
                    return
                }
                spaceApproved = true
            }
            guard !Task.isCancelled, syncOn, data.fontLibrary?.url == root else { return }
            let scope = DownloadScope(folder: WatchedFolder.fontLibraryID)
            downloads[scope] = WorkProgress(done: 0, total: online.paths.count)
            var last = SuspendingClock.now
            let batch = SharedDownload(paths: online.paths, root: root)
            sharedBatch = batch
            heldFonts.formUnion(paths)
            let result = await trackedDownload(online.paths, holding: false, automatic: !sharedManual, shared: batch) { [weak self] state in
                guard let self else { return }
                downloads[scope]?.done = state.files
                if SuspendingClock.now - last >= .seconds(2) {
                    last = .now
                    scanArrivals(batch.arrivals())
                }
            }
            downloads[scope] = nil
            guard syncOn, data.fontLibrary?.url == root else { return }
            if batch.full && !result.stopped {
                let message = String(localized: "The disk is almost full. Free up space, then click Download.")
                sharedDownloads.stopped = true
                sharedFailure = message
                showToast(message)
            } else if !result.stopped && !result.failed.isEmpty {
                let service = SyncPlace.providerName(for: root.path) ?? root.lastPathComponent
                sharedFailure = String(localized: "Some fonts couldn’t be downloaded from \(service). Check your connection or click Download to try again.")
            }
            let arrived = batch.arrivals().union(Set(paths).subtracting(online.paths))
            heldFonts.subtract(batch.paths.subtracting(result.failed))
            scanArrivals(arrived)
        }
    }
}
