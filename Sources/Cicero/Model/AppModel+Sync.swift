import AppKit
import CiceroCore
import Network
import SystemConfiguration

extension SyncFlow.Indicator {
    func title(in path: String) -> String {
        switch self {
        case .fonts: String(localized: "Fonts not downloaded")
        case .checking: String(localized: "Checking for changes…")
        case .synced: String(localized: "Synced")
        case .syncing: String(localized: "Syncing…")
        case .waiting: String(localized: "Waiting to sync")
        case .upload:
            if let name = SyncPlace.providerName(for: path) { String(localized: "Waiting for \(name)") }
            else { String(localized: "Waiting to sync") }
        case .problem: String(localized: "Check Sync")
        }
    }
}

extension AppModel: SyncHost {
    var syncIndicator: SyncFlow.Indicator? {
        uploadDetail == nil ? transferIndicator : .problem
    }

    var uploadDetail: String? {
        guard syncOn, syncStatus == .on, !sync.removing, !sync.removalNotice, waitingForLibrary == nil,
              sync.question == nil, sync.damaged.isEmpty, !sync.blocked, sharedFailure == nil, failedRegistrations.isEmpty,
              sync.unmountedLibrary == nil, library.unavailableFolders[WatchedFolder.fontLibraryID] == nil,
              data.pendingShare?.paused != true else { return nil }
        return uploadWarning
    }

    var transferIndicator: SyncFlow.Indicator? {
        if sync.removalNotice { return .waiting }
        let state = sync.indicator(waiting: waitingForLibrary != nil)
        if syncOn, !failedRegistrations.isEmpty { return .problem }
        if syncOn, state != .problem, let root = data.fontLibrary?.path,
           sync.unmountedLibrary == root || library.unavailableFolders[WatchedFolder.fontLibraryID] != nil { return .waiting }
        if syncOn, state == .synced, currentFileStage != nil || job == .importing { return .syncing }
        if syncOn, state != .problem, syncOptions.transferringShare { return .syncing }
        if syncOn, state == .synced || state == .waiting, let pending = data.pendingShare { return pending.paused ? .waiting : .syncing }
        if syncOn, state == .synced, !scannedShared || isShowingPart || !deferredReplacements.isEmpty { return .syncing }
        guard syncOn, state != .problem, !unreadFonts.isEmpty else { return state }
        return sharedDownloads.stopped || sharedFailure != nil || (!normalNetwork && !sharedManual) ? .fonts : .syncing
    }

    var syncDetail: String? {
        if sync.removalNotice { return removalMessage }
        if let path = waitingForLibrary {
            return String(localized: "Waiting for Cicero’s Library to arrive in “\((SyncPlace.displayPath(path) as NSString).lastPathComponent)”.")
        }
        if sync.question != nil { return String(localized: "Open Preferences → Sync to continue.") }
        if let syncMessage { return syncMessage }
        if let sharedFailure { return sharedFailure }
        if data.pendingShare?.paused == true { return String(localized: "Sharing is paused. Resume it in Preferences → Sync.") }
        if let uploadDetail { return uploadDetail }
        guard let last = sync.lastExchange else { return nil }
        return String(localized: "Last synced: \(Self.syncTime(last))")
    }

    static func syncTime(_ date: Date) -> String {
        let today = Calendar.current.isDateInToday(date)
        guard Calendar.current.isDateInYesterday(date) else { return date.formatted(date: today ? .omitted : .abbreviated, time: .shortened) }
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        formatter.doesRelativeDateFormatting = true
        return formatter.string(from: date)
    }

    func openSync(modified: Date?, whole: Bool) {
        let name = SCDynamicStoreCopyComputerName(nil, nil) as String? ?? ProcessInfo.processInfo.hostName
        let service = LibrarySync(support: locations.support, hardware: ThisMac.hardware, name: name)
        sync.didRemount = { [weak self] in
            Task { @MainActor in
                guard let self, self.syncOn, self.sync.unmountedLibrary == nil else { return }
                self.renewLibraryWatchers(self.data.fontLibrary?.url)
            }
        }
        sync.didUpload = { UserDefaults.standard.set($0, forKey: "sync.lastExchange") }
        syncOpening = Task { [self, data] in
            await sync.open(service, data: data, modified: modified ?? .distantPast, whole: whole, expectsRecord: UserDefaults.standard.bool(forKey: "sync.hasRecord"))
            await loadDecisions()
            if await service.hasRecord { UserDefaults.standard.set(true, forKey: "sync.hasRecord") }
            if sync.removalNotice { UserDefaults.standard.removeObject(forKey: "sync.hasRecord") }
            if sync.removing {
                stopWaitingForLibrary()
                syncOptions.sharing?.cancel()
            } else if self.data.departure?.finished == true {
                self.data.departure = nil
            }
            if syncOn { sync.lastExchange = UserDefaults.standard.object(forKey: "sync.lastExchange") as? Date }
            if !sync.removing, let message = syncMessage { showToast(message) }
            watchSync()
            resumeShare()
            if syncOn { updateProblems() }
            if syncOn { checkForSyncChanges() } else { scheduleSync() }
            let monitor = NWPathMonitor()
            network = monitor
            monitor.pathUpdateHandler = { [weak self] path in
                let connected = path.status == .satisfied
                let normal = connected && !path.isExpensive && !path.isConstrained
                Task { @MainActor in
                    guard let self else { return }
                    self.sync.networkAvailable = connected
                    if connected { self.scheduleSync() }
                    guard self.normalNetwork != normal else { return }
                    self.normalNetwork = normal
                    if normal { self.fetchSharedFonts(retry: true) }
                    else if !self.sharedManual { self.cancelSharedDownload() }
                }
            }
            monitor.start(queue: .global(qos: .utility))
            for event in [NSWorkspace.didWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
                NSWorkspace.shared.notificationCenter.addObserver(forName: event, object: nil, queue: .main) { [weak self] _ in
                    Task { @MainActor in
                        self?.checkForSyncChanges()
                        self?.fetchSharedFonts(retry: true)
                    }
                }
            }
            syncTimer = Task { [weak self] in
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(180)) } catch { return }
                    guard !Task.isCancelled else { return }
                    self?.scheduleSync()
                    self?.fetchSharedFonts(retry: true)
                }
            }
        }
    }

    private func rememberSharedFonts(_ new: Library, root: String, active: Set<String>, missing: Set<String>) {
        guard syncOn, syncReady else { return }
        var memory = data.records.sharedActivations.filter { path, item in
            path.hasPrefix(root + "/") && (item.until == .distantFuture ? active.contains(path) : (item.until > Date() || item.waitingPath != nil) && (item.temporary == nil || sharedSession.contains(path)))
        }
        let needed = active.filter { path in
            path.hasPrefix(root + "/") && (memory[path] == nil || memory[path]?.temporary != data.records.temporary[path] || new.replaced(path, since: library))
        }
        if !needed.isEmpty {
            for path in needed { memory[path] = nil }
            for path in needed {
                guard let faces = new.sharedNames[path] ?? new.missingNames(path) ?? library.sharedNames[path] else { continue }
                let temporary = data.records.temporary[path]
                if temporary == nil, !pendingOffStyles.isDisjoint(with: faces) { continue }
                if let temporary, temporary.scope != .untilQuit { continue }
                memory[path] = SharedActivation(faces: faces, temporary: temporary, until: .distantFuture)
                memory[path]?.digest = data.records.office[path]?.sharedDigest ?? new.sharedDigest(path) ?? library.sharedDigest(path)
                if temporary != nil { sharedSession.insert(path) }
            }
        }
        for path in missing where memory[path]?.excluded == nil {
            guard let names = memory[path]?.faces else { continue }
            memory[path]?.excluded = Set(names.flatMap { library.sharedPaths[$0] ?? [] }).subtracting([path])
        }
        if memory != data.records.sharedActivations { data.records.sharedActivations = memory }
        sharedSession.formIntersection(memory.keys)
    }

    private func restoreSharedFonts(_ new: Library, root: String, scan: Int, gone: Set<String>) async {
        let waiting = data.records.sharedActivations.filter { $0.value.until != .distantFuture }
        guard syncOn, !waiting.isEmpty else { return }
        let off = Set(await sync.service?.activeChanges.filter { !$0.on }.map(\.style) ?? [])
        let counts = Dictionary(grouping: waiting.values, by: \.faces)
        for (old, item) in waiting {
            guard off.isDisjoint(with: item.faces), counts[item.faces]?.count == 1, let first = item.faces.first else { continue }
            var candidates = [String: String]()
            for path in new.sharedPaths[first] ?? [] where path.hasPrefix(root + "/") && !versions.hidden.contains(path) && new.sharedNames[path] == item.faces {
                candidates[path] = new.sharedDigest(path)
            }
            guard let path = item.candidate(candidates, replacing: old, at: Date()) else {
                if let path = item.waitingPath, let digest = item.waitingDigest, !candidates.values.contains(digest),
                   gone.contains(path) || new.sharedDigest(path).map({ $0 != digest }) == true {
                    versionBlocks[path] = nil
                    versionOverrides[path] = nil
                    data.records.sharedActivations[old] = nil
                }
                continue
            }
            if let previous = item.waitingPath, previous != path {
                versionBlocks[previous] = nil
                versionOverrides[path] = versionOverrides.removeValue(forKey: previous)
            }
            if await !blockedReplacements([path], in: new).isEmpty {
                if sharedScan == scan, data.records.sharedActivations[old] == item, item.waitingPath != path {
                    data.records.sharedActivations[old]?.waitingPath = path
                    data.records.sharedActivations[old]?.waitingDigest = candidates[path]
                }
                continue
            }
            let faces = await item.verified(path, in: new)
            guard !faces.isEmpty, sharedScan == scan, syncOn, data.fontLibrary?.path == root,
                  data.records.sharedActivations[old] == item else { continue }
            if !data.records.inPlace.contains(path), data.records.temporary[path] == nil, !new.activePaths.contains(path) {
                if item.temporary != nil {
                    let result = await engine.activateTemporarily(faces, records: data.records)
                    guard result.failed.isEmpty, result.records.temporary[path] != nil else { failedRegistrations.insert(path); continue }
                    data.records = result.records
                } else {
                    var wishes = await UnsettledEntry.capture([path], wantOn: true)
                    wishes[path]?.useCopy = true
                    guard sharedScan == scan, syncOn, data.records.sharedActivations[old] == item else { continue }
                    guard await applySharedReplacement(wishes).isEmpty, data.records.inPlace.contains(path) else {
                        failedRegistrations.insert(path)
                        continue
                    }
                }
            }
            data.records.sharedActivations[old] = nil
            sharedSession.remove(old)
            failedRegistrations.remove(path)
        }
        if waiting.keys.contains(where: { data.records.sharedActivations[$0] == nil }) { rescanQuietly() }
    }

    func refreshSharedFiles(_ new: Library) {
        guard !sync.removing else { return }
        sharedScan &+= 1
        let scan = sharedScan
        sharedRecheck?.cancel()
        sharedRecheck = nil
        guard let root = data.fontLibrary?.path, new.unavailableFolders[WatchedFolder.fontLibraryID] == nil else {
            sharedWait = SharedFileWait()
            return
        }
        if syncOn && versionsExchanged { recoverVersions(root: root, scan: scan) }
        let active = data.records.inPlace.union(data.records.temporary.keys)
        deferredReplacements.formIntersection(active)
        let changed = active.filter { new.replaced($0, since: library) }
        deferredReplacements.formUnion(changed)
        guard !syncOn || versionsExchanged else { return }
        failedRegistrations.formIntersection(active)
        failedRegistrations.subtract(changed)
        let updateBaseline = !deferredReplacements.isEmpty
        if !updateBaseline { scanner.acceptedSharedFiles(new, active: active, pending: deferredReplacements) }
        let shared = libraryShared
        let recorded = shared ? active.union(data.records.installedCopies.keys).union(data.records.office.keys) : Set(data.records.office.keys)
        let downloads = Set(downloadingPaths.values.joined()).union(new.onlineOnlyFiles.values.joined())
        let paths = recorded.filter { path in
            guard path.hasPrefix(root + "/"), !downloads.contains(path), !new.offlinePaths.contains(path) else { return false }
            if syncOn && !new.scannedSharedFile(path) && (syncStatus != .on || !versionsExchanged || versions.protected.contains(path)) { return false }
            if new.missingOfficeSources.contains(path) { return true }
            guard shared, !new.unavailableOfficeSources.contains(path) else { return false }
            if !new.scannedSharedFile(path) { return !new.unreadableFiles.contains(path) }
            return active.contains(path) && !failedRegistrations.contains(path) && (!new.activePaths.contains(path) || deferredReplacements.contains(path))
        }
        let missing = paths.filter { !new.scannedSharedFile($0) }
        rememberSharedFonts(new, root: root, active: active, missing: missing)
        let waiting = Set(data.records.sharedActivations.values.compactMap(\.waitingPath)).filter {
            syncOn && syncStatus == .on && versionsExchanged && !new.scannedSharedFile($0) && !downloads.contains($0) && !new.offlinePaths.contains($0) && new.unreadShared.isEmpty
        }
        let absent = missing.union(waiting)
        let confirmed = sharedWait.confirmed(absent, active: syncOn ? active : [])
        let remaining = paths.subtracting(missing).union(confirmed.intersection(missing))
        if let deadline = sharedWait.nextCheck(excluding: confirmed) {
            recheckSharedFiles(absent, root: root, at: deadline)
        }
        let renamed = versions.renamed
        if syncOn, !renamed.isEmpty {
            enqueue { model in
                guard model.syncOn, model.sharedScan == scan, model.sharedRoot == root else { return }
                let records = model.data.records
                let updated = await model.engine.rebind(renamed, records: records)
                guard updated != records, model.data.records == records else { return }
                model.data.records = updated
                model.rescanQuietly()
            }
        }
        guard !remaining.isEmpty || syncOn && data.records.sharedActivations.values.contains(where: { $0.until != .distantFuture }) else { return }
        enqueue { model in
            guard model.sharedScan == scan, model.libraryShared == shared, model.data.fontLibrary?.path == root,
                  confirmed.isEmpty || !model.syncOn || model.syncStatus == .on else { return }
            let single = model.syncOn ? remaining.intersection(model.deferredReplacements) : []
            let links = single.isEmpty ? [] : model.linkedStyles
            var again = absent.subtracting(confirmed)
            for remaining in [remaining.subtracting(single)] + single.map({ Set([$0]) }) where !remaining.isEmpty {
                guard model.sharedScan == scan, model.libraryShared == shared, model.data.fontLibrary?.path == root else { return }
                let records = model.data.records
                let blocked = model.syncOn ? await model.blockedReplacements(remaining.intersection(model.deferredReplacements), in: new, linked: links) : []
                guard model.sharedScan == scan, model.data.records == records else { return }
                if !blocked.isEmpty { continue }
                let pending = remaining.filter { records.inPlace.contains($0) || records.temporary[$0] != nil || records.installedCopies[$0] != nil || records.office[$0] != nil }.subtracting(model.downloadingPaths.values.joined())
                let replacements = pending.intersection(model.deferredReplacements)
                let inPlace = pending.intersection(records.inPlace).subtracting(records.office.keys).subtracting(missing)
                let wishes = await model.engine.sharedUpdates(inPlace, replacements: replacements, scanned: new)
                guard model.sharedScan == scan, model.data.records == records else { return }
                let unreadable = inPlace.subtracting(wishes.keys)
                var failed = Set<String>()
                if model.syncOn, !replacements.isEmpty, !wishes.isEmpty {
                    failed.formUnion(await model.applySharedReplacement(wishes))
                } else if !wishes.isEmpty {
                    guard let outcome = await model.applyWanted(wishes) else { return }
                    failed.formUnion(outcome.result.failed)
                }
                let currentRecords = model.data.records
                let result = await model.engine.refreshSharedFiles(pending.subtracting(inPlace), records: currentRecords, scanned: new, replacements: replacements, confirmed: confirmed)
                failed.formUnion(result.failed)
                if result.records != currentRecords, model.data.records == currentRecords {
                    model.data.records = result.records
                    if result.records.office != records.office { model.rescanQuietly() }
                }
                guard model.sharedScan == scan, model.libraryShared == shared, model.data.fontLibrary?.path == root else { return }
                failed.formUnion(replacements.intersection(new.invalidOfficeCopies))
                let copies = pending.intersection(result.records.office.keys).subtracting(result.recheck)
                    .subtracting(new.invalidOfficeCopies).intersection(new.activePaths).intersection(replacements)
                var failedCopies = Set<String>()
                if !copies.isEmpty {
                    if model.syncOn {
                        let updates = await model.officeWishes(copies)
                        guard model.sharedScan == scan, model.syncOn else { return }
                        failedCopies = await model.applySharedReplacement(updates)
                        failed.formUnion(failedCopies)
                    } else { failedCopies = await model.reconcileOffice(only: copies) }
                }
                model.deferredReplacements.subtract(replacements.subtracting(result.recheck).subtracting(failed).subtracting(failedCopies))
                let retry = failed.intersection(replacements)
                if !retry.isEmpty {
                    for item in new.versionItems(at: retry) {
                        model.versionBlocks[item.path] = WaitingVersion(id: item.path, item: item, detail: String(localized: "Couldn’t update"), failed: true)
                        model.versionRetries[item.path] = item.digest
                    }
                }
                model.failedRegistrations.formUnion(failed)
                if !failed.isEmpty { model.showToast(String(localized: "Cicero couldn’t turn some synced fonts back on.")) }
                again.formUnion(result.recheck.union(unreadable).union(failedCopies.intersection(replacements)))
            }
            guard model.sharedScan == scan else { return }
            if updateBaseline {
                let active = model.data.records.inPlace.union(model.data.records.temporary.keys)
                model.scanner.acceptedSharedFiles(new, active: active, pending: model.deferredReplacements)
            }
            await model.restoreSharedFonts(new, root: root, scan: scan, gone: confirmed)
            if !again.isEmpty { model.recheckSharedFiles(again, root: root, at: model.sharedWait.nextCheck(excluding: confirmed) ?? .now + .seconds(15)) }
            else {
                model.sharedRecheck?.cancel()
                model.sharedRecheck = nil
            }
        }
    }

    private func applySharedReplacement(_ wishes: [String: UnsettledEntry]) async -> Set<String> {
        let paths = Set(wishes.keys), records = data.records
        guard paths.count == 1, paths.isDisjoint(with: records.unsettled.keys), records.pendingOffice == nil else { return paths }
        var copy = records
        for (path, entry) in wishes { copy.unsettled[path] = entry }
        // A restart must check open apps again before replacing a font.
        var result = await engine.settle(paths, records: copy)
        guard data.records == records else { return paths }
        result.records.unsettled = records.unsettled
        if result.records != records { data.records = result.records }
        return result.failed
    }

    private func recheckSharedFiles(_ paths: Set<String>, root: String, at deadline: SuspendingClock.Instant) {
        sharedRecheck?.cancel()
        sharedRecheck = Task { [weak self] in
            try? await Task.sleep(until: deadline, clock: .suspending)
            guard !Task.isCancelled, let self, data.fontLibrary?.path == root else { return }
            sharedRecheck = nil
            rescan(changes: paths)
        }
    }

    func pollSync(activated: Bool) {
        syncPoll?.cancel()
        guard syncOn, NSApp.isActive, let service = sync.service else { return }
        syncPoll = Task { [weak self] in
            var returning = activated
            while !Task.isCancelled {
                if !returning {
                    do { try await Task.sleep(for: .seconds(10)) } catch { return }
                }
                guard !Task.isCancelled, let self, syncOn, NSApp.isActive else { return }
                retryPreviews()
                let overdue = returning && lastSyncCheck.map { $0.duration(to: .now) > .seconds(10) } != false
                returning = false
                guard !syncBusy else { continue }
                if !overdue {
                    guard await service.filesChanged() else { continue }
                }
                guard !Task.isCancelled, syncOn, NSApp.isActive, !syncBusy else { continue }
                await runSync(.exchange, quiet: true)
            }
        }
    }

    func removeMac(_ mac: LibrarySync.Mac) async {
        let revision = syncOptions.windowRevision
        guard syncOn, syncStatus == .on, let root = sharedRoot else { return }
        let idle = await sync.waitForFontWork { self.followingActiveOnly && self.syncOptions.windowRevision == revision }
        guard canAskAboutSync(revision) else { return }
        await sync.waitForExchange()
        guard !Task.isCancelled, syncOn, sharedRoot == root, canAskAboutSync(revision) else { return }
        guard idle, canStartSync else {
            if isWorking { showToast(String(localized: "Cicero is still changing fonts. Try again when it’s done.")) }
            return
        }
        await runSync(.exchange)
        guard let current = await removalTarget(mac, root: root), canAskAboutSync(revision) else { return }
        await confirmRemoval(current, root: root)
    }

    private func removalTarget(_ mac: LibrarySync.Mac, root: String) async -> LibrarySync.Mac? {
        let idle = await sync.waitForFontWork { self.isWorking || self.job != nil || self.syncBusy }
        guard !Task.isCancelled, !sync.removing, !sync.removalNotice else { return nil }
        guard syncOn, sharedRoot == root else {
            showToast(String(localized: "The list of Macs changed. Check it and try again."))
            return nil
        }
        if isWorking {
            showToast(String(localized: "Cicero is still changing fonts. Try again when it’s done."))
            return nil
        }
        guard idle, canStartSync, syncStatus == .on, !sync.retry, !sync.blocked else {
            showToast(String(localized: "Cicero couldn’t sync your latest changes. Wait for sync to finish and try again."))
            return nil
        }
        guard let current = sync.macs.first(where: { $0.device == mac.device }) else {
            showToast(String(localized: "The list of Macs changed. Check it and try again."))
            return nil
        }
        return current
    }

    private func confirmRemoval(_ mac: LibrarySync.Mac, root: String) async {
        guard let service = sync.service else { return }
        let access: String
        if ActivationEngine.cloudService(ofPath: root) == .iCloudDrive {
            access = String(localized: "To cut its access to the files, sign it out of iCloud too.")
        } else if let provider = SyncPlace.providerName(for: root) {
            access = String(localized: "To cut its access to the files, sign it out of \(provider) too.")
        } else {
            access = String(localized: "To cut its access to the files, stop sharing this folder with it.")
        }
        let alert = NSAlert()
        alert.messageText = String(localized: "Remove “\(mac.name)” from sync?")
        alert.informativeText = String(localized: "Your fonts, tags and notes stay. If \(mac.name) opens Cicero again, fonts that are on there stay on, and it has to join again. \(access)")
        alert.addButton(withTitle: String(localized: "Cancel")).keyEquivalent = "\u{1b}"
        alert.addButton(withTitle: String(localized: "Remove")).hasDestructiveAction = true
        let answer = syncOptions.click.confirm { alert.runModal() }
        guard answer == .alertSecondButtonReturn else { return }
        guard let current = await removalTarget(mac, root: root), sync.service === service else { return }
        sync.busy = true
        let removed = await service.removeMac(current.id, root: root)
        sync.busy = false
        if !removed { showToast(String(localized: "Couldn’t remove “\(mac.name)” from sync. Check the shared folder and try again.")) }
        await runSync(.exchange)
    }

    var removalMessage: String {
        let count = sync.missingOnRemoval
        if count == 0 { return String(localized: "This Mac was removed from sync. Fonts that are on stay on. The others stay in the shared library.") }
        if count == 1 { return String(localized: "This Mac was removed from sync. 1 font couldn’t be kept because its file is gone.") }
        return String(localized: "This Mac was removed from sync. \(count.plain) fonts couldn’t be kept because their files are gone.")
    }

    func scheduleRemoval(retry: Bool = false) {
        if !sync.removing { sync.beginRemoval() }
        sync.status = .problem(.removed)
        stopWaitingForLibrary()
        syncOptions.sharing?.cancel()
        if syncOptions.transferringShare { cancelTransfer() }
        cancelSharedDownload()
        watchSync()
        guard officeAvailable, enqueue({ await $0.completeRemoval(retry: retry) }) else {
            sync.status = .problem(.cantWrite)
            return
        }
    }

    func completeRemoval(retry: Bool = false) async {
        guard sync.removing else { return }
        defer {
            if sync.removing {
                sync.status = .problem(.cantWrite)
                if data.departure != nil { rescan(check: true) }
            }
        }
        guard officeAvailable, let root = await sync.service?.prepareRemoval() else { return }
        let current = data
        guard let staged = try? await engine.beginDeparture(current, from: root),
              current.records == data.records, current.fontLibraryPath == data.fontLibraryPath,
              current.pendingShare == data.pendingShare, officeAvailable else { return }
        data.applyRemoval(staged)
        guard await saveSync() else { return }
        let saved = data
        let next: UserData
        do {
            next = try await engine.detaching(saved, from: root, retry: retry) { [self] plan in
                guard saved.records == data.records, saved.fontLibraryPath == data.fontLibraryPath,
                      saved.departure == data.departure, officeAvailable else { return false }
                data.departure = plan
                return await saveSync()
            }
        }
        catch let incomplete as LibraryDeparture.Incomplete { next = incomplete.data }
        catch { return }
        guard saved.records == data.records, saved.fontLibraryPath == data.fontLibraryPath,
              officeAvailable else { return }
        appSets.relocate(data.departure, to: next.records)
        data.applyRemoval(next)
        guard await saveSync(), next.departure?.finished == true, await sync.finishRemoval(root, missing: next.departure?.missing ?? 0, released: next.departure?.released) else { return }
        data.departure = nil
        engine.clearTemporaryCopies(data)
        UserDefaults.standard.removeObject(forKey: "sync.hasRecord")
        UserDefaults.standard.removeObject(forKey: "sync.lastExchange")
        if let offer = next.departure?.offer {
            let support = locations.support
            Task.detached { offer.forgetCache(in: support) }
        }
        await loadDecisions()
        watchSync()
        rescan(check: true)
        showToast(removalMessage)
    }

    func stopCheckingUploads() {
        uploadRetry?.cancel()
        uploadRetry = nil
        uploadTask?.cancel()
        uploadTask = nil
        uploadChecks = nil
        checkUploadsAgain = false
        uploadWarning = nil
    }

    private func retryUploads(after delay: Duration, exchange: Bool) {
        uploadRetry = Task(priority: .utility) { [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            guard !Task.isCancelled else { return }
            self?.checkUploads(exchange: exchange)
        }
    }

    private func checkUploads(exchange: Bool = true) {
        guard syncOn, !sharedPaused || uploadChecks != nil, !sync.removing, let root = data.fontLibrary?.path,
              ActivationEngine.cloudService(ofPath: resolvedLibrary ?? root) != nil else { return }
        guard uploadTask == nil else {
            checkUploadsAgain = true
            return
        }
        uploadRetry?.cancel()
        uploadRetry = nil
        let first = uploadChecks == nil
        let checks = uploadChecks ?? FontUploads(root: root, providerPath: resolvedLibrary ?? root)
        uploadChecks = checks
        uploadTask = Task(priority: .utility) { [weak self] in
            defer { if self?.uploadChecks === checks { self?.uploadTask = nil } }
            if first {
                do { try await Task.sleep(for: .seconds(30)) } catch { return }
            }
            var exchanged = exchange
            while !Task.isCancelled {
                guard let self, syncOn, !sync.removing, data.fontLibrary?.path == root else { return }
                guard !sharedPaused, scannedShared, library.unavailableFolders[WatchedFolder.fontLibraryID] == nil else {
                    return retryUploads(after: .seconds(30), exchange: exchanged || checkUploadsAgain)
                }
                exchanged = exchanged || checkUploadsAgain
                checkUploadsAgain = false
                let scan = sharedScan
                let result = await checks.inspect(library, exchange: exchanged)
                guard !Task.isCancelled, uploadChecks === checks, syncOn else { return }
                guard let result else { return retryUploads(after: .seconds(30), exchange: exchanged || checkUploadsAgain) }
                if scan != sharedScan || checkUploadsAgain { continue }
                if uploadWarning != result.message { uploadWarning = result.message }
                if let delay = result.retry { retryUploads(after: delay, exchange: false) }
                return
            }
        }
    }

    func watchSync() {
        pollSync(activated: false)
        let root = syncOn ? data.fontLibrary?.path : nil
        let defaults = UserDefaults.standard
        if let old = defaults.string(forKey: "sync.downloadRoot"), old != root {
            sharedDownloads.stopped = false
        }
        defaults.set(root, forKey: "sync.downloadRoot")
        if !syncOn || sync.removing || recheckRoot != root { stopCheckingUploads() }
        if recheckRoot != root {
            sync.unmountedLibrary = nil
            scannedShared = false
            pendingDownload = nil
            cancelSharedDownload()
            unreadFonts = []
            heldFonts = []
            sharedFailure = nil
            sharedRecheck?.cancel()
            sharedRecheck = nil
            sharedScan &+= 1
            sharedWait = SharedFileWait()
            recheckRoot = root
            failedRegistrations.removeAll()
            deferredReplacements.removeAll()
        }
        syncWatcher = nil
        sharingCheck?.cancel()
        let changed = sharingPath != data.fontLibrary?.path
        sharingPath = data.fontLibrary?.path
        if changed || syncOn {
            sync.folderShared = nil
            sync.ownSyncFile = nil
        }
        resolvedLibrary = nil
        guard !sync.removing, officeAvailable, let url = data.fontLibrary?.url else { return }
        syncWatcher = FolderWatcher(syncFiles: true) { [weak self] _ in
            guard let self else { return }
            if syncOn { scheduleSync() } else { checkSharing() }
        }
        watchSyncDirectory(url)
    }

    func watchSyncDirectory(_ url: URL, resolvedPath: String? = nil) {
        let resolved = resolvedPath.map { URL(fileURLWithPath: $0, isDirectory: true) } ?? url.resolvingSymlinksInPath()
        resolvedLibrary = resolved.path
        checkSharing()
        syncWatcher?.watch([resolved.appendingPathComponent("Cicero Sync").path])
    }

    func checkSharing() {
        guard !sync.removing, !syncOn, let root = data.fontLibrary?.url else { return }
        sharingCheck?.cancel()
        sharingCheck = Task { [weak self, service = sync.service] in
            let own = await service?.ownFile(in: root)
            guard !Task.isCancelled else { return }
            self?.sync.ownSyncFile = own
            let shared = await Task.detached(priority: .utility) { SyncPlace.isShared(root, ownFile: own) }.value
            guard !Task.isCancelled, let self, !sync.removing, !syncOn, data.fontLibrary?.url == root else { return }
            sharingCheck = nil
            if sync.confirmSharing(shared) {
                updateProblems()
                if hasScanned { rescanQuietly() }
            }
        }
    }

    private var checkingPreviousLibrary: Bool {
        guard !syncOn, syncOpening != nil else { return false }
        if !sync.ready || sharingPath != data.fontLibrary?.path { return true }
        return sharingCheck != nil && UserDefaults.standard.bool(forKey: "sync.hasRecord")
    }

    func afterSharingCheck(_ action: @escaping @MainActor (AppModel) -> Void) {
        guard checkingPreviousLibrary else { return action(self) }
        let root = data.fontLibrary?.path
        Task {
            await waitForSharing()
            guard root == data.fontLibrary?.path else { return sharingChanged() }
            action(self)
        }
    }

    func waitForSharing() async {
        guard checkingPreviousLibrary else { return }
        await syncOpening?.value
        let deadline = ContinuousClock.now + .milliseconds(300)
        while sharingCheck != nil, !Task.isCancelled, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(15))
        }
    }

    func sharingChanged() {
        showToast(String(localized: "The library’s sharing status changed. Try again."))
    }

    func sharingStillMatches(_ expected: String?) async -> Bool {
        guard !sync.removing else { return false }
        if let expected { return data.fontLibrary?.path == expected }
        guard let root = data.fontLibrary?.url else { return true }
        await waitForSharing()
        guard sharedRoot == nil, root == data.fontLibrary?.url else { return false }
        let own = ownSyncFile
        let shared = await Task.detached { SyncPlace.isShared(root, ownFile: own) }.value
        if shared { checkSharing() }
        return !shared && expected == sharedRoot && data.fontLibrary?.url == root
    }

    func resumeSync() {
        if sync.blocked && canSendSync { scheduleSync() }
    }

    private func checkForSyncChanges() {
        guard syncOn, sync.ready else { return }
        syncCheck?.cancel()
        let start = ContinuousClock.now
        syncCheck = Task { [weak self] in
            await self?.sync.checkForChanges(waitUntil: { seconds in
                try await Task.sleep(until: start + .seconds(seconds), clock: .continuous)
            }) {
                Task { [weak self] in
                    guard let self, self.syncOn else { return }
                    await self.runSync(.exchange, quiet: true)
                }
            }
        }
    }

    func scheduleSync() {
        guard !sync.removing else { return }
        guard sync.ready, syncDelay == nil else { return }
        syncDelay = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard let self, !Task.isCancelled else { return }
            syncDelay = nil
            await runSync(.exchange, quiet: true)
        }
    }

    var canSendSync: Bool { syncReady && job == nil }

    var canApplySync: Bool {
        canSendSync && editingSmartSet == nil && editingApps == nil && editingCharacterSet == nil && textPrompt == nil && syncEditors.isEmpty
    }

    func runSync(_ action: SyncFlow.Action, quiet: Bool = false, settingsRevision: Int? = nil, omitting: [String: Data] = [:]) async {
        guard !sync.removing else { return }
        if quiet && (syncOptions.working != nil || syncOptions.preparingShare) {
            scheduleSync()
            return
        }
        let revision = waitingForLibrary == nil ? settingsRevision ?? syncOptions.windowRevision : nil
        if syncOpening == nil {
            guard syncReady else { return }
            switch action {
            case .start, .join: break
            default: return
            }
            openSync(modified: nil, whole: store.hasSavedData)
            await syncOpening?.value
        }
        if case .join(let root, _) = action, !syncOn {
            guard await prepareJoinShare(in: root, settingsRevision: revision) else {
                if waitingForLibrary != nil { stopWaitingForLibrary() }
                return
            }
        }
        let former = data.fontLibrary?.path
        let wasOn = syncOn, previous = syncStatus
        await sync.run(action, on: self, quiet: quiet, omitting: omitting)
        if !quiet, sync.question != nil, let revision, revision != syncOptions.windowRevision {
            showToast(String(localized: "Open Preferences → Sync to continue."))
        }
        if syncStatus != .on { sharedWait = SharedFileWait() }
        else if previous != .on, wasOn { rescanQuietly() }
        await loadDecisions()
        if hasActiveChanges && syncStatus == .on { followActive() }
        if action != .exchange, sync.question == nil { discardShareOffer() }
        if sync.removing { scheduleRemoval() }
        else if wasOn && !syncOn { data.pendingShare = nil }
        if syncOn, let service = sync.service, let root = data.fontLibrary?.url, let copies = await service.released {
            await enqueued { model in
                guard model.syncOn, !model.sync.removing, model.data.fontLibrary?.url == root,
                      await service.released == copies else { return }
                let records = model.data.records
                let (next, waiting) = await model.engine.reclaim(copies, in: root, records: records)
                guard model.syncOn, !model.sync.removing, model.data.fontLibrary?.url == root, model.data.records == records else { return }
                if next != records {
                    model.data.records = next
                    model.rescanQuietly()
                }
                if waiting != copies, await model.saveSync() { await service.reclaimed(copies, waiting: waiting, root: root.path) }
            }
        }
        if syncOn { resumeShare() }
        if action == .exchange, syncOn, !syncBusy, !sync.retry, !sync.blocked, syncStatus == .on {
            lastSyncCheck = .now
            checkUploads()
        }
        if wasOn != syncOn || syncOn && former != data.fontLibrary?.path {
            watchSync()
            if syncOn || former != data.fontLibrary?.path { rescanQuietly() }
            updateProblems()
        }
        if syncOn { UserDefaults.standard.set(true, forKey: "sync.hasRecord") }
        UserDefaults.standard.set(sync.lastExchange, forKey: "sync.lastExchange")
        if !sync.removing, previous != syncStatus, let message = syncMessage { showToast(message) }
        if sync.retry { scheduleSync() }
    }

    nonisolated static func localApp(_ id: String, _ name: String) -> String {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)?.path ?? SyncSession.usualAppPath(bundleID: id, name: name)
    }

    func receiveSync(_ incoming: UserData, revision: Int) async -> Bool {
        var applied = false
        let waiting = waitingForLibrary
        let former = data.fontLibrary?.url
        let switching = sync.joining != nil && sync.joining?.path != former?.path
        let keepFormer = await Task.detached {
            guard switching, let former else { return false }
            return !FileManager.default.fileExists(atPath: former.path) || ActivationEngine.hasFontFiles(in: former)
        }.value
        guard !Task.isCancelled else { return false }
        await enqueued { model in
            guard model.waitingForLibrary == waiting, model.data.fontLibrary?.url == former else { return }
            guard model.canApplySync, model.sync.canReceive(into: model.data, revision: revision) else { return }
            var changed = model.data
            if let target = model.sync.joining {
                if let former, switching {
                    let active = changed.records.inPlace.union(changed.records.temporary.keys)
                    changed.keepFontLibraryAsLocation(hasFonts: keepFormer || active.contains { $0.hasPrefix(former.path + "/") })
                }
                let offer = model.syncOptions.offer
                changed.shareLocation = changed.folders.first { $0.path == (offer?.former ?? former?.path) }?.id
                changed.pendingShare = offer?.root.path == target.path && offer?.approved == true ? offer : nil
                changed.fontLibraryPath = target.path
                changed.takeBackFontLibrary()
                changed.installsIntoFontLibrary = true
            }
            changed.takeSyncedFields(from: incoming)
            model.data = changed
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
        guard !Task.isCancelled else { return false }
        await runSync(.replace)
        return syncStatus == .off
    }
}

extension AppModel {
    var syncMessage: String? {
        guard case .problem(let problem) = syncStatus else { return nil }
        return syncMessage(for: problem)
    }

    func syncMessage(for problem: LibrarySync.Problem) -> String {
        switch problem {
        case .folderMissing: return String(localized: "Can’t find Cicero’s Library. Reconnect its disk or choose its folder.")
        case .otherLibrary:
            return sync.groups.count > 1 ? String(localized: "This folder contains several libraries. Choose one to join or choose another folder.") : String(localized: "This is a different library. Choose the folder that contains your shared library.")
        case .noAccess: return String(localized: "Can’t read Cicero’s Library. Allow access in System Settings → Privacy & Security → Files and Folders.")
        case .cantWrite: return String(localized: "Couldn’t save changes to Cicero’s Library. Check the free space and your access, then try again.")
        case .newerVersion: return String(localized: "Another Mac uses a newer version of Cicero. Update Cicero here to keep syncing.")
        case .removed: return String(localized: "This Mac was removed from sync.")
        case .needsJoin: return String(localized: "This Mac needs to join Cicero’s Library again.")
        case .notDownloaded: return String(localized: "Some sync files aren’t on this Mac yet. Check that your cloud service is running, then try again.")
        case .damagedFile: return String(localized: "A sync file is damaged. Open Cicero on your other Mac to repair it.")
        case .largeDeletion: return String(localized: "Sync paused. Review the deletions in Preferences → Sync.")
        }
    }

    func retrySync() async {
        await runSync(!syncOn || syncStatus == .problem(.needsJoin) ? .start : .exchange)
    }
}
