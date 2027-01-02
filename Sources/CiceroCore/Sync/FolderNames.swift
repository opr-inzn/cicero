import Foundation
import Synchronization

final class SearchStop: Sendable {
    @TaskLocal private static var current: SearchStop?
    private let isSet = Atomic(false)

    static var isStopped: Bool { Task.isCancelled || current?.isSet.load(ordering: .relaxed) == true }

    // Task.isCancelled is always false on a dispatch queue.
    static func offPool<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        let stop = SearchStop()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .utility).async {
                    continuation.resume(returning: $current.withValue(stop) { work() })
                }
            }
        } onCancel: {
            stop.isSet.store(true, ordering: .relaxed)
        }
    }
}

enum FolderNames {
    private final class Waiter: Sendable {
        let group = DispatchGroup()
        let deadline: ContinuousClock.Instant
        private let isGone = Atomic(false)

        init(deadline: ContinuousClock.Instant) { self.deadline = deadline }

        var isWaiting: Bool { !isGone.load(ordering: .relaxed) && ContinuousClock.now < deadline }

        func leave() { isGone.store(true, ordering: .relaxed) }
    }

    private static let requests = Mutex<[String: [Waiter]]>([:])
    private static let queues = Mutex<[String: OperationQueue]>([:])

    private static func queue(for path: String) -> OperationQueue {
        let service = SyncPlace.serviceRoot(of: path) ?? SyncPlace.serviceRoot(of: URL(fileURLWithPath: path).resolvingSymlinksInPath().path) ?? ""
        return queues.withLock { queues in
            if let queue = queues[service] { return queue }
            let queue = OperationQueue()
            queue.name = "Cicero folder names"
            queue.maxConcurrentOperationCount = 8
            queue.qualityOfService = .utility
            queues[service] = queue
            return queue
        }
    }

    @discardableResult
    static func fetch(_ paths: [String], until deadline: ContinuousClock.Instant,
                      unopened: (String) -> Bool = Reachability.isOnlineOnly, list: @escaping @Sendable (String) -> Void = list) -> Bool {
        var seen = Set<String>()
        let paths = paths.filter { seen.insert($0).inserted && unopened($0) }
        guard !paths.isEmpty else { return false }
        guard !SearchStop.isStopped, ContinuousClock.now < deadline else { return true }
        let waiter = Waiter(deadline: deadline)
        let new = requests.withLock { requests in
            paths.filter { path in
                waiter.group.enter()
                let isNew = requests[path] == nil
                requests[path, default: []].append(waiter)
                return isNew
            }
        }
        for path in new {
            queue(for: path).addOperation {
                let isWanted = requests.withLock { requests in
                    if requests[path]?.contains(where: \.isWaiting) == true { return true }
                    finish(path, in: &requests)
                    return false
                }
                guard isWanted else { return }
                list(path)
                requests.withLock { finish(path, in: &$0) }
            }
        }
        while !SearchStop.isStopped, ContinuousClock.now < deadline, waiter.group.wait(timeout: .now() + .milliseconds(50)) == .timedOut {}
        waiter.leave()
        requests.withLock { requests in
            for path in paths {
                guard let index = requests[path]?.firstIndex(where: { $0 === waiter }) else { continue }
                requests[path]?.remove(at: index)
                waiter.group.leave()
            }
        }
        return true
    }

    private static func finish(_ path: String, in requests: inout [String: [Waiter]]) {
        for waiter in requests.removeValue(forKey: path) ?? [] { waiter.group.leave() }
    }

    private static func list(_ path: String) {
        _ = try? Reachability.listing { try FileManager.default.contentsOfDirectory(atPath: path) }
    }
}
