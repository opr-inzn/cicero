import Foundation

public actor SyncSearch {
    private var running = Set<String>()

    public init() {}

    public func read<Value: Sendable>(_ path: String, timeout: Duration = .seconds(5),
                                      _ work: @escaping @Sendable () throws -> Value) async -> Value? {
        guard !Task.isCancelled, running.insert(path).inserted else { return nil }
        let (stream, continuation) = AsyncStream<Value>.makeStream()
        DispatchQueue.global(qos: .utility).async {
            let result = try? work()
            Task {
                await self.finished(path)
                if let result { continuation.yield(result) }
                continuation.finish()
            }
        }
        let timer = Task {
            try? await Task.sleep(for: timeout)
            continuation.finish()
        }
        defer { timer.cancel() }
        for await value in stream { return value }
        return nil
    }

    private func finished(_ path: String) {
        running.remove(path)
    }
}

extension SyncPlace {
    public func checkRoot(list: (URL) throws -> [String] = { try FileManager.default.contentsOfDirectory(atPath: $0.path) }) throws {
        guard !Reachability.isOnlineOnly(url.path) else { throw CocoaError(.fileReadUnknown) }
        _ = try list(url)
    }
}
