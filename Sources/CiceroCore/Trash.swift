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
        // trashItem moves a link itself, so only the folders above the file are followed, never the file.
        let resolved = url.deletingLastPathComponent().resolvingSymlinksInPath().appendingPathComponent(url.lastPathComponent)
        if (try? resolved.resourceValues(forKeys: [.isUbiquitousItemKey]))?.isUbiquitousItem == true { return true }
        let home = URL(fileURLWithPath: NSHomeDirectoryForUser(NSUserName()) ?? NSHomeDirectory())
        let homes = Set([home.standardizedFileURL.path, home.resolvingSymlinksInPath().path])
        let clouds = homes.flatMap { home in ["/Library/Mobile Documents/", "/Library/CloudStorage/"].map { home + $0 } }
        return [url.standardizedFileURL.path, resolved.path].contains { path in clouds.contains { path.hasPrefix($0) } }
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
