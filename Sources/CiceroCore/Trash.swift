import Foundation

public enum Trash {
    static func permissionDenied(_ error: NSError) -> Bool {
        func denied(_ error: NSError) -> Bool {
            error.domain == NSCocoaErrorDomain && error.code == CocoaError.Code.fileWriteNoPermission.rawValue ||
            error.domain == NSPOSIXErrorDomain && (error.code == EACCES || error.code == EPERM)
        }
        return denied(error) || (error.userInfo[NSUnderlyingErrorKey] as? NSError).map(denied) == true
    }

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
        let standardized = url.standardizedFileURL
        // trashItem moves a link itself, not its target, so only the folders above the item are resolved.
        let parent = standardized.deletingLastPathComponent().resolvingSymlinksInPath()
        let resolved = parent.appendingPathComponent(standardized.lastPathComponent)
        let values = try? resolved.resourceValues(forKeys: [.isUbiquitousItemKey, .isSymbolicLinkKey])
        let judged = values?.isSymbolicLink == true ? (try? parent.resourceValues(forKeys: [.isUbiquitousItemKey])) : values
        if judged?.isUbiquitousItem == true { return true }
        let home = URL(fileURLWithPath: NSHomeDirectoryForUser(NSUserName()) ?? NSHomeDirectory())
        let homes = Set([home.standardizedFileURL.path, home.resolvingSymlinksInPath().path])
        let clouds = homes.flatMap { home in ["/Library/Mobile Documents/", "/Library/CloudStorage/"].map { home + $0 } }
        return [standardized.path, resolved.path].contains { path in clouds.contains { path.hasPrefix($0) } }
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
