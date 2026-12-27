import Foundation
import Observation

@MainActor @Observable public final class SyncClick {
    public enum State { case blocked, exchange, ready }

    public private(set) var running = false
    public private(set) var confirming = false
    private var waiting: Task<Void, Never>?
    public var pending: Bool { waiting != nil || running }

    public init() {}

    public func confirm<T>(_ question: () -> T) -> T {
        let previous = confirming
        confirming = true
        defer { confirming = previous }
        return question()
    }

    public func cancelWait() {
        waiting?.cancel()
        waiting = nil
    }

    @discardableResult
    public func perform(_ state: @escaping @MainActor () -> State, timeout: Duration = .seconds(3),
                        action: @escaping @MainActor () async -> Void) -> Task<Void, Never>? {
        guard !pending, !confirming, state() != .blocked else { return nil }
        let deadline = ContinuousClock.now + timeout
        waiting = Task {
            defer { if !Task.isCancelled { waiting = nil } }
            while !Task.isCancelled, ContinuousClock.now < deadline {
                switch state() {
                case .blocked: return
                case .exchange:
                    try? await Task.sleep(for: .milliseconds(30))
                case .ready:
                    waiting = nil
                    running = true
                    defer { running = false }
                    await action()
                    return
                }
            }
        }
        return waiting
    }
}
