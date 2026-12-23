import CryptoKit
import Foundation

struct SharedFontStamp: Hashable, Sendable {
    private struct Attributes: Equatable {
        let inode: UInt64
        let changed: Int64
        let size: Int64

        init?(_ path: String) {
            var info = stat()
            guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_flags & UInt32(SF_DATALESS) == 0 else { return nil }
            inode = info.st_ino
            changed = Int64(info.st_ctimespec.tv_sec) &* 1_000_000_000 &+ Int64(info.st_ctimespec.tv_nsec)
            size = info.st_size
        }
    }

    private let attributes: Attributes
    private let digest: SHA256.Digest
    var size: Int64 { attributes.size }
    var cacheKey: Int64 { digest.withUnsafeBytes { $0.loadUnaligned(as: Int64.self) } | Int64.min }

    init?(_ path: String, previous: SharedFontStamp? = nil) {
        guard let current = Attributes(path) else { return nil }
        if let previous, current == previous.attributes {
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
        digest = hash.finalize()
    }

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.digest == rhs.digest }
    func hash(into hasher: inout Hasher) { hasher.combine(digest) }
}

extension ActivationEngine {
    @concurrent
    public func refreshSharedFiles(_ paths: Set<String>, records: ActivationRecords, scanned: Library? = nil) async -> (records: ActivationRecords, failed: Bool) {
        guard let fontLibrary, Self.isFolder(fontLibrary.path), Self.isFolder(SyncFolder(library: fontLibrary).url.path) else { return (records, false) }
        var records = records
        var gone = Set<String>(), changed = Set<String>()
        for path in paths where isInFontLibrary(path) {
            var info = stat()
            if lstat(path, &info) != 0 {
                if errno == ENOENT { gone.insert(path) }
            } else if info.st_mode & S_IFMT == S_IFREG && !Reachability.isOnlineOnly(path) {
                if let scanned {
                    guard let stamp = scanned.sharedStamps[path], SharedFontStamp(path, previous: stamp) == stamp else { continue }
                }
                changed.insert(path)
            }
        }
        guard Self.isFolder(fontLibrary.path) else { return (records, false) }
        let affected = gone.union(changed)
        let persistent = records.inPlace.intersection(affected)
        let session = affected.intersection(records.temporary.keys)
        if !persistent.isEmpty { _ = await registrar.unregister(persistent.map(Self.url), scope: .persistent) }
        if !session.isEmpty { _ = await registrar.unregister(session.map(Self.url), scope: .session) }
        let failed = await registerAndConfirm(Array(persistent.intersection(changed)), scope: .persistent)
        let temporary = await registerAndConfirm(Array(session.intersection(changed)), scope: .session)
        records.inPlace.subtract(gone.union(failed))
        for path in gone.union(temporary) { records.temporary[path] = nil }
        for path in gone { records.installedCopies[path] = nil }
        return (records, !failed.isEmpty || !temporary.isEmpty)
    }
}
