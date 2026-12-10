import Foundation

public enum Trash {
    @discardableResult
    public static func move(_ url: URL) throws -> URL? {
        if isCloudItem(url) {
            // On macOS 26, trashItem asks fileproviderd, whose permission check fails and stays failed for the process unless a path check like this bookmark ran first.
            _ = try? url.bookmarkData(options: .minimalBookmark)
        }
        var location: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &location)
        return location as URL?
    }

    public static func isCloudItem(_ url: URL) -> Bool {
        if (try? url.resourceValues(forKeys: [.isUbiquitousItemKey]))?.isUbiquitousItem == true { return true }
        let path = url.standardizedFileURL.path
        return path.contains("/Library/Mobile Documents/") || path.contains("/Library/CloudStorage/")
    }

    public static func moves(_ url: URL) -> Bool {
        do {
            try move(url)
            return true
        } catch {
            return false
        }
    }
}
