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

public struct DownloadProgress: Equatable, Sendable {
    public var files: Int
    public var totalFiles: Int
    public var bytes: Int64
    public var totalBytes: Int64
    public var sequence = 0

    public init(files: Int, totalFiles: Int, bytes: Int64, totalBytes: Int64) {
        self.files = files
        self.totalFiles = totalFiles
        self.bytes = bytes
        self.totalBytes = totalBytes
    }
}

final class DownloadCount: @unchecked Sendable {
    private let lock = NSLock()
    private let sizes: [String: Int64]
    private let report: @Sendable (DownloadProgress) -> Void
    private var state: DownloadProgress
    private var finishedBytes: Int64 = 0
    private var parts: [String: Int64] = [:]
    private var watched: Set<String> = []
    private var finished: Set<String> = []
    // The Progress is kept with its observation: one freed while still observed takes the app down.
    private var observations: [String: (progress: Progress, observation: NSKeyValueObservation)] = [:]
    private var subscribers: [Any] = []
    private var stopped = false

    init(_ paths: [String], sizes: [String: Int64], report: @escaping @Sendable (DownloadProgress) -> Void) {
        self.sizes = sizes
        self.report = report
        state = DownloadProgress(files: 0, totalFiles: paths.count, bytes: 0, totalBytes: paths.reduce(0) { $0 + (sizes[$1] ?? 0) })
    }

    deinit { stop() }

    func start() {
        report(lock.withLock { snapshot() })
    }

    func watch(_ paths: [String]) {
        for path in paths {
            let url = URL(fileURLWithPath: path, isDirectory: false).resolvingSymlinksInPath()
            let subscriber = Progress.addSubscriber(forFileURL: url) { [weak self] progress in
                let id = self?.observe(progress, path)
                return { [weak self] in if let id { self?.forget(path, id) } }
            }
            let kept = lock.withLock {
                guard !stopped else { return false }
                watched.insert(path)
                subscribers.append(subscriber)
                return true
            }
            if !kept { Progress.removeSubscriber(subscriber) }
        }
    }

    func finish(_ path: String, downloaded: Bool) {
        let watch = lock.withLock {
            state.files += 1
            if downloaded { finishedBytes += sizes[path] ?? 0 }
            if watched.contains(path) {
                finished.insert(path)
                parts[path] = nil
            }
            return observations.removeValue(forKey: path)
        }
        watch?.observation.invalidate()
        report(lock.withLock { snapshot() })
    }

    func stop() {
        let (subscribers, watches) = lock.withLock {
            stopped = true
            defer {
                self.subscribers = []
                self.observations = [:]
            }
            return (self.subscribers, Array(self.observations.values))
        }
        watches.forEach { $0.observation.invalidate() }
        subscribers.forEach(Progress.removeSubscriber)
    }

    private func observe(_ progress: Progress, _ path: String) -> ObjectIdentifier? {
        let size = sizes[path] ?? 0
        // As a share of the file's own size: a cloud service may count in other units than bytes.
        let observation = progress.observe(\.fractionCompleted, options: [.initial, .new]) { [weak self] progress, _ in
            let fraction = progress.fractionCompleted
            guard progress.totalUnitCount > 0, fraction.isFinite else { return }
            self?.set(path, Int64(min(max(fraction, 0), 1) * Double(size)))
        }
        let replaced: (progress: Progress, observation: NSKeyValueObservation)?? = lock.withLock {
            guard !stopped, !finished.contains(path) else { return nil }
            defer { observations[path] = (progress, observation) }
            return .some(observations[path])
        }
        guard let replaced else {
            observation.invalidate()
            return nil
        }
        replaced?.observation.invalidate()
        return ObjectIdentifier(observation)
    }

    private func forget(_ path: String, _ id: ObjectIdentifier) {
        let watch = lock.withLock {
            guard let watch = observations[path], ObjectIdentifier(watch.observation) == id else { return nil as (progress: Progress, observation: NSKeyValueObservation)? }
            observations[path] = nil
            return watch
        }
        watch?.observation.invalidate()
    }

    private func set(_ path: String, _ bytes: Int64) {
        let update: DownloadProgress? = lock.withLock {
            guard !stopped, !finished.contains(path), bytes > parts[path, default: 0] else { return nil }
            parts[path] = bytes
            return snapshot()
        }
        if let update { report(update) }
    }

    private func snapshot() -> DownloadProgress {
        state.sequence += 1
        state.bytes = min(finishedBytes + parts.values.reduce(0, +), state.totalBytes)
        return state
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

    private struct Mount: Sendable {
        let point: String, lowercased: String, depth: Int, isLocal: Bool, isNetwork: Bool, disk: dev_t
    }

    private static func mounts(above path: String) -> [(mount: Mount, isExact: Bool)] {
        // Put together again: /Volumes//Server is /Volumes/Server too.
        let path = path.split(separator: "/").reduce(into: "/") { if $1 != "." { $0 += $1 + "/" } }, lowercased = path.lowercased()
        // Small letters too: /Volumes/server is /Volumes/Server, as a typed path may have it.
        return mounts().filter { lowercased.hasPrefix($0.lowercased) }.map { ($0, path.hasPrefix($0.point)) }
    }

    private static func closest(_ mounts: [(mount: Mount, isExact: Bool)], depth: Int = .max) -> Mount? {
        var closest: (mount: Mount, isExact: Bool)?
        for next in mounts where next.mount.depth <= depth {
            if let found = closest, (found.mount.depth, found.isExact ? 1 : 0) >= (next.mount.depth, next.isExact ? 1 : 0) { continue }
            closest = next
        }
        return closest?.mount
    }

    public static var hasNetworkVolume: Bool { mounts().contains(where: \.isNetwork) }

    static func mountPoint(of path: String) -> String { closest(mounts(above: path))?.point ?? "/" }

    public static func isOnLocalDisk(_ path: String) -> Bool {
        guard mounts().contains(where: { !$0.isLocal }) else { return true }
        return place(of: path).mount?.isLocal != false
    }

    static func serverPath(of path: String) -> String? {
        guard hasNetworkVolume else { return nil }
        let place = place(of: path)
        return place.mount?.isNetwork == true ? place.path : nil
    }

    static func followingLinks(_ path: String) -> String { place(of: path).path }

    static func isOnUnpluggedDrive(_ path: String) -> Bool {
        let place = place(of: path)
        // Not for a connected server: disconnectedVolume asks it, and one that stopped answering would hold up the launch.
        return place.mount?.isLocal != false && disconnectedVolume(of: place.path) != nil
    }

    private static let lookups = DispatchQueue(label: "Cicero drive lookup", qos: .userInitiated)

    public static func networkDrives(of paths: [UUID: String]) async -> [UUID: String] {
        await withCheckedContinuation { continuation in
            lookups.async {
                // A share mounted since the list was kept would be asked like a folder on this Mac, which waits for it.
                mountList.withLock { $0 = nil }
                continuation.resume(returning: hasNetworkVolume ? paths.compactMapValues { path in place(of: path).mount.flatMap { $0.isNetwork ? $0.point : nil } } : [:])
            }
        }
    }

    public static func forgetMounts() { mountList.withLock { $0 = nil } }

    static func isMounted(_ disk: dev_t) -> Bool {
        forgetMounts()
        return mounts().contains { $0.disk == disk }
    }

    static func networkDrives(of paths: [String], followingLinks: Bool = true) -> [String: String] {
        guard hasNetworkVolume else { return [:] }
        return paths.reduce(into: [:]) { drives, path in
            let mount = followingLinks ? place(of: path).mount : closest(mounts(above: path))
            if let mount, mount.isNetwork { drives[path] = mount.point }
        }
    }

    static func drive(of path: String) -> String {
        let place = place(of: path)
        if let mount = place.mount, mount.lowercased.hasPrefix("/volumes/") { return String(mount.point.dropLast()) }
        // A link to a drive that isn't connected ends at its folder.
        let parts = place.path.split(separator: "/", maxSplits: 2)
        return parts.count > 1 && parts[0] == "Volumes" ? "/Volumes/" + parts[1] : ""
    }

    public static func mountsChanged(_ volume: String) {
        mountList.withLock { $0 = nil }
        FolderPath.forget(volume)
    }

    private static func place(of path: String) -> (mount: Mount?, path: String) {
        var current = path.contains("/./") || path.hasSuffix("/.") ? "/" + path.split(separator: "/").filter { $0 != "." }.joined(separator: "/") : path
        for _ in 0..<32 {
            let components = (current as NSString).pathComponents, mounts = mounts(above: current)
            if let mount = closest(mounts), !mount.isLocal { return (mount, current) }
            var prefix = ""
            var expanded: String?
            for (index, part) in components.enumerated() {
                if part == ".." {
                    expanded = components[(index + 1)...].reduce((prefix as NSString).deletingLastPathComponent) { ($0 as NSString).appendingPathComponent($1) }
                    break
                }
                prefix = prefix.isEmpty ? part : (prefix as NSString).appendingPathComponent(part)
                if let mount = closest(mounts, depth: index + 1), !mount.isLocal { return (mount, current) }
                var info = stat()
                guard lstat(prefix, &info) == 0, info.st_mode & S_IFMT == S_IFLNK else { continue }
                var target = [CChar](repeating: 0, count: Int(PATH_MAX))
                let count = readlink(prefix, &target, target.count - 1)
                guard count > 0 else { return (nil, current) }
                target[count] = 0
                let linked = String(decoding: target.prefix(count).map(UInt8.init(bitPattern:)), as: UTF8.self)
                let base = linked.hasPrefix("/") ? "/" : (prefix as NSString).deletingLastPathComponent
                // Not standardizingPath: with a “..” in the path it asks the disk about each folder.
                expanded = ((linked as NSString).pathComponents + components[(index + 1)...]).filter { $0 != "." }.reduce(base) { ($0 as NSString).appendingPathComponent($1) }
                break
            }
            guard let next = expanded else { return (closest(mounts), current) }
            current = next
        }
        return (closest(mounts(above: current)), current)
    }

    private static func mounts() -> [Mount] {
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
            let kind = withUnsafeBytes(of: &entry.f_fstypename) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            let isLocal = entry.f_flags & UInt32(MNT_LOCAL) != 0
            let folder = point.hasSuffix("/") ? point : point + "/"
            return Mount(point: folder, lowercased: folder.lowercased(), depth: folder.utf8.count { $0 == UInt8(ascii: "/") }, isLocal: isLocal, isNetwork: !isLocal && kind != "autofs", disk: entry.f_fsid.val.0)
        }
        mountList.withLock { $0 = (now, mounts) }
        return mounts
    }

    private static let mountList = Mutex<(at: ContinuousClock.Instant, mounts: [Mount])?>(nil)

    @TaskLocal static var evictedPaths: Set<String> = []

    static func dataless(_ path: String, flags: UInt32) -> Bool {
        flags & UInt32(SF_DATALESS) != 0 || evictedPaths.contains(path)
    }

    static func canReadFile(_ path: String) -> Bool {
        fileStatus(path) == .readable
    }

    enum FileStatus {
        case readable, missing, unavailable
    }

    static func fileStatus(_ path: String) -> FileStatus {
        func failure(_ code: Int32) -> FileStatus {
            code == ENOENT || code == ENOTDIR ? .missing : .unavailable
        }
        var info = stat()
        guard stat(path, &info) == 0 else { return failure(errno) }
        guard info.st_mode & S_IFMT == S_IFREG, !dataless(path, flags: info.st_flags) else { return .missing }
        let fd = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return failure(errno) }
        defer { close(fd) }
        var byte: UInt8 = 0
        let count = pread(fd, &byte, 1, 0)
        guard count >= 0 else { return failure(errno) }
        return count == (info.st_size == 0 ? 0 : 1) ? .readable : .missing
    }

    public static func isOnlineOnly(_ path: String) -> Bool {
        var info = stat()
        return stat(path, &info) == 0 && dataless(path, flags: info.st_flags)
    }

    public static func onlineOnly(among paths: some Sequence<String>, copies: [String: OfficeCopy] = [:], in folder: URL? = nil) -> (paths: [String], bytes: Int64) {
        var found: [String] = []
        var bytes: Int64 = 0
        var info = stat()
        for path in Set(paths) where stat(path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG && dataless(path, flags: info.st_flags) {
            if let folder, let copy = copies[path], copy.canActivateOffline(path, in: folder) { continue }
            found.append(path)
            bytes += Int64(info.st_size)
        }
        return (found.sorted(), bytes)
    }

    @concurrent public static func onlineOnly(among faces: [LibraryFace], except checked: Set<String>, copies: [String: OfficeCopy], in folder: URL) async -> [String] {
        let paths = Set(faces.map(\.face.path)).subtracting(checked)
        return paths.isEmpty ? [] : onlineOnly(among: paths, copies: copies, in: folder).paths
    }

    // After this, every read of a file a cloud service took off the Mac fails with EDEADLK instead of downloading it, also inside Core Text.
    public static func stopDownloads() {
        setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_PROCESS, IOPOL_MATERIALIZE_DATALESS_FILES_OFF)
    }

    // A folder whose list of files is still in the cloud would look empty with downloads stopped. Listing it brings down names, never fonts.
    public static func listing<T>(_ body: () throws -> T) rethrows -> T {
        try allowingDownloads(body)
    }

    private static func allowingDownloads<T>(_ body: () throws -> T) rethrows -> T {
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

    public static func waitForReads() async -> Bool {
        let deadline = ContinuousClock.now + .seconds(2)
        while downloads.operationCount > 0 {
            guard !Task.isCancelled, ContinuousClock.now < deadline else { return false }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return true
    }

    @concurrent
    public static func download(_ paths: [String], shared: SharedDownload? = nil, progress: @escaping @Sendable (DownloadProgress) -> Void) async -> [String] {
        var sizes: [String: Int64] = [:]
        var info = stat()
        for path in paths { sizes[path] = stat(path, &info) == 0 ? Int64(info.st_size) : 0 }
        let count = DownloadCount(paths, sizes: sizes, report: progress)
        defer { count.stop() }
        count.start()
        // Only big files: each watch is a connection to the cloud service's daemon, and a font is too small for its progress to show.
        let big = Array(paths.filter { sizes[$0, default: 0] >= 4_000_000 }.prefix(100))
        if !big.isEmpty { await MainActor.run { count.watch(big) } }
        return await withTaskGroup(of: (String, Bool).self) { group in
            var pending = paths[...]
            var reserved: Int64 = 0
            func addNext() {
                guard !Task.isCancelled else { return }
                let next = if let shared { shared.next(&pending, sizes: sizes, reserved: reserved) } else { pending.popFirst() }
                guard let path = next else { return }
                let size = sizes[path, default: 0]
                reserved += size
                group.addTask { (path, await download(path, size: size)) }
            }
            for _ in 0..<4 { addNext() }
            var failed: [String] = []
            var consecutiveFailures = 0
            while let (path, downloaded) = await group.next() {
                reserved -= sizes[path, default: 0]
                shared?.finish(path, success: downloaded)
                if !downloaded { failed.append(path) }
                count.finish(path, downloaded: downloaded)
                consecutiveFailures = downloaded ? 0 : consecutiveFailures + 1
                if shared == nil || consecutiveFailures < 4 { addNext() }
            }
            return (failed + (shared?.remaining() ?? Array(pending))).sorted()
        }
    }

    private static func download(_ path: String, size: Int64) async -> Bool {
        guard !Task.isCancelled else { return false }
        let url = URL(fileURLWithPath: path, isDirectory: false).resolvingSymlinksInPath()
        let intent = NSFileAccessIntent.readingIntent(with: url, options: [])
        let answer = Answer(NSFileCoordinator())
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                answer.wait(continuation, timer: Task {
                    try? await Task.sleep(for: .seconds(120 + size / 500_000), clock: .suspending)
                    guard !Task.isCancelled else { return }
                    answer.give(false)
                })
                // A coordinated read has the cloud service bring the file down first. Reading it then makes sure it's all there.
                answer.coordinate(intent, queue: downloads) { error in
                    answer.give(error == nil && !answer.isOver && allowingDownloads { readsToEnd(intent.url.path, until: { answer.isOver }) })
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

public final class SharedDownload: Sendable {
    private struct State {
        var pending: Set<String>
        var urgent = Set<String>()
        var waiters: [String: [CheckedContinuation<Bool, Never>]] = [:]
        var finished: [String: Bool] = [:]
        var arrived = Set<String>()
        var full = false
        var available: Int64 = 0
        var checked: SuspendingClock.Instant?
    }

    private let state: Mutex<State>
    private let root: URL
    public let paths: Set<String>

    public init(paths: [String], root: URL) {
        self.paths = Set(paths)
        self.root = root
        state = Mutex(State(pending: self.paths))
    }

    public static func freeSpace(_ root: URL) -> Int64 { reportedFreeSpace(root) ?? 0 }

    static func reportedFreeSpace(_ root: URL) -> Int64? {
        let volume = try? URL(fileURLWithPath: root.path).resourceValues(forKeys: [.volumeIsRootFileSystemKey, .volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        // This is 0 on a disk that isn’t the startup disk.
        if let important = volume?.volumeAvailableCapacityForImportantUsage, important > 0 || volume?.volumeIsRootFileSystem == true { return important }
        return volume?.volumeAvailableCapacity.map(Int64.init)
    }

    public var full: Bool { state.withLock { $0.full } }

    public func arrivals() -> Set<String> {
        state.withLock { state in
            defer { state.arrived.removeAll() }
            return state.arrived
        }
    }

    @concurrent
    public func prioritize(_ requested: [String]) async -> [String] {
        let wanted = requested.filter(paths.contains)
        state.withLock { state in
            state.urgent.formUnion(wanted.filter(state.pending.contains))
        }
        var failed = Set<String>()
        for path in wanted {
            if !(await completed(path)) { failed.insert(path) }
        }
        return wanted.filter { failed.contains($0) || !FileManager.default.fileExists(atPath: $0) || Reachability.isOnlineOnly($0) }
    }

    private func completed(_ path: String) async -> Bool {
        guard paths.contains(path) else { return false }
        return await withCheckedContinuation { waiter in
            state.withLock { state in
                if let result = state.finished[path] { return waiter.resume(returning: result) }
                state.waiters[path, default: []].append(waiter)
            }
        }
    }

    fileprivate func next(_ pending: inout ArraySlice<String>, sizes: [String: Int64], reserved: Int64) -> String? {
        state.withLock { state in
            guard !state.full else { return nil }
            while let path = pending.first, !state.pending.contains(path) { pending.removeFirst() }
            guard let path = state.urgent.popFirst() ?? pending.first else { return nil }
            let now = SuspendingClock.now
            if state.checked.map({ now - $0 >= .seconds(1) }) ?? true {
                state.available = Self.freeSpace(root) - reserved
                state.checked = now
            }
            state.available -= sizes[path, default: 0]
            guard state.available >= 100_000_000 else {
                state.full = true
                return nil
            }
            state.pending.remove(path)
            return path
        }
    }

    fileprivate func finish(_ path: String, success: Bool) {
        state.withLock { state in
            state.finished[path] = success
            if success { state.arrived.insert(path) }
            for waiter in state.waiters.removeValue(forKey: path) ?? [] { waiter.resume(returning: success) }
        }
    }

    fileprivate func remaining() -> [String] {
        let paths = state.withLock { Array($0.pending) }
        for path in paths { finish(path, success: false) }
        return paths
    }
}
