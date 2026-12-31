import AppKit
import CiceroCore

extension AppModel {
    func personalFonts() async -> Set<String> {
        let prefix = locations.userFonts.path + "/"
        let records = data.records, library = library
        return await Task.detached(priority: .utility) {
            let copies = Set(records.office.values.map(\.path))
            return Set(library.families.lazy.flatMap(\.faces).flatMap { [$0.face.path] + $0.otherCopies }.filter {
                $0.hasPrefix(prefix) && !copies.contains($0) && records.temporary[$0] == nil
            })
        }.value
    }

    func transfer(_ paths: Set<String>, intoLibrary: Bool, destination: URL? = nil, approvedRoot: String? = nil, returning: [String: String] = [:], offer: JoinOffer? = nil, sharing: JoinOffer? = nil) async -> Bool {
        guard syncReady, !syncBusy, !isWorking, startJob(.movingFonts) else { return false }
        let root = data.fontLibrary?.url
        let firstMove = intoLibrary && root == nil && destination == nil
        var succeeded = false
        transferProgress = WorkProgress(done: 0, total: 1)
        transferCancelled = false
        syncOptions.transferringShare = sharing != nil
        defer {
            syncOptions.transferringShare = false
            transferTask = nil
            transferProgress = nil
            transferFinishing = false
            endJob(.movingFonts)
        }
        await enqueued { model in
            var target = destination
            if firstMove {
                let proposed = URL(fileURLWithPath: model.data.fontLibraryPath, isDirectory: true)
                guard let folder = await model.firstLibraryFolder(proposed, folders: model.data.scannedFolders()) else { return }
                target = folder
            }
            guard !model.transferCancelled, await model.prepareActivation() else { return }
            if destination == nil, !(await model.sharingStillMatches(approvedRoot)) { return model.sharingChanged() }
            guard model.data.fontLibrary?.url == root else { return model.sharingChanged() }
            if let offer {
                guard model.syncOn, sharing == nil || sharing == model.data.pendingShare, !Task.isCancelled,
                      let id = await model.sync.service?.libraryID, id == offer.libraryID,
                      await JoinOffer.identity(in: offer.root) == id else { return }
            }
            var engine = model.engine
            var records = model.data.records
            var active = model.shareActive
            var movedLibrary = false, note: String?
            if offer != nil {
                let on = await Task.detached(priority: .utility) { [engine] in paths.filter { engine.isOn($0) } }.value
                active.formUnion(on)
            }
            do {
                if let destination = target {
                    if root == nil {
                        let folders = model.data.scannedFolders(), locations = model.locations
                        guard await Task.detached(operation: {
                            ActivationEngine.canStartLibrary(at: destination, folders: folders, locations: locations)
                        }).value, model.data.fontLibrary == nil, model.data.scannedFolders() == folders else {
                            return model.showToast(String(localized: "Choose an empty folder outside your locations."))
                        }
                    } else if let old = root, old.path != destination.path {
                        let userFonts = model.locations.userFonts, sharesFonts = !paths.isEmpty
                        let (staying, refused) = await Task.detached {
                            let staying = ActivationEngine.movesByCopying(old, to: destination)
                            return (staying, staying && sharesFonts && ActivationEngine.movesByCopying(userFonts, to: destination))
                        }.value
                        guard !refused else { throw CocoaError(.fileWriteUnknown) }
                        engine.ownSyncFile = await model.sync.service?.ownFile(in: old)
                        let moved = await engine.moveFontLibrary(to: destination, records: records, movesByCopying: staying)
                        guard moved.failed.isEmpty else { throw CocoaError(.fileWriteUnknown) }
                        records = moved.records
                        movedLibrary = moved.succeeded > 0 && !model.libraryShared
                        if movedLibrary && staying { note = moved.message }
                    }
                    engine.fontLibrary = destination
                    if paths.isEmpty { try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true) }
                }
                guard !model.transferCancelled else { throw CancellationError() }
                var placed: [String: String] = [:]
                if !paths.isEmpty {
                    let task = Task { [engine, records, active] in
                        try await engine.transferFonts(paths, intoLibrary: intoLibrary, active: active, office: true, records: records, returning: returning, offer: offer, leaving: { await model.sync.removing }) { done, total in
                            Task { @MainActor in
                                if model.transferProgress != nil, !model.puttingFontsBack, total == 0 || sharing == nil || model.data.pendingShare == sharing {
                                    model.transferProgress = WorkProgress(done: done, total: total)
                                    if let sharing { model.syncOptions.shareProgress = max(model.syncOptions.shareProgress, sharing.done + done - paths.count) }
                                }
                            }
                        }
                    }
                    model.transferTask = task
                    let result = try await task.value
                    records = result.records
                    placed = result.placed
                }
                guard !model.transferCancelled, sharing == nil || model.data.pendingShare == sharing else { throw CancellationError() }
                model.transferTask = nil
                let remaining = await Task.detached(priority: .utility) { [placed] in
                    guard let sharing, let offer else { return nil as JoinOffer? }
                    return sharing.remaining(after: offer, placed: placed)
                }.value
                guard !model.transferCancelled, sharing == nil || model.data.pendingShare == sharing else { throw CancellationError() }
                model.transferFinishing = true
                var changed = model.data
                if let destination = target {
                    changed.fontLibraryPath = destination.path
                    changed.installsIntoFontLibrary = true
                }
                changed.records = records
                if let remaining { changed.pendingShare = remaining }
                var seen = Set<String>()
                changed.fontFiles = changed.fontFiles.map { placed[$0] ?? $0 }.filter { seen.insert($0).inserted }
                let before = model.data, history = model.temporaryHistory
                model.moveTemporaryHistory(from: root?.path, to: target?.path ?? root?.path ?? "")
                model.setTemporaryHistory { $0.move { placed[$0] ?? $0 } }
                model.restoringTemporary { model.data = changed }
                guard await model.saveSync() else {
                    model.restoringTemporary { model.data.records = before.records }
                    model.setTemporaryHistory { $0 = history }
                    model.data.pendingShare = before.pendingShare
                    model.data.fontFiles = before.fontFiles
                    model.data.fontLibraryPath = before.fontLibraryPath
                    model.data.installsIntoFontLibrary = before.installsIntoFontLibrary
                    model.transferProgress = WorkProgress(done: 0, total: 0)
                    if await model.saveSync(), !model.sync.removing { _ = await engine.finishTransfer(records: before.records) }
                    model.showToast(String(localized: "Couldn’t save the move. Check the disk and reopen Cicero."))
                    return
                }
                if movedLibrary, let target { model.moveFollowed(from: root?.path, to: target.path) }
                guard !model.sync.removing else { return }
                guard await engine.finishTransfer(records: records) else {
                    model.data.pendingShare?.paused = true
                    model.showToast(String(localized: "Couldn’t finish saving the move. Check the disk and reopen Cicero."))
                    return
                }
                engine.clearTransfer(&model.data.records)
                if model.syncOn, intoLibrary {
                    let existing = offer.map { Set($0.matches.values) } ?? []
                    await model.noteOrigins(Set(placed.values).subtracting(existing))
                }
                if destination != nil {
                    engine.forgetLibraryMove()
                    if let note { model.showToast(note) }
                } else if offer != nil {
                    if sharing != nil { succeeded = true; model.rescanQuietly(); return }
                    model.showToast(String(localized: "Moved to Cicero’s Library"))
                } else if returning.isEmpty {
                    let back = Dictionary(uniqueKeysWithValues: placed.map { ($0.value, $0.key) })
                    model.showToast(intoLibrary ? String(localized: "Moved to Cicero’s Library") : String(localized: "Moved to Fonts Folder")) { [weak model] in
                        guard let model else { return }
                        if model.libraryShared {
                            let title = back.count == 1 ? String(localized: "this font") : String(localized: "these fonts")
                            model.requestTransfer(Set(back.keys), title: title, intoLibrary: !intoLibrary, returning: back)
                        } else {
                            Task { _ = await model.transfer(Set(back.keys), intoLibrary: !intoLibrary, returning: back) }
                        }
                    }
                }
                succeeded = true
            } catch {
                if !model.sync.removing {
                    model.transferProgress = WorkProgress(done: 0, total: 0)
                    let undone = await engine.finishTransfer(records: model.data.records)
                    if destination != nil, let root, engine.hasLibraryMove,
                       await engine.finishLibraryMove(libraryPath: root.path, records: model.data.records), !undone {
                        _ = await model.engine.finishTransfer(records: model.data.records)
                    }
                }
                if (error as? CocoaError)?.code == .fileWriteNoPermission,
                   let path = (error as NSError).userInfo[NSFilePathErrorKey] as? String, paths.contains(path) {
                    let name = (path as NSString).lastPathComponent
                    model.showToast(String(localized: "Couldn’t move “\(name)”. Check that the file is unlocked and you can change it."))
                } else if !model.transferCancelled {
                    model.showToast(String(localized: "Couldn’t move the fonts. Check both folders and the free space, then try again."))
                }
            }
            model.rescanQuietly()
        }
        return succeeded
    }

    func cancelTransfer() {
        transferCancelled = true
        transferTask?.cancel()
    }

    func requestTransfer(_ paths: Set<String>, title: String, intoLibrary: Bool, returning: [String: String] = [:]) {
        guard !refusesWhileReading() else { return }
        afterSharingCheck { model in
            Task {
                let library = URL(fileURLWithPath: model.data.fontLibraryPath, isDirectory: true)
                let keepsOriginals = await model.syncOptions.keepsOriginals(in: [model.locations.userFonts], to: library)
                var offer: JoinOffer?
                if intoLibrary, model.syncOn, returning.isEmpty, let root = model.data.fontLibrary?.url {
                    let active = model.shareActive, library = model.library, engine = model.engine
                    offer = await Task.detached(priority: .utility) {
                        try? JoinOffer(paths: paths, former: nil, root: root, active: active.union(paths.filter { engine.isOn($0) }), library: library)
                    }.value
                    guard model.syncOn, model.data.fontLibrary?.url == root, offer?.waiting == false else {
                        return model.showToast(String(localized: "Wait for the fonts to download and try again."))
                    }
                    guard offer?.paths == paths else {
                        return model.showToast(String(localized: "Some fonts aren’t available. Check the files and try again."))
                    }
                    offer?.libraryID = await model.sync.service?.libraryID
                }
                model.presentTransfer(paths, title: title, intoLibrary: intoLibrary, returning: returning, offer: offer, keepsOriginals: keepsOriginals)
            }
        }
    }

    private func presentTransfer(_ paths: Set<String>, title: String, intoLibrary: Bool, returning: [String: String], offer: JoinOffer?, keepsOriginals: Bool) {
        let alert = NSAlert()
        let libraryRoot = data.fontLibrary?.path
        let approvedRoot = sharedRoot
        let shared = approvedRoot != nil
        if shared {
            alert.messageText = intoLibrary ? String(localized: "Share \(title) with your other Macs?") : String(localized: "Keep \(title) on this Mac only?")
            if !syncOn {
                alert.messageText = intoLibrary ? String(localized: "Move \(title) to Cicero’s Library?") : String(localized: "Move \(title) to your Fonts folder?")
                if intoLibrary {
                    alert.informativeText = paths.count == 1 ? String(localized: "Sync is off on this Mac. Other Macs using this folder will still get the file.") : String(localized: "Sync is off on this Mac. Other Macs using this folder will still get the files.")
                } else {
                    alert.informativeText = paths.count == 1 ? String(localized: "Sync is off on this Mac. Other Macs using this folder will lose the file.") : String(localized: "Sync is off on this Mac. Other Macs using this folder will lose the files.")
                }
            } else if intoLibrary {
                alert.informativeText = paths.count == 1 ? String(localized: "It moves to Cicero’s Library and is off on your other Macs at first.") : String(localized: "They move to Cicero’s Library and are off on your other Macs at first.")
            } else {
                alert.informativeText = paths.count == 1 ? String(localized: "Your other Macs won’t have it anymore. Its tags and notes stay on all Macs.") : String(localized: "Your other Macs won’t have them anymore. Their tags and notes stay on all Macs.")
            }
        } else {
            alert.messageText = intoLibrary ? String(localized: "Move \(title) to Cicero’s Library?") : String(localized: "Move \(title) to your Fonts folder?")
        }
        let active = !library.activePaths.isDisjoint(with: paths)
        if intoLibrary {
            let note = OfficeCopy.transferMessage(single: paths.count == 1, active: active, installed: Self.officeInstalled, synced: shared)
            alert.informativeText = [alert.informativeText, note].filter { !$0.isEmpty }.joined(separator: " ")
        }
        if keepsOriginals {
            alert.informativeText = [alert.informativeText, SyncOptions.keptOriginals].filter { !$0.isEmpty }.joined(separator: " ")
        } else if let offer, offer.trashCount > 0 {
            alert.informativeText += " " + (offer.trashCount == 1 ? String(localized: "1 identical inactive font goes to the Trash.") : String(localized: "\(offer.trashCount.plain) identical inactive fonts go to the Trash together."))
        }
        let button = intoLibrary ? String(localized: "Share") : String(localized: "Move to Fonts Folder")
        alert.addButton(withTitle: syncOn ? button : String(localized: "Move"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        if alert.runModal() == .alertFirstButtonReturn {
            Task {
                guard libraryRoot == data.fontLibrary?.path else { return sharingChanged() }
                _ = await transfer(paths, intoLibrary: intoLibrary, approvedRoot: approvedRoot, returning: returning, offer: offer)
            }
        }
    }
}
