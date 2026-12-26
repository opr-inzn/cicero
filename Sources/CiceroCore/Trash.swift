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
        let cloud = isCloudItem(url)
        if cloud {
            // On macOS 26, trashItem asks fileproviderd, whose permission check fails and stays failed for the process unless a path check like this bookmark ran first.
            _ = try? url.bookmarkData(options: .minimalBookmark)
        }
        do {
            return try nativeMove(url)
        } catch {
            let fm = FileManager.default
            guard !cloud, FontFormat.fileExtensions.contains(url.pathExtension.lowercased()),
                  (error as? CocoaError)?.code == .featureUnsupported,
                  let values = try? url.resourceValues(forKeys: [.volumeIsLocalKey, .volumeIsReadOnlyKey]),
                  canUseLocalTrash(error, local: values.volumeIsLocal, readOnly: values.volumeIsReadOnly),
                  ActivationEngine.cloudService(syncing: url.deletingLastPathComponent()) == nil,
                  SyncPlace.providerName(for: url.path) == nil else { throw error }
            guard lacksTrash(url), (try? fm.temporaryDirectory.resourceValues(forKeys: [.volumeIsLocalKey]).volumeIsLocal) == true else { throw error }
            do { return try localCopy(url, in: fm.temporaryDirectory, trash: nativeMove) }
            catch { throw CocoaError(.fileWriteUnknown, userInfo: [NSUnderlyingErrorKey: error]) }
        }
    }

    private static func lacksTrash(_ url: URL) -> Bool {
        do {
            _ = try FileManager.default.url(for: .trashDirectory, in: .userDomainMask, appropriateFor: url, create: false)
            return false
        } catch let error as CocoaError where error.code == .featureUnsupported {
            guard let cause = error.userInfo[NSUnderlyingErrorKey] as? NSError else { return true }
            return cause.domain == NSPOSIXErrorDomain && cause.code == ENOENT
        } catch { return false }
    }

    private static func nativeMove(_ url: URL) throws -> URL? {
        var location: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &location)
        return location as URL?
    }

    static func canUseLocalTrash(_ error: Error, local: Bool?, readOnly: Bool?) -> Bool {
        guard local == false, readOnly == false, (error as? CocoaError)?.code == .featureUnsupported else { return false }
        guard let cause = (error as NSError).userInfo[NSUnderlyingErrorKey] as? NSError else { return true }
        return cause.domain == NSOSStatusErrorDomain && cause.code == -120
    }

    private static func writable(_ url: URL) -> Bool {
        let parent = url.deletingLastPathComponent().path
        var file = stat(), folder = stat()
        return lstat(url.path, &file) == 0 && file.st_mode & S_IFMT == S_IFREG && file.st_mode & 0o222 != 0
            && file.st_flags & UInt32(UF_IMMUTABLE | SF_IMMUTABLE | UF_APPEND | SF_APPEND | SF_DATALESS) == 0
            && stat(parent, &folder) == 0 && folder.st_mode & 0o222 != 0
            && access(url.path, R_OK | W_OK) == 0 && access(parent, W_OK | X_OK) == 0
    }

    static func localCopy(_ url: URL, in temporary: URL, copy: (URL, URL) throws -> Void = FileManager.default.copyItem(at:to:),
                          trash: (URL) throws -> URL?) throws -> URL {
        let fm = FileManager.default
        guard writable(url), let original = SharedFontStamp(url.path) else { throw CocoaError(.fileReadUnknown) }
        let folder = temporary.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: folder) }
        let staged = folder.appendingPathComponent(url.lastPathComponent, isDirectory: false)
        try copy(url, staged)
        let fd = open(staged.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { throw CocoaError(.fileReadUnknown) }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
              fchflags(fd, info.st_flags & ~UInt32(UF_IMMUTABLE | UF_APPEND)) == 0, fchmod(fd, 0o600) == 0, fsync(fd) == 0,
              SharedFontStamp(staged.path) == original, SharedFontStamp.Attributes(url.path) == original.attributes,
              writable(url) else { throw CocoaError(.fileWriteUnknown) }
        // Never unlink the shared file without a verified copy at the actual name returned by the Trash.
        guard let location = try trash(staged), let saved = SharedFontStamp(location.path),
              saved == original, saved.size == original.size,
              saved.attributes.volume != Int64(info.st_dev) || saved.attributes.inode == info.st_ino,
              let current = SharedFontStamp(url.path), current == original, current.attributes == original.attributes,
              writable(url), SharedFontStamp.Attributes(location.path) == saved.attributes,
              SharedFontStamp.Attributes(url.path) == original.attributes else { throw CocoaError(.fileWriteUnknown) }
        guard unlink(url.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        return location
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
