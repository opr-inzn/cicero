import CryptoKit
import Foundation

public struct SharedFileWait {
    private var active = Set<String>()
    private var since: [String: SuspendingClock.Instant] = [:]

    public init() {}

    public mutating func confirmed(_ missing: Set<String>, active: Set<String> = [], at now: SuspendingClock.Instant = .now) -> Set<String> {
        since = since.filter { missing.contains($0.key) && self.active.contains($0.key) == active.contains($0.key) }
        self.active = active.intersection(missing)
        for path in missing where since[path] == nil { since[path] = now }
        return missing.filter { now - (since[$0] ?? now) >= .seconds(active.contains($0) ? 300 : 15) }
    }

    public func nextCheck(excluding confirmed: Set<String>) -> SuspendingClock.Instant? {
        since.compactMap { confirmed.contains($0.key) ? nil : $0.value + .seconds(active.contains($0.key) ? 300 : 15) }.min()
    }
}

struct SharedFontStamp: Hashable, Sendable {
    struct Attributes: Equatable, Codable {
        let volume: Int64
        let modified: Int64
        let inode: UInt64
        let changed: Int64
        let size: Int64

        init(volume: Int64, modified: Int64, inode: UInt64, changed: Int64, size: Int64) {
            (self.volume, self.modified, self.inode, self.changed, self.size) = (volume, modified, inode, changed, size)
        }

        init?(_ path: String, online: Bool = false) {
            try? self.init(reading: path, online: online)
        }

        init(reading path: String, online: Bool = false) throws {
            var info = stat()
            guard lstat(path, &info) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            guard info.st_mode & S_IFMT == S_IFREG, Reachability.dataless(path, flags: info.st_flags) == online else { throw CocoaError(.fileReadUnknown) }
            volume = Int64(info.st_dev)
            modified = Int64(info.st_mtimespec.tv_sec) &* 1_000_000_000 &+ Int64(info.st_mtimespec.tv_nsec)
            inode = info.st_ino
            changed = Int64(info.st_ctimespec.tv_sec) &* 1_000_000_000 &+ Int64(info.st_ctimespec.tv_nsec)
            size = info.st_size
        }
    }

    let attributes: Attributes
    let digest: Data
    var size: Int64 { attributes.size }
    var cacheKey: Int64 { digest.withUnsafeBytes { $0.loadUnaligned(as: Int64.self) } }

    func copyName(of source: URL) -> String {
        let name = String(source.deletingPathExtension().lastPathComponent.prefix(60)) + " " + digest.prefix(4).map { String(format: "%02x", $0) }.joined()
        return source.pathExtension.isEmpty ? name : name + "." + source.pathExtension
    }

    init(attributes: Attributes, digest: Data) {
        self.attributes = attributes
        self.digest = digest
    }

    init?(_ path: String, previous: SharedFontStamp? = nil) {
        try? self.init(reading: path, previous: previous)
    }

    init(reading path: String, previous: SharedFontStamp? = nil, confirming: Self? = nil) throws {
        let current = try Attributes(reading: path)
        if let previous, previous.digest.count == SHA256.Digest.byteCount, current == previous.attributes {
            self = previous
            return
        }
        let url = URL(fileURLWithPath: path, isDirectory: false)
        guard (try? url.resourceValues(forKeys: [.ubiquitousItemIsDownloadingKey]).ubiquitousItemIsDownloading) != true else { throw CocoaError(.fileReadUnknown) }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var hash = SHA256()
        var bytes = 0
        while let block = try file.read(upToCount: 262144), !block.isEmpty {
            hash.update(data: block)
            bytes += block.count
        }
        guard bytes == current.size else { throw CocoaError(.fileReadUnknown) }
        let read = Self(attributes: current, digest: Data(hash.finalize()))
        Self.beforeCheck?(path)
        let latest = try Attributes(reading: path)
        if latest == current {
            self = read
        } else if let confirming {
            guard read.sameSource(as: confirming),
                  latest.sameFile(as: current) else { throw CocoaError(.fileReadUnknown) }
            self = read
        } else {
            // File Provider can update the change time during the first read of a new file.
            self = try Self(reading: path, confirming: read)
        }
    }

    @TaskLocal static var beforeCheck: (@Sendable (String) -> Void)?

    func sameSource(as other: Self) -> Bool {
        attributes.sameFile(as: other.attributes) && self == other
    }

    func unchanged(at path: String) -> Bool {
        Self.beforeCheck?(path)
        guard let current = Attributes(path) else { return false }
        if current == attributes { return true }
        // macOS can update the change time of a file in the Trash seconds after moving it.
        guard current.sameFile(as: attributes), let verified = Self(path) else { return false }
        return sameSource(as: verified)
    }

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.digest == rhs.digest }
    func hash(into hasher: inout Hasher) { hasher.combine(digest) }
}

extension SharedFontStamp {
    private static let magic: UInt32 = 0x4353_4643
    private static let version: UInt32 = 1

    static func encode(_ files: [String: Self]) -> Data {
        var writer = ByteWriter()
        writer.write(magic)
        writer.write(version)
        writer.write(UInt32(files.count))
        for (path, file) in files {
            writer.write(path)
            writer.write(file.attributes.volume)
            writer.write(file.attributes.inode)
            writer.write(file.attributes.modified)
            writer.write(file.attributes.changed)
            writer.write(file.attributes.size)
            writer.data.append(file.digest)
        }
        return writer.data
    }

    static func decode(_ data: Data) -> [String: Self]? {
        try? data.withUnsafeBytes { bytes in
            var reader = ByteReader(buffer: bytes)
            guard try reader.u32() == magic, try reader.u32() == version else { return nil }
            let count = try reader.u32()
            var files: [String: Self] = [:]
            for _ in 0..<count {
                let path = try reader.string()
                let volume = try reader.i64(), inode = try reader.u64(), modified = try reader.i64()
                let attributes = try Attributes(volume: volume, modified: modified, inode: inode, changed: reader.i64(), size: reader.i64())
                guard reader.remaining >= SHA256.Digest.byteCount, files[path] == nil else { return nil }
                let end = reader.offset + SHA256.Digest.byteCount
                files[path] = Self(attributes: attributes, digest: Data(bytes[reader.offset..<end]))
                reader.offset = end
            }
            return reader.remaining == 0 ? files : nil
        }
    }
}

extension Library {
    @concurrent public func damagedOfficeSources(among paths: Set<String>) async -> Set<String> {
        Set(Array(paths.intersection(changedOfficeSources)).concurrentFilter { FontFileReader.faces(atPath: $0).isEmpty })
    }

    public func copiesToRefresh(records: ActivationRecords, returned: Set<String>) -> Set<String> {
        changedPaths.union(returned).filter {
            records.office[$0] != nil && records.inPlace.contains($0) && activePaths.contains($0)
                && !unavailableOfficeSources.contains($0) && !invalidOfficeCopies.contains($0)
        }
    }
}

extension ActivationEngine {
    @concurrent
    public func sharedUpdates(_ paths: Set<String>, replacements: Set<String>, scanned: Library) async -> [String: UnsettledEntry] {
        var wishes: [String: UnsettledEntry] = [:]
        for path in paths {
            guard let stamp = scanned.sharedStamps[path], SharedFontStamp(path, previous: stamp) == stamp,
                  !FontFileReader.faces(atPath: path).isEmpty else { continue }
            var entry = UnsettledEntry.capture(path, wantOn: true)
            guard entry.inode == stamp.attributes.inode, entry.modified == stamp.attributes.modified else { continue }
            entry.useCopy = false
            entry.refresh = replacements.contains(path)
            wishes[path] = entry
        }
        return wishes
    }

    @concurrent
    public func refreshSharedFiles(_ paths: Set<String>, records: ActivationRecords, scanned: Library? = nil, replacements: Set<String> = [], confirmed: Set<String> = []) async -> (records: ActivationRecords, failed: Set<String>, recheck: Set<String>) {
        guard let fontLibrary else { return (records, [], []) }
        let folder = SyncFolder(library: fontLibrary)
        let shared = syncing || SyncPlace.isShared(fontLibrary, ownFile: ownSyncFile)
        func present() -> Bool {
            Self.diskIsThere(fontLibrary.path) && Self.isFolder(fontLibrary.path) && (!shared || Self.isFolder(folder.url.path))
        }
        guard present() else { return (records, [], paths) }
        var gone = Set<String>(), changed = Set<String>(), inactive = Set<String>()
        var recheck = Set<String>()
        for path in paths where isInFontLibrary(path) {
            var info = stat()
            if lstat(path, &info) != 0 {
                if errno == ENOENT { gone.insert(path) }
            } else if info.st_mode & S_IFMT == S_IFREG && !Reachability.isOnlineOnly(path) {
                if let scanned {
                    guard let stamp = scanned.sharedStamps[path], SharedFontStamp(path, previous: stamp) == stamp else {
                        if replacements.contains(path) { recheck.insert(path) }
                        continue
                    }
                }
                if !registrar.isActive(Self.url(path)) { inactive.insert(path) }
                else if scanned == nil || replacements.contains(path) { changed.insert(path) }
            }
        }
        guard present() else { return (records, [], paths) }
        recheck.formUnion(gone.subtracting(confirmed))
        gone.formIntersection(confirmed)
        var updated = records
        let absent = gone.intersection(records.office.keys)
        if !absent.isEmpty {
            let byInode = Dictionary(grouping: absent, by: { records.office[$0]?.origin?.inode })
            let files = LibraryScanner.fontFiles(in: fontLibrary)
            guard !Task.isCancelled else { return (records, [], paths) }
            for file in files where isInFontLibrary(file) && !file.hasPrefix(folder.url.path + "/") && updated.office[file] == nil {
                var info = stat()
                guard lstat(file, &info) == 0, let paths = byInode[info.st_ino] else { continue }
                let stamp = SharedFontStamp(file)
                guard let path = paths.first(where: { updated.office[$0] != nil && (stamp == nil || updated.office[$0]?.digest == stamp?.digest) }) else { continue }
                updated.office[file] = updated.office.removeValue(forKey: path)?.relocatingSource(to: file, in: locations.userFonts)
                if updated.inPlace.remove(path) != nil { updated.inPlace.insert(file) }
                updated.installedCopies[file] = updated.installedCopies.removeValue(forKey: path)
                gone.remove(path)
            }
        }
        if shared, !gone.isEmpty {
            let names = try? folder.names()
            if names?.isEmpty != false {
                if syncing || !gone.isSubset(of: records.office.keys) {
                    recheck.formUnion(gone)
                    gone.removeAll()
                } else if names == nil || Self.exists(locations.support.appendingPathComponent(SyncStore.fileName).path) {
                    gone.removeAll()
                }
            }
        }
        let affected = gone.union(changed)
        let persistent = records.inPlace.intersection(affected).subtracting(records.office.keys)
        let session = affected.intersection(records.temporary.keys)
        if !persistent.isEmpty { _ = await registrar.unregister(persistent.map(Self.url), scope: .persistent) }
        if !session.isEmpty { _ = await registrar.unregister(session.map(Self.url), scope: .session) }
        guard present() else { return (records, [], paths) }
        let restore = changed.union(inactive).subtracting(records.office.keys)
        let failed = await registerAndConfirm(Array(records.inPlace.intersection(restore)), scope: .persistent)
        let temporary = await registerAndConfirm(Array(restore.intersection(records.temporary.keys)), scope: .session)
        guard present() else { return (records, [], paths) }
        for path in gone where !Self.exists(path) {
            if let copy = updated.office[path], copy.owns(copy.path) {
                let url = Self.url(copy.path)
                guard url.deletingLastPathComponent().path == locations.userFonts.path,
                      await registrar.unregister([url], scope: .persistent).isEmpty else {
                    recheck.insert(path)
                    continue
                }
                do {
                    var info = stat()
                    guard present(), lstat(path, &info) != 0, errno == ENOENT, copy.owns(copy.path) else { throw CocoaError(.fileReadUnknown) }
                    if syncing { _ = try trash(url) }
                    else { try recoverFont(copy.path, named: url.lastPathComponent) }
                } catch {
                    if records.inPlace.contains(path), copy.owns(copy.path) { _ = await registerAndConfirm([copy.path], scope: .persistent) }
                    recheck.insert(path)
                    continue
                }
            }
            if syncing, var memory = updated.sharedActivations[path] {
                memory.disappeared(at: Date())
                updated.sharedActivations[path] = memory
            }
            updated.office[path] = nil
            updated.inPlace.remove(path)
            updated.temporary[path] = nil
            updated.installedCopies[path] = nil
        }
        return (updated, failed.union(temporary), recheck)
    }
}

extension SharedFontStamp.Attributes {
    func sameFile(as other: Self) -> Bool {
        volume == other.volume && inode == other.inode && size == other.size && modified / 100 == other.modified / 100
    }

    func sameVersion(as other: Self) -> Bool {
        sameVersion(seconds: seconds(other.modified, units: 1_000_000_000), size: other.size)
    }

    func sameVersion(as stamp: FaceStamp) -> Bool {
        sameVersion(seconds: seconds(stamp.modified, units: 1000), size: stamp.size)
    }

    private func sameVersion(seconds: Int64, size: Int64) -> Bool {
        self.seconds(modified, units: 1_000_000_000) == seconds && self.size == size
    }

    private func seconds(_ time: Int64, units: Int64) -> Int64 {
        time / units - (time % units < 0 ? 1 : 0)
    }
}

public struct SharedDownloads {
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        stopped = defaults.bool(forKey: "sync.downloadsStopped")
    }

    public var stopped: Bool {
        didSet { defaults.set(stopped, forKey: "sync.downloadsStopped") }
    }

    public static func scanDelay(files: Int) -> Double {
        switch files {
        case ..<100: 2
        case ..<5000: 12
        default: 45
        }
    }

    public static func needsPermission(bytes: Int64, free: Int64) -> Bool {
        free - bytes < 1_000_000_000 || bytes > 100_000_000 && free - bytes < 10_000_000_000
    }
}


public struct SharedActivation: Codable, Equatable, Sendable {
    public let faces: Set<String>
    public let temporary: TemporaryRecord?
    public var until: Date
    public var excluded: Set<String>?
    public var digest: String?
    public var waitingPath: String?
    public var waitingDigest: String?

    public func candidate(_ files: [String: String], replacing old: String, at date: Date) -> String? {
        if let waitingPath, let waitingDigest {
            if files[waitingPath] == waitingDigest { return waitingPath }
            let moved = files.filter { $0.value == waitingDigest }
            return moved.count == 1 ? moved.keys.first : nil
        }
        guard until > date else { return nil }
        if let digest {
            let same = files.filter { $0.value == digest && excluded?.contains($0.key) != true }
            if !same.isEmpty { return same.count == 1 ? same.keys.first : nil }
        }
        return matching(files.mapValues { _ in faces }, replacing: old, at: date)
    }

    public init(faces: Set<String>, temporary: TemporaryRecord?, until: Date) {
        self.faces = faces
        self.temporary = temporary
        self.until = until
    }

    private var missingSince: Date?

    mutating func disappeared(at date: Date) {
        missingSince = date
        until = date.addingTimeInterval(3600)
    }

    public func matching(_ candidates: [String: Set<String>], replacing old: String, at date: Date) -> String? {
        guard let missingSince, date >= missingSince, date.timeIntervalSince(missingSince) < 3600 else { return nil }
        let folder = (old as NSString).deletingLastPathComponent
        return matching(candidates.filter { ($0.key as NSString).deletingLastPathComponent == folder }, at: date)
    }

    func matching(_ candidates: [String: Set<String>], at date: Date) -> String? {
        guard until > date, !faces.isEmpty else { return nil }
        let matches = candidates.filter { $0.value == faces && excluded?.contains($0.key) != true }
        return matches.count == 1 ? matches.keys.first : nil
    }

    public static func key(_ face: FontFace) -> String {
        face.familyName + "\0" + face.postScriptName
    }

    @concurrent public func verified(_ path: String, in library: Library) async -> [LibraryFace] {
        guard let stamp = library.sharedStamps[path], SharedFontStamp(path, previous: stamp) == stamp else { return [] }
        let loaded = FontFileReader.faces(atPath: path)
        guard Set(loaded.map(Self.key)) == faces, SharedFontStamp(path, previous: stamp) == stamp else { return [] }
        return loaded.map { LibraryFace(face: $0, state: .inactive) }
    }
}
