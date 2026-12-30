import Foundation
import Synchronization

public struct TrashDrives: Equatable, Sendable {
    public var none: [String: String] = [:]
    public var unknown: Set<String> = []

    public init() {}

    private static let asking = Mutex<Set<String>>([])

    public var changesTrash: Bool { !none.isEmpty || !unknown.isEmpty }

    public func covers(_ path: String) -> Bool { none[path] != nil || unknown.contains(path) }

    public static func check(_ paths: [String], wait: Duration = .milliseconds(500)) async -> TrashDrives {
        let drives = await answer(within: wait) { Reachability.networkDrives(of: paths) } ?? Reachability.networkDrives(of: paths, followingLinks: false)
        return await withTaskGroup(of: TrashDrives.self) { group in
            for (drive, paths) in Dictionary(grouping: drives.keys, by: { drives[$0]! }) {
                group.addTask { await check(drive, paths: paths, wait: wait) }
            }
            return await group.reduce(into: TrashDrives()) { result, found in
                result.none.merge(found.none) { first, _ in first }
                result.unknown.formUnion(found.unknown)
            }
        }
    }

    private static func check(_ drive: String, paths: [String], wait: Duration) async -> TrashDrives {
        var unclear = TrashDrives()
        unclear.unknown = Set(paths)
        // A silent drive keeps its thread until macOS gives up on it, so each drive has one at most.
        guard asking.withLock({ $0.insert(drive).inserted }) else { return unclear }
        return await answer(within: wait) {
            defer { asking.withLock { _ = $0.remove(drive) } }
            var result = TrashDrives(), folders: [String: Bool] = [:]
            let affected = paths.filter { path in
                let url = URL(fileURLWithPath: path), folder = (path as NSString).deletingLastPathComponent
                let canDelete = folders[folder] ?? Trash.canCopyHere(from: url.deletingLastPathComponent())
                folders[folder] = canDelete
                return canDelete && !Trash.isLink(url)
            }
            guard !affected.isEmpty else { return result }
            switch Trash.lacksTrash(URL(fileURLWithPath: affected[0]), on: drive) {
            case true?: for path in affected { result.none[path] = drive }
            case nil: result.unknown = Set(affected)
            case false?: break
            }
            return result
        } ?? unclear
    }

    private static func answer<T: Sendable>(within wait: Duration, _ ask: @escaping @Sendable () -> T) async -> T? {
        await withCheckedContinuation { continuation in
            let reply = Reply(continuation)
            let thread = Thread { reply.give(ask()) }
            thread.name = "Cicero Trash question"
            thread.start()
            Task {
                try? await Task.sleep(for: wait)
                reply.give(nil)
            }
        }
    }

    private final class Reply<T: Sendable>: Sendable {
        private let waiting: Mutex<CheckedContinuation<T?, Never>?>

        init(_ continuation: CheckedContinuation<T?, Never>) { waiting = Mutex(continuation) }

        func give(_ value: T?) {
            let continuation = waiting.withLock { waiting in
                defer { waiting = nil }
                return waiting
            }
            continuation?.resume(returning: value)
        }
    }
}
