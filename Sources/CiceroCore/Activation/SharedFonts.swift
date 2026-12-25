import CryptoKit
import Foundation

public struct SharedFileWait {
    private var since: [String: SuspendingClock.Instant] = [:]

    public init() {}

    public mutating func confirmed(_ missing: Set<String>, at now: SuspendingClock.Instant = .now) -> Set<String> {
        since = since.filter { missing.contains($0.key) }
        for path in missing where since[path] == nil { since[path] = now }
        return missing.filter { now - (since[$0] ?? now) >= .seconds(15) }
    }

    public func nextCheck(excluding confirmed: Set<String>) -> SuspendingClock.Instant? {
        since.compactMap { confirmed.contains($0.key) ? nil : $0.value }.min().map { $0 + .seconds(15) }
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
            var info = stat()
            guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG, (info.st_flags & UInt32(SF_DATALESS) != 0) == online else { return nil }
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

    init(attributes: Attributes, digest: Data) {
        self.attributes = attributes
        self.digest = digest
    }

    init?(_ path: String, previous: SharedFontStamp? = nil) {
        self.init(path, previous: previous, retry: true)
    }

    private init?(_ path: String, previous: SharedFontStamp?, retry: Bool) {
        guard let current = Attributes(path) else { return nil }
        if let previous, previous.digest.count == SHA256.Digest.byteCount, current == previous.attributes {
            self = previous
            return
        }
        let url = URL(fileURLWithPath: path, isDirectory: false)
        guard (try? url.resourceValues(forKeys: [.ubiquitousItemIsDownloadingKey]).ubiquitousItemIsDownloading) != true,
              let file = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? file.close() }
        var hash = SHA256()
        var bytes = 0
        do {
            while let block = try file.read(upToCount: 262144), !block.isEmpty {
                hash.update(data: block)
                bytes += block.count
            }
        } catch { return nil }
        guard bytes == current.size else { return nil }
        // File Provider can update the change time during the first read of a new file.
        if Attributes(path) != current {
            guard retry, let stable = Self(path, previous: nil, retry: false) else { return nil }
            self = stable
            return
        }
        attributes = current
        digest = Data(hash.finalize())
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

    private func restoreSessions(_ backups: [String: URL]) async {
        for (path, backup) in backups {
            guard !registrar.isActive(Self.url(path)), let copy = try? SessionCopies(support: locations.support).restore(backup, for: path) else { continue }
            SessionCopies.pin(path, to: copy)
            _ = await registrar.register([copy], scope: .session)
        }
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
            for file in LibraryScanner.fontFiles(in: fontLibrary) where isInFontLibrary(file) && !file.hasPrefix(folder.url.path + "/") && updated.office[file] == nil {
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
        var backups = [String: URL]()
        defer { for url in backups.values { try? FileManager.default.removeItem(at: url) } }
        for path in session {
            guard let copy = SessionCopies.copy(of: Self.url(path)) else { continue }
            let backup = copy.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
            do {
                try FileManager.default.copyItem(at: copy, to: backup)
                backups[path] = backup
            } catch { recheck.insert(path) }
        }
        let releasing = session.subtracting(recheck)
        if !releasing.isEmpty { recheck.formUnion(await registrar.unregister(releasing.map(Self.url), scope: .session)) }
        gone.subtract(recheck)
        changed.subtract(recheck)
        guard present() else {
            await restoreSessions(backups)
            return (records, [], paths)
        }
        let restore = changed.union(inactive).subtracting(records.office.keys)
        let failed = await registerAndConfirm(Array(records.inPlace.intersection(restore)), scope: .persistent)
        let temporary = await registerAndConfirm(Array(restore.intersection(records.temporary.keys)), scope: .session)
        if !temporary.isEmpty { await restoreSessions(backups.filter { temporary.contains($0.key) }) }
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
