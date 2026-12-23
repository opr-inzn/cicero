import AppKit
import CiceroCore
import Network
import SystemConfiguration

extension AppModel: SyncHost {
    func openSync(modified: Date?, whole: Bool) {
        let name = SCDynamicStoreCopyComputerName(nil, nil) as String? ?? ProcessInfo.processInfo.hostName
        let service = LibrarySync(support: locations.support, hardware: ThisMac.hardware, name: name)
        syncOpening = Task { [self, data] in
            await sync.open(service, data: data, modified: modified ?? .distantPast, whole: whole, expectsRecord: UserDefaults.standard.bool(forKey: "sync.hasRecord"))
            if await service.hasRecord { UserDefaults.standard.set(true, forKey: "sync.hasRecord") }
            if syncOn { sync.lastExchange = UserDefaults.standard.object(forKey: "sync.lastExchange") as? Date }
            if let message = syncMessage { showToast(message) }
            watchSync()
            if syncOn { updateProblems() }
            scheduleSync()
            network.pathUpdateHandler = { [weak self] path in
                if path.status == .satisfied { Task { @MainActor in self?.scheduleSync() } }
            }
            network.start(queue: .global(qos: .utility))
            NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.scheduleSync() }
            }
            syncTimer = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(180))
                    self?.scheduleSync()
                }
            }
        }
    }

    func refreshSharedFiles(_ new: Library, confirmed: Set<String> = []) {
        guard syncOn, let root = data.fontLibrary?.path, new.unavailableFolders[WatchedFolder.fontLibraryID] == nil else { return }
        let active = data.records.inPlace.union(data.records.temporary.keys)
        scanner.acceptedSharedFiles(new, active: active)
        deferredReplacements.formIntersection(active)
        deferredReplacements.formUnion(active.filter { new.replaced($0, since: library) })
        failedRegistrations.formIntersection(active)
        failedRegistrations.subtract(new.activePaths)
        failedRegistrations.subtract(deferredReplacements)
        let recorded = active.union(data.records.installedCopies.keys)
        let downloads = Set(downloadingPaths.values.joined()).union(new.onlineOnlyFiles.values.joined())
        let paths = recorded.filter { path in
            guard path.hasPrefix(root + "/"), !downloads.contains(path), !new.offlinePaths.contains(path) else { return false }
            if !new.scannedSharedFile(path) { return !new.unreadableFiles.contains(path) }
            return active.contains(path) && !failedRegistrations.contains(path) && (!new.activePaths.contains(path) || deferredReplacements.contains(path))
        }
        guard !paths.isEmpty else { return }

        enqueue { model in
            guard model.syncOn, model.data.fontLibrary?.path == root else { return }
            var remaining = paths.subtracting(model.downloadingPaths.values.joined()).subtracting(model.failedRegistrations.filter { new.scannedSharedFile($0) })
            if model.sharedRecheck != nil && confirmed.isEmpty {
                remaining = remaining.filter { new.scannedSharedFile($0) }
            }
            guard !remaining.isEmpty else { return }
            let replacements = remaining.intersection(model.deferredReplacements)
            model.deferredReplacements.subtract(replacements)
            let result = await model.engine.refreshSharedFiles(remaining, records: model.data.records, scanned: new, replacements: replacements, confirmed: confirmed)
            let stale = replacements.intersection(result.recheck)
            if !stale.isEmpty {
                model.deferredReplacements.formUnion(stale)
                if !new.hasSameSnapshot(as: model.library) { model.refreshSharedFiles(model.library) }
            }
            let missing = result.recheck.filter { !new.scannedSharedFile($0) }
            if !result.recheck.isEmpty && model.sharedRecheck == nil {
                model.sharedRecheck = Task { [weak model] in
                    try? await Task.sleep(for: .seconds(15))
                    guard !Task.isCancelled, let model, model.data.fontLibrary?.path == root else { return }
                    model.sharedRecheck = nil
                    if !stale.isEmpty { model.rescan(changes: stale) }
                    if !missing.isEmpty { model.refreshSharedFiles(model.library, confirmed: missing) }
                }
            }
            if result.records != model.data.records { model.data.records = result.records }
            model.failedRegistrations.formUnion(result.failed)
            if !result.failed.isEmpty { model.showToast(String(localized: "Some fonts couldn’t be reactivated. Turn them on again.")) }
        }
    }

    func watchSync() {
        let root = syncOn ? data.fontLibrary?.path : nil
        if recheckRoot != root {
            sharedRecheck?.cancel()
            sharedRecheck = nil
            recheckRoot = root
            failedRegistrations.removeAll()
            deferredReplacements.removeAll()
        }
        syncWatcher = nil
        guard syncOn, let url = data.fontLibrary?.url else { return }
        syncWatcher = FolderWatcher(syncFiles: true) { [weak self] _ in self?.scheduleSync() }
        syncWatcher?.watch([url.appendingPathComponent("Cicero Sync").path])
    }

    func resumeSync() {
        if sync.blocked && canApplySync { scheduleSync() }
    }

    func scheduleSync() {
        guard syncReady, syncDelay == nil else { return }
        syncDelay = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard let self, !Task.isCancelled else { return }
            syncDelay = nil
            await runSync(.exchange)
        }
    }

    var canApplySync: Bool {
        syncReady && job == nil && editingSmartSet == nil && editingApps == nil && editingCharacterSet == nil && textPrompt == nil && syncEditors.isEmpty
    }

    func runSync(_ action: SyncFlow.Action) async {
        let wasOn = syncOn, previous = syncStatus
        await sync.run(action, on: self)
        if wasOn != syncOn {
            watchSync()
            rescanQuietly()
            updateProblems()
        }
        if syncOn { UserDefaults.standard.set(true, forKey: "sync.hasRecord") }
        UserDefaults.standard.set(sync.lastExchange, forKey: "sync.lastExchange")
        if previous != syncStatus, let message = syncMessage { showToast(message) }
        if sync.retry { scheduleSync() }
    }

    nonisolated static func localApp(_ id: String, _ name: String) -> String {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)?.path ?? SyncSession.usualAppPath(bundleID: id, name: name)
    }

    func receiveSync(_ incoming: UserData, revision: Int) async -> Bool {
        var applied = false
        await enqueued { model in
            guard model.canApplySync, model.sync.revision == revision else { return }
            model.data.takeSyncedFields(from: incoming)
            model.deselect {
                switch $0 {
                case .set(let id): !incoming.sets.contains { $0.id == id }
                case .smartSet(let id): !incoming.smartSets.contains { $0.id == id }
                case .tag(let name): !incoming.tags.contains(name)
                case .characterSet(let id): model.characterSet(id) == nil
                case .foundry(let name): !model.foundryNames.contains(name)
                case .classification(let name): !model.presentClassifications.contains(name)
                default: false
                }
            }
            model.store.save(model.data)
            applied = true
        }
        return applied
    }

    func saveSync() async -> Bool {
        let store = store
        return await Task.detached(priority: .utility) { store.flush(durably: true) }.value
    }

    func prepareForReplace() async -> Bool {
        guard !store.isReadOnly else { return false }
        if librarySettingsAvailable && sync.service == nil {
            let current = data, support = locations.support
            let saved = await Task.detached { SyncStore.prepareForReplace(current, support: support) }.value
            if !saved { showToast(String(localized: "Couldn’t turn off sync. Nothing was restored.")) }
            return saved
        }
        while syncBusy || !syncReady {
            if Task.isCancelled { return false }
            try? await Task.sleep(for: .milliseconds(100))
        }
        await runSync(.replace)
        return syncStatus == .off
    }
}

extension AppModel {
    var syncMessage: String? {
        guard case .problem(let problem) = syncStatus else { return nil }
        switch problem {
        case .folderMissing: return String(localized: "Cicero can’t find the shared folder. Reconnect its disk or choose the folder.")
        case .otherLibrary:
            return sync.groups.count > 1 ? String(localized: "This folder contains several libraries. Choose one to join or choose another folder.") : String(localized: "This folder belongs to another library. Choose the original shared folder.")
        case .noAccess: return String(localized: "Cicero can’t read the shared folder. Allow access in System Settings → Privacy & Security → Files and Folders.")
        case .cantWrite: return String(localized: "Cicero couldn’t save changes. Check free space and write access, then try again.")
        case .newerVersion: return String(localized: "A newer Cicero saved this setup. Update Cicero on this Mac.")
        case .needsJoin: return String(localized: "This Mac needs to join the shared library again.")
        case .notDownloaded: return String(localized: "Some sync files haven’t downloaded. Download “Cicero Sync” in Finder and try again.")
        case .damagedFile: return String(localized: "A sync file is damaged. Open Cicero on the Mac that saved it.")
        case .largeDeletion: return String(localized: "Sync paused. Review the deletions in General settings.")
        }
    }

    func retrySync() {
        Task { await runSync(!syncOn || syncStatus == .problem(.needsJoin) ? .start : .exchange) }
    }
}
