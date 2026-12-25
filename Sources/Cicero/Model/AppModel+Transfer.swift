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

    var setupOffice: Bool {
        UserDefaults.standard.object(forKey: "office.enabled") as? Bool ?? Self.officeInstalled
    }

    func transfer(_ paths: Set<String>, intoLibrary: Bool, destination: URL? = nil, approvedRoot: String? = nil, returning: [String: String] = [:]) async -> Bool {
        guard syncReady, !syncBusy, !isWorking, startJob(.movingFonts) else { return false }
        let root = data.fontLibraryPath
        let setting = destination == nil ? officeEnabled : setupOffice
        var succeeded = false
        transferProgress = WorkProgress(done: 0, total: 1)
        transferCancelled = false
        defer {
            transferTask = nil
            transferProgress = nil
            endJob(.movingFonts)
        }
        await enqueued { model in
            guard await model.prepareActivation() else { return }
            if destination == nil, !(await model.sharingStillMatches(approvedRoot)) { return model.sharingChanged() }
            var engine = model.engine
            var records = model.data.records
            let active = model.library.activePaths.union(records.inPlace)
            do {
                if let destination {
                    let old = root.isEmpty ? model.locations.defaultFontLibrary : URL(fileURLWithPath: root, isDirectory: true)
                    engine.fontLibrary = old
                    if old.path != destination.path {
                        engine.ownSyncFile = await model.sync.service?.ownFile(in: old)
                        let moved = await engine.moveFontLibrary(to: destination, records: records)
                        guard moved.failed.isEmpty else { throw CocoaError(.fileWriteUnknown) }
                        records = moved.records
                    }
                    engine.fontLibrary = destination
                    if paths.isEmpty { try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true) }
                }
                guard !model.transferCancelled else { throw CancellationError() }
                var placed: [String: String] = [:]
                if !paths.isEmpty {
                    let task = Task { [engine, records] in
                        try await engine.transferFonts(paths, intoLibrary: intoLibrary, active: active, office: setting, records: records, returning: returning) { done, total in
                            Task { @MainActor in
                                if model.transferProgress != nil { model.transferProgress = WorkProgress(done: done, total: total) }
                            }
                        }
                    }
                    model.transferTask = task
                    let result = try await task.value
                    records = result.records
                    placed = result.placed
                }
                guard !model.transferCancelled else { throw CancellationError() }
                model.transferTask = nil
                model.transferProgress = nil
                var changed = model.data
                if let destination {
                    if let location = changed.takeBackFontLibrary() { model.deselect { $0 == .folder(location.id) } }
                    changed.fontLibraryPath = destination.path
                    changed.installsIntoFontLibrary = true
                }
                changed.records = records
                changed.fontFiles = changed.fontFiles.map { placed[$0] ?? $0 }
                model.data = changed
                guard await model.saveSync(), await engine.finishTransfer(records: records) else {
                    model.showToast(String(localized: "Couldn’t finish saving the move. Check the disk and reopen Cicero."))
                    return
                }
                engine.clearTransfer(&model.data.records)
                if destination != nil {
                    engine.forgetLibraryMove()
                    model.officeEnabled = setting
                    UserDefaults.standard.set(setting, forKey: "office.enabled")
                    await model.reconcileOffice()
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
                if await engine.finishTransfer(records: model.data.records), destination != nil, engine.hasLibraryMove {
                    _ = await engine.finishLibraryMove(libraryPath: root, records: model.data.records)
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
        afterSharingCheck { $0.presentTransfer(paths, title: title, intoLibrary: intoLibrary, returning: returning) }
    }

    private func presentTransfer(_ paths: Set<String>, title: String, intoLibrary: Bool, returning: [String: String]) {
        let alert = NSAlert()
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
                alert.informativeText = paths.count == 1 ? String(localized: "Your other Macs won’t have it anymore. Nothing changes on this Mac. Its tags and notes stay on all Macs.") : String(localized: "Your other Macs won’t have them anymore. Nothing changes on this Mac. Their tags and notes stay on all Macs.")
            }
        } else {
            alert.messageText = intoLibrary ? String(localized: "Move \(title) to Cicero’s Library?") : String(localized: "Move \(title) to your Fonts folder?")
        }
        let active = !library.activePaths.isDisjoint(with: paths)
        if intoLibrary {
            let note = OfficeCopy.transferMessage(single: paths.count == 1, active: active, installed: Self.officeInstalled, enabled: officeEnabled, synced: shared)
            alert.informativeText = [alert.informativeText, note].filter { !$0.isEmpty }.joined(separator: " ")
        } else if !shared && active && Self.officeInstalled && !officeEnabled {
            alert.informativeText = paths.count == 1 ? String(localized: "Microsoft Office on this Mac can use it in your Fonts folder.") : String(localized: "Microsoft Office on this Mac can use them in your Fonts folder.")
        }
        let button = intoLibrary ? String(localized: "Share") : String(localized: "Move to Fonts Folder")
        alert.addButton(withTitle: syncOn ? button : String(localized: "Move"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        if alert.runModal() == .alertFirstButtonReturn {
            Task { _ = await transfer(paths, intoLibrary: intoLibrary, approvedRoot: approvedRoot, returning: returning) }
        }
    }
}
