import Foundation
import os

public enum Trash {
    struct Batch {
        enum Scope: Hashable {
            case volume(Int64)
            case folder(String)
        }

        private var failures: [Scope: (code: Int, count: Int)] = [:]

        func stopped(_ scope: Scope) -> Bool {
            (failures[scope]?.count ?? 0) >= 3
        }

        mutating func record(_ error: Error?, in scope: Scope) {
            guard let error, let code = Self.diskError(error as NSError) else {
                failures[scope] = nil
                return
            }
            let previous = failures[scope]
            failures[scope] = (code, previous?.code == code ? (previous?.count ?? 0) + 1 : 1)
        }

        func canRetry(_ scope: Scope, path: String, original: SharedFontStamp?) async -> Bool {
            guard let original, let failure = failures[scope], !stopped(scope) else { return false }
            guard Self.connectionError(failure.code) else { return false }
            for _ in 0..<4 {
                do {
                    try await Task.sleep(for: .milliseconds(failure.count == 1 ? 500 : 1000))
                } catch { return false }
                if let current = SharedFontStamp(path) { return current.sameSource(as: original) }
                if FileManager.default.fileExists(atPath: (path as NSString).deletingLastPathComponent) { return false }
            }
            return false
        }

        static func connectionError(_ code: Int) -> Bool {
            switch Int32(truncatingIfNeeded: code) {
            case ENOTCONN, ENETDOWN, ENETUNREACH, EHOSTUNREACH, ECONNRESET, ETIMEDOUT, ENXIO, ENODEV: return true
            default: return false
            }
        }

        static func diskError(_ error: NSError, depth: Int = 0) -> Int? {
            if error.domain == NSPOSIXErrorDomain {
                if connectionError(error.code) { return error.code }
                switch Int32(truncatingIfNeeded: error.code) {
                case ENOTSUP, EROFS, ENOSPC, EDQUOT:
                    return error.code
                default: return nil
                }
            }
            if error.domain == NSCocoaErrorDomain {
                switch CocoaError.Code(rawValue: error.code) {
                case .fileWriteVolumeReadOnly: return Int(EROFS)
                case .fileWriteOutOfSpace: return Int(ENOSPC)
                case .featureUnsupported: return Int(ENOTSUP)
                default: break
                }
            }
            guard depth < 8, let cause = error.userInfo[NSUnderlyingErrorKey] as? NSError else { return nil }
            return diskError(cause, depth: depth + 1)
        }
    }

    static func permissionDenied(_ error: NSError) -> Bool {
        func denied(_ error: NSError) -> Bool {
            error.domain == NSCocoaErrorDomain && error.code == CocoaError.Code.fileWriteNoPermission.rawValue ||
            error.domain == NSPOSIXErrorDomain && (error.code == EACCES || error.code == EPERM)
        }
        return denied(error) || (error.userInfo[NSUnderlyingErrorKey] as? NSError).map(denied) == true
    }

    // Data loss: with false, a file on a drive without a Trash stays, as nobody was told that its original would be deleted there.
    @TaskLocal public static var deletesOriginals = true

    @discardableResult
    public static func move(_ url: URL, support: URL = Locations.standard.support) throws -> URL? {
        let cloud = isCloudItem(url)
        if cloud {
            // On macOS 26, trashItem asks fileproviderd, whose permission check fails and stays failed for the process unless a path check like this bookmark ran first.
            _ = try? url.bookmarkData(options: .minimalBookmark)
        }
        do {
            return try nativeMove(url)
        } catch {
            let fm = FileManager.default
            guard deletesOriginals, !cloud, FontFormat.fileExtensions.contains(url.pathExtension.lowercased()),
                  (error as? CocoaError)?.code == .featureUnsupported,
                  let values = try? url.resourceValues(forKeys: [.volumeIsLocalKey, .volumeIsReadOnlyKey]),
                  canUseLocalTrash(error, local: values.volumeIsLocal, readOnly: values.volumeIsReadOnly),
                  ActivationEngine.cloudService(syncing: url.deletingLastPathComponent()) == nil,
                  SyncPlace.providerName(for: url.path) == nil else { throw error }
            guard lacksTrash(url) == true, (try? fm.temporaryDirectory.resourceValues(forKeys: [.volumeIsLocalKey]).volumeIsLocal) == true else { throw error }
            do {
                let key = URLResourceKey.volumeSupportsExclusiveRenamingKey
                let exclusive = try? url.resourceValues(forKeys: [key]).allValues[key] as? Bool
                return try localCopy(url, in: fm.temporaryDirectory, support: support, probe: { folder in
                    if exclusive != true { try probeRename(in: folder) }
                }, trash: nativeMove)
            } catch { throw CocoaError(.fileWriteUnknown, userInfo: [NSUnderlyingErrorKey: error]) }
        }
    }

    static func isLink(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 && info.st_mode & S_IFMT == S_IFLNK
    }

    static func canCopyHere(from folder: URL) -> Bool {
        let values = try? folder.resourceValues(forKeys: [.volumeIsLocalKey, .volumeIsReadOnlyKey])
        return values?.volumeIsLocal != true && values?.volumeIsReadOnly != true && !isCloudItem(folder)
            && ActivationEngine.cloudService(syncing: folder) == nil && SyncPlace.providerName(for: folder.path + "/") == nil
    }

    static func lacksTrash(_ url: URL, on drive: String) -> Bool? {
        let lacks = lacksTrash(url)
        guard lacks == true else { return lacks }
        // macOS also finds no Trash on a drive where it can still make or use one, and only a .Trashes folder shows that.
        var info = stat()
        return lstat(drive + ".Trashes", &info) != 0 && errno == ENOENT ? true : nil
    }

    private static func lacksTrash(_ url: URL) -> Bool? {
        do {
            _ = try FileManager.default.url(for: .trashDirectory, in: .userDomainMask, appropriateFor: url, create: false)
            return false
        } catch let error as CocoaError where error.code == .featureUnsupported {
            guard let cause = error.userInfo[NSUnderlyingErrorKey] as? NSError else { return true }
            return cause.domain == NSPOSIXErrorDomain && cause.code == ENOENT || cause.domain == NSOSStatusErrorDomain && cause.code == -120 ? true : nil
        } catch { return nil }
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
        let locked = UInt32(UF_IMMUTABLE | SF_IMMUTABLE | UF_APPEND | SF_APPEND)
        return lstat(url.path, &file) == 0 && file.st_mode & S_IFMT == S_IFREG
            && file.st_flags & (locked | UInt32(SF_DATALESS)) == 0
            && stat(parent, &folder) == 0 && folder.st_mode & 0o222 != 0 && folder.st_flags & locked == 0
            && access(url.path, R_OK) == 0 && access(parent, W_OK | X_OK) == 0
    }

    enum Step: String {
        case staging, ready, copied, trashed, noted, hidden, verified, removed, published
    }

    struct Interruption: Error {}

    @TaskLocal static var renameAttempt: @Sendable (String, String) -> Int32 = { renamex_np($0, $1, UInt32(RENAME_EXCL)) }

    static func exclusive(_ source: URL, _ destination: URL) throws {
        guard ActivationEngine.renameExclusively(source.path, to: destination.path, allowInvalidArgument: false, attempt: renameAttempt) else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    private static func probeRename(in folder: URL) throws {
        let start = folder.appendingPathComponent(".cicero-probe-" + UUID().uuidString)
        let end = folder.appendingPathComponent(".cicero-probe-" + UUID().uuidString)
        let fd = open(start.path, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        close(fd)
        do { try exclusive(start, end) }
        catch { unlink(start.path); throw error }
        guard unlink(end.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }

    static func localCopy(_ url: URL, in temporary: URL, support: URL? = nil,
                          checkpoint: (Step) throws -> Void = { _ in },
                          probe: (URL) throws -> Void = probeRename(in:),
                          copy: (URL, URL) throws -> Void = FileManager.default.copyItem(at:to:),
                          trash: (URL) throws -> URL?) throws -> URL {
        let fm = FileManager.default
        var phase = "permission check"
        defer {
            if !phase.isEmpty { Signposts.sync.error("Shared Trash stopped at \(phase, privacy: .public)") }
        }
        guard writable(url) else { throw CocoaError(.fileReadUnknown) }
        phase = "rename check"
        try probe(url.deletingLastPathComponent())
        phase = "source read"
        guard let original = SharedFontStamp(url.path) else { throw CocoaError(.fileReadUnknown) }
        phase = "temporary copy"
        let folder = temporary.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: folder) }
        let staged = folder.appendingPathComponent(url.lastPathComponent, isDirectory: false)
        var source = stat()
        guard lstat(url.path, &source) == 0 else { throw CocoaError(.fileReadUnknown) }
        try copy(url, staged)
        try checkpoint(.copied)
        phase = "temporary file permissions"
        let fd = open(staged.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { throw CocoaError(.fileReadUnknown) }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
              fchflags(fd, info.st_flags & ~UInt32(UF_IMMUTABLE | UF_APPEND)) == 0, fchmod(fd, source.st_mode & 0o777) == 0, fsync(fd) == 0 else { throw CocoaError(.fileWriteUnknown) }
        phase = "temporary copy verification"
        guard SharedFontStamp(staged.path) == original else { throw CocoaError(.fileWriteUnknown) }
        phase = "source check before Trash"
        guard let current = SharedFontStamp(url.path, previous: original), current.sameSource(as: original),
              writable(url) else { throw CocoaError(.fileWriteUnknown) }
        phase = "local Trash"
        guard let location = try trash(staged) else { throw CocoaError(.fileWriteUnknown) }
        var committed = false
        do {
            try checkpoint(.trashed)
            phase = "Trash verification"
            let savedFD = open(location.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
            guard savedFD >= 0 else { throw CocoaError(.fileReadUnknown) }
            defer { close(savedFD) }
            var actual = stat()
            guard fstat(savedFD, &actual) == 0, actual.st_mode & S_IFMT == S_IFREG,
                  fcntl(savedFD, F_FULLFSYNC) == 0, let saved = SharedFontStamp(location.path),
                  saved == original, saved.attributes.inode == actual.st_ino, saved.attributes.volume == Int64(actual.st_dev),
                  actual.st_dev != info.st_dev || actual.st_ino == info.st_ino else { throw CocoaError(.fileWriteUnknown) }
            phase = "source check after Trash"
            guard writable(url), let latest = SharedFontStamp(url.path, previous: current),
                  latest.sameSource(as: original) else { throw CocoaError(.fileWriteUnknown) }
            phase = "recovery note"
            _ = UserDataStore.syncDirectory(location.deletingLastPathComponent())
            let receipt = HeldFile(original: url.path)
            let note = try receipt.save(in: support ?? folder)
            defer { close(note.fd) }
            do {
                try checkpoint(.noted)
                phase = "exclusive rename"
                try exclusive(url, receipt.hidden)
                phase = "held file verification"
                try checkpoint(.hidden)
                // A different Mac can replace the visible name even between the last check and the rename.
                guard let held = SharedFontStamp(receipt.hidden.path), held.sameSource(as: original) else { throw CocoaError(.fileWriteUnknown) }
                phase = "held file removal"
                try checkpoint(.verified)
                guard saved.unchanged(at: location.path),
                      held.unchanged(at: receipt.hidden.path),
                      unlink(receipt.hidden.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
                committed = true
                try checkpoint(.removed)
                try? fm.removeItem(at: note.url)
                phase = ""
                return location
            } catch {
                if !committed, Batch.diskError(error as NSError).map(Batch.connectionError) == true {
                    for delay in [0.5, 1.0] {
                        if ActivationEngine.exists(url.path) || ActivationEngine.exists(receipt.hidden.path) { break }
                        Thread.sleep(forTimeInterval: delay)
                    }
                }
                if !(error is Interruption) { receipt.recover(note.url, allowAnotherName: false) }
                throw error
            }
        } catch {
            let interrupted = Batch.diskError(error as NSError).map(Batch.connectionError) == true
            // Never stage a second copy if the first one could still be the only intact file.
            guard !committed, let kept = SharedFontStamp(url.path), kept.sameSource(as: original),
                  let copy = SharedFontStamp(location.path), copy == original,
                  copy.attributes.volume == Int64(info.st_dev), copy.attributes.inode == info.st_ino,
                  kept.unchanged(at: url.path), copy.unchanged(at: location.path),
                  unlink(location.path) == 0 else {
                if interrupted { throw CocoaError(.fileWriteUnknown) }
                throw error
            }
            throw error
        }
    }

    struct HeldFile: Codable {
        var original: String
        var token = UUID()

        var hidden: URL {
            URL(fileURLWithPath: original).deletingLastPathComponent().appendingPathComponent(".cicero-held-" + token.uuidString)
        }

        func save(in support: URL) throws -> (url: URL, fd: Int32) {
            let folder = support.appendingPathComponent("Held Fonts", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let note = folder.appendingPathComponent(token.uuidString + ".json")
            let fd = open(note.path, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC | O_EXLOCK, 0o600)
            guard fd >= 0 else { throw CocoaError(.fileWriteUnknown) }
            guard let data = try? JSONEncoder().encode(self), UserDataStore.writeAll(data, to: fd),
                  UserDataStore.syncDescriptor(fd), UserDataStore.syncDirectory(folder) else {
                close(fd)
                try? FileManager.default.removeItem(at: note)
                throw CocoaError(.fileWriteUnknown)
            }
            return (note, fd)
        }

        @discardableResult
        func recover(_ note: URL, allowAnotherName: Bool) -> Bool {
            let parent = hidden.deletingLastPathComponent()
            guard ActivationEngine.diskIsThere(original), FolderAvailability.of(parent.path) == nil else { return false }
            if !ActivationEngine.isAbsent(hidden.path) {
                let target = allowAnotherName ? ActivationEngine.uniqueURL(for: (original as NSString).lastPathComponent, in: parent)
                    : URL(fileURLWithPath: original)
                guard (try? Trash.exclusive(hidden, target)) != nil else { return false }
                try? FileManager.default.removeItem(at: note)
                return true
            }
            try? FileManager.default.removeItem(at: note)
            return false
        }
    }

    @discardableResult
    static func recover(in support: URL) -> Bool {
        var changed = false
        let folder = support.appendingPathComponent("Held Fonts", isDirectory: true)
        for note in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] {
            let fd = open(note.path, O_RDONLY | O_NOFOLLOW | O_EXLOCK | O_NONBLOCK | O_CLOEXEC)
            guard fd >= 0 else { continue }
            defer { close(fd) }
            guard let data = try? Data(contentsOf: note), let receipt = try? JSONDecoder().decode(HeldFile.self, from: data),
                  note.lastPathComponent == receipt.token.uuidString + ".json" else { continue }
            if receipt.recover(note, allowAnotherName: true) { changed = true }
        }
        return changed
    }

    static func restore(_ source: URL, to destination: URL) throws {
        var file = stat(), parent = stat()
        guard lstat(source.path, &file) == 0, stat(destination.deletingLastPathComponent().path, &parent) == 0 else {
            throw CocoaError(.fileReadUnknown)
        }
        if file.st_dev == parent.st_dev {
            try exclusive(source, destination)
        } else {
            try copyBack(source, to: destination)
        }
    }

    static func copyBack(_ source: URL, to destination: URL,
                         copy: (URL, URL) throws -> Void = FileManager.default.copyItem(at:to:),
                         checkpoint: (Step) throws -> Void = { _ in }) throws {
        var phase = "source verification"
        defer {
            if !phase.isEmpty { Signposts.sync.error("Shared Put Back stopped at \(phase, privacy: .public)") }
        }
        guard let original = SharedFontStamp(source.path) else { throw CocoaError(.fileReadUnknown) }
        let parent = destination.deletingLastPathComponent()
        var retries = 0
        while true {
            let stage = parent.appendingPathComponent(".cicero-return-" + UUID().uuidString)
            defer { unlink(stage.path) }
            do {
                phase = "copy"
                try copy(source, stage)
                try checkpoint(.copied)
                phase = "copy verification"
                try UserDataStore.syncFile(stage)
                let staged = try SharedFontStamp(reading: stage.path)
                guard staged == original, original.unchanged(at: source.path) else { throw CocoaError(.fileWriteUnknown) }
                try checkpoint(.verified)
                phase = "file attributes"
                guard staged.unchanged(at: stage.path) else { throw CocoaError(.fileWriteUnknown) }
                phase = "exclusive rename"
                try exclusive(stage, destination)
                break
            } catch {
                guard retries < 2, !Task.isCancelled,
                      Batch.diskError(error as NSError).map(Batch.connectionError) == true else { throw error }
                retries += 1
                Thread.sleep(forTimeInterval: Double(retries) * 0.5)
                guard ActivationEngine.isAbsent(destination.path), let current = SharedFontStamp(source.path),
                      current == original, original.unchanged(at: source.path) else { throw error }
            }
        }
        phase = "destination verification"
        try checkpoint(.published)
        while true {
            do {
                guard try SharedFontStamp(reading: destination.path) == original else { throw CocoaError(.fileWriteUnknown) }
                break
            } catch {
                guard retries < 2, !Task.isCancelled,
                      Batch.diskError(error as NSError).map(Batch.connectionError) == true else { throw error }
                retries += 1
                Thread.sleep(forTimeInterval: Double(retries) * 0.5)
            }
        }
        phase = "source removal"
        if original.unchanged(at: source.path), unlink(source.path) == 0 { phase = "" }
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
