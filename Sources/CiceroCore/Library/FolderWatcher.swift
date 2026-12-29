import CoreServices
import Foundation

@MainActor
public final class FolderWatcher {
    private let syncFiles: Bool
    private let onChange: (Set<String>?) -> Void
    @MainActor private final class Listener {
        weak var watcher: FolderWatcher?
        init(_ watcher: FolderWatcher) { self.watcher = watcher }
    }

    private var stream: FSEventStreamRef?
    private var queue: DispatchQueue?
    private var listener: Listener?
    private var watched: [String] = []
    private var folders: [String] = []
    private var syncDirectory: String?
    private var fileFolders: [String] = []
    private var files: Set<String> = []
    private var rawFiles: [String] = []
    private var rawHidden: [String] = []
    private var hiddenFolders: [String] = []
    private var aliases: [(resolved: String, given: String)] = []
    private var generation = 0
    private var revision = 0
    private var resolve: (FolderWatcher) -> Void = { _ in }
    private let mountSearch = SyncSearch<String>()
    private static let creating = DispatchQueue(label: "Cicero folder watching")

    public init(syncFiles: Bool = false, onChange: @escaping (Set<String>?) -> Void) {
        self.syncFiles = syncFiles
        self.onChange = onChange
    }

    isolated deinit {
        stop()
    }

    nonisolated static func isMounted(_ volume: String) -> Bool {
        let parent = (volume as NSString).deletingLastPathComponent
        guard let disk = ActivationEngine.disk(of: volume), let enclosing = ActivationEngine.disk(of: parent) else { return false }
        return disk != enclosing
    }

    @concurrent public nonisolated static func waitForMount(_ volume: String) async -> Bool {
        for _ in 0..<40 {
            guard !Task.isCancelled else { return false }
            if isMounted(volume) { return true }
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return false }
        }
        return false
    }

    public func restartOnNextWatch() {
        stop()
        watched = []
        rawFiles = []
        files = []
        rawHidden = []
        hiddenFolders = []
    }

    public func watches(volume: String) -> Bool {
        let prefix = volume + "/"
        return aliases.contains { $0.resolved.hasPrefix(prefix) || $0.given.hasPrefix(prefix) }
    }

    public func resolveMount(_ volume: String, paths: Set<String>, timeout: Duration = .seconds(2),
                             resolve: @escaping @Sendable (String) -> String = { URL(fileURLWithPath: $0, isDirectory: true).resolvingSymlinksInPath().path }) async -> [String: String] {
        let candidates = paths.union(watched)
        let search = mountSearch
        var matches: [String: String] = [:]
        await withTaskGroup(of: (String, String?).self) { group in
            for path in candidates {
                group.addTask {
                    let result = await search.read(path, timeout: timeout) { resolve(path) }
                    return (path, result)
                }
            }
            for await (path, result) in group {
                if let result, result == volume || result.hasPrefix(volume + "/") { matches[path] = result }
            }
        }
        guard !Task.isCancelled else { return [:] }
        for index in aliases.indices {
            if let path = matches[String(aliases[index].given.dropLast())] { aliases[index].resolved = path + "/" }
        }
        return matches
    }

    public func prefixes(on volume: String) -> Set<String> {
        let prefix = volume + "/"
        var paths: Set<String> = [prefix]
        for alias in aliases where alias.resolved.hasPrefix(prefix) && !alias.given.hasPrefix(prefix) {
            paths.insert(alias.given)
        }
        return paths
    }

    public func watch(_ paths: [String], files: [String] = [], hidden: [String] = [], sharedLibrary: String? = nil) {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let parents = Set(files.map { ($0 as NSString).deletingLastPathComponent }).filter { !(home + "/").hasPrefix($0 + "/") }.sorted()
        let watched = paths + hidden + parents
        resolve = { watcher in
            watcher.syncDirectory = sharedLibrary.map { FolderPath.realPath($0) + "/" + SyncFolder.name }
            // Every symlink resolved, as FSEvents reports paths (e.g. /private/var for /var).
            let learned = FolderPath.revision
            if files != watcher.rawFiles || learned != watcher.revision {
                watcher.rawFiles = files
                watcher.files = Set(files.map(FolderPath.realPath))
            }
            watcher.revision = learned
            if hidden != watcher.rawHidden {
                watcher.rawHidden = hidden
                watcher.hiddenFolders = hidden.map { FolderPath.realPath($0) + "/" }
            }
            watcher.folders = (paths + hidden).map { FolderPath.realPath($0) + "/" }
            watcher.fileFolders = parents.map { FolderPath.realPath($0) + "/" }
            watcher.aliases = Set(watched).map { (FolderPath.realPath($0) + "/", $0 + "/") }.sorted { $0.resolved.count > $1.resolved.count }
        }
        resolve(self)
        guard watched != self.watched else { return }
        let since = FSEventsGetCurrentEventId()
        stop()
        self.watched = watched
        guard !watched.isEmpty else { return }
        let generation = generation
        let listener = Listener(self)
        // Its own queue: a stopped stream closes its folders there, which a server that stopped answering holds up.
        let queue = DispatchQueue(label: "Cicero folder events", qos: .userInitiated)
        let callback: FSEventStreamCallback = { _, info, count, eventPaths, eventFlags, _ in
            guard let info else { return }
            let paths = Unmanaged<CFArray>.fromOpaque(eventPaths).takeUnretainedValue() as? [String] ?? []
            let flags = Array(UnsafeBufferPointer(start: eventFlags, count: count))
            let listener = Unmanaged<Listener>.fromOpaque(info).takeUnretainedValue()
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let watcher = listener.watcher else { return }
                    var changed: Set<String>? = []
                    var matters = false
                    for (path, flag) in zip(paths, flags) where watcher.matters(path, flag) {
                        matters = true
                        if let given = watcher.followed(path, flag) { changed?.insert(given) } else { changed = nil }
                    }
                    if matters { watcher.onChange(changed) }
                }
            }
        }
        let flags = FSEventStreamCreateFlags(
            kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagWatchRoot | kFSEventStreamCreateFlagNoDefer
        )
        // Made off the main thread: FSEventStreamCreate opens every watched folder, and that open waits while macOS asks the user for access to one, like Downloads or iCloud Drive.
        let started = ContinuousClock.now
        Self.creating.async { [weak self] in
            var context = FSEventStreamContext(
                version: 0, info: Unmanaged.passUnretained(listener).toOpaque(),
                retain: { info in info.map { UnsafeRawPointer(Unmanaged<Listener>.fromOpaque($0).retain().toOpaque()) } },
                release: { info in if let info { Unmanaged<Listener>.fromOpaque(info).release() } }, copyDescription: nil
            )
            nonisolated(unsafe) let stream = FSEventStreamCreate(
                nil, callback, &context, watched as CFArray, since, 0.5, flags
            )
            let late = ContinuousClock.now - started > .seconds(1)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let stream else {
                        if let self, self.generation == generation { self.watched = [] }
                        return
                    }
                    guard let self, self.generation == generation, self.stream == nil else {
                        nonisolated(unsafe) let late = stream
                        return queue.async { FSEventStreamRelease(late) }
                    }
                    (self.stream, self.queue, self.listener) = (stream, queue, listener)
                    FSEventStreamSetDispatchQueue(stream, queue)
                    guard FSEventStreamStart(stream) else {
                        self.stop()
                        self.watched = []
                        return
                    }
                    // A disk without a history of its own, like a server, doesn’t report changes from before the stream was made.
                    if late { self.onChange(nil) }
                }
            }
        }
    }

    public func followLearned() -> Set<String> {
        guard FolderPath.revision != revision else { return [] }
        let former = Dictionary(aliases.map { ($0.given, $0.resolved) }, uniquingKeysWith: { first, _ in first }), formerFiles = files
        resolve(self)
        return Set(aliases.filter { former[$0.given] != $0.resolved }.map { String($0.given.dropLast()) } + (files == formerFiles ? [] : rawFiles))
    }

    private func stop() {
        generation += 1
        guard let stream, let queue else { return }
        listener?.watcher = nil
        (self.stream, self.queue, listener) = (nil, nil, nil)
        nonisolated(unsafe) let stopped = stream
        queue.async {
            FSEventStreamStop(stopped)
            FSEventStreamInvalidate(stopped)
            FSEventStreamRelease(stopped)
        }
    }

    func matters(_ path: String, _ flags: FSEventStreamEventFlags) -> Bool {
        let rescan = FSEventStreamEventFlags(
            kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagRootChanged
                | kFSEventStreamEventFlagUserDropped | kFSEventStreamEventFlagKernelDropped
                | kFSEventStreamEventFlagMount | kFSEventStreamEventFlagUnmount
        )
        if syncFiles || flags & rescan != 0 || files.contains(path) { return true }
        if path == syncDirectory {
            let creation = UInt32(kFSEventStreamEventFlagItemIsDir | kFSEventStreamEventFlagItemCreated)
            let moved = UInt32(kFSEventStreamEventFlagItemRenamed | kFSEventStreamEventFlagItemRemoved)
            if flags & creation == creation, flags & moved == 0 { return false }
        }
        func isIn(_ folder: String) -> Bool { path.hasPrefix(folder) || path + "/" == folder }
        if fileFolders.contains(where: isIn), !folders.contains(where: isIn) { return false }
        let name = (path as NSString).lastPathComponent
        guard !name.hasPrefix(".") || hiddenFolders.contains(where: isIn) else { return false }
        if flags & FSEventStreamEventFlags(kFSEventStreamEventFlagItemIsDir) != 0 { return true }
        let metadata = UInt32(kFSEventStreamEventFlagItemInodeMetaMod | kFSEventStreamEventFlagItemChangeOwner | kFSEventStreamEventFlagItemXattrMod)
        if flags & metadata != 0, flags & UInt32(kFSEventStreamEventFlagItemIsFile) == 0 { return true }
        return FontFormat.isFontFile(name)
    }

    private func followed(_ path: String, _ flags: FSEventStreamEventFlags) -> String? {
        let whole = FSEventStreamEventFlags(
            kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagRootChanged | kFSEventStreamEventFlagUserDropped | kFSEventStreamEventFlagKernelDropped | kFSEventStreamEventFlagItemIsDir | kFSEventStreamEventFlagItemIsSymlink
        )
        guard flags & whole == 0, flags & FSEventStreamEventFlags(kFSEventStreamEventFlagItemIsFile) != 0,
              let alias = aliases.first(where: { path.hasPrefix($0.resolved) })
        else { return nil }
        return alias.given + path.dropFirst(alias.resolved.count)
    }
}
