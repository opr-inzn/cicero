import Foundation

struct SharedFontStamp: Hashable, Sendable {
    let inode: UInt64
    let changed: Int64
    let size: Int64

    init?(_ path: String) {
        var info = stat()
        guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        inode = info.st_ino
        changed = Int64(info.st_ctimespec.tv_sec) &* 1_000_000_000 &+ Int64(info.st_ctimespec.tv_nsec)
        size = info.st_size
    }

    var cacheKey: Int64 { changed ^ Int64(bitPattern: inode) }
}

extension ActivationEngine {
    @concurrent
    public func refreshSharedFiles(_ paths: Set<String>, records: ActivationRecords) async -> (records: ActivationRecords, failed: Bool) {
        guard let fontLibrary, Self.isFolder(fontLibrary.path), Self.isFolder(SyncFolder(library: fontLibrary).url.path) else { return (records, false) }
        var records = records
        var gone = Set<String>(), changed = Set<String>()
        for path in paths where isInFontLibrary(path) {
            var info = stat()
            if lstat(path, &info) != 0 {
                if errno == ENOENT { gone.insert(path) }
            } else if info.st_mode & S_IFMT == S_IFREG && !Reachability.isOnlineOnly(path) {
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
