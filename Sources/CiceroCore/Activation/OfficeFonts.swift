import Foundation

public struct OfficeCopy: Codable, Equatable, Sendable {
    public static func transferMessage(single: Bool, active: Bool, installed: Bool, enabled: Bool, synced: Bool) -> String {
        guard active, synced || installed else { return "" }
        if installed && enabled {
            return single ? String(localized: "On this Mac it stays active and keeps working in Microsoft Office.") : String(localized: "Active fonts stay active and keep working in Microsoft Office.")
        }
        let status = single ? String(localized: "On this Mac it stays active.") : String(localized: "Active fonts stay active.")
        guard installed else { return status }
        let warning = single
            ? String(localized: "Microsoft Office on this Mac can’t use it there. Turn on “Use active fonts in Microsoft Office” to keep that.")
            : String(localized: "Microsoft Office on this Mac can’t use them there. Turn on “Use active fonts in Microsoft Office” to keep that.")
        return synced ? status + " " + warning : warning
    }

    public static func preference(_ defaults: UserDefaults, libraryOn: Bool, installed: Bool) -> Bool {
        if let choice = defaults.object(forKey: "office.enabled") as? Bool { return choice }
        if let initial = defaults.object(forKey: "office.initial") as? Bool { return initial }
        let initial = !libraryOn && installed
        defaults.set(initial, forKey: "office.initial")
        return initial
    }

    public let path: String
    let inode: UInt64
    let volume: Int64
    let modified: Int64
    private let size: Int64?
    let digest: Data
    private let mark: String?
    public let sourceInode: UInt64?
    public let sourceVolume: Int64?
    public let sourceVolumeUUID: String?
    public let sourceModified: Int64?
    public let sourceDigest: Data?
    private static let attribute = "com.maximilianinzinger.Cicero.copy"

    init(path: String, stamp: SharedFontStamp, mark: String? = nil,
         sourceInode: UInt64? = nil, sourceVolume: Int64? = nil,
         sourceVolumeUUID: String? = nil, sourceModified: Int64? = nil, sourceDigest: Data? = nil) {
        self.mark = mark
        self.path = path
        inode = stamp.attributes.inode
        volume = stamp.attributes.volume
        modified = stamp.attributes.modified
        size = stamp.size
        digest = stamp.digest
        self.sourceInode = sourceInode
        self.sourceVolume = sourceVolume
        self.sourceVolumeUUID = sourceVolumeUUID
        self.sourceModified = sourceModified
        self.sourceDigest = sourceDigest
    }

    static func volumeUUID(for path: String) -> String? {
        try? URL(fileURLWithPath: path, isDirectory: false).resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString
    }

    static func identity(_ support: URL) throws -> UUID {
        let url = support.appendingPathComponent("office-id")
        if let text = try? String(contentsOf: url, encoding: .utf8), let id = UUID(uuidString: text) { return id }
        let id = UUID()
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        try Data(id.uuidString.utf8).write(to: url, options: .atomic)
        return id
    }

    static func marked(_ staged: String, path: String, stamp: SharedFontStamp, support: URL? = nil, source: String? = nil, sourceInode: UInt64? = nil, officeID: UUID? = nil) throws -> Self {
        var mark = UUID().uuidString
        let srcAttrs = source.flatMap { SharedFontStamp.Attributes($0) }
        let resolvedSourceInode = sourceInode ?? srcAttrs?.inode
        if let source, let id = try officeID ?? support.map(identity) {
            mark += ":\(id):\(stamp.attributes.inode):\(stamp.digest.base64EncodedString()):\(resolvedSourceInode ?? 0):\(source)"
        }
        let result = mark.withCString { setxattr(staged, attribute, $0, mark.utf8.count, 0, XATTR_NOFOLLOW) }
        guard result == 0 else { throw CocoaError(.fileWriteUnknown) }
        return Self(path: path, stamp: stamp, mark: mark,
                    sourceInode: resolvedSourceInode,
                    sourceVolume: srcAttrs?.volume,
                    sourceVolumeUUID: source.flatMap(volumeUUID(for:)),
                    sourceModified: srcAttrs?.modified,
                    sourceDigest: source != nil ? stamp.digest : nil)
    }

    var origin: (inode: UInt64, path: String)? {
        guard let parts = mark?.split(separator: ":", maxSplits: 5), parts.count == 6, let inode = UInt64(parts[4]) else { return nil }
        return (inode, String(parts[5]))
    }

    static func unmark(_ path: String) {
        _ = removexattr(path, attribute, XATTR_NOFOLLOW)
    }

    static func recover(_ path: String, support: URL) -> Self? {
        var bytes = [UInt8](repeating: 0, count: 4096)
        let count = getxattr(path, attribute, &bytes, bytes.count, 0, XATTR_NOFOLLOW)
        guard count > 0, let mark = String(bytes: bytes.prefix(count), encoding: .utf8) else { return nil }
        let parts = mark.split(separator: ":", maxSplits: 5)
        guard parts.count == 6, UUID(uuidString: String(parts[0])) != nil,
              let id = try? String(contentsOf: support.appendingPathComponent("office-id"), encoding: .utf8),
              UUID(uuidString: id) != nil, parts[1] == id,
              let stamp = SharedFontStamp(path), UInt64(parts[2]) == stamp.attributes.inode,
              parts[3] == stamp.digest.base64EncodedString() else { return nil }
        let srcPath = String(parts[5])
        let srcAttrs = SharedFontStamp.Attributes(srcPath)
        return Self(path: path, stamp: stamp, mark: mark,
                    sourceInode: UInt64(parts[4]) ?? srcAttrs?.inode,
                    sourceVolume: srcAttrs?.volume,
                    sourceVolumeUUID: volumeUUID(for: srcPath),
                    sourceModified: srcAttrs?.modified,
                    sourceDigest: stamp.digest)
    }

    static func restored(_ path: String, source: String, stamp: SharedFontStamp, support: URL, in folder: URL, expectedPath: String?) -> Self? {
        let fileFolder = URL(fileURLWithPath: path, isDirectory: false).standardizedFileURL.deletingLastPathComponent().path
        guard fileFolder == folder.standardizedFileURL.path else { return nil }
        var bytes = [UInt8](repeating: 0, count: 4096)
        let count = getxattr(path, attribute, &bytes, bytes.count, 0, XATTR_NOFOLLOW)
        guard count > 0, let mark = String(bytes: bytes.prefix(count), encoding: .utf8) else { return nil }
        let parts = mark.split(separator: ":", maxSplits: 5)
        guard parts.count == 6, UUID(uuidString: String(parts[0])) != nil,
              let idText = try? String(contentsOf: support.appendingPathComponent("office-id"), encoding: .utf8),
              let officeID = UUID(uuidString: idText), parts[1] == idText,
              path == expectedPath || String(parts[5]) == source,
              let current = SharedFontStamp(path), current.digest == stamp.digest,
              parts[3] == current.digest.base64EncodedString() else { return nil }
        return try? marked(path, path: path, stamp: current, source: source, sourceInode: stamp.attributes.inode, officeID: officeID)
    }

    func matchesForScan() -> Bool {
        guard let current = SharedFontStamp.Attributes(path) else { return false }
        guard current.inode == inode, current.modified == modified, current.size == size, let mark else { return owns(path) }
        return hasMark(mark, at: path)
    }

    private var markParts: (inode: UInt64, digest: String)? {
        guard let parts = mark?.split(separator: ":", maxSplits: 5), parts.count == 6,
              let markInode = UInt64(parts[2]) else { return nil }
        return (markInode, String(parts[3]))
    }

    func owns(_ file: String, in folder: URL? = nil) -> Bool {
        if let folder {
            let fileFolder = URL(fileURLWithPath: file, isDirectory: false).standardizedFileURL.deletingLastPathComponent().path
            guard fileFolder == folder.standardizedFileURL.path else { return false }
        }
        guard let stamp = SharedFontStamp(file), digest == stamp.digest else { return false }
        guard let mark else {
            return inode == stamp.attributes.inode && modified == stamp.attributes.modified
        }
        if let parts = markParts {
            guard parts.inode == stamp.attributes.inode,
                  parts.digest == stamp.digest.base64EncodedString() else { return false }
        } else if folder != nil {
            guard inode == stamp.attributes.inode else { return false }
        }
        return hasMark(mark, at: file)
    }

    private func hasMark(_ mark: String, at file: String) -> Bool {
        var bytes = [UInt8](repeating: 0, count: mark.utf8.count)
        return getxattr(file, Self.attribute, &bytes, bytes.count, 0, XATTR_NOFOLLOW) == bytes.count && bytes.elementsEqual(mark.utf8)
    }

    func release(in folder: URL? = nil) throws {
        guard mark != nil, owns(path, in: folder) else { return }
        guard removexattr(path, Self.attribute, XATTR_NOFOLLOW) == 0 else { throw CocoaError(.fileWriteUnknown) }
    }

    func matchesContents(_ file: String) -> Bool {
        SharedFontStamp(file)?.digest == digest
    }

}

extension ActivationEngine {
    func officeEntries(excluding records: ActivationRecords, recovering: Bool = false) -> [String: OfficeCopy] {
        let known = Set(records.office.values.map(\.path))
        let names = (try? FileManager.default.contentsOfDirectory(atPath: locations.userFonts.path)) ?? []
        var copies: [String: OfficeCopy] = [:]
        for name in names {
            let file = locations.userFonts.appendingPathComponent(name, isDirectory: false)
            guard !known.contains(file.path), let copy = OfficeCopy.recover(file.path, support: locations.support), let source = copy.origin?.path else { continue }
            if file.lastPathComponent.hasPrefix(".office-") && file.pathExtension == "tmp" {
                guard recovering else { continue }
                if copy.matchesContents(source) { try? FileManager.default.removeItem(at: file) }
                else { try? recoverFont(file.path, named: Self.url(source).lastPathComponent) }
            } else if !file.lastPathComponent.hasPrefix(".") {
                copies[source] = copy
            }
        }
        return copies
    }

    func removeOffice(_ copy: OfficeCopy, source: String) async throws {
        guard copy.owns(copy.path, in: locations.userFonts) else { return }
        try await takeOfficeCopy(copy, original: source)
    }

    func completingOffice(_ change: ActivationResult, only: Set<String>, deferred: Set<String> = []) async -> ActivationResult {
        guard !only.isEmpty, officeEnabled || !change.records.office.isEmpty else { return change }
        let updated = await updateOffice(officeEnabled, records: change.records, only: only) { _, _ in }
        var result = change
        result.records = updated.records
        result.officeConflicts = updated.officeConflicts
        result.failed += updated.failed
        if !deferred.isEmpty, !updated.failed.isEmpty {
            for path in updated.failed where deferred.contains(path) {
                let copyActive = result.records.office[path].map { registrar.isActive(Self.url($0.path)) } ?? false
                if !copyActive && !registrar.isActive(Self.url(path)) {
                    if result.records.inPlace.remove(path) != nil { result.succeeded = max(0, result.succeeded - 1) }
                }
            }
        }
        if !updated.failed.isEmpty {
            result.message = String(localized: "Some fonts couldn’t be updated for Office. Check your Fonts folder and try again.")
        }
        return result
    }

    func takeOfficeCopy(_ copy: OfficeCopy, original: String) async throws {
        guard copy.owns(copy.path, in: locations.userFonts) else { throw CocoaError(.fileReadUnknown) }
        let item = RemovedOfficeItem(source: original, copy: copy, wasOn: registrar.isActive(Self.url(copy.path), scope: .persistent), replacing: false)
        let outcomes = try await removeOfficeBatch([item])
        guard outcomes.first?.removed == true else { throw CocoaError(.fileWriteUnknown) }
    }

    public func repairOffice(_ enabled: Bool, records: ActivationRecords, journal: ActivationJournal?) async -> ActivationResult {
        var paths = Set<String>()
        if !enabled {
            paths.formUnion(records.office.keys)
        }
        let pending = officeEntries(excluding: records, recovering: true)
        var repaired = records
        adopt(pending, into: &repaired)
        paths.formUnion(pending.keys)
        guard !paths.isEmpty || repaired != records else {
            return ActivationResult(records: records, succeeded: 0, failed: [], message: "")
        }
        return paths.isEmpty
            ? ActivationResult(records: repaired, succeeded: 0, failed: [], message: "")
            : await updateOffice(enabled, records: repaired, only: paths) { _, _ in }
    }

    private func adopt(_ pending: [String: OfficeCopy], into records: inout ActivationRecords, anyLocation: Bool = false) {
        for (source, copy) in pending {
            guard copy.owns(copy.path, in: locations.userFonts) else { continue }
            if (anyLocation ? !isInsideFontsFolder(source) : isInFontLibrary(source)), records.office[source] == nil,
               records.inPlace.contains(source) || copy.matchesContents(source) {
                records.office[source] = copy
            } else {
                try? copy.release(in: locations.userFonts)
            }
        }
    }

    private struct InspectedOfficeSource: Sendable {
        let source: String
        let stamp: SharedFontStamp?
        let copy: OfficeCopy?
        let ownsCopy: Bool
        let originalActive: Bool
        let copyActive: Bool
    }

    struct RemovedOfficeItem: Sendable {
        let source: String
        let copy: OfficeCopy
        let wasOn: Bool
        let replacing: Bool
        let deleteIfChanged: Bool

        init(source: String, copy: OfficeCopy, wasOn: Bool, replacing: Bool, deleteIfChanged: Bool = false) {
            self.source = source
            self.copy = copy
            self.wasOn = wasOn
            self.replacing = replacing
            self.deleteIfChanged = deleteIfChanged
        }
    }

    private struct StagedOfficeItem: Sendable {
        let source: String
        let destination: URL
        let staged: URL
        let copy: OfficeCopy
        let originalActive: Bool
        let replacedCopy: OfficeCopy?
    }

    struct RemovalResult: Sendable {
        let item: RemovedOfficeItem
        let removed: Bool
        let restoreRegistration: Bool
    }

    func removeOfficeBatch(_ items: [RemovedOfficeItem]) async throws -> [RemovalResult] {
        guard !items.isEmpty else { return [] }
        let userFonts = locations.userFonts
        let ownedMask = items.concurrentMap { $0.copy.owns($0.copy.path, in: userFonts) }
        let ownedItems = zip(items, ownedMask).compactMap { $1 ? $0 : nil }
        let urls = ownedItems.map { Self.url($0.copy.path) }
        for url in urls { Self.unlock(url) }
        let activeUrls = urls.filter { registrar.isActive($0, scope: .persistent) }
        let stuck = activeUrls.isEmpty ? Set<String>() : await registrar.unregister(activeUrls, scope: .persistent)
        let recoveredDir = recoveredFonts
        let hook = settleFileHook
        let libraryCheck: @Sendable (String) -> Bool = { self.isInFontLibrary($0) }
        var outcomes: [RemovalResult] = []
        outcomes.reserveCapacity(items.count)
        if hook != nil {
            for (item, isOwned) in zip(items, ownedMask) {
                outcomes.append(try Self.removeOneOfficeItem(item, isOwned: isOwned, stuck: stuck,
                                                             registrar: registrar, userFonts: userFonts,
                                                             recoveredDir: recoveredDir, isLibrary: libraryCheck(item.source),
                                                             hook: hook))
            }
        } else {
            outcomes = zip(items, ownedMask).map { ($0, $1) }.concurrentMap { pair -> RemovalResult in
                (try? Self.removeOneOfficeItem(pair.0, isOwned: pair.1, stuck: stuck,
                                               registrar: registrar, userFonts: userFonts,
                                               recoveredDir: recoveredDir, isLibrary: libraryCheck(pair.0.source),
                                               hook: nil))
                    ?? RemovalResult(item: pair.0, removed: false, restoreRegistration: false)
            }
        }
        let restorePaths = outcomes.filter(\.restoreRegistration).map(\.item.copy.path)
        if !restorePaths.isEmpty { _ = await registerAndConfirm(restorePaths, scope: .persistent) }
        return outcomes
    }

    private static func removeOneOfficeItem(
        _ item: RemovedOfficeItem, isOwned: Bool, stuck: Set<String>,
        registrar: any FontRegistrar, userFonts: URL, recoveredDir: URL,
        isLibrary: Bool, hook: (@Sendable (SettleFileAction, Bool) throws -> Void)?
    ) throws -> RemovalResult {
        guard isOwned else {
            return RemovalResult(item: item, removed: false, restoreRegistration: false)
        }
        let path = item.copy.path
        if stuck.contains(path) || registrar.isActive(Self.url(path), scope: .persistent) {
            return RemovalResult(item: item, removed: false, restoreRegistration: false)
        }
        let url = Self.url(path)
        let fm = FileManager.default
        let alreadyHeld = url.lastPathComponent.hasPrefix(".office-") && url.lastPathComponent.hasSuffix(".tmp")
        let holding = alreadyHeld ? url : userFonts.appendingPathComponent(".office-\(UUID()).tmp", isDirectory: false)
        do {
            if !alreadyHeld {
                try runFileHook(hook, .holdCopy(path: path, holding: holding.path), after: false)
                try fm.moveItem(at: url, to: holding)
                try runFileHook(hook, .holdCopy(path: path, holding: holding.path), after: true)
            }
            // A file can be replaced while macOS unregisters it. Never delete its replacement.
            guard item.copy.owns(holding.path, in: userFonts) else { throw CocoaError(.fileReadUnknown) }
            if item.deleteIfChanged {
                try runFileHook(hook, .removeCopy(path: holding.path), after: false)
                try fm.removeItem(at: holding)
                try runFileHook(hook, .removeCopy(path: holding.path), after: true)
            } else {
                guard let stamp = SharedFontStamp(item.source) else { throw CocoaError(.fileReadUnknown) }
                let sourceUUID = OfficeCopy.volumeUUID(for: item.source)
                let sameVolume = sourceUUID != nil && (item.copy.sourceVolumeUUID == nil || item.copy.sourceVolumeUUID == sourceUUID)
                if stamp.digest == item.copy.digest && sameVolume {
                    try runFileHook(hook, .removeCopy(path: holding.path), after: false)
                    try fm.removeItem(at: holding)
                    try runFileHook(hook, .removeCopy(path: holding.path), after: true)
                } else if item.replacing && !isLibrary {
                    try runFileHook(hook, .removeCopy(path: holding.path), after: false)
                    try fm.removeItem(at: holding)
                    try runFileHook(hook, .removeCopy(path: holding.path), after: true)
                } else {
                    try Self.recoverFontFile(holding.path, named: url.lastPathComponent, into: recoveredDir, hook: hook)
                }
            }
            return RemovalResult(item: item, removed: true, restoreRegistration: false)
        } catch let stop as SettleHookAbort {
            throw stop
        } catch {
            if !alreadyHeld, fm.fileExists(atPath: holding.path) {
                try runFileHook(hook, .restoreCopy(holding: holding.path, path: path), after: false)
                try? fm.moveItem(at: holding, to: url)
                try runFileHook(hook, .restoreCopy(holding: holding.path, path: path), after: true)
            }
            let restore = !alreadyHeld && item.wasOn && item.copy.owns(path, in: userFonts)
            return RemovalResult(item: item, removed: false, restoreRegistration: restore)
        }
    }

    private static func recoverFontFile(
        _ path: String, named name: String, into folder: URL,
        hook: (@Sendable (SettleFileAction, Bool) throws -> Void)? = nil
    ) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let target = Self.uniqueURL(for: name, in: folder)
        try runFileHook(hook, .recoverCopy(path: path, destination: target.path), after: false)
        try fm.moveItem(atPath: path, toPath: target.path)
        OfficeCopy.unmark(target.path)
        try runFileHook(hook, .recoverCopy(path: path, destination: target.path), after: true)
    }

    @concurrent
    public func updateOffice(_ enabled: Bool, records: ActivationRecords, only: Set<String>? = nil,
                             progress: @escaping @Sendable (Int, Int) -> Void) async -> ActivationResult {
        (try? await updateOfficeThrowing(enabled, records: records, only: only, progress: progress))
            ?? ActivationResult(records: records, succeeded: 0, failed: [], message: "")
    }

    @concurrent
    func updateOfficeThrowing(_ enabled: Bool, records: ActivationRecords, only: Set<String>? = nil,
                              anyLocation: Bool = false,
                              progress: @escaping @Sendable (Int, Int) -> Void) async throws -> ActivationResult {
        let fm = FileManager.default
        var result = records
        if only == nil && !hasTransfer {
            try? fm.removeItem(at: locations.support.appendingPathComponent("office.json"))
            adopt(officeEntries(excluding: records, recovering: true), into: &result, anyLocation: anyLocation)
        }
        let sources = Set(records.inPlace.filter {
            (anyLocation ? (!isInsideFontsFolder($0) && WatchedFolder.detectAppName(forPath: $0) == nil) : isInFontLibrary($0))
                && records.temporary[$0] == nil
        })
        let wanted = enabled ? sources : []
        var claimed = Set(result.office.values.map { $0.path.lowercased() })
        let all = wanted.union(result.office.keys)
        let paths = (only.map { all.intersection($0) } ?? all).sorted()
        guard !paths.isEmpty else {
            progress(0, 0)
            return ActivationResult(records: result, succeeded: 0, failed: [], message: "")
        }

        let conflicts: [String: String] = [:]
        var failedSet = Set<String>()
        var done = 0
        var processed = 0
        let total = paths.count
        progress(0, total)

        func fail(_ source: String) {
            failedSet.insert(source)
        }

        let officeSnapshot = result.office
        let registrar = self.registrar
        let userFonts = locations.userFonts
        let inspected = paths.concurrentMap { source -> InspectedOfficeSource in
            let copy = officeSnapshot[source]
            let stamp = SharedFontStamp(source)
            let owns = copy.map { $0.owns($0.path, in: userFonts) } ?? false
            let originalActive = registrar.isActive(Self.url(source), scope: .persistent)
            let copyActive = copy.map { registrar.isActive(Self.url($0.path), scope: .persistent) } ?? false
            return InspectedOfficeSource(source: source, stamp: stamp, copy: copy, ownsCopy: owns,
                                         originalActive: originalActive, copyActive: copyActive)
        }
        guard !Task.isCancelled else {
            var outcome = ActivationResult(records: result, succeeded: 0, failed: [], message: "")
            outcome.officeConflicts = conflicts
            return outcome
        }

        var disableExisting: [(source: String, copy: OfficeCopy)] = []
        var enableExisting: [(source: String, copy: OfficeCopy, originalActive: Bool)] = []
        var toRemove: [RemovedOfficeItem] = []
        var unregisterOriginals: [String] = []
        var registerOriginals: [String] = []
        var wantPlace: [(info: InspectedOfficeSource, replacedCopy: OfficeCopy?)] = []
        var bySource: [String: InspectedOfficeSource] = [:]
        bySource.reserveCapacity(inspected.count)

        for info in inspected {
            bySource[info.source] = info
            let active = records.inPlace.contains(info.source)
            let isWanted = wanted.contains(info.source)
            if let copy = info.copy {
                let destination = Self.url(copy.path)
                guard destination.standardizedFileURL.deletingLastPathComponent().path == userFonts.standardizedFileURL.path else {
                    fail(info.source)
                    continue
                }
                if !info.ownsCopy {
                    claimed.remove(copy.path.lowercased())
                    result.office[info.source] = nil
                    if isWanted {
                        wantPlace.append((info, nil))
                    } else if active, info.stamp != nil, !info.originalActive {
                        registerOriginals.append(info.source)
                    }
                    continue
                }
                if info.stamp == nil || (isWanted && info.stamp?.digest == copy.digest) {
                    if info.copyActive != active {
                        if active { enableExisting.append((info.source, copy, info.originalActive)) }
                        else { disableExisting.append((info.source, copy)) }
                    } else {
                        if active && info.originalActive {
                            if registrar.isActive(destination, scope: .persistent), copy.owns(copy.path, in: userFonts) {
                                unregisterOriginals.append(info.source)
                            } else {
                                fail(info.source)
                            }
                        }
                        processed += 1
                    }
                    continue
                }
                if isWanted && active {
                    // Place and confirm the renewed copy under a free name before retiring the old copy.
                    wantPlace.append((info, copy))
                } else {
                    toRemove.append(RemovedOfficeItem(source: info.source, copy: copy, wasOn: info.copyActive, replacing: false))
                }
            } else if isWanted {
                wantPlace.append((info, nil))
            }
        }

        if !disableExisting.isEmpty, !Task.isCancelled {
            var stillOwned: [(source: String, copy: OfficeCopy)] = []
            for item in disableExisting {
                if item.copy.owns(item.copy.path, in: userFonts) {
                    stillOwned.append(item)
                } else {
                    claimed.remove(item.copy.path.lowercased())
                    result.office[item.source] = nil
                    processed += 1
                }
            }
            if !stillOwned.isEmpty {
                let stuck = await registrar.setEnabled(stillOwned.map { Self.url($0.copy.path) }, false)
                for item in stillOwned {
                    if stuck.contains(item.copy.path) || registrar.isActive(Self.url(item.copy.path), scope: .persistent) {
                        fail(item.source)
                        if item.copy.owns(item.copy.path, in: userFonts), registrar.isActive(Self.url(item.copy.path), scope: .persistent) {
                            result.inPlace.insert(item.source)
                        }
                    }
                    processed += 1
                }
            }
            progress(processed, total)
        }

        if !enableExisting.isEmpty, !Task.isCancelled {
            let stuck = await registerAndConfirm(enableExisting.map(\.copy.path), scope: .persistent)
            for item in enableExisting {
                if stuck.contains(item.copy.path)
                    || !registrar.isActive(Self.url(item.copy.path), scope: .persistent)
                    || !item.copy.owns(item.copy.path, in: userFonts) {
                    fail(item.source)
                } else if item.originalActive {
                    unregisterOriginals.append(item.source)
                }
                processed += 1
            }
            progress(processed, total)
        }

        if !toRemove.isEmpty, !Task.isCancelled {
            // Register the library original before removing its Office copy so open apps never fall back to a substitute font.
            let restoring = toRemove.filter { records.inPlace.contains($0.source) }
            let origToRegister = restoring.compactMap { item -> String? in
                guard bySource[item.source]?.originalActive != true,
                      SharedFontStamp.Attributes(item.source) != nil else { return nil }
                return item.source
            }
            let stuckOrig = origToRegister.isEmpty ? Set<String>() : await registerAndConfirm(origToRegister, scope: .persistent)
            var removable: [RemovedOfficeItem] = []
            removable.reserveCapacity(toRemove.count)
            for item in toRemove {
                if records.inPlace.contains(item.source) {
                    if stuckOrig.contains(item.source) || !registrar.isActive(Self.url(item.source), scope: .persistent) {
                        fail(item.source)
                        processed += 1
                        continue
                    }
                }
                removable.append(item)
            }
            let outcomes = try await removeOfficeBatch(removable)
            for outcome in outcomes {
                let source = outcome.item.source
                if outcome.removed {
                    claimed.remove(outcome.item.copy.path.lowercased())
                    result.office[source] = nil
                    done += 1
                    processed += 1
                } else {
                    fail(source)
                    if outcome.item.copy.owns(outcome.item.copy.path, in: userFonts),
                       registrar.isActive(Self.url(outcome.item.copy.path), scope: .persistent) {
                        result.inPlace.insert(source)
                        if records.inPlace.contains(source), bySource[source]?.originalActive != true {
                            unregisterOriginals.append(source)
                        }
                    }
                    processed += 1
                }
            }
            progress(processed, total)
        }

        var toStage: [(info: InspectedOfficeSource, stamp: SharedFontStamp, destination: URL, replacedCopy: OfficeCopy?)] = []
        var restoredToEnable: [(source: String, copy: OfficeCopy, originalActive: Bool, replacedCopy: OfficeCopy?, adoptedExisting: Bool)] = []
        var retireAfterRenewal: [RemovedOfficeItem] = []

        // Recover any marked copies or temp/holding files already in ~/Library/Fonts for requested sources.
        var recoveredBySource: [String: [OfficeCopy]] = [:]
        var tempBySource: [String: [OfficeCopy]] = [:]
        if !wantPlace.isEmpty {
            let wantedSources = Set(wantPlace.map(\.info.source))
            let recordedPaths = Set(result.office.values.map { $0.path.lowercased() })
            if let names = try? fm.contentsOfDirectory(atPath: userFonts.path) {
                for name in names.sorted() {
                    let isOfficeTemp = name.hasPrefix(".office-") && name.hasSuffix(".tmp")
                    guard !name.hasPrefix(".") || isOfficeTemp else { continue }
                    let path = userFonts.appendingPathComponent(name, isDirectory: false).path
                    guard !recordedPaths.contains(path.lowercased()),
                          let recovered = OfficeCopy.recover(path, support: locations.support),
                          let origin = recovered.origin,
                          wantedSources.contains(origin.path) else { continue }
                    if isOfficeTemp {
                        tempBySource[origin.path, default: []].append(recovered)
                    } else {
                        recoveredBySource[origin.path, default: []].append(recovered)
                    }
                }
            }
        }

        for (info, replacedCopy) in wantPlace {
            if Task.isCancelled { break }
            guard let stamp = info.stamp else {
                processed += 1
                continue
            }
            for tempCopy in tempBySource[info.source] ?? [] {
                retireAfterRenewal.append(RemovedOfficeItem(source: info.source, copy: tempCopy, wasOn: false, replacing: true))
            }
            let original = Self.url(info.source)
            let defaultDest = locations.userFonts.appendingPathComponent(original.lastPathComponent, isDirectory: false)
            var adopted: OfficeCopy?
            let recoveredList = recoveredBySource[info.source] ?? []
            if let match = recoveredList.first(where: { !claimed.contains($0.path.lowercased()) && $0.digest == stamp.digest }) {
                adopted = match
                for stray in recoveredList where stray.path != match.path {
                    retireAfterRenewal.append(RemovedOfficeItem(source: info.source, copy: stray, wasOn: registrar.isActive(Self.url(stray.path), scope: .persistent), replacing: true))
                }
            } else {
                for stray in recoveredList {
                    retireAfterRenewal.append(RemovedOfficeItem(source: info.source, copy: stray, wasOn: registrar.isActive(Self.url(stray.path), scope: .persistent), replacing: true))
                }
                var candidates: [String] = []
                if replacedCopy == nil, let expected = info.copy?.path { candidates.append(expected) }
                if !candidates.contains(defaultDest.path) { candidates.append(defaultDest.path) }
                for candidate in candidates where !claimed.contains(candidate.lowercased()) && fm.fileExists(atPath: candidate) {
                    if let refreshed = OfficeCopy.restored(candidate, source: info.source, stamp: stamp,
                                                           support: locations.support, in: userFonts, expectedPath: info.copy?.path) {
                        adopted = refreshed
                        break
                    }
                }
            }
            if let refreshed = adopted {
                claimed.insert(refreshed.path.lowercased())
                if registrar.isActive(Self.url(refreshed.path), scope: .persistent), refreshed.owns(refreshed.path, in: userFonts) {
                    result.office[info.source] = refreshed
                    if info.originalActive { unregisterOriginals.append(info.source) }
                    if let old = replacedCopy {
                        retireAfterRenewal.append(RemovedOfficeItem(source: info.source, copy: old, wasOn: info.copyActive, replacing: true))
                    }
                    done += 1
                    processed += 1
                } else {
                    restoredToEnable.append((info.source, refreshed, info.originalActive, replacedCopy, !recoveredList.isEmpty))
                }
                continue
            }
            let destination = Self.uniqueURL(for: original.lastPathComponent, in: locations.userFonts, taken: claimed)
            claimed.insert(destination.path.lowercased())
            toStage.append((info, stamp, destination, replacedCopy))
        }

        if !restoredToEnable.isEmpty, !Task.isCancelled {
            let stuck = await registerAndConfirm(restoredToEnable.map(\.copy.path), scope: .persistent)
            for item in restoredToEnable {
                if stuck.contains(item.copy.path)
                    || !registrar.isActive(Self.url(item.copy.path), scope: .persistent)
                    || !item.copy.owns(item.copy.path, in: userFonts) {
                    claimed.remove(item.copy.path.lowercased())
                    fail(item.source)
                } else {
                    result.office[item.source] = item.copy
                    if item.originalActive { unregisterOriginals.append(item.source) }
                    if let old = item.replacedCopy {
                        retireAfterRenewal.append(RemovedOfficeItem(source: item.source, copy: old, wasOn: true, replacing: true))
                    }
                    done += 1
                }
                processed += 1
            }
            progress(processed, total)
        }

        if !toStage.isEmpty, !Task.isCancelled {
            let support = locations.support
            let officeID: UUID?
            do {
                try fm.createDirectory(at: userFonts, withIntermediateDirectories: true)
                officeID = try OfficeCopy.identity(support)
            } catch {
                officeID = nil
                for item in toStage {
                    claimed.remove(item.destination.path.lowercased())
                    fail(item.info.source)
                    if item.replacedCopy == nil, records.inPlace.contains(item.info.source), !item.info.originalActive {
                        registerOriginals.append(item.info.source)
                    }
                }
            }

            if let officeID {
                var stagedItems: [StagedOfficeItem] = []
                stagedItems.reserveCapacity(toStage.count)
                let hook = settleFileHook
                let stageOne: @Sendable ((info: InspectedOfficeSource, stamp: SharedFontStamp, destination: URL, replacedCopy: OfficeCopy?)) throws -> StagedOfficeItem? = { item in
                    let fm = FileManager.default
                    let staged = userFonts.appendingPathComponent(".office-\(UUID()).tmp", isDirectory: false)
                    do {
                        try Self.runFileHook(hook, .stageCopy(source: item.info.source, destination: staged.path), after: false)
                        try fm.copyItem(at: Self.url(item.info.source), to: staged)
                        Self.unlock(staged)
                        guard let made = SharedFontStamp(staged.path), made == item.stamp else {
                            try? fm.removeItem(at: staged)
                            return nil
                        }
                        let copy = try OfficeCopy.marked(staged.path, path: item.destination.path, stamp: made,
                                                         source: item.info.source, sourceInode: item.stamp.attributes.inode, officeID: officeID)
                        try Self.runFileHook(hook, .stageCopy(source: item.info.source, destination: staged.path), after: true)
                        return StagedOfficeItem(source: item.info.source, destination: item.destination,
                                                staged: staged, copy: copy, originalActive: item.info.originalActive,
                                                replacedCopy: item.replacedCopy)
                    } catch let stop as SettleHookAbort {
                        throw stop
                    } catch {
                        try? fm.removeItem(at: staged)
                        return nil
                    }
                }
                let chunkSize = 64
                for start in stride(from: 0, to: toStage.count, by: chunkSize) {
                    if Task.isCancelled {
                        for item in toStage[start..<toStage.count] { claimed.remove(item.destination.path.lowercased()) }
                        break
                    }
                    let chunk = Array(toStage[start..<min(start + chunkSize, toStage.count)])
                    let results: [(source: String, staged: StagedOfficeItem?)]
                    if hook != nil {
                        var serial: [(source: String, staged: StagedOfficeItem?)] = []
                        serial.reserveCapacity(chunk.count)
                        for item in chunk {
                            serial.append((item.info.source, try stageOne(item)))
                        }
                        results = serial
                    } else {
                        results = chunk.concurrentMap { item in
                            (item.info.source, try? stageOne(item))
                        }
                    }
                    for (item, stagedResult) in zip(chunk, results) {
                        if let staged = stagedResult.staged {
                            stagedItems.append(staged)
                        } else {
                            claimed.remove(item.destination.path.lowercased())
                            fail(item.info.source)
                            if item.replacedCopy == nil, records.inPlace.contains(item.info.source), !item.info.originalActive {
                                registerOriginals.append(item.info.source)
                            }
                        }
                    }
                    progress(min(total, processed + stagedItems.count / 2), total)
                }

                if Task.isCancelled {
                    for item in stagedItems {
                        try? fm.removeItem(at: item.staged)
                        claimed.remove(item.destination.path.lowercased())
                    }
                } else if !stagedItems.isEmpty {
                    // Register and verify the Office copy before unregistering the original so open apps never fall back to a substitute font.
                    var movedItems: [StagedOfficeItem] = []
                    movedItems.reserveCapacity(stagedItems.count)
                    for item in stagedItems {
                        try Self.runFileHook(hook, .moveCopyIn(staged: item.staged.path, destination: item.destination.path), after: false)
                        if Self.renameExclusively(item.staged.path, to: item.destination.path) {
                            try Self.runFileHook(hook, .moveCopyIn(staged: item.staged.path, destination: item.destination.path), after: true)
                            movedItems.append(item)
                        } else {
                            try? fm.removeItem(at: item.staged)
                            claimed.remove(item.destination.path.lowercased())
                            fail(item.source)
                            if item.replacedCopy == nil, records.inPlace.contains(item.source), !item.originalActive { registerOriginals.append(item.source) }
                        }
                    }
                    if !movedItems.isEmpty {
                        let stuckCopies = await registerAndConfirm(movedItems.map(\.destination.path), scope: .persistent)
                        let verified = movedItems.concurrentMap { item -> Bool in
                            guard !stuckCopies.contains(item.destination.path) else { return false }
                            return registrar.isActive(item.destination, scope: .persistent) && item.copy.owns(item.destination.path, in: userFonts)
                        }
                        var rollback: [RemovedOfficeItem] = []
                        var confirmedOriginals: [StagedOfficeItem] = []
                        for (item, isGood) in zip(movedItems, verified) {
                            if isGood {
                                result.office[item.source] = item.copy
                                if item.originalActive { confirmedOriginals.append(item) }
                                if let old = item.replacedCopy {
                                    retireAfterRenewal.append(RemovedOfficeItem(source: item.source, copy: old, wasOn: true, replacing: true))
                                }
                                done += 1
                            } else {
                                rollback.append(RemovedOfficeItem(source: item.source, copy: item.copy, wasOn: false, replacing: true, deleteIfChanged: true))
                                fail(item.source)
                            }
                            processed += 1
                        }
                        if !confirmedOriginals.isEmpty {
                            let stuckOriginals = await registrar.unregister(confirmedOriginals.map { Self.url($0.source) }, scope: .persistent)
                            for item in confirmedOriginals where stuckOriginals.contains(item.source) && registrar.isActive(Self.url(item.source), scope: .persistent) {
                                // Original refused retirement: undo the newly added copy so only one version stays active.
                                result.office[item.source] = item.replacedCopy
                                retireAfterRenewal.removeAll { $0.source == item.source && $0.copy.path == item.replacedCopy?.path }
                                rollback.append(RemovedOfficeItem(source: item.source, copy: item.copy, wasOn: false, replacing: true, deleteIfChanged: true))
                                fail(item.source)
                            }
                        }
                        if !rollback.isEmpty {
                            let rolled = try await removeOfficeBatch(rollback)
                            for item in rolled {
                                if item.removed {
                                    claimed.remove(item.item.copy.path.lowercased())
                                    if result.office[item.item.source] == nil,
                                       records.inPlace.contains(item.item.source),
                                       bySource[item.item.source]?.originalActive != true,
                                       SharedFontStamp.Attributes(item.item.source) != nil {
                                        registerOriginals.append(item.item.source)
                                    }
                                }
                            }
                        }
                    }
                    progress(processed, total)
                }
            }
        }

        let readyToRetire = retireAfterRenewal.filter { !failedSet.contains($0.source) }
        if !readyToRetire.isEmpty {
            let retired = try await removeOfficeBatch(readyToRetire)
            for outcome in retired {
                if outcome.removed {
                    claimed.remove(outcome.item.copy.path.lowercased())
                } else {
                    fail(outcome.item.source)
                }
            }
        }

        if !unregisterOriginals.isEmpty {
            let stuckOriginals = await registrar.unregister(unregisterOriginals.map(Self.url), scope: .persistent)
            var undoCopies: [RemovedOfficeItem] = []
            for orig in stuckOriginals where registrar.isActive(Self.url(orig), scope: .persistent) {
                if let copy = result.office[orig], copy.owns(copy.path, in: userFonts),
                   registrar.isActive(Self.url(copy.path), scope: .persistent) {
                    undoCopies.append(RemovedOfficeItem(source: orig, copy: copy, wasOn: false, replacing: true, deleteIfChanged: true))
                    result.office[orig] = nil
                }
                fail(orig)
            }
            if !undoCopies.isEmpty {
                let undone = try await removeOfficeBatch(undoCopies)
                for outcome in undone where !outcome.removed {
                    result.office[outcome.item.source] = outcome.item.copy
                }
            }
        }

        let uniqueRegisterOriginals = Array(Set(registerOriginals)).sorted().filter {
            result.office[$0] == nil && SharedFontStamp.Attributes($0) != nil && !registrar.isActive(Self.url($0), scope: .persistent)
        }
        if !uniqueRegisterOriginals.isEmpty {
            let stuck = await registerAndConfirm(uniqueRegisterOriginals, scope: .persistent)
            for source in uniqueRegisterOriginals {
                if stuck.contains(source) {
                    fail(source)
                } else if !failedSet.contains(source), records.inPlace.contains(source), !wanted.contains(source) {
                    done += 1
                }
            }
        }

        progress(total, total)
        var outcome = ActivationResult(records: result, succeeded: done, failed: paths.filter(failedSet.contains), message: "")
        outcome.officeConflicts = conflicts
        return outcome
    }
}
