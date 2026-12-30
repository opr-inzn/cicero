import Foundation
import Synchronization

public struct TrashDrives: Equatable, Sendable {
    public var none: [String: String] = [:]
    public var unknown: Set<String> = []

    public init() {}

    private static let asking = Mutex<Set<String>>([])

    public static func check(_ paths: [String], wait: Duration = .milliseconds(500)) async -> TrashDrives {
        let drives = await answer(within: wait) { Reachability.networkDrives(of: paths) } ?? Reachability.networkDrives(of: paths, followingLinks: false)
        return await withTaskGroup(of: (String, [String], Bool?).self) { group in
            for (drive, paths) in Dictionary(grouping: drives.keys, by: { drives[$0]! }) {
                group.addTask { (drive, paths, await lacksTrash(drive, paths: paths, wait: wait)) }
            }
            var result = TrashDrives()
            for await (drive, paths, lacks) in group {
                switch lacks {
                case true?: for path in paths { result.none[path] = drive }
                case nil: result.unknown.formUnion(paths)
                case false?: break
                }
            }
            return result
        }
    }

    private static func lacksTrash(_ drive: String, paths: [String], wait: Duration) async -> Bool? {
        // A silent drive keeps its thread until macOS gives up on it, so each drive has one at most.
        guard asking.withLock({ $0.insert(drive).inserted }) else { return nil }
        return await answer(within: wait) {
            defer { asking.withLock { _ = $0.remove(drive) } }
            for path in paths.sorted() {
                if let lacks = Trash.deletesOriginal(URL(fileURLWithPath: path), on: drive) { return lacks }
            }
            return nil
        } ?? nil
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
