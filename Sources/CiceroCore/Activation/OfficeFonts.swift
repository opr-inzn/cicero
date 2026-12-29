import Foundation
import Synchronization

public struct OfficeCopy: Codable, Equatable, Sendable {
    public var sharedDigest: String { digest.base64EncodedString() }
    public static func transferMessage(single: Bool, active: Bool, installed: Bool, synced: Bool) -> String {
        guard active, synced || installed else { return "" }
        if installed {
            return single ? String(localized: "On this Mac it stays active and keeps working in Microsoft Office.") : String(localized: "Active fonts stay active and keep working in Microsoft Office.")
        }
        return single ? String(localized: "On this Mac it stays active.") : String(localized: "Active fonts stay active.")
    }

    public let path: String
    let inode: UInt64
    let volume: Int64
    let modified: Int64
    private let size: Int64?
    let digest: Data
    private let mark: String?
    let made: Bool?
    public private(set) var sourceInode: UInt64?
    public private(set) var sourceVolume: Int64?
    public let sourceVolumeUUID: String?
    public private(set) var sourceModified: Int64?
    public let sourceDigest: Data?
    private static let attribute = "com.maximilianinzinger.Cicero.copy"

    init(path: String, stamp: SharedFontStamp, mark: String? = nil,
         sourceInode: UInt64? = nil, sourceVolume: Int64? = nil,
         sourceVolumeUUID: String? = nil, sourceModified: Int64? = nil, sourceDigest: Data? = nil, made: Bool? = nil) {
        self.made = made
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

    func isOlder(than source: stat) -> Bool {
        let modified = Int64(source.st_mtimespec.tv_sec) &* 1_000_000_000 &+ Int64(source.st_mtimespec.tv_nsec)
        return sourceModified.map { $0 / 100 } != modified / 100 || size != Int64(source.st_size)
    }

    func matching(_ source: SharedFontStamp.Attributes) -> Self {
        var copy = self
        (copy.sourceInode, copy.sourceVolume, copy.sourceModified) = (source.inode, source.volume, source.modified)
        return copy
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

    static func marked(_ staged: String, path: String, stamp: SharedFontStamp, support: URL? = nil, source: String? = nil, sourceInode: UInt64? = nil, stagedSource: String? = nil, officeID: UUID? = nil, made: Bool? = nil) throws -> Self {
        var mark = UUID().uuidString
        let file = stagedSource ?? source
        let srcAttrs = file.flatMap { SharedFontStamp.Attributes($0) }
        let resolvedSourceInode = sourceInode ?? srcAttrs?.inode
        if let source, let id = try officeID ?? support.map(identity) {
            mark += ":\(id):\(stamp.attributes.inode):\(stamp.digest.base64EncodedString()):\(resolvedSourceInode ?? 0):\(source)"
        }
        let result = mark.withCString { setxattr(staged, attribute, $0, mark.utf8.count, 0, XATTR_NOFOLLOW) }
        guard result == 0 else { throw CocoaError(.fileWriteUnknown) }
        return Self(path: path, stamp: stamp, mark: mark,
                    sourceInode: resolvedSourceInode,
                    sourceVolume: srcAttrs?.volume,
                    sourceVolumeUUID: file.flatMap(volumeUUID(for:)),
                    sourceModified: srcAttrs?.modified,
                    sourceDigest: source != nil ? stamp.digest : nil, made: made)
    }

    var origin: (inode: UInt64, path: String)? {
        guard let parts = mark?.split(separator: ":", maxSplits: 5), parts.count == 6, let inode = UInt64(parts[4]) else { return nil }
        return (inode, String(parts[5]))
    }

    static func unmark(_ path: String) {
        _ = removexattr(path, attribute, XATTR_NOFOLLOW)
    }

    private static func readMarkParts(_ path: String, support: URL) -> (mark: String, parts: [Substring], officeID: UUID)? {
        var bytes = [UInt8](repeating: 0, count: 4096)
        let count = getxattr(path, attribute, &bytes, bytes.count, 0, XATTR_NOFOLLOW)
        guard count > 0, let mark = String(bytes: bytes.prefix(count), encoding: .utf8) else { return nil }
        let parts = mark.split(separator: ":", maxSplits: 5)
        guard parts.count == 6, UUID(uuidString: String(parts[0])) != nil,
              let idText = try? String(contentsOf: support.appendingPathComponent("office-id"), encoding: .utf8),
              let officeID = UUID(uuidString: idText), parts[1] == idText else { return nil }
        return (mark, parts, officeID)
    }

    static func recover(_ path: String, support: URL) -> Self? {
        guard let (mark, parts, _) = readMarkParts(path, support: support),
              let stamp = SharedFontStamp(path), UInt64(parts[2]) == stamp.attributes.inode,
              parts[3] == stamp.digest.base64EncodedString() else { return nil }
        let srcPath = String(parts[5]), srcAttrs = SharedFontStamp.Attributes(srcPath)
        return Self(path: path, stamp: stamp, mark: mark,
                    sourceInode: UInt64(parts[4]) ?? srcAttrs?.inode, sourceVolume: srcAttrs?.volume,
                    sourceVolumeUUID: volumeUUID(for: srcPath), sourceModified: srcAttrs?.modified, sourceDigest: stamp.digest)
    }

    static func restored(_ path: String, source: String, stamp: SharedFontStamp, support: URL, in folder: URL, expectedPath: String?) -> Self? {
        guard URL(fileURLWithPath: path, isDirectory: false).standardizedFileURL.deletingLastPathComponent().path == folder.standardizedFileURL.path,
              let (_, parts, officeID) = readMarkParts(path, support: support),
              path == expectedPath || String(parts[5]) == source,
              let current = SharedFontStamp(path), current.digest == stamp.digest,
              parts[3] == current.digest.base64EncodedString() else { return nil }
        return try? marked(path, path: path, stamp: current, source: source, sourceInode: stamp.attributes.inode, officeID: officeID)
    }

    func matchesForScan(onRelocated: () -> Void = {}) -> Bool {
        guard let current = SharedFontStamp.Attributes(path) else { return false }
        guard current.inode == inode, current.modified == modified, current.size == size, let mark else { return owns(path, onRelocated: onRelocated) }
        return hasMark(mark, at: path, onRelocated: onRelocated)
    }

    private var markParts: (inode: UInt64, digest: String)? {
        guard let parts = mark?.split(separator: ":", maxSplits: 5), parts.count == 6,
              let markInode = UInt64(parts[2]) else { return nil }
        return (markInode, String(parts[3]))
    }

    func canActivateOffline(_ source: String, in folder: URL) -> Bool {
        guard WatchedFolder.detectAppName(forPath: source) == nil,
              let attributes = SharedFontStamp.Attributes(source, online: true),
              sourceInode == attributes.inode,
              sourceModified == attributes.modified, size == attributes.size, sourceDigest == digest,
              sourceVolumeUUID.map({ $0 == Self.volumeUUID(for: source) }) ?? (sourceVolume == attributes.volume) else { return false }
        return owns(path, in: folder)
    }

    func owns(_ file: String, in folder: URL? = nil, onRelocated: () -> Void = {}) -> Bool {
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
        return hasMark(mark, at: file, onRelocated: onRelocated)
    }

    private func hasMark(_ mark: String, at file: String, onRelocated: () -> Void) -> Bool {
        var bytes = [UInt8](repeating: 0, count: max(mark.utf8.count, 4096))
        let count = getxattr(file, Self.attribute, &bytes, bytes.count, 0, XATTR_NOFOLLOW)
        guard count > 0 else { return false }
        let actual = bytes.prefix(count)
        if actual.elementsEqual(mark.utf8) { return true }
        // A stop after changing the origin can leave the saved record with the previous path and inode.
        let parts = mark.split(separator: ":", maxSplits: 5)
        guard parts.count == 6 else { return false }
        let current = actual.split(separator: 58, maxSplits: 5)
        guard current.count == 6, zip(current.prefix(4), parts).allSatisfy({ $0.elementsEqual($1.utf8) }) else { return false }
        onRelocated()
        return true
    }

    func reclaim(source: String, locations: Locations) -> Self? {
        guard let mark, origin != nil,
              URL(fileURLWithPath: path).deletingLastPathComponent().path == locations.userFonts.path,
              let original = SharedFontStamp(source), original.digest == digest,
              let local = SharedFontStamp(path), local.digest == digest, local.attributes.inode == inode,
              local.attributes.volume == volume, local.attributes.modified == modified else { return nil }
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_ino == inode, Int64(info.st_dev) == volume,
              SharedFontStamp.Attributes(source) == original.attributes, SharedFontStamp.Attributes(path) == local.attributes else { return nil }
        let identity = mark.split(separator: ":", maxSplits: 4).prefix(4).joined(separator: ":")
        let updated = "\(identity):\(original.attributes.inode):\(source)"
        let copy = Self(path: path, stamp: local, mark: updated, sourceInode: original.attributes.inode,
                        sourceVolume: original.attributes.volume, sourceVolumeUUID: Self.volumeUUID(for: source),
                        sourceModified: original.attributes.modified, sourceDigest: digest, made: made)
        guard updated.withCString({ fsetxattr(fd, Self.attribute, $0, updated.utf8.count, 0, XATTR_CREATE) }) == 0 ||
              errno == EEXIST && copy.owns(path) else { return nil }
        return copy
    }

    func relocatingSource(to source: String, in folder: URL) -> Self {
        guard let mark, origin != nil, let original = SharedFontStamp(source), original.digest == digest,
              let uuid = Self.volumeUUID(for: source), let file = try? FileHandle(forReadingFrom: URL(fileURLWithPath: path)) else { return self }
        defer { try? file.close() }
        var info = stat()
        guard fstat(file.fileDescriptor, &info) == 0, info.st_ino == inode,
              owns(path, in: folder), let stamp = SharedFontStamp(path), stamp.digest == digest,
              stamp.attributes.inode == inode, Int64(info.st_dev) == stamp.attributes.volume,
              SharedFontStamp.Attributes(source) == original.attributes else { return self }
        let identity = mark.split(separator: ":", maxSplits: 4).prefix(4).joined(separator: ":")
        let updated = "\(identity):\(original.attributes.inode):\(source)"
        guard updated.withCString({ fsetxattr(file.fileDescriptor, Self.attribute, $0, updated.utf8.count, 0, XATTR_REPLACE) }) == 0 else { return self }
        return Self(path: path, stamp: stamp, mark: updated, sourceInode: original.attributes.inode,
                    sourceVolume: original.attributes.volume, sourceVolumeUUID: uuid,
                    sourceModified: original.attributes.modified, sourceDigest: original.digest, made: made)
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
    @concurrent func relocatedCopies(_ copies: [String: OfficeCopy], stale: Set<String>) async -> [String: OfficeCopy] {
        var repairs: [String: OfficeCopy] = [:]
        for (path, copy) in copies {
            guard let origin = copy.origin, origin.path != path || stale.contains(path), isInFontLibrary(path) else { continue }
            let updated = copy.relocatingSource(to: path, in: locations.userFonts)
            if updated != copy { repairs[path] = updated }
        }
        return repairs
    }

    @concurrent public func takesOffice(_ folder: WatchedFolder) async -> Bool {
        WatchedFolder.detectAppName(forPath: folder.path) == nil && !isInsideFontsFolder(folder.path + "/") && Reachability.isOnLocalDisk(folder.path)
            && OfficeCopy.volumeUUID(for: folder.path) != nil
    }

    @concurrent public func takingOffice(_ paths: [String]) async -> Set<String> {
        var taking = Set<String>()
        for path in paths where await takesOffice(WatchedFolder(path: path)) { taking.insert(path) }
        return taking
    }

    public func officeFolder(_ path: String) -> WatchedFolder? {
        isInFontLibrary(path) ? nil : identityFolders.filter { path.hasPrefix($0.path + "/") }.max { $0.path.count < $1.path.count }
    }

    public func officeChoice(_ path: String) -> Bool? { officeFolder(path)?.inOffice }

    public func copiesToEnd(in library: Library, records: ActivationRecords) -> Set<String> {
        guard identityFolders.contains(where: { $0.inOffice == false }) else { return [] }
        return Set(records.office.keys.filter { officeChoice($0) == false }).subtracting(library.unavailableOfficeSources).subtracting(library.missingOfficeSources)
    }

    @concurrent func lostCopies(among paths: Set<String>, records: ActivationRecords) async -> Set<String> {
        let lost = paths.filter { path in
            guard let copy = records.office[path], records.unsettled[path] == nil, SharedFontStamp.Attributes(path) != nil,
                  let volume = copy.sourceVolumeUUID, OfficeCopy.volumeUUID(for: path) == volume,
                  Self.isAbsent(copy.path) || Self.isNoFile(copy.path) || SharedFontStamp(copy.path) != nil else { return false }
            return !copy.owns(copy.path, in: locations.userFonts) && !registrar.isActive(Self.url(path), scope: .persistent)
        }
        return lost.subtracting(untrackedOfficeCopies(for: lost, records: records).published.keys)
    }

    private static func isNoFile(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0 && info.st_mode & S_IFMT != S_IFREG
    }

    @concurrent public func followMoved(_ moved: [String: String], records: ActivationRecords) async -> ActivationRecords {
        var records = records
        for (old, new) in moved where records.unsettled[old] == nil && records.office[new] == nil && Self.isAbsent(old) {
            guard let copy = records.office[old]?.relocatingSource(to: new, in: locations.userFonts), copy.origin?.path == new else { continue }
            records.follow(copy, from: old, to: new)
        }
        return records
    }

    @concurrent public func dropCopies(_ paths: Set<String>, records: ActivationRecords, onlyDeleted: Bool = false) async -> ActivationRecords {
        var records = records
        let gone = records.office.filter { path, copy in
            paths.contains(path) && records.unsettled[path] == nil && (!onlyDeleted || Self.isDeleted(path, on: copy.sourceVolumeUUID))
        }
        let left = untrackedOfficeCopies(for: Set(gone.keys), records: records)
        let copies = gone.map { ($0.key, $0.value) } + (Array(left.published) + Array(left.temp)).flatMap { path, copies in copies.map { (path, $0) } }
        let items = copies.map { RemovedOfficeItem(source: $0, copy: $1, wasOn: isOn($1.path), replacing: false) }
        guard (try? await removeOfficeBatch(items)) != nil else { return records }
        for (path, copy) in gone where !copy.owns(copy.path, in: locations.userFonts) {
            records.office[path] = nil
            records.inPlace.remove(path)
        }
        return records
    }

    static func folderLeft(of path: String) -> String {
        var folder = url(path).deletingLastPathComponent()
        while folder.path != "/", isAbsent(folder.path) { folder.deleteLastPathComponent() }
        return folder.path
    }

    @concurrent public func letGo(_ paths: [String]) async -> Set<String> {
        let gone = paths.filter(Self.isAbsent)
        return Set(gone).subtracting(await registrar.unregister(gone.map(Self.url), scope: .persistent)).filter(Self.isAbsent)
    }

    @concurrent public func present(_ paths: [String]) async -> Set<String> { Set(paths.filter(Self.exists)) }

    static func isDeleted(_ path: String, on volume: String?) -> Bool {
        guard let volume, isAbsent(path) else { return false }
        return OfficeCopy.volumeUUID(for: LibraryScanner.realPath(folderLeft(of: path))) == volume
    }

    @concurrent func officeSources(among paths: Set<String>) async -> (fit: Set<String>, full: Set<String>) {
        var fit = paths.filter(isInFontLibrary), full = Set<String>(), known = [Int64: Bool](), folder = locations.userFonts
        guard identityFolders.contains(where: { $0.inOffice == true }) else { return (fit, full) }
        while folder.path != "/", Self.isAbsent(folder.path) { folder.deleteLastPathComponent() }
        let disk = Self.disk(of: folder.path).map { Int64($0) }
        var space = SharedDownload.freeSpace(folder) - officeReserve
        for path in paths.sorted() where officeChoice(path) == true && WatchedFolder.detectAppName(forPath: path) == nil && !isInsideFontsFolder(path) {
            guard Reachability.isOnLocalDisk(path), let file = SharedFontStamp.Attributes(path) else { continue }
            // Without its volume’s ID a copy could never be told from the last file of a font and deleted.
            let isKnown = known[file.volume] ?? (OfficeCopy.volumeUUID(for: path) != nil)
            known[file.volume] = isKnown
            guard isKnown else { continue }
            if file.volume != disk {
                guard file.size < space else { full.insert(path); continue }
                space -= file.size
            }
            fit.insert(path)
        }
        return (fit, full)
    }

    @concurrent public func officeCandidates(in library: Library, records: ActivationRecords,
                                             among paths: Set<String>? = nil) async -> (paths: Set<String>, mixed: Set<String>, full: Set<String>) {
        let hasLibrary = library.unavailableFolders[WatchedFolder.fontLibraryID] == nil
        let wanted = (paths ?? records.inPlace).filter { path in
            records.canMakeAvailable(path) && library.activePaths.contains(path) && (hasLibrary || !isInFontLibrary(path))
                && !library.offlinePaths.contains(path) && !library.unavailableOfficeSources.contains(path)
                && !library.missingOfficeSources.contains(path) && WatchedFolder.detectAppName(forPath: path) == nil
        }
        let (fit, full) = await officeSources(among: wanted)
        let candidates = fit.filter { path in
            !Reachability.isOnlineOnly(path) && FileManager.default.isReadableFile(atPath: path)
                && (paths == nil || registrar.isActive(URL(fileURLWithPath: path), scope: .persistent))
        }
        // Copying a collection would turn on its disabled faces as well.
        let mixed = listedOff(candidates.filter { ["ttc", "otc"].contains(($0 as NSString).pathExtension.lowercased()) }.sorted())
        return (candidates.subtracting(mixed), mixed, full)
    }

    @concurrent public func turnOnCopies(_ copies: [OfficeCopy]) async {
        let off = copies.filter { !isOn($0.path) && $0.owns($0.path, in: locations.userFonts) }
        _ = await registerAndConfirm(off.map(\.path), scope: .persistent)
    }

    func discardStagingCopy(_ path: String, keeping source: String) {
        guard SharedFontStamp.Attributes(path) != nil, !Self.removeVerifiedDuplicate(path, keeping: source) else { return }
        try? recoverFont(path, named: Self.url(source).lastPathComponent)
    }

    func officeEntries(excluding records: ActivationRecords, recovering: Bool = false) -> [String: OfficeCopy] {
        let known = Set(records.office.values.map(\.path))
        let names = (try? FileManager.default.contentsOfDirectory(atPath: locations.userFonts.path)) ?? []
        var copies: [String: OfficeCopy] = [:]
        for name in names {
            let file = locations.userFonts.appendingPathComponent(name, isDirectory: false)
            guard !known.contains(file.path), let copy = OfficeCopy.recover(file.path, support: locations.support), let source = copy.origin?.path else { continue }
            if file.lastPathComponent.hasPrefix(".office-") && file.pathExtension == "tmp" {
                guard recovering else { continue }
                discardStagingCopy(file.path, keeping: source)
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

    func completingOffice(_ change: ActivationResult, only: Set<String>, deferred: Set<String> = [], keepingCopies: Bool = false, replacedOriginals: [String: String] = [:]) async -> ActivationResult {
        guard !only.isEmpty, keepingCopies || officeEnabled || !change.records.office.isEmpty else { return change }
        let updated = (try? await updateOfficeThrowing(keepingCopies || officeEnabled, records: change.records, only: only,
                                                      anyLocation: keepingCopies, replacedOriginals: replacedOriginals) { _, _ in })
            ?? ActivationResult(records: change.records, succeeded: 0, failed: Array(only), message: "")
        var result = change
        result.records = updated.records
        result.failed += updated.failed
        if !deferred.isEmpty, !updated.failed.isEmpty {
            for path in updated.failed where deferred.contains(path) {
                let copyActive = result.records.office[path].map { registrar.isActive(Self.url($0.path), scope: .persistent) } ?? false
                if !copyActive && !registrar.isActive(Self.url(path), scope: .persistent) {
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

    func untrackedOfficeCopies(for sources: Set<String>, records: ActivationRecords) -> (published: [String: [OfficeCopy]], temp: [String: [OfficeCopy]]) {
        guard !sources.isEmpty, let names = try? FileManager.default.contentsOfDirectory(atPath: locations.userFonts.path) else { return ([:], [:]) }
        let recorded = Set(records.office.values.map { $0.path.lowercased() })
        var published: [String: [OfficeCopy]] = [:], temp: [String: [OfficeCopy]] = [:]
        for name in names.sorted() {
            let isTemp = name.hasPrefix(".office-") && name.hasSuffix(".tmp")
            guard !name.hasPrefix(".") || isTemp else { continue }
            let path = locations.userFonts.appendingPathComponent(name, isDirectory: false).path
            guard !recorded.contains(path.lowercased()), let copy = OfficeCopy.recover(path, support: locations.support),
                  let origin = copy.origin, sources.contains(origin.path) else { continue }
            if isTemp { temp[origin.path, default: []].append(copy) } else { published[origin.path, default: []].append(copy) }
        }
        return (published, temp)
    }

    private struct InspectedOfficeSource: Sendable {
        let source: String; let stamp: SharedFontStamp?; let copy: OfficeCopy?
        let ownsCopy, originalActive, copyActive: Bool
    }

    struct RemovedOfficeItem: Sendable {
        let source: String
        let copy: OfficeCopy
        let wasOn: Bool
        let replacing: Bool
        var trashedOriginal: String?
    }

    private struct StagedOfficeItem: Sendable {
        let source: String; let destination, staged: URL; let copy: OfficeCopy
        let originalActive: Bool; let replacedCopy: OfficeCopy?
    }

    struct RemovalResult: Sendable { let item: RemovedOfficeItem; let removed, restoreRegistration: Bool }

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
        _ item: RemovedOfficeItem, isOwned: Bool, stuck: Set<String>, registrar: any FontRegistrar,
        userFonts: URL, recoveredDir: URL, isLibrary: Bool, hook: (@Sendable (SettleFileAction, Bool) throws -> Void)?
    ) throws -> RemovalResult {
        let path = item.copy.path, url = Self.url(path), fm = FileManager.default
        guard isOwned, !stuck.contains(path), !registrar.isActive(url) else {
            return RemovalResult(item: item, removed: false, restoreRegistration: false)
        }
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
            let sourceUUID = OfficeCopy.volumeUUID(for: item.source)
            let known = sourceUUID != nil && sourceUUID == item.copy.sourceVolumeUUID && OfficeCopy.volumeUUID(for: holding.path) != nil
            let inTrash = item.trashedOriginal.map {
                OfficeCopy.volumeUUID(for: $0) != nil && Self.isIdenticalCopy(holding.path, of: $0)
            } ?? false
            let deleteDirectly = known && (inTrash || Self.isIdenticalCopy(holding.path, of: item.source)
                || (item.replacing && !isLibrary && SharedFontStamp(item.source) != nil))
            if deleteDirectly {
                try runFileHook(hook, .removeCopy(path: holding.path), after: false)
                try fm.removeItem(at: holding)
                try runFileHook(hook, .removeCopy(path: holding.path), after: true)
            } else {
                try Self.recoverFontFile(holding.path, named: url.lastPathComponent, into: recoveredDir, hook: hook)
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
            return RemovalResult(item: item, removed: false, restoreRegistration: !alreadyHeld && item.wasOn && item.copy.owns(path, in: userFonts))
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
                              anyLocation: Bool = false, replacedOriginals: [String: String] = [:],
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

        let copyError = Mutex<String?>(nil)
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
            // Another drive can have the same name and a file at the same path.
            let isOther = copy?.sourceVolumeUUID != nil && !Reachability.drive(of: source).isEmpty && OfficeCopy.volumeUUID(for: source) != copy?.sourceVolumeUUID
            let stamp = isOther ? nil : SharedFontStamp(source)
            let owns = copy.map { $0.owns($0.path, in: userFonts) } ?? false
            let originalActive = records.unsettled[source]?.allowInPlace == true
                ? isOn(source) : registrar.isActive(Self.url(source), scope: .persistent)
            let copyActive = copy.map { registrar.isActive(Self.url($0.path), scope: .persistent) } ?? false
            return InspectedOfficeSource(source: source, stamp: stamp, copy: copy, ownsCopy: owns,
                                         originalActive: originalActive, copyActive: copyActive)
        }
        guard !Task.isCancelled else {
            let outcome = ActivationResult(records: result, succeeded: 0, failed: [], message: "")
            return outcome
        }

        var disableExisting: [(source: String, copy: OfficeCopy)] = [], enableExisting: [(source: String, copy: OfficeCopy, originalActive: Bool)] = []
        var lost = Set<String>(), toRemove: [RemovedOfficeItem] = [], unregisterOriginals: [String] = [], registerOriginals: [String] = []
        var wantPlace: [(info: InspectedOfficeSource, replacedCopy: OfficeCopy?)] = [], bySource: [String: InspectedOfficeSource] = [:]
        bySource.reserveCapacity(inspected.count)

        for info in inspected {
            bySource[info.source] = info
            let active = records.inPlace.contains(info.source), isWanted = wanted.contains(info.source)
            if info.originalActive, isWanted, records.unsettled[info.source]?.allowInPlace == true,
               registrar.isActive(Self.url(info.source), scope: .session) {
                fail(info.source)
                continue
            }
            if let copy = info.copy {
                let destination = Self.url(copy.path)
                guard destination.standardizedFileURL.deletingLastPathComponent().path == userFonts.standardizedFileURL.path else { fail(info.source); continue }
                if !info.ownsCopy {
                    claimed.remove(copy.path.lowercased()); result.office[info.source] = nil
                    if !isWanted { lost.insert(info.source) }
                    if isWanted { wantPlace.append((info, nil)) }
                    else if active, info.stamp != nil, !info.originalActive { registerOriginals.append(info.source) }
                    continue
                }
                if info.stamp == nil || (isWanted && info.stamp?.digest == copy.digest) {
                    if let stamp = info.stamp { result.office[info.source] = copy.matching(stamp.attributes) }
                    if info.copyActive != active {
                        if active { enableExisting.append((info.source, copy, info.originalActive)) } else { disableExisting.append((info.source, copy)) }
                    } else {
                        if active && info.originalActive {
                            if registrar.isActive(destination, scope: .persistent), copy.owns(copy.path, in: userFonts) { unregisterOriginals.append(info.source) }
                            else { fail(info.source) }
                        }
                        processed += 1
                    }
                    continue
                }
                if isWanted && active { wantPlace.append((info, copy)) }
                else { toRemove.append(RemovedOfficeItem(source: info.source, copy: copy, wasOn: info.copyActive, replacing: false)) }
            } else if isWanted { wantPlace.append((info, nil)) }
        }

        if !disableExisting.isEmpty, !Task.isCancelled {
            var stillOwned: [(source: String, copy: OfficeCopy)] = []
            for item in disableExisting {
                if item.copy.owns(item.copy.path, in: userFonts) { stillOwned.append(item) }
                else { claimed.remove(item.copy.path.lowercased()); result.office[item.source] = nil; processed += 1 }
            }
            if !stillOwned.isEmpty {
                let stuck = await registrar.setEnabled(stillOwned.map { Self.url($0.copy.path) }, false)
                for item in stillOwned {
                    if stuck.contains(item.copy.path) || registrar.isActive(Self.url(item.copy.path), scope: .persistent) {
                        fail(item.source)
                        if item.copy.owns(item.copy.path, in: userFonts), registrar.isActive(Self.url(item.copy.path), scope: .persistent) { result.inPlace.insert(item.source) }
                    }
                    processed += 1
                }
            }
            progress(processed, total)
        }

        if !enableExisting.isEmpty, !Task.isCancelled {
            enableExisting = enableExisting.filter { item in
                guard Reachability.isOnlineOnly(item.source), !item.copy.canActivateOffline(item.source, in: userFonts) else { return true }
                fail(item.source)
                return false
            }
            let stuck = await registerAndConfirm(enableExisting.map(\.copy.path), scope: .persistent)
            for item in enableExisting {
                if stuck.contains(item.copy.path) || !item.copy.owns(item.copy.path, in: userFonts) {
                    fail(item.source)
                } else if item.originalActive { unregisterOriginals.append(item.source) }
                processed += 1
            }
            progress(processed, total)
        }

        for (source, copies) in untrackedOfficeCopies(for: lost, records: result).temp {
            toRemove += copies.map { RemovedOfficeItem(source: source, copy: $0, wasOn: false, replacing: false) }
        }
        if !toRemove.isEmpty, !Task.isCancelled {
            // Register the library original before removing its Office copy so open apps never fall back to a substitute font.
            let origToRegister = toRemove.compactMap { item -> String? in
                guard records.inPlace.contains(item.source), bySource[item.source]?.originalActive != true,
                      SharedFontStamp.Attributes(item.source) != nil else { return nil }
                return item.source
            }
            let confirmed = Set(origToRegister).subtracting(await registerAndConfirm(origToRegister, scope: .persistent))
            var removable: [RemovedOfficeItem] = []
            removable.reserveCapacity(toRemove.count)
            for item in toRemove {
                if records.inPlace.contains(item.source), !confirmed.contains(item.source), !registrar.isActive(Self.url(item.source), scope: .persistent) {
                    fail(item.source); processed += 1; continue
                }
                removable.append(item)
            }
            for outcome in try await removeOfficeBatch(removable) {
                let source = outcome.item.source
                if outcome.removed {
                    claimed.remove(outcome.item.copy.path.lowercased()); result.office[source] = nil; done += 1
                } else {
                    fail(source)
                    if outcome.item.copy.owns(outcome.item.copy.path, in: userFonts), registrar.isActive(Self.url(outcome.item.copy.path), scope: .persistent) {
                        result.inPlace.insert(source)
                        if records.inPlace.contains(source), bySource[source]?.originalActive != true { unregisterOriginals.append(source) }
                    }
                }
                processed += 1
            }
            progress(processed, total)
        }

        var toStage: [(info: InspectedOfficeSource, stamp: SharedFontStamp, destination: URL, replacedCopy: OfficeCopy?)] = []
        var restoredToEnable: [(source: String, copy: OfficeCopy, originalActive: Bool, replacedCopy: OfficeCopy?)] = []
        var retireAfterRenewal: [RemovedOfficeItem] = []

        let (recoveredBySource, tempBySource) = untrackedOfficeCopies(for: Set(wantPlace.map(\.info.source)), records: result)

        for (info, replacedCopy) in wantPlace {
            if Task.isCancelled { break }
            guard let stamp = info.stamp else { processed += 1; continue }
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
                let candidates = ([replacedCopy == nil ? info.copy?.path : nil, defaultDest.path].compactMap { $0 })
                for candidate in candidates where !claimed.contains(candidate.lowercased()) && fm.fileExists(atPath: candidate) {
                    if let refreshed = OfficeCopy.restored(candidate, source: info.source, stamp: stamp,
                                                           support: locations.support, in: userFonts, expectedPath: info.copy?.path) {
                        adopted = refreshed; break
                    }
                }
            }
            if let refreshed = adopted {
                claimed.insert(refreshed.path.lowercased())
                if registrar.isActive(Self.url(refreshed.path), scope: .persistent), refreshed.owns(refreshed.path, in: userFonts) {
                    result.office[info.source] = refreshed
                    if info.originalActive { unregisterOriginals.append(info.source) }
                    if let old = replacedCopy { retireAfterRenewal.append(RemovedOfficeItem(source: info.source, copy: old, wasOn: info.copyActive, replacing: true)) }
                    done += 1; processed += 1
                } else {
                    restoredToEnable.append((info.source, refreshed, info.originalActive, replacedCopy))
                }
                continue
            }
            // Apps that are open keep showing what they once read under a file name, so a renewed copy never gets an earlier one's.
            let name = replacedCopy == nil ? original.lastPathComponent : stamp.copyName(of: original)
            let destination = Self.uniqueURL(for: name, in: locations.userFonts, taken: claimed)
            claimed.insert(destination.path.lowercased())
            toStage.append((info, stamp, destination, replacedCopy))
        }

        if !restoredToEnable.isEmpty, !Task.isCancelled {
            let stuck = await registerAndConfirm(restoredToEnable.map(\.copy.path), scope: .persistent)
            for item in restoredToEnable {
                if stuck.contains(item.copy.path) || !item.copy.owns(item.copy.path, in: userFonts) {
                    fail(item.source)
                } else {
                    result.office[item.source] = item.copy
                    if item.originalActive { unregisterOriginals.append(item.source) }
                    if let old = item.replacedCopy { retireAfterRenewal.append(RemovedOfficeItem(source: item.source, copy: old, wasOn: true, replacing: true)) }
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
                copyError.withLock { $0 = error.localizedDescription }
                officeID = nil
                for item in toStage {
                    fail(item.info.source)
                }
            }

            if let officeID {
                var stagedItems: [StagedOfficeItem] = []
                stagedItems.reserveCapacity(toStage.count)
                let hook = settleFileHook
                let stageOne: @Sendable ((info: InspectedOfficeSource, stamp: SharedFontStamp, destination: URL, replacedCopy: OfficeCopy?)) throws -> StagedOfficeItem? = { item in
                    let fm = FileManager.default, staged = userFonts.appendingPathComponent(".office-\(UUID()).tmp", isDirectory: false)
                    var created = false
                    do {
                        try Self.runFileHook(hook, .stageCopy(source: item.info.source, destination: staged.path), after: false)
                        try fm.copyItem(at: Self.url(item.info.source), to: staged)
                        created = true
                        Self.unlock(staged)
                        guard let made = SharedFontStamp(staged.path), made == item.stamp else { throw CocoaError(.fileReadUnknown) }
                        let copy = try OfficeCopy.marked(staged.path, path: item.destination.path, stamp: made,
                                                         source: item.info.source, sourceInode: item.stamp.attributes.inode, officeID: officeID, made: true)
                        try Self.runFileHook(hook, .stageCopy(source: item.info.source, destination: staged.path), after: true)
                        return StagedOfficeItem(source: item.info.source, destination: item.destination, staged: staged, copy: copy,
                                                originalActive: item.info.originalActive, replacedCopy: item.replacedCopy)
                    } catch let stop as SettleHookAbort { throw stop }
                    catch {
                        copyError.withLock { if $0 == nil { $0 = error.localizedDescription } }
                        if created { self.discardStagingCopy(staged.path, keeping: item.info.source) }
                        return nil
                    }
                }
                for start in stride(from: 0, to: toStage.count, by: 64) {
                    if Task.isCancelled { break }
                    let chunk = Array(toStage[start..<min(start + 64, toStage.count)])
                    let results = hook != nil ? try chunk.map(stageOne) : chunk.concurrentMap { try? stageOne($0) }
                    for (item, staged) in zip(chunk, results) {
                        if let staged { stagedItems.append(staged) }
                        else { fail(item.info.source) }
                    }
                    progress(min(total, processed + stagedItems.count / 2), total)
                }

                if Task.isCancelled {
                    for item in stagedItems {
                        discardStagingCopy(item.staged.path, keeping: item.source)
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
                            let reason = NSError(domain: NSPOSIXErrorDomain, code: Int(errno)).localizedDescription
                            copyError.withLock { if $0 == nil { $0 = reason } }
                            discardStagingCopy(item.staged.path, keeping: item.source)
                            fail(item.source)
                        }
                    }
                    if !movedItems.isEmpty {
                        let stuckCopies = await registerAndConfirm(movedItems.map(\.destination.path), scope: .persistent)
                        let verified = movedItems.concurrentMap { item -> Bool in
                            guard !stuckCopies.contains(item.destination.path) else { return false }
                            return item.copy.owns(item.destination.path, in: userFonts)
                        }
                        var rollback: [RemovedOfficeItem] = [], confirmedOriginals: [StagedOfficeItem] = []
                        for (item, isGood) in zip(movedItems, verified) {
                            if isGood {
                                result.office[item.source] = item.copy
                                if item.originalActive { confirmedOriginals.append(item) }
                                if let old = item.replacedCopy { retireAfterRenewal.append(RemovedOfficeItem(source: item.source, copy: old, wasOn: true, replacing: true)) }
                                done += 1
                            } else {
                                rollback.append(RemovedOfficeItem(source: item.source, copy: item.copy, wasOn: false, replacing: false))
                                fail(item.source)
                            }
                            processed += 1
                        }
                        if !confirmedOriginals.isEmpty {
                            let stuckOriginals = await registrar.unregister(confirmedOriginals.map { Self.url($0.source) }, scope: .persistent)
                            for item in confirmedOriginals where stuckOriginals.contains(item.source) && registrar.isActive(Self.url(item.source), scope: .persistent) {
                                result.office[item.source] = item.replacedCopy
                                retireAfterRenewal.removeAll { $0.source == item.source && $0.copy.path == item.replacedCopy?.path }
                                rollback.append(RemovedOfficeItem(source: item.source, copy: item.copy, wasOn: false, replacing: false))
                                fail(item.source)
                            }
                        }
                        if !rollback.isEmpty { _ = try await removeOfficeBatch(rollback) }
                    }
                    progress(processed, total)
                }
            }
        }

        let readyToRetire = retireAfterRenewal.filter { item in
            guard !failedSet.contains(item.source), let new = result.office[item.source],
                  new.path != item.copy.path, new.owns(new.path, in: userFonts), new.matchesContents(item.source),
                  registrar.isActive(Self.url(new.path), scope: .persistent) else { return false }
            return true
        }
        if !readyToRetire.isEmpty {
            let retiring = readyToRetire.map { item in
                var item = item
                item.trashedOriginal = replacedOriginals[item.source]
                return item
            }
            for outcome in try await removeOfficeBatch(retiring) where !outcome.removed { fail(outcome.item.source) }
        }

        if !unregisterOriginals.isEmpty {
            let stuckOriginals = await registrar.unregister(unregisterOriginals.map(Self.url), scope: .persistent)
            var undoCopies: [RemovedOfficeItem] = []
            for orig in stuckOriginals where registrar.isActive(Self.url(orig), scope: .persistent) {
                if let copy = result.office[orig], copy.owns(copy.path, in: userFonts), registrar.isActive(Self.url(copy.path), scope: .persistent) {
                    undoCopies.append(RemovedOfficeItem(source: orig, copy: copy, wasOn: false, replacing: false))
                    result.office[orig] = nil
                }
                fail(orig)
            }
            if !undoCopies.isEmpty {
                for outcome in try await removeOfficeBatch(undoCopies) where !outcome.removed {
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
                if stuck.contains(source) { fail(source) }
                else if !failedSet.contains(source), records.inPlace.contains(source), !wanted.contains(source) { done += 1 }
            }
        }

        progress(total, total)
        let outcome = ActivationResult(records: result, succeeded: done, failed: paths.filter(failedSet.contains), message: copyError.withLock { $0 ?? "" })
        return outcome
    }
}

extension OfficeCopy {
    static func releaseShared(in locations: Locations, root: String, records: ActivationRecords) throws {
        let folder = locations.userFonts
        let copies = Dictionary(grouping: records.office.filter { $0.key.hasPrefix(root + "/") }.values, by: \.path)
        let files: [URL]
        do { files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: .skipsHiddenFiles) }
        catch CocoaError.fileReadNoSuchFile { return }
        for file in files {
            let path = file.path
            guard copies[path] != nil || readMarkParts(path, support: locations.support)?.parts.last?.hasPrefix(root + "/") == true else { continue }
            let fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
            guard fd >= 0 else {
                if errno == ENOENT || errno == ELOOP { continue }
                throw CocoaError(.fileReadUnknown)
            }
            defer { close(fd) }
            var info = stat()
            guard fstat(fd, &info) == 0 else { throw CocoaError(.fileReadUnknown) }
            guard info.st_mode & S_IFMT == S_IFREG else { continue }
            var bytes = [UInt8](repeating: 0, count: 4096)
            let count = fgetxattr(fd, attribute, &bytes, bytes.count, 0, 0)
            if count < 0 && errno == ENOATTR {
                guard UserDataStore.syncDescriptor(fd) else { throw CocoaError(.fileWriteUnknown) }
                continue
            }
            guard count > 0 else { throw CocoaError(.fileReadUnknown) }
            let mark = String(decoding: bytes.prefix(count), as: UTF8.self)
            let known = copies[path]?.contains { $0.mark == mark && $0.inode == info.st_ino } == true
            let parts = mark.split(separator: ":", maxSplits: 5)
            guard known || (parts.count == 6 && parts[5].hasPrefix(root + "/") && UInt64(parts[2]) == info.st_ino &&
                            readMarkParts(path, support: locations.support)?.mark == mark) else { continue }
            guard fremovexattr(fd, attribute, 0) == 0, UserDataStore.syncDescriptor(fd) else { throw CocoaError(.fileWriteUnknown) }
            try JoinOffer.checkpoint("released")
        }
    }
}
