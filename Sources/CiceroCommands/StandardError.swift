import Darwin
import Foundation

public enum StandardError {
    public static func write(_ text: String) {
        // Ignored only during this write, so `cicero list | head` still ends by the signal. F_SETNOSIGPIPE would also change standard output and other programs when they share the pipe.
        let before = signal(SIGPIPE, SIG_IGN)
        defer { signal(SIGPIPE, before) }
        // FileHandle's older write(_:) raises an exception Swift can't catch when the reader is gone.
        try? FileHandle.standardError.write(contentsOf: Data(text.utf8))
    }
}
