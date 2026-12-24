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
    public var officeConflicts: [String: String]
    public var message: String

    public init(
        records: ActivationRecords,
        confirmedOn: Set<String> = [],
        confirmedOff: Set<String> = [],
        failed: Set<String> = [],
        officeConflicts: [String: String] = [:],
        message: String = ""
    ) {
        self.records = records
        self.confirmedOn = confirmedOn
        self.confirmedOff = confirmedOff
        self.failed = failed
        self.officeConflicts = officeConflicts
        self.message = message
    }
}

extension ActivationEngine {
    static func runFileHook(
        _ hook: (@Sendable (SettleFileAction, Bool) throws -> Void)?,
        _ action: SettleFileAction,
        after: Bool
    ) throws {
        guard let hook else { return }
        do {
            try hook(action, after)
        } catch {
            throw SettleHookAbort()
        }
    }

    @concurrent
    public func settle(
        _ sources: Set<String>? = nil,
        records: ActivationRecords,
        progress: (@Sendable (Int, Int) -> Void)? = nil
    ) async -> SettleResult {
        let requested = sources ?? Set(records.unsettled.keys)
        var remaining: [String: UnsettledEntry] = [:]
        remaining.reserveCapacity(requested.count)
        for path in requested {
            if let entry = records.unsettled[path] { remaining[path] = entry }
        }
        // Pull in prerequisites from records.unsettled when a caller asked for a subset.
        var expanded = true
        while expanded {
            expanded = false
            for entry in remaining.values {
                for dep in entry.after where remaining[dep] == nil {
                    if let depEntry = records.unsettled[dep] {
                        remaining[dep] = depEntry
                        expanded = true
                    }
                }
            }
        }
        guard !remaining.isEmpty else {
            progress?(0, 0)
            return SettleResult(records: records)
        }

        let processedKeys = Set(remaining.keys)
        let total = remaining.count
        var done = 0
        progress?(0, total)

        var updated = records
        var confirmedOn = Set<String>()
        var confirmedOff = Set<String>()
        var failed = Set<String>()
        var conflicts: [String: String] = [:]
        var newlyActivated = Set<String>()
        var aborted = false

        do {
            while !remaining.isEmpty {
                var dropped = Set<String>()
                for (path, entry) in remaining {
                    let blocked = entry.after.contains { dep in
                        if confirmedOn.contains(dep) { return false }
                        if let depEntry = remaining[dep], depEntry.wantOn { return false }
                        return true
                    }
                    if blocked { dropped.insert(path) }
                }
                if !dropped.isEmpty {
                    for path in dropped {
                        remaining.removeValue(forKey: path)
                        failed.insert(path)
                        done += 1
                    }
                    progress?(done, total)
                    continue
                }

                let readyKeys = remaining.keys.filter { key in
                    remaining[key]!.after.allSatisfy { confirmedOn.contains($0) }
                }.sorted()

                if readyKeys.isEmpty {
                    for path in remaining.keys {
                        failed.insert(path)
                        done += 1
                    }
                    remaining.removeAll()
                    progress?(done, total)
                    break
                }

                var waveOn: [(path: String, entry: UnsettledEntry)] = []
                var waveOff: [(path: String, entry: UnsettledEntry)] = []
                for key in readyKeys {
                    guard let entry = remaining.removeValue(forKey: key) else { continue }
                    if entry.wantOn { waveOn.append((key, entry)) }
                    else { waveOff.append((key, entry)) }
                }

                if !waveOn.isEmpty {
                    let beforeOn = confirmedOn
                    try await settleOn(
                        waveOn,
                        records: &updated,
                        confirmedOn: &confirmedOn,
                        failed: &failed,
                        conflicts: &conflicts
                    )
                    newlyActivated.formUnion(confirmedOn.subtracting(beforeOn))
                    done += waveOn.count
                    progress?(done, total)
                }

                if !waveOff.isEmpty {
                    let beforeFailed = failed
                    try await settleOff(
                        waveOff,
                        records: &updated,
                        confirmedOff: &confirmedOff,
                        failed: &failed
                    )
                    let newlyFailedOff = failed.subtracting(beforeFailed)
                    // Between two of Cicero's own versions, if the old version won't turn off, take back the new one.
                    var takeBack = Set<String>()
                    for item in waveOff where newlyFailedOff.contains(item.path) && !item.entry.after.isEmpty {
                        let ciceroOwn = records.inPlace.contains(item.path)
                            || records.office[item.path] != nil
                            || isInsideFontsFolder(item.path)
                        if ciceroOwn {
                            for dep in item.entry.after where newlyActivated.contains(dep) {
                                takeBack.insert(dep)
                            }
                        }
                    }
                    if !takeBack.isEmpty {
                        let rollbackItems = takeBack.sorted().map { ($0, UnsettledEntry(wantOn: false)) }
                        var rolledOff = Set<String>()
                        var rolledFailed = Set<String>()
                        try await settleOff(
                            rollbackItems,
                            records: &updated,
                            confirmedOff: &rolledOff,
                            failed: &rolledFailed
                        )
                        for path in takeBack {
                            confirmedOn.remove(path)
                            newlyActivated.remove(path)
                            failed.insert(path)
                        }
                    }
                    done += waveOff.count
                    progress?(done, total)
                }
            }
        } catch is SettleHookAbort {
            aborted = true
        } catch {
            aborted = true
        }

        if !aborted {
            for key in processedKeys { updated.unsettled.removeValue(forKey: key) }
        }

        let message: String
        if !failed.isEmpty {
            let anyOn = processedKeys.contains { records.unsettled[$0]?.wantOn == true }
            let anyOff = processedKeys.contains { records.unsettled[$0]?.wantOn == false }
            if anyOn && !anyOff {
                message = Self.message("Activated", "activate", succeeded: confirmedOn.count, failed: failed.count)
            } else if anyOff && !anyOn {
                message = Self.message("Deactivated", "deactivate", succeeded: confirmedOff.count, failed: failed.count)
            } else {
                message = Self.message("Updated", "update", succeeded: confirmedOn.count + confirmedOff.count, failed: failed.count)
            }
        } else {
            message = ""
        }

        return SettleResult(
            records: updated,
            confirmedOn: confirmedOn,
            confirmedOff: confirmedOff,
            failed: failed,
            officeConflicts: conflicts,
            message: message
        )
    }

    @concurrent
    public func reconcileLate(
        _ paths: Set<String>,
        records: ActivationRecords
    ) async -> Set<String> {
        guard !paths.isEmpty else { return [] }
        var wantedPersistent = Set<String>()
        for path in records.inPlace where records.office[path] == nil {
            wantedPersistent.insert(path)
        }
        for (source, copy) in records.office where records.inPlace.contains(source) {
            wantedPersistent.insert(copy.path)
        }
        for (source, entry) in records.unsettled where entry.wantOn {
            wantedPersistent.insert(source)
            if let copy = records.office[source] { wantedPersistent.insert(copy.path) }
        }
        let ownedCopyPaths = Set(records.office.values.map(\.path))
        let unwanted = paths.filter { path in
            guard !wantedPersistent.contains(path) else { return false }
            if isInsideFontsFolder(path), !ownedCopyPaths.contains(path), records.unsettled[path]?.wantOn != false {
                return false
            }
            return registrar.isActive(Self.url(path), scope: .persistent)
        }.sorted()
        guard !unwanted.isEmpty else { return [] }
        let stuck = await registrar.unregister(unwanted.map(Self.url), scope: .persistent)
        return Set(unwanted.filter { stuck.contains($0) || registrar.isActive(Self.url($0), scope: .persistent) })
    }

    private static func matchesUnsettledSource(_ path: String, entry: UnsettledEntry) -> Bool {
        var info = stat()
        guard lstat(path, &info) == 0,
              info.st_mode & S_IFMT == S_IFREG,
              info.st_flags & UInt32(SF_DATALESS) == 0 else { return false }
        if let inode = entry.inode, UInt64(info.st_ino) != inode { return false }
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

    private func settleOn(
        _ items: [(path: String, entry: UnsettledEntry)],
        records: inout ActivationRecords,
        confirmedOn: inout Set<String>,
        failed: inout Set<String>,
        conflicts: inout [String: String]
    ) async throws {
        var fontsFolder: [(path: String, entry: UnsettledEntry)] = []
        var wantOffice: [(path: String, entry: UnsettledEntry)] = []
        var wantInPlace: [(path: String, entry: UnsettledEntry)] = []

        for item in items {
            guard Self.matchesUnsettledSource(item.path, entry: item.entry) else {
                failed.insert(item.path)
                continue
            }
            if isInsideFontsFolder(item.path) {
                fontsFolder.append(item)
            } else if (officeEnabled && installsIntoFontLibrary && WatchedFolder.detectAppName(forPath: item.path) == nil)
                        || records.office[item.path] != nil {
                wantOffice.append(item)
            } else {
                wantInPlace.append(item)
            }
        }

        if !fontsFolder.isEmpty {
            let paths = fontsFolder.map(\.path)
            _ = cancelTurningOff(paths)
            let needEnable = paths.filter { !registrar.isActive(Self.url($0), scope: .persistent) }
            if !needEnable.isEmpty {
                _ = await registrar.setEnabled(needEnable.map(Self.url), true)
                let stillNeed = needEnable.filter { !registrar.isActive(Self.url($0), scope: .persistent) }
                if !stillNeed.isEmpty {
                    _ = await registerAndConfirm(stillNeed, scope: .persistent)
                }
            }
            var endSession: [String] = []
            for item in fontsFolder {
                if Self.matchesUnsettledSource(item.path, entry: item.entry),
                   registrar.isActive(Self.url(item.path), scope: .persistent) {
                    if records.temporary[item.path] != nil { endSession.append(item.path) }
                    confirmedOn.insert(item.path)
                } else {
                    failed.insert(item.path)
                }
            }
            if !endSession.isEmpty {
                let stuckSession = await registrar.unregister(endSession.map(Self.url), scope: .session)
                for path in endSession where !stuckSession.contains(path) { records.temporary[path] = nil }
            }
        }

        if !wantInPlace.isEmpty {
            let paths = wantInPlace.map(\.path)
            _ = cancelTurningOff(paths)
            let sessionPaths = paths.filter { records.temporary[$0] != nil }
            let stuckSession = sessionPaths.isEmpty ? Set<String>() : await registrar.unregister(sessionPaths.map(Self.url), scope: .session)
            for path in sessionPaths where !stuckSession.contains(path) { records.temporary[path] = nil }
            let ready = wantInPlace.filter { !stuckSession.contains($0.path) }
            for path in stuckSession { failed.insert(path) }
            let toRegister = ready.map(\.path).filter { !registrar.isActive(Self.url($0), scope: .persistent) }
            let stuck = toRegister.isEmpty ? Set<String>() : await registerAndConfirm(toRegister, scope: .persistent)
            for item in ready {
                if !stuck.contains(item.path),
                   Self.matchesUnsettledSource(item.path, entry: item.entry),
                   registrar.isActive(Self.url(item.path), scope: .persistent) {
                    records.inPlace.insert(item.path)
                    confirmedOn.insert(item.path)
                } else {
                    failed.insert(item.path)
                }
            }
        }

        if !wantOffice.isEmpty {
            let useCopy = officeEnabled && installsIntoFontLibrary
            let paths = wantOffice.map(\.path)
            _ = cancelTurningOff(paths)
            let sessionPaths = paths.filter { records.temporary[$0] != nil }
            let stuckSession = sessionPaths.isEmpty ? Set<String>() : await registrar.unregister(sessionPaths.map(Self.url), scope: .session)
            for path in sessionPaths where !stuckSession.contains(path) { records.temporary[path] = nil }
            let ready = wantOffice.filter { !stuckSession.contains($0.path) }
            for path in stuckSession { failed.insert(path) }
            guard !ready.isEmpty else { return }

            var stagedRecords = records
            for item in ready { stagedRecords.inPlace.insert(item.path) }
            let only = Set(ready.map(\.path))
            let officeResult = try await updateOfficeThrowing(useCopy, records: stagedRecords, only: only, anyLocation: true) { _, _ in }
            let officeFailed = Set(officeResult.failed)
            conflicts.merge(officeResult.officeConflicts) { _, new in new }
            let userFonts = locations.userFonts

            for item in ready {
                let path = item.path
                let newCopy = officeResult.records.office[path]
                if useCopy && WatchedFolder.detectAppName(forPath: path) == nil {
                    if !officeFailed.contains(path),
                       let copy = newCopy,
                       copy.owns(copy.path, in: userFonts),
                       registrar.isActive(Self.url(copy.path), scope: .persistent),
                       !registrar.isActive(Self.url(path), scope: .persistent),
                       Self.matchesUnsettledSource(path, entry: item.entry) {
                        records.office[path] = copy
                        records.inPlace.insert(path)
                        confirmedOn.insert(path)
                    } else {
                        if let copy = newCopy, copy.owns(copy.path, in: userFonts),
                           registrar.isActive(Self.url(copy.path), scope: .persistent) {
                            records.office[path] = copy
                            records.inPlace.insert(path)
                        } else if newCopy == nil, records.office[path] != nil,
                                  records.office[path]?.owns(records.office[path]!.path, in: userFonts) != true {
                            records.office[path] = nil
                        }
                        failed.insert(path)
                    }
                } else {
                    if !officeFailed.contains(path),
                       newCopy == nil,
                       registrar.isActive(Self.url(path), scope: .persistent),
                       Self.matchesUnsettledSource(path, entry: item.entry) {
                        records.office[path] = nil
                        records.inPlace.insert(path)
                        confirmedOn.insert(path)
                    } else {
                        if let copy = newCopy { records.office[path] = copy }
                        failed.insert(path)
                    }
                }
            }
        }
    }

    private func settleOff(
        _ items: [(path: String, entry: UnsettledEntry)],
        records: inout ActivationRecords,
        confirmedOff: inout Set<String>,
        failed: inout Set<String>
    ) async throws {
        var fontsFolder: [String] = []
        var withOffice: [(source: String, copy: OfficeCopy, entry: UnsettledEntry)] = []
        var plain: [String] = []

        // Also locate any unrecorded marked copy left by a stop right after moveCopyIn.
        let requestedOff = Set(items.map(\.path))
        var orphanCopies: [String: [OfficeCopy]] = [:]
        if let names = try? FileManager.default.contentsOfDirectory(atPath: locations.userFonts.path) {
            let recordedPaths = Set(records.office.values.map { $0.path.lowercased() })
            for name in names.sorted() {
                let isOfficeTemp = name.hasPrefix(".office-") && name.hasSuffix(".tmp")
                guard !name.hasPrefix(".") || isOfficeTemp else { continue }
                let copyPath = locations.userFonts.appendingPathComponent(name, isDirectory: false).path
                guard !recordedPaths.contains(copyPath.lowercased()),
                      let recovered = OfficeCopy.recover(copyPath, support: locations.support),
                      let origin = recovered.origin,
                      requestedOff.contains(origin.path) else { continue }
                orphanCopies[origin.path, default: []].append(recovered)
            }
        }

        for item in items {
            if isInsideFontsFolder(item.path) {
                fontsFolder.append(item.path)
            } else if let copy = records.office[item.path] {
                withOffice.append((item.path, copy, item.entry))
                for orphan in orphanCopies[item.path] ?? [] {
                    withOffice.append((item.path, orphan, item.entry))
                }
            } else if let orphans = orphanCopies[item.path], !orphans.isEmpty {
                for orphan in orphans {
                    withOffice.append((item.path, orphan, item.entry))
                }
            } else {
                plain.append(item.path)
            }
        }

        if !fontsFolder.isEmpty {
            let present = fontsFolder.filter { Self.exists($0) }
            let absent = fontsFolder.filter { !Self.exists($0) }
            for path in absent { confirmedOff.insert(path) }
            var active: [String] = []
            for path in present {
                // Turning a Fonts-folder file off permanently while a session registration is active would disable the session too.
                if records.temporary[path] != nil || registrar.isActive(Self.url(path), scope: .session) {
                    failed.insert(path)
                } else if registrar.isActive(Self.url(path), scope: .persistent) {
                    active.append(path)
                } else {
                    confirmedOff.insert(path)
                }
            }
            if !active.isEmpty {
                let stillOn = await registrar.setEnabled(active.map(Self.url), false)
                for path in active {
                    if !stillOn.contains(path) && !registrar.isActive(Self.url(path), scope: .persistent) {
                        confirmedOff.insert(path)
                    } else {
                        failed.insert(path)
                    }
                }
            }
        }

        if !withOffice.isEmpty {
            let userFonts = locations.userFonts
            var disableInPlace: [(source: String, copy: OfficeCopy)] = []
            var removeCopies: [RemovedOfficeItem] = []
            var unownedSources: [String] = []

            for (source, copy, entry) in withOffice {
                guard copy.owns(copy.path, in: userFonts) else {
                    if records.office[source]?.path == copy.path { records.office[source] = nil }
                    unownedSources.append(source)
                    continue
                }
                let stamp = SharedFontStamp(source)
                let sourceUUID = OfficeCopy.volumeUUID(for: source)
                let hasVolume = entry.volumeUUID != nil && sourceUUID != nil
                let sameVolume = hasVolume && (copy.sourceVolumeUUID == nil || copy.sourceVolumeUUID == sourceUUID)
                if stamp == nil || !sameVolume {
                    // Original disk is away or volume identity is missing: disable the copy in place and keep its bytes.
                    disableInPlace.append((source, copy))
                } else {
                    let wasOn = registrar.isActive(Self.url(copy.path), scope: .persistent)
                    removeCopies.append(RemovedOfficeItem(source: source, copy: copy, wasOn: wasOn, replacing: false))
                }
            }

            var alsoUnregisterOriginals = Set(unownedSources)
            var copyFailedSources = Set<String>()

            if !disableInPlace.isEmpty {
                let activeCopies = disableInPlace.filter { registrar.isActive(Self.url($0.copy.path), scope: .persistent) }
                let stuck = activeCopies.isEmpty ? Set<String>() : await registrar.setEnabled(activeCopies.map { Self.url($0.copy.path) }, false)
                for (source, copy) in disableInPlace {
                    if stuck.contains(copy.path) || registrar.isActive(Self.url(copy.path), scope: .persistent) {
                        copyFailedSources.insert(source)
                    } else {
                        alsoUnregisterOriginals.insert(source)
                    }
                }
            }

            if !removeCopies.isEmpty {
                let outcomes = try await removeOfficeBatch(removeCopies)
                for outcome in outcomes {
                    let source = outcome.item.source
                    if outcome.removed {
                        if records.office[source]?.path == outcome.item.copy.path { records.office[source] = nil }
                        alsoUnregisterOriginals.insert(source)
                    } else {
                        copyFailedSources.insert(source)
                    }
                }
            }

            for source in copyFailedSources { failed.insert(source) }
            let checkOriginals = alsoUnregisterOriginals.subtracting(copyFailedSources).sorted()
            let activeOriginals = checkOriginals.filter { registrar.isActive(Self.url($0), scope: .persistent) }
            let stuckOriginals = activeOriginals.isEmpty ? Set<String>() : await registrar.unregister(activeOriginals.map(Self.url), scope: .persistent)
            for source in checkOriginals {
                if stuckOriginals.contains(source) || registrar.isActive(Self.url(source), scope: .persistent) {
                    failed.insert(source)
                } else {
                    records.inPlace.remove(source)
                    confirmedOff.insert(source)
                }
            }
        }

        if !plain.isEmpty {
            let active = plain.filter { registrar.isActive(Self.url($0), scope: .persistent) }
            let stuck = active.isEmpty ? Set<String>() : await registrar.unregister(active.map(Self.url), scope: .persistent)
            for path in plain {
                if !stuck.contains(path) && !registrar.isActive(Self.url(path), scope: .persistent) {
                    records.inPlace.remove(path)
                    confirmedOff.insert(path)
                } else {
                    failed.insert(path)
                }
            }
        }
    }
}
