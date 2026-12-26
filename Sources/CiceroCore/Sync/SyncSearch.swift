import Foundation

public actor SyncSearch<Value: Sendable> {
    private var running = [String: [UUID: AsyncStream<Value>.Continuation]]()

    public init() {}

    public func read(_ path: String, timeout: Duration = .seconds(5),
                     _ work: @escaping @Sendable () throws -> Value) async -> Value? {
        guard !Task.isCancelled else { return nil }
        let (stream, continuation) = AsyncStream<Value>.makeStream()
        let id = UUID()
        let start = running[path] == nil
        running[path, default: [:]][id] = continuation
        if start {
            DispatchQueue.global(qos: .utility).async {
                let result = try? work()
                Task { await self.finished(path, result) }
            }
        }
        let timer = Task {
            try? await Task.sleep(for: timeout)
            continuation.finish()
        }
        defer {
            timer.cancel()
            running[path]?[id] = nil
        }
        for await value in stream { return value }
        return nil
    }

    private func finished(_ path: String, _ result: Value?) {
        guard let readers = running.removeValue(forKey: path) else { return }
        for reader in readers.values {
            if let result { reader.yield(result) }
            reader.finish()
        }
    }
}

extension SyncPlace {
    public func checkRoot(list: (URL) throws -> [String] = { try FileManager.default.contentsOfDirectory(atPath: $0.path) }) throws {
        guard !Reachability.isOnlineOnly(url.path) else { throw CocoaError(.fileReadUnknown) }
        _ = try list(url)
    }
}
