import CiceroCore
import Foundation
import Synchronization

enum WaitHint {
    private static let secondsLeft = Mutex<Int?>(nil)

    static func start() {
        guard isatty(STDERR_FILENO) == 1 else { return }
        restart()
        Thread.detachNewThread {
            repeat { sleep(1) } while !isDone()
        }
    }

    static func restart() { secondsLeft.withLock { $0 = 10 } }
    static func pause() { secondsLeft.withLock { $0 = nil } }

    private static func isDone() -> Bool {
        secondsLeft.withLock { left in
            left = left.map { $0 - 1 }
            guard left == 0 else { return false }
            if Reachability.hasNetworkVolume, tcgetpgrp(STDERR_FILENO) == getpgrp() {
                let line = "Still waiting. If a network drive isn’t answering, press Control-C to stop.\n"
                _ = write(STDERR_FILENO, line, line.utf8.count)
            }
            return true
        }
    }
}
