import AppKit
import CiceroCore

extension AppModel {
    func openSync(modified: Date?, whole: Bool) {
        let service = LibrarySync(support: locations.support, hardware: ThisMac.hardware, name: Host.current().localizedName ?? ProcessInfo.processInfo.hostName)
        syncService = service
        Task { [self, data] in
            await service.open(data, modified: modified ?? .distantPast, isWhole: whole, expectsRecord: UserDefaults.standard.bool(forKey: "sync.hasRecord"))
            syncStatus = await service.status
            syncOn = await service.enabled
            if await service.hasRecord { UserDefaults.standard.set(true, forKey: "sync.hasRecord") }
            if syncOn { lastExchange = UserDefaults.standard.object(forKey: "sync.lastExchange") as? Date }
            syncReady = true
            watchSync()
            scheduleSync()
            syncTimer = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(180))
                    self?.scheduleSync()
                }
            }
        }
    }

    func watchSync() {
        syncWatcher = nil
        guard syncOn, let url = data.fontLibrary?.url else { return }
        syncWatcher = FolderWatcher(syncFiles: true) { [weak self] _ in self?.scheduleSync() }
        syncWatcher?.watch([url.appendingPathComponent("Cicero Sync").path])
    }

    func scheduleSync() {
        guard syncReady, syncDelay == nil else { return }
        syncDelay = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard let self, !Task.isCancelled else { return }
            syncDelay = nil
            await runSync()
        }
    }

    private var canApplySync: Bool {
        syncReady && job == nil && !isShowingPrompt && !NSApp.windows.contains { $0.firstResponder is NSTextView && $0.isVisible }
    }

    func runSync(send: Bool = false) async {
        guard syncReady, let service = syncService else { return }
        guard !syncBusy, syncQuestion == nil, job == nil else { return scheduleSync() }
        syncBusy = true
        defer { syncBusy = false }
        guard await finishSyncSave(service) else { return }
        let current = data, revision = syncRevision, date = syncEdit
        guard syncOn, let url = current.fontLibrary?.url else {
            await service.record(current, at: date)
            return
        }
        let result = await service.exchange(current, in: url, sendsLargeDeletion: send, at: date, appPath: Self.localApp)
        guard syncReady else { return }
        syncMacs = await service.otherMacs
        syncCheckedRevision = revision
        if result.status == .on, !result.notHere.isEmpty {
            syncStatus = .problem(.notDownloaded)
        } else if result.status == .on, !result.damaged.isEmpty {
            syncStatus = .problem(.damagedFile)
        } else {
            syncStatus = result.status
        }
        if let incoming = result.data {
            guard await applySync(incoming, revision: revision, service: service) else { return }
        }
        if syncStatus == .on, lastExchange == nil || result.wrote || result.data != nil {
            lastExchange = Date()
            UserDefaults.standard.set(lastExchange, forKey: "sync.lastExchange")
        }
    }

    nonisolated static func localApp(_ id: String, _ name: String) -> String {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)?.path ?? SyncSession.usualAppPath(bundleID: id, name: name)
    }

    func applySync(_ incoming: UserData, revision: Int, service: LibrarySync) async -> Bool {
        var applied = false
        await enqueued { model in
            guard model.canApplySync, model.syncRevision == revision else {
                await service.discard()
                model.scheduleSync()
                return
            }
            model.data = incoming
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
            model.syncNeedsSave = true
            applied = await model.finishSyncSave(service)
        }
        return applied
    }

    private func finishSyncSave(_ service: LibrarySync) async -> Bool {
        guard syncNeedsSave else { return true }
        let store = store
        guard await Task.detached(priority: .utility, operation: { store.flush(durably: true) }).value else {
            syncStatus = .problem(.cantWrite)
            return false
        }
        guard await service.commit() else {
            syncStatus = .problem(.cantWrite)
            return false
        }
        syncNeedsSave = false
        if !syncOn {
            syncOn = await service.enabled
            watchSync()
        }
        UserDefaults.standard.set(true, forKey: "sync.hasRecord")
        return true
    }

    @discardableResult
    func stopSync() async -> Bool {
        guard let service = syncService else { return false }
        while !syncReady || syncBusy {
            if Task.isCancelled { return false }
            try? await Task.sleep(for: .milliseconds(100))
        }
        syncBusy = true
        defer { syncBusy = false }
        guard await finishSyncSave(service), await service.stop() else {
            syncStatus = .problem(.cantWrite)
            return false
        }
        syncQuestion = nil
        syncMacs = []
        lastExchange = nil
        UserDefaults.standard.removeObject(forKey: "sync.lastExchange")
        syncOn = false
        syncStatus = .off
        watchSync()
        return true
    }
}

struct SyncQuestion: Identifiable {
    let id = UUID()
    let revision: Int
    var removed: Int?
    var replacingLibrary = false
}

extension AppModel {
    func startSync(prefersOwn: Bool? = nil, replacingLibrary: Bool = false) async {
        guard syncReady, !syncBusy, job == nil, !isWorking, let service = syncService, let url = data.fontLibrary?.url else { return }
        syncBusy = true
        defer { syncBusy = false }
        guard await finishSyncSave(service) else { return }
        let current = data, revision = syncRevision
        switch await service.start(in: url, data: current, replacingLibrary: replacingLibrary) {
        case .failed(let problem):
            syncStatus = .problem(problem)
            return
        case .started:
            break
        case .joins(let differences):
            guard revision == syncRevision, job == nil else { return }
            if (differences.any || replacingLibrary) && prefersOwn == nil {
                syncQuestion = SyncQuestion(revision: revision, replacingLibrary: replacingLibrary)
                return
            }
            switch await service.join(in: url, data: current, prefersOwn: prefersOwn ?? false, replacingLibrary: replacingLibrary, appPath: Self.localApp) {
            case .failed(let problem):
                syncStatus = .problem(problem)
                return
            case .joined(let joined):
                guard await applySync(joined, revision: revision, service: service) else { return }
            }
        }
        UserDefaults.standard.set(true, forKey: "sync.hasRecord")
        syncOn = true
        syncStatus = .on
        watchSync()
        scheduleSync()
    }

    func answerSync(_ question: SyncQuestion, own: Bool) {
        guard syncQuestion?.id == question.id else { return }
        syncQuestion = nil
        Task {
            guard question.revision == syncRevision, job == nil, !syncBusy else { return scheduleSync() }
            if question.removed != nil && own {
                await runSync(send: true)
            } else {
                await startSync(prefersOwn: own, replacingLibrary: question.replacingLibrary)
            }
        }
    }
}

extension AppModel {
    var syncMessage: String? {
        guard case .problem(let problem) = syncStatus else { return nil }
        switch problem {
        case .folderMissing: return String(localized: "Cicero can’t find the shared folder. Reconnect its disk or choose the folder.")
        case .otherLibrary: return String(localized: "This folder belongs to another library. Choose the original shared folder.")
        case .noAccess: return String(localized: "Cicero can’t read the shared folder. Allow access in Finder and try again.")
        case .cantWrite: return String(localized: "Cicero couldn’t save changes. Check free space and write access, then try again.")
        case .newerVersion: return String(localized: "A newer Cicero saved this setup. Update Cicero on this Mac.")
        case .needsJoin: return String(localized: "This Mac’s sync record is missing or damaged. Join the shared library again.")
        case .notDownloaded: return String(localized: "Some sync files haven’t downloaded. Download “Cicero Sync” in Finder and try again.")
        case .damagedFile: return String(localized: "A sync file is damaged. Restore it from a backup and try again.")
        case .largeDeletion: return String(localized: "Sync paused. Review the deletions in General settings.")
        }
    }

    func retrySync() {
        Task {
            if !syncOn || syncStatus == .problem(.needsJoin) { await startSync() }
            else { await runSync() }
        }
    }
}
