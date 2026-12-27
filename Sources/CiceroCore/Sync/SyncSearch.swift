import Foundation

public actor SyncSearch<Value: Sendable> {
    private var running = [String: [UUID: AsyncStream<Value>.Continuation]]()
    private var waiting = [String: [UUID: AsyncStream<Void>.Continuation]]()
    private var abandoned = Set<String>()
    private var late = [String: (value: Value, at: ContinuousClock.Instant)]()

    public init() {}

    public func read(_ path: String, timeout: Duration = .seconds(5), keepsLate: Bool = false,
                     _ work: @escaping @Sendable () throws -> Value) async -> Value? {
        guard !Task.isCancelled else { return nil }
        if keepsLate, let answer = late.removeValue(forKey: path), ContinuousClock.now - answer.at < .seconds(10) { return answer.value }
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
            expire(path, id, keepsLate: keepsLate)
        }
        defer {
            timer.cancel()
            running[path]?[id] = nil
        }
        for await value in stream { return value }
        return nil
    }

    private func expire(_ path: String, _ id: UUID, keepsLate: Bool) {
        guard !Task.isCancelled, let reader = running[path]?.removeValue(forKey: id) else { return }
        if keepsLate { abandoned.insert(path) }
        reader.finish()
    }

    public func waitUntilFinished(_ path: String) async {
        guard running[path] != nil, !Task.isCancelled else { return }
        let (stream, continuation) = AsyncStream<Void>.makeStream()
        let id = UUID()
        waiting[path, default: [:]][id] = continuation
        defer { waiting[path]?[id] = nil }
        for await _ in stream { return }
    }

    private func finished(_ path: String, _ result: Value?) {
        guard let readers = running.removeValue(forKey: path) else { return }
        let wasAbandoned = abandoned.remove(path) != nil
        if wasAbandoned, readers.isEmpty, let result { late[path] = (result, .now) }
        for waiter in (waiting.removeValue(forKey: path) ?? [:]).values { waiter.finish() }
        for reader in readers.values {
            if let result { reader.yield(result) }
            reader.finish()
        }
    }
}

extension SyncPlace {
    public var isDisconnected: Bool {
        guard url.deletingLastPathComponent().path.hasSuffix("/Library/CloudStorage") else { return false }
        return getxattr(url.path, "com.apple.file-provider-domain-id", nil, 0, 0, XATTR_NOFOLLOW) < 0 && errno == ENOATTR
    }

    public func checkRoot(list: (URL) throws -> [String] = { try FileManager.default.contentsOfDirectory(atPath: $0.path) }) throws {
        guard !Reachability.isOnlineOnly(url.path) else { throw CocoaError(.fileReadUnknown) }
        _ = try list(url)
    }
}
