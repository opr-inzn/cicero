import Foundation
import Synchronization

public enum FolderAvailability: Hashable, Sendable {
    case notFound
    case disconnected(String)
    case noAccess

    public static func of(_ path: String) -> FolderAvailability? {
        var info = stat()
        guard stat(path, &info) == 0 else { return errno == EACCES || errno == EPERM ? .noAccess : notFound(path) }
        guard info.st_mode & S_IFMT == S_IFDIR else { return .notFound }
        // A cloud folder Cicero may not read can still be looked at. Its contents can't.
        let (directory, error) = Reachability.listing { (opendir(path), errno) }
        guard let directory else { return error == EACCES || error == EPERM ? .noAccess : notFound(path) }
        closedir(directory)
        return nil
    }

    private static func notFound(_ path: String) -> FolderAvailability {
        Reachability.disconnectedVolume(of: path).map(FolderAvailability.disconnected) ?? .notFound
    }
}

public enum Reachability {
    public static func disconnectedVolume(of path: String) -> String? {
        let parts = path.split(separator: "/")
        guard parts.count >= 2, parts[0] == "Volumes" else { return nil }
        let name = String(parts[1])
        var volume = stat(), volumes = stat()
        guard lstat("/Volumes/" + name, &volume) == 0 else { return name }
        // A folder left where the disk was mounted is on the same disk as /Volumes. The startup disk is there as a link.
        guard volume.st_mode & S_IFMT == S_IFDIR, stat("/Volumes", &volumes) == 0 else { return nil }
        return volume.st_dev == volumes.st_dev ? name : nil
    }

    public static func isGone(_ path: String) -> Bool {
        var info = stat()
        guard lstat(path, &info) != 0 else { return false }
        return (errno == ENOENT || errno == ENOTDIR) && disconnectedVolume(of: path) == nil
    }

    public static func isOnLocalDisk(_ path: String) -> Bool {
        var closest = (length: 0, isLocal: true)
        for mount in mounts() where mount.prefix.count > closest.length && path.hasPrefix(mount.prefix) {
            closest = (mount.prefix.count, mount.isLocal)
        }
        return closest.isLocal
    }

    private static func mounts() -> [(prefix: String, isLocal: Bool)] {
        let now = ContinuousClock.now
        if let listed = mountList.withLock({ $0 }), now - listed.at < .seconds(2) { return listed.mounts }
        // macOS's own list of mounted disks, which asks none of them: a server that stopped answering holds up whatever asks it anything.
        let count = getfsstat(nil, 0, MNT_NOWAIT)
        guard count > 0 else { return [] }
        var entries: [statfs] = Array(repeating: .init(), count: Int(count))
        let listed = getfsstat(&entries, Int32(MemoryLayout<statfs>.stride * entries.count), MNT_NOWAIT)
        guard listed > 0 else { return [] }
        let mounts = entries.prefix(Int(listed)).map { entry in
            var entry = entry
            let point = withUnsafeBytes(of: &entry.f_mntonname) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            return (prefix: point.hasSuffix("/") ? point : point + "/", isLocal: entry.f_flags & UInt32(MNT_LOCAL) != 0)
        }
        mountList.withLock { $0 = (now, mounts) }
        return mounts
    }

    private static let mountList = Mutex<(at: ContinuousClock.Instant, mounts: [(prefix: String, isLocal: Bool)])?>(nil)

    public static func isOnlineOnly(_ path: String) -> Bool {
        var info = stat()
        return stat(path, &info) == 0 && info.st_flags & UInt32(SF_DATALESS) != 0
    }

    public static func onlineOnly(among paths: some Sequence<String>) -> (paths: [String], bytes: Int64) {
        var found: [String] = []
        var bytes: Int64 = 0
        var info = stat()
        for path in Set(paths) where stat(path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG && info.st_flags & UInt32(SF_DATALESS) != 0 {
            found.append(path)
            bytes += Int64(info.st_size)
        }
        return (found.sorted(), bytes)
    }

    // After this, every read of a file a cloud service took off the Mac fails with EDEADLK instead of downloading it, also inside Core Text.
    public static func stopDownloads() {
        setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_PROCESS, IOPOL_MATERIALIZE_DATALESS_FILES_OFF)
    }

    // A folder whose list of files is still in the cloud would look empty with downloads stopped. Listing it brings down names, never fonts.
    public static func listing<T>(_ body: () throws -> T) rethrows -> T {
        let before = getiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD)
        setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD, IOPOL_MATERIALIZE_DATALESS_FILES_ON)
        defer { setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD, max(before, IOPOL_MATERIALIZE_DATALESS_FILES_DEFAULT)) }
        return try body()
    }

    private static let downloads: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "Cicero downloads"
        queue.maxConcurrentOperationCount = 4
        return queue
    }()

    public static func download(_ paths: [String], progress: @escaping @Sendable (Int) -> Void) async -> [String] {
        await withTaskGroup(of: (String, Bool).self) { group in
            var pending = paths[...]
            func addNext() {
                guard !Task.isCancelled, let path = pending.popFirst() else { return }
                group.addTask { (path, await download(path)) }
            }
            for _ in 0..<4 { addNext() }
            var failed: [String] = []
            var done = 0
            while let (path, downloaded) = await group.next() {
                done += 1
                if !downloaded { failed.append(path) }
                progress(done)
                addNext()
            }
            return (failed + pending).sorted()
        }
    }

    private static func download(_ path: String) async -> Bool {
        guard !Task.isCancelled else { return false }
        var info = stat()
        let size = stat(path, &info) == 0 ? Int64(info.st_size) : 0
        let url = URL(fileURLWithPath: path, isDirectory: false).resolvingSymlinksInPath()
        let intent = NSFileAccessIntent.readingIntent(with: url, options: [])
        let answer = Answer(NSFileCoordinator())
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                answer.wait(continuation, timer: Task {
                    try? await Task.sleep(for: .seconds(120 + size / 500_000))
                    guard !Task.isCancelled else { return }
                    answer.give(false)
                })
                // A coordinated read has the cloud service bring the file down first. Reading it then makes sure it's all there.
                answer.coordinate(intent, queue: downloads) { error in
                    answer.give(error == nil && readsToEnd(intent.url.path, until: { answer.isOver }))
                }
            }
        } onCancel: {
            answer.give(false)
        }
    }

    private static func readsToEnd(_ path: String, until stopped: () -> Bool) -> Bool {
        let file = open(path, O_RDONLY | O_CLOEXEC)
        guard file >= 0 else { return false }
        defer { close(file) }
        var buffer = [UInt8](repeating: 0, count: 1 << 20)
        while !stopped() {
            let count = read(file, &buffer, buffer.count)
            if count == 0 { return true }
            if count < 0, errno != EINTR { return false }
        }
        return false
    }

    private final class Answer: @unchecked Sendable {
        private let lock = NSLock()
        private let coordinator: NSFileCoordinator
        private var continuation: CheckedContinuation<Bool, Never>?
        private var timer: Task<Void, Never>?
        private var given: Bool?

        init(_ coordinator: NSFileCoordinator) {
            self.coordinator = coordinator
        }

        var isOver: Bool { lock.withLock { given != nil } }

        func wait(_ continuation: CheckedContinuation<Bool, Never>, timer: Task<Void, Never>) {
            lock.lock()
            if let given {
                lock.unlock()
                timer.cancel()
                continuation.resume(returning: given)
                return
            }
            self.continuation = continuation
            self.timer = timer
            lock.unlock()
        }

        func coordinate(_ intent: NSFileAccessIntent, queue: OperationQueue, then accessor: @escaping @Sendable (Error?) -> Void) {
            lock.withLock {
                guard given == nil else { return }
                coordinator.coordinate(with: [intent], queue: queue, byAccessor: accessor)
            }
        }

        func give(_ value: Bool) {
            lock.lock()
            guard given == nil else { return lock.unlock() }
            given = value
            let continuation = self.continuation, timer = self.timer
            self.continuation = nil
            self.timer = nil
            lock.unlock()
            if !value { coordinator.cancel() }
            timer?.cancel()
            continuation?.resume(returning: value)
        }
    }
}
