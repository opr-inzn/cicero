import Foundation

public enum StandardError {
    public static func write(_ text: String) {
        // FileHandle's older write(_:) raises an exception Swift can't catch when the reader is gone.
        try? FileHandle.standardError.write(contentsOf: Data(text.utf8))
    }
}
