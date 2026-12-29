import Foundation
import Synchronization

public final class DriveQuestion: Sendable {
    private static let open = Mutex<[String: DriveQuestion]>([:])

    private let waiting = Mutex<[CheckedContinuation<Void, Never>]?>([])

    public static func ask(_ drive: String) -> DriveQuestion? {
        let question = DriveQuestion()
        let isNew = open.withLock { open in
            guard open[drive] == nil else { return false }
            open[drive] = question
            return true
        }
        guard isNew else { return nil }
        let thread = Thread {
            var info = stat()
            // A new name each time: macOS answers for one it knows from memory, also when the drive is silent.
            _ = lstat(drive + ".cicero-" + UUID().uuidString, &info)
            open.withLock { if $0[drive] === question { $0[drive] = nil } }
            question.close()
        }
        thread.name = "Cicero drive question"
        thread.start()
        return question
    }

    public static func forget(_ volume: String) {
        let dropped = open.withLock { open in
            let drives = open.keys.filter { $0.hasPrefix(volume + "/") }
            return drives.compactMap { open.removeValue(forKey: $0) }
        }
        dropped.forEach { $0.close() }
    }

    public var isOpen: Bool { waiting.withLock { $0 != nil } }

    public func closed() async {
        await withCheckedContinuation { continuation in
            let isOpen = waiting.withLock { waiting in
                waiting?.append(continuation)
                return waiting != nil
            }
            if !isOpen { continuation.resume() }
        }
    }

    private func close() {
        let waiting = waiting.withLock { waiting in
            defer { waiting = nil }
            return waiting ?? []
        }
        waiting.forEach { $0.resume() }
    }
}
