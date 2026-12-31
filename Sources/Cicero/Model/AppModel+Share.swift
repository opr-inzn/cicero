import AppKit
import CiceroCore

private final class ShareDetails: NSTextField {
    var checked = ""
    var unchecked = ""

    @objc func update(_ sender: NSButton) {
        stringValue = sender.state == .on ? checked : unchecked
    }
}

extension AppModel {
    var shareActive: Set<String> {
        library.activePaths.union(data.records.inPlace).union(data.records.temporary.keys)
    }

    func discardShareOffer() {
        guard let offer = syncOptions.offer else { return }
        syncOptions.offer = nil
        if data.pendingShare?.cacheID != offer.cacheID {
            let support = locations.support
            Task.detached { offer.forgetCache(in: support) }
        }
    }

    var earlierLibrary: String? {
        data.shareLocation.flatMap { id in data.folders.first { $0.id == id }?.path }
    }

    func shareSources(root: URL, old: String?) async -> (Set<String>, String?, Bool) {
        let locations = locations, copies = Set(data.records.office.values.map(\.path))
        return await Task.detached(priority: .utility) {
            var unreadable = false
            let former = old.flatMap { path -> String? in
                let url = URL(fileURLWithPath: path, isDirectory: true)
                guard !SyncPlace.sameFolder(root, url), !SyncPlace.isShared(url, ownFile: nil) else { return nil }
                return path
            }
            var paths = Set<String>()
            for path in [locations.userFonts.path, former].compactMap({ $0 }) {
                let folder = URL(fileURLWithPath: path, isDirectory: true)
                guard !SyncPlace.sameFolder(folder, root) else { continue }
                guard FileManager.default.fileExists(atPath: path) else { continue }
                guard let visible = try? JoinOffer.files(in: folder, local: true) else { unreadable = true; continue }
                paths.formUnion(visible.map { folder.appendingPathComponent($0).path }.filter {
                    !copies.contains($0) && !locations.isInInactiveFolder($0)
                })
            }
            return (paths, former, unreadable)
        }.value
    }

    func shareOffer(root: URL, old: String?, id: UUID?, returning: Bool = false) async -> (JoinOffer?, Bool) {
        let active = shareActive, locations = locations, engine = engine, current = library
        let sources = await shareSources(root: root, old: old)
        let result = await Task.detached(priority: .utility) { () -> JoinOffer? in
            let (all, former, _) = sources
            let paths = returning ? all.filter { path in
                guard let former else { return false }
                return path.hasPrefix(former + "/") && !path.hasPrefix(locations.userFonts.path + "/")
            } : all
            guard !paths.isEmpty else { return nil }
            let on = active.union(paths.filter { engine.isOn($0) })
            return try? JoinOffer(paths: paths, former: former, root: root, active: on, library: current, support: locations.support, libraryID: id)
        }.value
        return (result, sources.2 || result?.readFailure == true || !sources.0.isEmpty && result == nil)
    }

    func keepsOriginals(of offer: JoinOffer) async -> Bool {
        let folders = [locations.userFonts.path, offer.former].compactMap { $0 }.filter { folder in offer.paths.contains { $0.hasPrefix(folder + "/") } }
        guard !folders.isEmpty else { return false }
        return await syncOptions.keepsOriginals(in: folders.map { URL(fileURLWithPath: $0, isDirectory: true) }, to: offer.root)
    }

    func prepareJoinShare(in root: URL, settingsRevision: Int?) async -> Bool {
        guard !syncOptions.preparingShare, syncReady else { return false }
        syncOptions.preparingShare = true
        defer { syncOptions.preparingShare = false }
        syncOptions.shareFailures = []
        syncOptions.message = nil
        discardShareOffer()
        let previous = data.fontLibrary?.path
        let old = syncOn ? nil : previous
        let locations = locations
        let known = await sync.service?.libraryID
        let id = await JoinOffer.identity(in: root)
        let damaged = await sync.service?.unreadableHistory == true
        if damaged {
            guard canAskAboutSync(settingsRevision) else { return false }
            let alert = NSAlert()
            alert.messageText = String(localized: "Join without sharing personal fonts?")
            alert.informativeText = String(localized: "Cicero couldn’t read this Mac’s sync history. Fonts in your Fonts folder will stay on this Mac. Folders and tags deleted on your other Macs can come back.")
            alert.addButton(withTitle: String(localized: "Join"))
            alert.addButton(withTitle: String(localized: "Cancel"))
            guard syncOptions.click.confirm({ alert.runModal() }) == .alertFirstButtonReturn else { return false }
        }
        let returning = damaged || known != nil && (id == nil || known == id)
        let (result, _) = await shareOffer(root: root, old: old, id: id, returning: returning)
        var keepCache = false
        defer {
            if !keepCache, let result { Task.detached { result.forgetCache(in: locations.support) } }
        }
        let keepsOriginals = if let result { await self.keepsOriginals(of: result) } else { false }
        guard !Task.isCancelled, previous == data.fontLibrary?.path, syncReady, !syncBusy else { return false }
        guard var offer = result, !offer.paths.isEmpty else { return true }
        if returning {
            offer.keepIdentical()
            if offer.paths.isEmpty { return true }
        }
        if waitingForLibrary != nil, !canApplySync {
            syncOptions.shareDeferred = true
            return false
        }
        guard canAskAboutSync(settingsRevision) else { return false }
        offer.libraryID = id
        let alert = NSAlert()
        alert.messageText = String(localized: "Share this Mac’s fonts too?")
        let count = offer.paths.count
        let personal = offer.paths.contains { $0.hasPrefix(locations.userFonts.path + "/") }
        let own = offer.former.map { path in offer.paths.contains { $0.hasPrefix(path + "/") } } ?? false
        alert.showCheckbox()
        if own && personal {
            alert.suppressionButton?.title = count == 1
                ? String(localized: "Sync the font in your Fonts folder and this Mac’s Cicero Library")
                : String(localized: "Sync the \(count.plain) fonts in your Fonts folder and this Mac’s Cicero Library")
        } else if own {
            alert.suppressionButton?.title = count == 1
                ? String(localized: "Sync the font in this Mac’s Cicero Library")
                : String(localized: "Sync the \(count.plain) fonts in this Mac’s Cicero Library")
        } else {
            alert.suppressionButton?.title = count == 1
                ? String(localized: "Sync the font in your Fonts folder")
                : String(localized: "Sync the \(count.plain) fonts in your Fonts folder")
        }
        alert.suppressionButton?.state = .on
        if returning {
            alert.messageText = count == 1
                ? String(localized: "Use the shared library for the font in this Mac’s Cicero Library?")
                : String(localized: "Use the shared library for the \(count.plain) fonts in this Mac’s Cicero Library?")
            alert.suppressionButton?.title = String(localized: "Use the shared library")
        }
        var lines = [String(localized: "Fonts move to the shared library. Fonts that are on stay on, and fonts that are off stay off.")]
        var trash = ""
        if returning {
            lines = [String(localized: "Fonts that are on stay on.")]
            trash = count == 1 ? String(localized: "This Mac’s own copy goes to the Trash.") : String(localized: "This Mac’s own copies go to the Trash together.")
        } else if offer.waiting && offer.maximumTrash == 1 {
            trash = String(localized: "Up to 1 identical inactive font may go to the Trash after downloads finish.")
        } else if offer.waiting && offer.maximumTrash > 0 {
            trash = String(localized: "Up to \(offer.maximumTrash.plain) identical inactive fonts may go to the Trash after downloads finish.")
        } else if offer.trashCount > 0 {
            trash = offer.trashCount == 1 ? String(localized: "1 identical inactive font goes to the Trash.") : String(localized: "\(offer.trashCount.plain) identical inactive fonts go to the Trash together.")
        }
        if keepsOriginals { trash = SyncOptions.keptOriginals }
        if !returning, !offer.leftOut.isEmpty { lines.append(String(localized: "Unavailable fonts and unchanged copies of deleted fonts stay on this Mac.")) }
        alert.informativeText = lines.joined(separator: "\n\n")
        if !trash.isEmpty, let button = alert.suppressionButton {
            let details = ShareDetails(wrappingLabelWithString: trash)
            details.checked = trash
            details.unchecked = count == 1
                ? String(localized: "This Mac’s own copy stays where it is.")
                : String(localized: "This Mac’s own copies stay where they are.")
            details.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            details.preferredMaxLayoutWidth = 320
            details.setFrameSize(details.fittingSize)
            let inset = NSView(frame: details.frame.insetBy(dx: -2, dy: 0))
            details.setFrameOrigin(NSPoint(x: 4, y: 0))
            inset.addSubview(details)
            alert.accessoryView = inset
            button.target = details
            button.action = #selector(ShareDetails.update(_:))
            details.update(button)
        }
        alert.addButton(withTitle: String(localized: "Join"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        guard syncOptions.click.confirm({ alert.runModal() }) == .alertFirstButtonReturn else { return false }
        offer.approved = alert.suppressionButton?.state == .on
        if offer.approved { offer.beginSharing() }
        keepCache = offer.approved
        syncOptions.offer = offer
        return true
    }

    func shareChoices(_ offer: JoinOffer) async -> ShareChoices? {
        let ignored = await sync.service?.omissions ?? [:]
        let support = locations.support, current = library
        return await Task.detached(priority: .utility) {
            try? ShareChoices(offer: offer, support: support, ignored: ignored, library: current)
        }.value
    }

    func confirmSharing(_ choices: ShareChoices) async -> Bool {
        guard syncReady, syncOn, !syncBusy, data.pendingShare == nil, let service = sync.service,
              let id = choices.offer.libraryID, data.fontLibrary?.url == choices.offer.root else { return false }
        let active = shareActive, engine = engine
        let reviewed = await Task.detached(priority: .utility) { () -> (offer: JoinOffer?, omissions: [String: Data])? in
            let on = active.union(choices.offer.paths.filter { engine.isOn($0) })
            guard choices.offer.stillCurrent(active: on), await JoinOffer.identity(in: choices.offer.root) == id else { return nil }
            return (choices.approvedOffer(), choices.omissions)
        }.value
        guard let reviewed, !Task.isCancelled, syncReady, syncOn, !syncBusy, sync.service === service, data.pendingShare == nil,
              choices.offer.former == nil || choices.offer.former == earlierLibrary,
              data.fontLibrary?.url == choices.offer.root, await service.rememberOmissions(reviewed.omissions, library: id),
              syncReady, syncOn, sync.service === service, data.fontLibrary?.url == choices.offer.root, data.pendingShare == nil else { return false }
        syncOptions.shareFailures = []
        syncOptions.message = nil
        syncOptions.countRevision &+= 1
        syncOptions.pendingFamilies = 0
        if let offer = reviewed.offer {
            data.pendingShare = offer
            resumeShare()
        }
        return true
    }

    func continueSharing(download: Bool = false) {
        guard syncOn, syncReady, let offer = data.pendingShare, !syncOptions.finishingShare else { return }
        if offer.ending != true {
            data.pendingShare?.paused = false
            if offer.waiting {
                sharedDownloads.stopped = false
                spaceApproved = false
                heldFonts.subtract(offer.needed)
                if download { fetchSharedFonts(manual: Array(offer.needed)) }
            }
        }
        resumeShare()
    }

    func resumeShare() {
        guard syncOn, syncReady, syncOptions.sharing == nil, !syncOptions.finishingShare, let offer = data.pendingShare, offer.shouldResume else { return }
        syncOptions.sharing = Task { [weak self] in
            guard let self else { return }
            defer { syncOptions.sharing = nil }
            if offer.ending == true || offer.paths.isEmpty {
                _ = await finishShare()
                return
            }
            syncOptions.shareProgress = offer.done
            var pending = offer
            let support = locations.support
            while !Task.isCancelled, syncOn, data.pendingShare == pending, pending.root.path == data.fontLibrary?.path {
                if !scannedShared || isWorking || syncBusy || job != nil || sync.question != nil {
                    try? await Task.sleep(for: .seconds(2))
                    continue
                }
                let active = shareActive, current = library, snapshot = pending, engine = engine
                let id = await sync.service?.libraryID
                let verification = Task.detached(priority: .utility) { () -> JoinOffer? in
                    guard let id, snapshot.libraryID == id, await JoinOffer.identity(in: snapshot.root) == id,
                          snapshot.sameFolder else { return nil }
                    if let former = snapshot.former, SyncPlace.isShared(URL(fileURLWithPath: former), ownFile: nil) { return nil }
                    let paths = snapshot.paths
                    let on = active.union(paths.filter { engine.isOn($0) })
                    return try? JoinOffer(paths: paths, former: snapshot.former, root: snapshot.root, active: on,
                                          library: current, support: support, previous: snapshot)
                }
                let check = await withTaskCancellationHandler { await verification.value } onCancel: { verification.cancel() }
                guard !Task.isCancelled, data.pendingShare == pending, syncOn else { return }
                guard var check else {
                    data.pendingShare?.paused = true
                    syncOptions.message = String(localized: "The files changed. Check the fonts before sharing again.")
                    return
                }
                check.libraryID = id
                check.approved = true
                if check.waiting {
                    let needed = check.needed
                    guard !needed.isEmpty else {
                        data.pendingShare?.paused = true
                        syncOptions.message = String(localized: "Some shared fonts couldn’t be read. Check the folder and resume sharing.")
                        return
                    }
                    if pending != check {
                        check.limitTrash(to: pending)
                        pending = check
                        data.pendingShare = pending
                    }
                    if sharedDownloads.stopped {
                        pauseSharingFonts()
                        return
                    }
                    fetchSharedFonts()
                    var deadline = SuspendingClock.now + .seconds(30)
                    var scan = sharedScan
                    while !Task.isCancelled, syncOn, data.pendingShare == pending {
                        try? await Task.sleep(for: .seconds(2))
                        guard !Task.isCancelled else { break }
                        if sharedTask != nil && SuspendingClock.now < deadline { continue }
                        guard sharedScan != scan || SuspendingClock.now >= deadline else { continue }
                        scan = sharedScan
                        if await check.downloadsChanged() { break }
                        deadline = SuspendingClock.now + .seconds(30)
                    }
                    continue
                }
                check.limitTrash(to: pending)
                pending = check
                data.pendingShare = pending
                break
            }
            while !Task.isCancelled, syncOn, data.pendingShare == pending, !pending.paused, pending.root.path == data.fontLibrary?.path {
                if pending.paths.isEmpty {
                    _ = await finishShare()
                    return
                }
                if syncBusy || isWorking || job != nil || sync.question != nil {
                    try? await Task.sleep(for: .seconds(2))
                    continue
                }
                let active = shareActive, records = data.records, engine = engine
                let batch = await Task.detached(priority: .utility) { [pending] in
                    let part = pending.batch()
                    let on = active.union(part.paths.filter { engine.isOn($0) }).union(part.matchedPaths.filter { engine.isOn($0) })
                    return part.checked(active: on, records: records)
                }.value
                guard !Task.isCancelled, syncOn, data.pendingShare == pending else { return }
                if batch.paths.isEmpty {
                    pending = pending.remaining(after: batch)
                    data.pendingShare = pending
                    continue
                }
                guard await transfer(batch.paths, intoLibrary: true, approvedRoot: pending.root.path, offer: batch, sharing: pending),
                      let next = data.pendingShare else {
                    if data.pendingShare == pending { data.pendingShare?.paused = true }
                    return
                }
                pending = next
            }
        }
    }

    func pauseSharingFonts() {
        guard data.pendingShare != nil, !syncOptions.finishingShare else { return }
        data.pendingShare?.paused = true
        syncOptions.sharing?.cancel()
        if syncOptions.transferringShare { cancelTransfer() }
        if sharingDownload { pendingDownload = nil; cancelSharedDownload() }
    }

    func finishShare(stopping: Bool = false) async -> Bool {
        guard !syncOptions.finishingShare else { return false }
        guard data.pendingShare != nil else { return true }
        if stopping { pauseSharingFonts() }
        syncOptions.finishingShare = true
        syncOptions.shareFailures = []
        syncOptions.message = nil
        defer { syncOptions.finishingShare = false }
        data.pendingShare?.ending = true
        data.pendingShare?.paused = true
        var finished = false
        await enqueued { model in
            guard let pending = model.data.pendingShare, await model.saveSync(),
                  await model.engine.finishSharing(pending, records: model.data.records),
                  model.data.pendingShare == pending else { return }
            model.engine.clearTransfer(&model.data.records)
            if let former = pending.former, let id = model.data.shareLocation,
               await Task.detached(operation: { !ActivationEngine.hasFontFiles(in: URL(fileURLWithPath: former)) }).value {
                model.data.folders.removeAll { $0.id == id && $0.path == former }
                model.data.shareLocation = nil
            }
            model.data.pendingShare = nil
            guard await model.saveSync() else {
                model.data.pendingShare = pending
                return
            }
            let support = model.locations.support, library = model.library
            let (shared, failures) = await Task.detached(priority: .utility) {
                pending.forgetCache(in: support)
                var pending = pending
                pending.nameLeftOut(in: library)
                return (pending.sharedFamilies, pending.failures)
            }.value
            model.syncOptions.shareFailures = failures
            await model.syncOptions.countFonts(model)
            if stopping {
                model.showToast(String(localized: "Sharing stopped."))
            } else if shared.count == 1 {
                model.showToast(String(localized: "\(shared[0]) is shared now."))
            } else if !shared.isEmpty {
                model.showToast(String(localized: "\(shared.count.plain) fonts are shared now."))
            } else if failures.isEmpty {
                model.showToast(String(localized: "Finished sharing this Mac’s fonts."))
            }
            finished = true
        }
        if !finished {
            syncOptions.message = String(localized: "Couldn’t finish sharing. Check the disk and try again.")
        }
        return finished
    }
}
