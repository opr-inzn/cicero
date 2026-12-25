import AppKit
import CiceroCore

extension AppModel {
    var shareActive: Set<String> {
        library.activePaths.union(data.records.inPlace).union(data.records.temporary.keys)
    }

    func prepareShare(in root: URL, joining: Bool) async -> Bool {
        guard !syncOptions.preparingShare, syncReady else { return false }
        syncOptions.preparingShare = true
        defer { syncOptions.preparingShare = false }
        syncOptions.message = nil
        syncOptions.offer = nil
        let previous = data.fontLibrary?.path
        let old = joining ? (syncOn ? nil : previous) : data.shareLocation.flatMap { id in data.folders.first { $0.id == id }?.path }
        let active = shareActive, locations = locations, engine = engine
        let copies = Set(data.records.office.values.map(\.path))
        let known = await sync.service?.libraryID
        let result = await Task.detached(priority: .utility) { () -> JoinOffer? in
            let former = old.flatMap { path -> String? in
                let url = URL(fileURLWithPath: path, isDirectory: true)
                guard !SyncPlace.sameFolder(root, url), !SyncPlace.isShared(url, ownFile: nil) else { return nil }
                return path
            }
            var paths = Set<String>()
            for path in [locations.userFonts.path, former].compactMap({ $0 }) {
                let folder = URL(fileURLWithPath: path, isDirectory: true)
                guard !SyncPlace.sameFolder(folder, root) else { continue }
                let visible = (try? JoinOffer.files(in: folder)) ?? []
                paths.formUnion(visible.map { folder.appendingPathComponent($0).path }.filter {
                    !copies.contains($0) && !locations.isInInactiveFolder($0)
                })
            }
            guard !paths.isEmpty else { return nil }
            let on = active.union(paths.filter { engine.isOn($0) })
            return try? JoinOffer(paths: paths, former: former, root: root, active: on)
        }.value
        guard !Task.isCancelled, previous == data.fontLibrary?.path, syncReady, !syncBusy else { return false }
        guard var offer = result else {
            if !joining { syncOptions.message = String(localized: "No local fonts are ready to share. Check that they’re downloaded.") }
            return true
        }
        let id = await JoinOffer.identity(in: root)
        guard !Task.isCancelled, previous == data.fontLibrary?.path, !syncBusy else { return false }
        let returning = joining && known != nil && (id == nil || known == id)
        offer.libraryID = id
        let alert = NSAlert()
        alert.messageText = joining ? String(localized: "Share this Mac’s fonts too?") : String(localized: "Share this Mac’s fonts?")
        let count = offer.paths.count
        let personal = offer.paths.contains { $0.hasPrefix(locations.userFonts.path + "/") }
        let own = offer.former.map { path in offer.paths.contains { $0.hasPrefix(path + "/") } } ?? false
        let place = own && personal ? String(localized: "your Fonts folder and this Mac’s Cicero Library") : own ? String(localized: "this Mac’s Cicero Library") : String(localized: "your Fonts folder")
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = count == 1 ? String(localized: "Sync the font in \(place)") : String(localized: "Sync the \(count.plain) fonts in \(place)")
        alert.suppressionButton?.state = returning ? .off : .on
        var lines = [String(localized: "Fonts move to the shared library. Fonts that are on stay on, and fonts that are off stay off.")]
        if returning { lines.append(String(localized: "Sharing this copy could bring back fonts deleted on your other Macs.")) }
        if offer.trashCount > 0 {
            lines.append(offer.trashCount == 1 ? String(localized: "One identical inactive font goes to the Trash.") : String(localized: "\(offer.trashCount.plain) identical inactive fonts go to the Trash together."))
        }
        if offer.waiting { lines.append(String(localized: "Sharing continues after downloads finish. Cicero asks again if more copies would go to the Trash.")) }
        alert.informativeText = lines.joined(separator: "\n\n")
        alert.addButton(withTitle: joining ? String(localized: "Join") : String(localized: "Share"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        guard alert.runModal() == .alertFirstButtonReturn else { return false }
        offer.approved = alert.suppressionButton?.state == .on
        if joining { syncOptions.offer = offer }
        else if offer.approved, known == id, id != nil {
            data.pendingShare = offer
            resumeShare()
        }
        return true
    }

    func resumeShare() {
        guard syncOn, syncReady, syncOptions.sharing == nil, let offer = data.pendingShare, !offer.paused else { return }
        syncOptions.sharing = Task { [weak self] in
            guard let self else { return }
            defer { syncOptions.sharing = nil }
            while !Task.isCancelled, syncOn, data.pendingShare == offer, offer.root.path == data.fontLibrary?.path {
                if !scannedShared || isWorking || syncBusy || job != nil || sync.question != nil {
                    try? await Task.sleep(for: .seconds(2))
                    continue
                }
                if offer.waiting && !unreadFonts.isEmpty {
                    fetchSharedFonts()
                    try? await Task.sleep(for: .seconds(10))
                    continue
                }
                let active = shareActive, current = library
                let id = await sync.service?.libraryID
                let check = await Task.detached(priority: .utility) { () -> JoinOffer? in
                    guard let id, offer.libraryID == id, await JoinOffer.identity(in: offer.root) == id,
                          offer.stillCurrent(active: active) else { return nil }
                    if let former = offer.former, SyncPlace.isShared(URL(fileURLWithPath: former), ownFile: nil) { return nil }
                    return try? JoinOffer(paths: offer.paths, former: offer.former, root: offer.root, active: active, library: current)
                }.value
                guard !Task.isCancelled, data.pendingShare == offer, syncOn else { return }
                guard let check, check.sameSources(as: offer), offer.covers(check) else {
                    data.pendingShare?.paused = true
                    syncOptions.message = String(localized: "The files changed. Check the fonts before sharing again.")
                    return
                }
                if check.waiting {
                    fetchSharedFonts()
                    try? await Task.sleep(for: .seconds(15))
                    continue
                }
                guard !syncBusy, !isWorking, job == nil else {
                    try? await Task.sleep(for: .seconds(2))
                    continue
                }
                var verified = check
                verified.libraryID = id
                if !(await transfer(check.paths, intoLibrary: true, approvedRoot: offer.root.path, offer: verified)), data.pendingShare == offer {
                    data.pendingShare?.paused = true
                }
                return
            }
        }
    }

    func stopSharingFonts() {
        data.pendingShare?.paused = true
        syncOptions.sharing?.cancel()
        if transferProgress != nil { cancelTransfer() }
    }
}
