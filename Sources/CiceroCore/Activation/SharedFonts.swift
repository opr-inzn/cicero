import CryptoKit
import Foundation

struct SharedFontStamp: Hashable, Sendable, Codable {
    struct Attributes: Equatable, Codable {
        let inode: UInt64
        let changed: Int64
        let size: Int64

        init?(_ path: String, online: Bool = false) {
            var info = stat()
            guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG, (info.st_flags & UInt32(SF_DATALESS) != 0) == online else { return nil }
            inode = info.st_ino
            changed = Int64(info.st_ctimespec.tv_sec) &* 1_000_000_000 &+ Int64(info.st_ctimespec.tv_nsec)
            size = info.st_size
        }
    }

    let attributes: Attributes
    private let digest: Data
    var size: Int64 { attributes.size }
    var cacheKey: Int64 { digest.withUnsafeBytes { $0.loadUnaligned(as: Int64.self) } | Int64.min }

    init?(_ path: String, previous: SharedFontStamp? = nil) {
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
        guard bytes == current.size, Attributes(path) == current else { return nil }
        attributes = current
        digest = Data(hash.finalize())
    }

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.digest == rhs.digest }
    func hash(into hasher: inout Hasher) { hasher.combine(digest) }
}

extension ActivationEngine {
    @concurrent
    public func refreshSharedFiles(_ paths: Set<String>, records: ActivationRecords, scanned: Library? = nil, replacements: Set<String> = [], confirmed: Set<String> = []) async -> (records: ActivationRecords, failed: Set<String>, recheck: Set<String>) {
        guard let fontLibrary else { return (records, [], []) }
        let folder = SyncFolder(library: fontLibrary)
        func present() -> Bool {
            Self.diskIsThere(fontLibrary.path) && Self.isFolder(fontLibrary.path) && Self.isFolder(folder.url.path)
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
        if !gone.isEmpty && (try? folder.names().isEmpty) != false {
            recheck.formUnion(gone)
            gone.removeAll()
        }
        let affected = gone.union(changed)
        let persistent = records.inPlace.intersection(affected)
        let session = affected.intersection(records.temporary.keys)
        if !persistent.isEmpty { _ = await registrar.unregister(persistent.map(Self.url), scope: .persistent) }
        if !session.isEmpty { _ = await registrar.unregister(session.map(Self.url), scope: .session) }
        guard present() else { return (records, [], paths) }
        let restore = changed.union(inactive)
        let failed = await registerAndConfirm(Array(records.inPlace.intersection(restore)), scope: .persistent)
        let temporary = await registerAndConfirm(Array(restore.intersection(records.temporary.keys)), scope: .session)
        guard present() else { return (records, [], paths) }
        var updated = records
        for path in gone where !Self.exists(path) {
            updated.inPlace.remove(path)
            updated.temporary[path] = nil
            updated.installedCopies[path] = nil
        }
        return (updated, failed.union(temporary), recheck)
    }
}
