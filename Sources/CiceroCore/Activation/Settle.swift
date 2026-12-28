import CoreText
import Foundation

enum SettleFileAction: Equatable, Sendable {
    case stageCopy(source: String, destination: String)
    case moveCopyIn(staged: String, destination: String)
    case holdCopy(path: String, holding: String)
    case removeCopy(path: String)
    case recoverCopy(path: String, destination: String)
    case restoreCopy(holding: String, path: String)
}

struct SettleHookAbort: Error, Sendable {}

public struct SettleResult: Equatable, Sendable {
    public var records: ActivationRecords
    public var confirmedOn: Set<String>
    public var confirmedOff: Set<String>
    public var failed: Set<String>
    var skipped = Set<String>()
    public var message: String

    public func restoreNote(wanted: Set<String>, fallback: String) -> String {
        if message.isEmpty && (!failed.isEmpty || !wanted.isSubset(of: confirmedOn)) { return fallback }
        return message
    }

    public init(records: ActivationRecords, confirmedOn: Set<String> = [], confirmedOff: Set<String> = [],
                failed: Set<String> = [], message: String = "") {
        self.records = records
        self.confirmedOn = confirmedOn
        self.confirmedOff = confirmedOff
        self.failed = failed
        self.message = message
    }
}

extension ActivationEngine {
    static func runFileHook(_ hook: (@Sendable (SettleFileAction, Bool) throws -> Void)?, _ action: SettleFileAction, after: Bool) throws {
        guard let hook else { return }
        do { try hook(action, after) } catch { throw SettleHookAbort() }
    }

    @concurrent
    public func settle(_ sources: Set<String>? = nil, records: ActivationRecords,
                       progress: (@Sendable (Int, Int) -> Void)? = nil) async -> SettleResult {
        let requested = sources ?? Set(records.unsettled.keys)
        var remaining = Dictionary(uniqueKeysWithValues: requested.compactMap { p in records.unsettled[p].map { (p, $0) } })
        var expanded = true
        while expanded {
            expanded = false
            for entry in remaining.values {
                for dep in entry.after where remaining[dep] == nil {
                    if let depEntry = records.unsettled[dep] { remaining[dep] = depEntry; expanded = true }
                }
            }
        }
        guard !remaining.isEmpty else {
            progress?(0, 0)
            return SettleResult(records: records)
        }
        var fallback = Set<String>(), reason = ""
        let processedKeys = Set(remaining.keys), total = remaining.count
        var done = 0
        progress?(0, total)
        var updated = records, confirmedOn = Set<String>(), confirmedOff = Set<String>(), failed = Set<String>()
        var skipped = Set<String>(), waiting = Set<String>()
        var newlyActivated = Set<String>(), aborted = false

        do {
            while !remaining.isEmpty {
                let dropped = remaining.filter { (_, entry) in
                    entry.after.contains { dep in !confirmedOn.contains(dep) && !(remaining[dep]?.wantOn == true) }
                }.keys
                if !dropped.isEmpty {
                    skipped.formUnion(dropped)
                    for path in dropped { remaining.removeValue(forKey: path); failed.insert(path); done += 1 }
                    progress?(done, total)
                    continue
                }
                let readyKeys = remaining.keys.filter { remaining[$0]!.after.allSatisfy(confirmedOn.contains) }.sorted()
                if readyKeys.isEmpty {
                    failed.formUnion(remaining.keys)
                    done += remaining.count
                    remaining.removeAll()
                    progress?(done, total)
                    break
                }
                var waveOn: [(path: String, entry: UnsettledEntry)] = []
                var waveOff: [(path: String, entry: UnsettledEntry)] = []
                for key in readyKeys {
                    if let entry = remaining.removeValue(forKey: key) {
                        if entry.wantOn { waveOn.append((key, entry)) } else { waveOff.append((key, entry)) }
                    }
                }
                if !waveOn.isEmpty {
                    let targets = Set(records.unsettled.values.flatMap(\.after))
                    let alreadyOn = Set(waveOn.compactMap { item -> String? in
                        guard targets.contains(item.path) else { return nil }
                        let path = updated.office[item.path]?.path ?? item.path
                        return registrar.isActive(Self.url(path), scope: .persistent) ? item.path : nil
                    })
                    let beforeOn = confirmedOn
                    try await settleOn(waveOn, records: &updated, confirmedOn: &confirmedOn, failed: &failed, fallback: &fallback, reason: &reason)
                    let promoted = waveOn.map(\.path).filter { confirmedOn.contains($0) && updated.temporary[$0] != nil }
                    let stuck = await endSessionRegistrations(for: promoted, records: &updated, failed: &failed)
                    confirmedOn.subtract(stuck)
                    // Releasing the session again after removing the new copy could leave the font off.
                    let undoCopies = stuck.compactMap { path -> RemovedOfficeItem? in
                        guard records.office[path] == nil, let copy = updated.office[path] else { return nil }
                        return RemovedOfficeItem(source: path, copy: copy, wasOn: true, replacing: false)
                    }
                    for outcome in try await removeOfficeBatch(undoCopies) where outcome.removed {
                        let path = outcome.item.source
                        updated.office[path] = nil
                        if !records.inPlace.contains(path) { updated.inPlace.remove(path) }
                    }
                    newlyActivated.formUnion(confirmedOn.subtracting(beforeOn).subtracting(alreadyOn))
                    done += waveOn.count
                    progress?(done, total)
                }
                if !waveOff.isEmpty {
                    let beforeFailed = failed
                    waiting.formUnion(try await settleOff(waveOff, records: &updated, confirmedOff: &confirmedOff, failed: &failed))
                    let newlyFailedOff = failed.subtracting(beforeFailed)
                    var takeBack = Set<String>()
                    for item in waveOff where newlyFailedOff.contains(item.path) && !item.entry.after.isEmpty {
                        if !item.entry.handoff {
                            for dep in item.entry.after where newlyActivated.contains(dep) { takeBack.insert(dep) }
                        }
                    }
                    for path in confirmedOff { takeBack.subtract(records.unsettled[path]?.after ?? []) }
                    if !takeBack.isEmpty {
                        var rolledOff = Set<String>(), rolledFailed = Set<String>()
                        try await settleOff(takeBack.sorted().map { ($0, UnsettledEntry(wantOn: false)) },
                                            records: &updated, confirmedOff: &rolledOff, failed: &rolledFailed)
                        for path in rolledOff {
                            confirmedOn.remove(path)
                            newlyActivated.remove(path)
                            failed.insert(path)
                        }
                        failed.formUnion(rolledFailed)
                        confirmedOn.subtract(rolledFailed)
                    }
                    done += waveOff.count
                    progress?(done, total)
                }
            }
        } catch {
            aborted = true
        }

        if !aborted {
            var prior: [String: (TemporaryRecord, UnsettledEntry)] = [:]
            for path in failed {
                if let session = records.temporary[path], let entry = records.unsettled[path], entry.wantOn {
                    prior[path] = (session, entry)
                }
            }
            await restoreSessions(prior, records: &updated)
            for key in processedKeys {
                guard var entry = records.unsettled[key] else { continue }
                if waiting.contains(key) || (failed.contains(key) && entry.refresh == true && !entry.retry) {
                    entry.retry = true
                    updated.unsettled[key] = entry
                } else if failed.contains(key), !entry.wantOn, !entry.retry, entry.after.isEmpty, isInsideFontsFolder(key),
                   records.temporary[key] == nil, !registrar.isActive(Self.url(key), scope: .session),
                   !registrar.isActive(Self.url(key), scope: .persistent), Self.matchesUnsettledSource(key, entry: entry) {
                    entry.retry = true
                    updated.unsettled[key] = entry
                } else { updated.unsettled[key] = nil }
            }
        }
        let message: String
        if !failed.isEmpty {
            let anyOn = processedKeys.contains { records.unsettled[$0]?.wantOn == true }
            let anyOff = processedKeys.contains { records.unsettled[$0]?.wantOn == false }
            message = anyOn && !anyOff ? Self.message("Activated", "activate", succeeded: confirmedOn.count, failed: failed.count)
                : anyOff && !anyOn ? Self.message("Deactivated", "deactivate", succeeded: confirmedOff.count, failed: failed.count)
                : Self.message("Updated", "update", succeeded: confirmedOn.count + confirmedOff.count, failed: failed.count)
        } else {
            message = ""
        }
        (registrar as? CoreTextRegistrar)?.confirmed(on: confirmedOn, off: confirmedOff)
        var result = SettleResult(records: updated, confirmedOn: confirmedOn, confirmedOff: confirmedOff,
                                  failed: failed, message: message)
        fallback.formIntersection(confirmedOn)
        if !fallback.isEmpty {
            let names = FontNames.describe(FontNames.fonts(inFiles: Array(fallback))) ?? String(localized: "Some fonts")
            let note = String(localized: "Activated \(names), but Cicero couldn’t make a copy for Microsoft Office.")
            result.message = [message, note, reason].filter { !$0.isEmpty }.joined(separator: " ")
        }
        result.skipped = skipped
        return result
    }

    @concurrent
    public func reconcileLate(_ paths: Set<String>, records: ActivationRecords, activeInFonts: Set<String> = []) async -> Set<String> {
        guard !paths.isEmpty else { return [] }
        var wantedPersistent = Set(records.inPlace.filter { records.office[$0] == nil })
        for (source, copy) in records.office where records.inPlace.contains(source) { wantedPersistent.insert(copy.path) }
        for (source, entry) in records.unsettled where entry.wantOn {
            wantedPersistent.insert(source)
            if let copy = records.office[source] { wantedPersistent.insert(copy.path) }
        }
        let timedOut = (registrar as? CoreTextRegistrar)?.finishWaiting(paths, fallback: activeInFonts) ?? activeInFonts.intersection(paths)
        let endingOff = notedToEndOff(paths).filter { records.temporary[$0] == nil && !wantedPersistent.contains($0) }
        let pendingOff = await pendingTurnOffs(paths)
        let owned = Set(records.office.values.map(\.path))
        wantedPersistent.formUnion(timedOut.filter { isInsideFontsFolder($0) && !owned.contains($0) && records.unsettled[$0] == nil && records.temporary[$0] == nil })
        wantedPersistent.subtract(pendingOff)
        let missing = paths.intersection(wantedPersistent).filter { !registrar.isActive(Self.url($0), scope: .persistent) && Self.exists($0) }
        var failed = await registerAndConfirm(Array(missing), scope: .persistent)
        // A late permanent registration may be hidden by a newer session. Unregister only the permanent scope.
        let unwanted = paths.subtracting(wantedPersistent).subtracting(pendingOff.subtracting(endingOff)).filter { registrar.isActive(Self.url($0)) }
        let disable = unwanted.filter {
            // A muted session registration can hide that macOS has the file on for good.
            endingOff.contains($0) || isInsideFontsFolder($0) && records.temporary[$0] == nil && !registrar.isActive(Self.url($0), scope: .session)
        }
        let unregister = unwanted.filter { !isInsideFontsFolder($0) }
        if !disable.isEmpty { failed.formUnion(await registrar.setEnabled(disable.map(Self.url), false)) }
        if !unregister.isEmpty { failed.formUnion(await registrar.unregister(unregister.map(Self.url), scope: .persistent)) }
        failed.formUnion(unwanted.filter { registrar.isActive(Self.url($0), scope: .persistent) || endingOff.contains($0) && registrar.isActive(Self.url($0)) })
        dropNotesOfOff(endingOff.subtracting(failed))
        return failed
    }

    @concurrent
    func latePromotions(_ paths: Set<String>) async -> [String: UnsettledEntry] {
        let disabled = listedOff(paths.filter(isInsideFontsFolder).sorted()).union(await pendingTurnOffs(paths))
        var wishes: [String: UnsettledEntry] = [:]
        for path in paths where !disabled.contains(path) && registrar.isActive(Self.url(path), scope: .session) {
            var entry = UnsettledEntry.capture(path, wantOn: true)
            guard Self.matchesUnsettledSource(path, entry: entry) else { continue }
            entry.useCopy = false
            entry.latePromotion = true
            wishes[path] = entry
        }
        return wishes
    }

    static func matchesUnsettledSource(_ path: String, entry: UnsettledEntry, offlineCopy: OfficeCopy? = nil, in folder: URL? = nil) -> Bool {
        var info = stat()
        guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return false }
        if Reachability.dataless(path, flags: info.st_flags) {
            guard let folder, offlineCopy?.canActivateOffline(path, in: folder) == true else { return false }
        }
        guard entry.inode == UInt64(info.st_ino), entry.size != nil, entry.modified != nil else { return false }
        if let size = entry.size, Int64(info.st_size) != size { return false }
        if let modified = entry.modified {
            let current = Int64(info.st_mtimespec.tv_sec) &* 1_000_000_000 &+ Int64(info.st_mtimespec.tv_nsec)
            if current != modified { return false }
        }
        if let volumeUUID = entry.volumeUUID {
            let current = try? URL(fileURLWithPath: path, isDirectory: false).resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString
            if current != volumeUUID { return false }
        }
        return true
    }

    private func endSessionRegistrations(for paths: [String], records: inout ActivationRecords, failed: inout Set<String>) async -> Set<String> {
        let sessionPaths = paths.filter { records.temporary[$0] != nil }
        let stuck = sessionPaths.isEmpty ? Set<String>() : await registrar.unregister(sessionPaths.map(Self.url), scope: .session)
        for path in sessionPaths where !stuck.contains(path) { records.temporary[path] = nil }
        failed.formUnion(stuck)
        return stuck
    }

    private func registerOriginals(_ paths: [String], records: inout ActivationRecords) async -> Set<String> {
        let promoting: Set<String> = records.temporary.isEmpty ? [] : Set(paths.filter { records.temporary[$0] != nil })
        var failed = await registerAndConfirm(paths, scope: .persistent, originals: true, promoting: promoting)
        let accepted = promoting.subtracting(failed)
        guard !accepted.isEmpty else { return failed }
        let retained = await endSessionRegistrations(for: Array(accepted), records: &records, failed: &failed)
        var rollback = retained
        var retry: [String] = []
        for path in accepted where !retained.contains(path) {
            guard let entry = records.unsettled[path], Self.matchesUnsettledSource(path, entry: entry) else {
                rollback.insert(path)
                failed.insert(path)
                continue
            }
            if !registrar.isActive(Self.url(path), scope: .persistent) { retry.append(path) }
        }
        if !rollback.isEmpty {
            let stuck = await registrar.unregister(rollback.map(Self.url), scope: .persistent)
            records.inPlace.formUnion(stuck.intersection(retained))
        }
        if !retry.isEmpty { failed.formUnion(await registerAndConfirm(retry, scope: .persistent)) }
        return failed
    }

    func restoreSessions(_ prior: [String: (TemporaryRecord, UnsettledEntry)], records: inout ActivationRecords) async {
        let eligible = prior.filter { path, previous in
            records.temporary[path] == nil && !records.inPlace.contains(path) && Self.matchesUnsettledSource(path, entry: previous.1)
        }
        guard !eligible.isEmpty else { return }
        // An accepted registration can still be invisible when confirmation times out. Cancel it before a session can hide it.
        let fonts = eligible.keys.filter(isInsideFontsFolder)
        let originals = eligible.keys.filter { !isInsideFontsFolder($0) }
        var refused = originals.isEmpty ? Set<String>() : await registrar.unregister(originals.map(Self.url), scope: .persistent)
        if !fonts.isEmpty { refused.formUnion(await registrar.setEnabled(fonts.map(Self.url), false)) }
        let restore = eligible.filter { path, previous in
            !refused.contains(path) && Self.matchesUnsettledSource(path, entry: previous.1)
        }
        let missing = await registerAndConfirm(Array(restore.keys), scope: .session)
        for (path, previous) in restore where !missing.contains(path) { records.temporary[path] = previous.0 }
        verifyDisabledSessions(Array(restore.keys), records: &records)
    }

    private static func missingTrashSource(_ path: String, entry: UnsettledEntry) -> Bool {
        guard entry.trashRollback == true, let volume = entry.volumeUUID, diskIsThere(path), isAbsent(path) else { return false }
        var folder = url(path).deletingLastPathComponent()
        while folder.path != "/", isAbsent(folder.path) { folder.deleteLastPathComponent() }
        return OfficeCopy.volumeUUID(for: folder.path) == volume
    }

    private func settleOn(_ items: [(path: String, entry: UnsettledEntry)], records: inout ActivationRecords,
                          confirmedOn: inout Set<String>, failed: inout Set<String>, fallback: inout Set<String>, reason: inout String) async throws {
        var fontsFolder: [(path: String, entry: UnsettledEntry)] = [], wantOffice: [(path: String, entry: UnsettledEntry)] = [], wantInPlace: [(path: String, entry: UnsettledEntry)] = []
        for item in items {
            if item.entry.latePromotion == true {
                let path = item.path
                guard Self.matchesUnsettledSource(path, entry: item.entry) else {
                    records.inPlace.remove(path)
                    failed.insert(path)
                    continue
                }
                if records.temporary[path] != nil {
                    let retained = await endSessionRegistrations(for: [path], records: &records, failed: &failed)
                    if !retained.isEmpty { continue }
                }
                if registrar.isActive(Self.url(path), scope: .persistent) { confirmedOn.insert(path) }
                else { records.inPlace.remove(path); failed.insert(path) }
                continue
            }
            if Self.missingTrashSource(item.path, entry: item.entry),
               records.office[item.path].map({ Self.diskIsThere($0.path) && Self.isAbsent($0.path) }) ?? true {
                records.inPlace.remove(item.path)
                records.office[item.path] = nil
                continue
            }
            let useCopy = item.entry.useCopy ?? (officeEnabled && installsIntoFontLibrary)
            guard Self.matchesUnsettledSource(item.path, entry: item.entry, offlineCopy: useCopy ? records.office[item.path] : nil, in: locations.userFonts) else {
                failed.insert(item.path)
                continue
            }
            if isInsideFontsFolder(item.path) {
                if records.temporary[item.path] == nil && registrar.isActive(Self.url(item.path), scope: .session) {
                    failed.insert(item.path)
                } else { fontsFolder.append(item) }
            } else if ((item.entry.useCopy ?? (officeEnabled && installsIntoFontLibrary)) && WatchedFolder.detectAppName(forPath: item.path) == nil) || records.office[item.path] != nil { wantOffice.append(item) }
            else { wantInPlace.append(item) }
        }
        if !fontsFolder.isEmpty {
            let paths = fontsFolder.map(\.path)
            if !(await cancelTurningOff(paths)) {
                failed.formUnion(paths)
                try await settleOn(wantInPlace + wantOffice, records: &records, confirmedOn: &confirmedOn, failed: &failed, fallback: &fallback, reason: &reason)
                return
            }
            let needEnable = paths.filter { !registrar.isActive(Self.url($0), scope: .persistent) }
            let wereListedOff = listedOff(needEnable)
            let stillOff = needEnable.isEmpty ? [] : await registrar.setEnabled(needEnable.map(Self.url), true)
            // macOS kept the session registration of a file that was on until quit and then turned off. Back since the file is on, it hides that the file is on for good.
            let resurfaced = wereListedOff.filter { records.temporary[$0] == nil && !stillOff.contains($0) && registrar.isActive(Self.url($0), scope: .session) }
            let leftover = resurfaced.subtracting(listedOff(resurfaced.sorted()))
            if !leftover.isEmpty { _ = await registrar.unregister(leftover.map(Self.url), scope: .session) }
            let sessions = paths.filter { records.temporary[$0] != nil }
            if !sessions.isEmpty {
                // A session can make a disabled file look active even when enabling failed.
                let refused = listedOff(sessions).union(stillOff).intersection(sessions)
                failed.formUnion(refused)
                let accepted = sessions.filter { !refused.contains($0) }
                let retained = await endSessionRegistrations(for: accepted, records: &records, failed: &failed)
                verifyDisabledSessions(Array(retained), records: &records)
                fontsFolder.removeAll { failed.contains($0.path) }
            }
            let stillNeed = fontsFolder.map(\.path).filter { !registrar.isActive(Self.url($0), scope: .persistent) }
            let stuck = await registerAndConfirm(stillNeed, scope: .persistent)
            for item in fontsFolder {
                if !stuck.contains(item.path), Self.matchesUnsettledSource(item.path, entry: item.entry) {
                    confirmedOn.insert(item.path)
                } else { failed.insert(item.path) }
            }
        }
        if !wantInPlace.isEmpty {
            let validated = wantInPlace.filter {
                if Self.matchesUnsettledSource($0.path, entry: $0.entry) { return true }
                failed.insert($0.path)
                return false
            }
            let refresh = validated.filter {
                $0.entry.refresh == true && !$0.entry.retry && registrar.isActive(Self.url($0.path), scope: .persistent)
            }
            if !refresh.isEmpty {
                _ = await registrar.unregister(refresh.map { Self.url($0.path) }, scope: .persistent)
                failed.formUnion(refresh.map(\.path).filter { registrar.isActive(Self.url($0), scope: .persistent) })
            }
            let ready = validated.filter { !failed.contains($0.path) }
            let toRegister = ready.map(\.path).filter { !registrar.isActive(Self.url($0), scope: .persistent) }
            let stuck = await registerOriginals(toRegister, records: &records)
            for item in ready {
                if !stuck.contains(item.path), Self.matchesUnsettledSource(item.path, entry: item.entry),
                   isOn(item.path) {
                    records.inPlace.insert(item.path); confirmedOn.insert(item.path)
                } else {
                    failed.insert(item.path)
                    if item.entry.refresh == true, !registrar.isActive(Self.url(item.path), scope: .persistent) {
                        records.inPlace.remove(item.path)
                    }
                }
            }
        }
        for useCopy in [false, true] {
            let group = wantOffice.filter { ($0.entry.useCopy ?? (officeEnabled && installsIntoFontLibrary)) == useCopy }
            guard !group.isEmpty else { continue }
            let originals = group.filter { !useCopy || WatchedFolder.detectAppName(forPath: $0.path) != nil }
            let stuck = await endSessionRegistrations(for: originals.map(\.path), records: &records, failed: &failed)
            let ready = group.filter { !stuck.contains($0.path) }
            guard !ready.isEmpty else { continue }
            var stagedRecords = records
            for item in ready {
                stagedRecords.inPlace.insert(item.path)
                if stagedRecords.temporary.removeValue(forKey: item.path) != nil {
                    stagedRecords.unsettled[item.path]?.allowInPlace = nil
                }
            }
            let officeResult = try await updateOfficeThrowing(useCopy, records: stagedRecords, only: Set(ready.map(\.path)), anyLocation: true) { _, _ in }
            let officeFailed = Set(officeResult.failed), userFonts = locations.userFonts
            let retry = ready.filter {
                $0.entry.allowInPlace == true && officeFailed.contains($0.path) && officeResult.records.office[$0.path] == nil
                    && records.office[$0.path] == nil
                    && Self.matchesUnsettledSource($0.path, entry: $0.entry)
            }
            if !retry.isEmpty, !Task.isCancelled {
                let refused = await registerOriginals(retry.map(\.path), records: &records)
                for item in retry where !refused.contains(item.path) && Self.matchesUnsettledSource(item.path, entry: item.entry) {
                    records.inPlace.insert(item.path)
                    confirmedOn.insert(item.path)
                    fallback.insert(item.path)
                    reason = officeResult.message
                }
            }
            for item in ready {
                let path = item.path, newCopy = officeResult.records.office[path]
                if fallback.contains(path) { continue }
                if useCopy && WatchedFolder.detectAppName(forPath: path) == nil {
                    if !officeFailed.contains(path), let copy = newCopy, copy.owns(copy.path, in: userFonts),
                       registrar.isActive(Self.url(copy.path), scope: .persistent), !registrar.isActive(Self.url(path), scope: .persistent),
                       Self.matchesUnsettledSource(path, entry: item.entry, offlineCopy: copy, in: userFonts) {
                        records.office[path] = copy; records.inPlace.insert(path); confirmedOn.insert(path)
                    } else {
                        if let copy = newCopy, copy.owns(copy.path, in: userFonts), registrar.isActive(Self.url(copy.path), scope: .persistent) {
                            records.office[path] = copy; records.inPlace.insert(path)
                        } else if newCopy == nil, let old = records.office[path], !old.owns(old.path, in: userFonts) { records.office[path] = nil }
                        failed.insert(path)
                    }
                } else if !officeFailed.contains(path), newCopy == nil, registrar.isActive(Self.url(path), scope: .persistent),
                          Self.matchesUnsettledSource(path, entry: item.entry) {
                    records.office[path] = nil; records.inPlace.insert(path); confirmedOn.insert(path)
                } else {
                    if let copy = newCopy { records.office[path] = copy }
                    failed.insert(path)
                }
            }
        }
    }

    @discardableResult
    private func settleOff(_ items: [(path: String, entry: UnsettledEntry)], records: inout ActivationRecords,
                           confirmedOff: inout Set<String>, failed: inout Set<String>) async throws -> Set<String> {
        var waiting = Set<String>()
        var fontsFolder: [String] = [], withOffice: [(source: String, copy: OfficeCopy, entry: UnsettledEntry)] = [], plain: [String] = []
        let (publishedOrphans, tempOrphans) = untrackedOfficeCopies(for: Set(items.map(\.path)), records: records)
        for item in items {
            if item.entry.retry, !isInsideFontsFolder(item.path) {
                guard Self.matchesUnsettledSource(item.path, entry: item.entry) else { continue }
                if registrar.isActive(Self.url(item.path), scope: .session) {
                    waiting.insert(item.path)
                    continue
                }
            }
            if item.entry.handoff {
                guard Self.matchesUnsettledSource(item.path, entry: item.entry),
                      !item.entry.after.isEmpty, item.entry.after.allSatisfy({ target in
                          guard let entry = records.unsettled[target], Self.matchesUnsettledSource(target, entry: entry),
                                registrar.isActive(Self.url(records.office[target]?.path ?? target), scope: .persistent) else { return false }
                          return Self.isIdenticalCopy(item.path, of: target)
                      }) else {
                    failed.insert(item.path)
                    continue
                }
            }
            let orphans = (publishedOrphans[item.path] ?? []) + (tempOrphans[item.path] ?? [])
            if isInsideFontsFolder(item.path) { fontsFolder.append(item.path) }
            else if let copy = records.office[item.path] {
                withOffice.append((item.path, copy, item.entry))
                for orphan in orphans { withOffice.append((item.path, orphan, item.entry)) }
            } else if !orphans.isEmpty {
                for orphan in orphans { withOffice.append((item.path, orphan, item.entry)) }
            } else { plain.append(item.path) }
        }
        if !fontsFolder.isEmpty {
            var active: [String] = []
            let disabled = registrar.offFontPaths()
            let prefix = locations.userFonts.path + "/"
            let aliases = LibraryScanner.linkedPaths(locations.userFonts.path).map { $0 + "/" }
            var unregistered: [String] = []
            for path in fontsFolder {
                if Self.isAbsent(path), !registrar.isActive(Self.url(path)) {
                    confirmedOff.insert(path)
                    continue
                }
                guard Self.exists(path), let entry = records.unsettled[path],
                      entry.wantOn || Self.matchesUnsettledSource(path, entry: entry) else { failed.insert(path); continue }
                // Turning a Fonts-folder file off permanently while a session registration is active would disable the session too.
                if records.temporary[path] != nil || registrar.isActive(Self.url(path), scope: .session) { failed.insert(path) }
                else if registrar.isActive(Self.url(path), scope: .persistent) { active.append(path) }
                else if isListedOff(path, in: disabled, prefix: prefix, aliases: aliases) { confirmedOff.insert(path) }
                else { unregistered.append(path) }
            }
            if !unregistered.isEmpty {
                let refused = await registerAndConfirm(unregistered, scope: .persistent)
                failed.formUnion(refused)
                active += unregistered.filter { !refused.contains($0) }
            }
            if !active.isEmpty {
                let stillOn = await registrar.setEnabled(active.map(Self.url), false)
                let off = registrar.offFontPaths()
                for path in active {
                    if !stillOn.contains(path), !isOn(path),
                       isListedOff(path, in: off, prefix: prefix, aliases: aliases) {
                        confirmedOff.insert(path)
                    } else { failed.insert(path) }
                }
            }
            dropNotesOfOff(confirmedOff.intersection(fontsFolder))
        }
        var toUnregister = plain
        if !withOffice.isEmpty {
            let userFonts = locations.userFonts
            var disableInPlace: [(source: String, copy: OfficeCopy)] = [], removeCopies: [RemovedOfficeItem] = [], unowned: [String] = []
            for (source, copy, entry) in withOffice {
                guard copy.owns(copy.path, in: userFonts) else {
                    if records.office[source]?.path == copy.path { records.office[source] = nil }
                    unowned.append(source); continue
                }
                let sourceUUID = OfficeCopy.volumeUUID(for: source)
                let sameVolume = sourceUUID != nil && entry.volumeUUID == sourceUUID && copy.sourceVolumeUUID == sourceUUID
                if SharedFontStamp(source) == nil || !sameVolume { disableInPlace.append((source, copy)) }
                else { removeCopies.append(RemovedOfficeItem(source: source, copy: copy, wasOn: registrar.isActive(Self.url(copy.path), scope: .persistent), replacing: false)) }
            }
            var checkOriginals = Set(unowned), copyFailed = Set<String>()
            if !disableInPlace.isEmpty {
                let activeCopies = disableInPlace.filter { registrar.isActive(Self.url($0.copy.path), scope: .persistent) }
                let stuck = activeCopies.isEmpty ? Set<String>() : await registrar.setEnabled(activeCopies.map { Self.url($0.copy.path) }, false)
                for (source, copy) in disableInPlace {
                    if stuck.contains(copy.path) || isOn(copy.path) { copyFailed.insert(source) }
                    else { checkOriginals.insert(source) }
                }
            }
            if !removeCopies.isEmpty {
                for outcome in try await removeOfficeBatch(removeCopies) {
                    let source = outcome.item.source
                    if outcome.removed {
                        if records.office[source]?.path == outcome.item.copy.path { records.office[source] = nil }
                        checkOriginals.insert(source)
                    } else { copyFailed.insert(source) }
                }
            }
            failed.formUnion(copyFailed)
            toUnregister.append(contentsOf: checkOriginals.subtracting(copyFailed).sorted())
        }
        if !toUnregister.isEmpty {
            // A session can hide a permanent registration until the session ends.
            let active = toUnregister.filter(isOn)
            let stuck = active.isEmpty ? Set<String>() : await registrar.unregister(active.map(Self.url), scope: .persistent)
            let sessions = records.temporary.isEmpty ? Set<String>() : await endSessionRegistrations(for: toUnregister, records: &records, failed: &failed)
            for path in toUnregister {
                if stuck.contains(path) || sessions.contains(path) {
                    if records.unsettled[path]?.retry == true, registrar.isActive(Self.url(path), scope: .persistent) {
                        records.inPlace.insert(path)
                    }
                    failed.insert(path)
                } else if !isOn(path) {
                    records.inPlace.remove(path)
                    confirmedOff.insert(path)
                } else {
                    failed.insert(path)
                    if let entry = records.unsettled[path], !entry.wantOn, entry.after.isEmpty,
                       registrar.isActive(Self.url(path), scope: .session), Self.matchesUnsettledSource(path, entry: entry) {
                        records.inPlace.remove(path)
                        waiting.insert(path)
                    }
                }
            }
        }
        return waiting
    }
}
