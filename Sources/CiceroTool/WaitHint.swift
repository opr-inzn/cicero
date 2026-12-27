import CiceroCore
import Foundation
import Synchronization

enum WaitHint {
    private static let secondsLeft = Mutex<Int?>(nil)

    static func start() {
        guard isatty(STDERR_FILENO) == 1 else { return }
        restart()
        Thread.detachNewThread {
            repeat { sleep(1) } while !isDue()
            guard Reachability.hasNetworkVolume, tcgetpgrp(STDERR_FILENO) == getpgrp() else { return }
            let line = "Still waiting. If a network drive isn’t answering, press Control-C to stop.\n"
            _ = write(STDERR_FILENO, line, line.utf8.count)
        }
    }

    static func restart() { secondsLeft.withLock { $0 = 10 } }
    static func pause() { secondsLeft.withLock { $0 = nil } }

    private static func isDue() -> Bool {
        secondsLeft.withLock { left in
            left = left.map { $0 - 1 }
            return left == 0
        }
    }
}
