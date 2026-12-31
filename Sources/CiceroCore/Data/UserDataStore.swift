import Foundation
import Synchronization

public final class UserDataStore: Sendable {
    private let supportURL: URL
    private let fileURL: URL
    private let queue = DispatchQueue(label: "Cicero.UserDataStore", qos: .utility)
    private let pending = Mutex<Pending>(Pending())
    private let failureHandler = Mutex<(@Sendable () -> Void)?>(nil)
    private let readOnly = Mutex<String?>(nil)
    private let damagedFile = Mutex<URL?>(nil)

    private struct Pending {
        var data: UserData?
        var generation = 0
    }

    static let coalescingDelay: TimeInterval = 0.25

    private let publishedVersion = Mutex<Int?>(nil)
    private let publications = Mutex(0)
    var publicationCount: Int { publications.withLock { $0 } }

    private let saveHook: (@Sendable (UserData, Bool) throws -> Void)?

    public init(locations: Locations, saveHook: (@Sendable (UserData, Bool) throws -> Void)? = nil) {
        self.saveHook = saveHook
        supportURL = locations.support
        fileURL = locations.support.appendingPathComponent("user-data.json", isDirectory: false)
    }

    public var hasSavedData: Bool {
        FileManager.default.fileExists(atPath: fileURL.path)
    }

    public var isReadOnly: Bool { readOnly.withLock { $0 != nil } }

    public var readOnlyMessage: String { readOnly.withLock { $0 } ?? UserData.newerVersionMessage }

    public func markReadOnly(_ message: String) {
        readOnly.withLock { if $0 == nil { $0 = message } }
    }
    public var keptDamagedFile: URL? { damagedFile.withLock { $0 } }

    public func load(startFreshIfDamaged: Bool = false) -> UserData {
        var exists = stat()
        if lstat(fileURL.path, &exists) == 0 {
            // A file that is there but can't be read is never written over: the next save would replace the user's data.
            guard let data = try? Data(contentsOf: fileURL) else {
                readOnly.withLock { $0 = UserData.unreadableMessage }
                return UserData()
            }
            if var decoded = try? JSONDecoder().decode(UserData.self, from: data) {
                if decoded.isFromNewerVersion { readOnly.withLock { $0 = UserData.newerVersionMessage } }
                decoded.updateLicenseTags()
                return decoded
            }
            if UserData.isFromNewerVersion(data) {
                readOnly.withLock { $0 = UserData.newerVersionMessage }
                // Never a newer Cicero's file, which only holds what this one can't read: it stays, untouched, for that Cicero.
                return UserData()
            }
            // Keep a damaged file for the user instead of silently writing over it.
            guard !isReadOnly else { return UserData() }
            let kept = setAside(data, moving: startFreshIfDamaged)
            damagedFile.withLock { $0 = kept }
            if kept == nil || !startFreshIfDamaged { markReadOnly(UserData.unreadableMessage) }
            return UserData()
        }
        if errno != ENOENT { markReadOnly(UserData.unreadableMessage) }
        return UserData()
    }

    public func prepareForActivation() async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                let ready = !isReadOnly && writePending(for: nil, durably: true)
                    && backUpBeforeUpdateIfNeeded(savingAs: 6)
                continuation.resume(returning: ready)
            }
        }
    }

    public func saveLibraryCopy(_ data: UserData, encoded: Data? = nil) -> Bool {
        queue.sync {
            let generation = pending.withLock { $0.generation }
            let count = publicationCount
            // After rename the disk already points to the copy, even if syncing the directory fails.
            guard write(data, durably: true, prepared: encoded) || publicationCount != count else { return false }
            pending.withLock { if $0.generation == generation { $0.data = nil } }
            return true
        }
    }

    private func setAside(_ data: Data, moving: Bool) -> URL? {
        let fm = FileManager.default
        for number in 1...1000 {
            let name = number == 1 ? "user-data.unreadable.json" : "user-data.unreadable \(number).json"
            let destination = fileURL.deletingLastPathComponent().appendingPathComponent(name, isDirectory: false)
            if fm.fileExists(atPath: destination.path) {
                if !moving, (try? Data(contentsOf: destination)) == data { return destination }
                continue
            }
            if !moving { return (try? data.write(to: destination, options: .withoutOverwriting)) != nil ? destination : nil }
            return (try? fm.moveItem(at: fileURL, to: destination)) != nil ? destination : nil
        }
        return nil
    }

    public func save(_ data: UserData) {
        let generation = pending.withLock { pending in
            pending.data = data
            pending.generation += 1
            return pending.generation
        }
        queue.asyncAfter(deadline: .now() + Self.coalescingDelay) { [self] in writePending(for: generation, durably: false) }
    }

    public func onFailedWrite(_ handler: @escaping @Sendable () -> Void) {
        failureHandler.withLock { $0 = handler }
    }

    @discardableResult
    public func flush(durably: Bool = false) -> Bool {
        queue.sync { flushOnQueue(durably: durably) }
    }

    public func flushAsync(durably: Bool = false, completion: (@Sendable (Bool) -> Void)? = nil) {
        queue.async { [self] in
            let saved = flushOnQueue(durably: durably)
            completion?(saved)
        }
    }

    public func flushDurably() async -> Bool {
        await withCheckedContinuation { continuation in
            flushAsync(durably: true) { continuation.resume(returning: $0) }
        }
    }

    private func flushOnQueue(durably: Bool) -> Bool {
        let hadPending = pending.withLock { $0.data != nil }
        guard writePending(for: nil, durably: durably) else { return false }
        if durably && !hadPending {
            var info = stat()
            if lstat(fileURL.path, &info) == 0 {
                return Self.syncToDisk(fileURL) && Self.syncDirectory(supportURL)
            }
        }
        return true
    }

    public static func syncToDisk(_ url: URL) -> Bool {
        (try? syncFile(url)) != nil
    }

    static func syncFile(_ url: URL) throws {
        let fd = open(url.path, O_RDONLY)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(fd) }
        guard syncDescriptor(fd) else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }

    public static func syncDirectory(_ url: URL) -> Bool { syncToDisk(url) }

    static func syncDescriptor(_ fd: Int32) -> Bool { fcntl(fd, F_FULLFSYNC) == 0 || fsync(fd) == 0 }

    static func writeAll(_ data: Data, to fd: Int32) -> Bool {
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return true }
            var written = 0
            while written < raw.count {
                let n = Darwin.write(fd, base.advanced(by: written), raw.count - written)
                if n > 0 { written += n }
                else if n < 0 && errno == EINTR { continue }
                else { return false }
            }
            return true
        }
    }

    static func writeAtomically(_ data: Data, to destination: URL, in dir: URL, syncDirectory: Bool, published: () -> Void = {}) -> Bool {
        guard (try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)) != nil else { return false }
        let temp = dir.appendingPathComponent(".\(destination.lastPathComponent)-\(UUID().uuidString).tmp", isDirectory: false)
        let fd = open(temp.path, O_CREAT | O_EXCL | O_WRONLY, 0o644)
        guard fd >= 0 else { return false }
        let wrote = writeAll(data, to: fd) && syncDescriptor(fd)
        let closed = close(fd) == 0
        guard wrote && closed && rename(temp.path, destination.path) == 0 else { unlink(temp.path); return false }
        published()
        return !syncDirectory || Self.syncDirectory(dir)
    }

    @discardableResult
    private func writePending(for generation: Int?, durably: Bool) -> Bool {
        let taken = pending.withLock { pending -> (data: UserData, generation: Int)? in
            if let generation, generation != pending.generation { return nil }
            return pending.data.map { ($0, pending.generation) }
        }
        guard let taken else { return true }
        guard !isReadOnly else { return false }
        // Cleared only once written: a write that fails keeps the data for the next one, and flush says so, so no caller drops pending state the file doesn't yet cover.
        guard write(taken.data, durably: durably) else {
            failureHandler.withLock { $0 }?()
            return false
        }
        pending.withLock { if $0.generation == taken.generation { $0.data = nil } }
        return true
    }

    @discardableResult
    private func write(_ data: UserData, durably: Bool, prepared: Data? = nil) -> Bool {
        guard !isReadOnly else { return false }
        var data = data
        data.version = data.savedVersion
        guard data.version < 5 || backUpBeforeUpdateIfNeeded(savingAs: data.version) else { return false }
        guard let encoded = prepared ?? (try? Self.encoded(data)) else { return false }
        markNewSetup()
        do {
            try saveHook?(data, false)
            guard Self.writeAtomically(encoded, to: fileURL, in: supportURL, syncDirectory: durably, published: {
                publishedVersion.withLock { $0 = data.version }
                publications.withLock { $0 &+= 1 }
            }) else { return false }
            try saveHook?(data, true)
            return true
        } catch { return false }
    }

    private static let newSetup = "new"
    private var backupMarker: URL { supportURL.appendingPathComponent("before-library-copies.backup", isDirectory: false) }

    private func markNewSetup() {
        var info = stat()
        guard lstat(fileURL.path, &info) != 0, errno == ENOENT, lstat(backupMarker.path, &info) != 0, errno == ENOENT else { return }
        _ = Self.writeAtomically(Data(Self.newSetup.utf8), to: backupMarker, in: supportURL, syncDirectory: false)
    }

    private func backUpBeforeUpdateIfNeeded(savingAs newVersion: Int) -> Bool {
        if publishedVersion.withLock({ ($0 ?? 0) >= newVersion }) { return true }
        let backups = supportURL.appendingPathComponent("Backups", isDirectory: true)
        if let saved = try? String(contentsOf: backupMarker, encoding: .utf8), !saved.isEmpty, !saved.contains("/"),
           saved != ".", saved != "..",
           saved == Self.newSetup || FileManager.default.fileExists(atPath: backups.appendingPathComponent(saved, isDirectory: false).path) { return true }
        var info = stat()
        if lstat(fileURL.path, &info) != 0 { return errno == ENOENT }
        guard let raw = try? Data(contentsOf: fileURL) else { return false }
        let version = UserData.version(of: raw)
        publishedVersion.withLock { $0 = version }
        if version >= newVersion { return true }
        guard (try? FileManager.default.createDirectory(at: backups, withIntermediateDirectories: true)) != nil else { return false }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let stamp = formatter.string(from: Date())
        for number in 1...1000 {
            let name = number == 1 ? "Before Update \(stamp).json" : "Before Update \(stamp) \(number).json"
            let candidate = backups.appendingPathComponent(name, isDirectory: false)
            let fd = open(candidate.path, O_CREAT | O_EXCL | O_WRONLY, 0o644)
            if fd < 0 { if errno == EEXIST { continue } else { return false } }
            let wrote = Self.writeAll(raw, to: fd) && Self.syncDescriptor(fd)
            let closed = close(fd) == 0
            guard wrote && closed && Self.syncDirectory(backups) else { unlink(candidate.path); return false }
            return Self.writeAtomically(Data(name.utf8), to: backupMarker, in: supportURL, syncDirectory: true)
        }
        return false
    }

    public static func encoded(_ data: UserData) throws -> Data {
        var data = data
        data.version = data.savedVersion
        // JSONEncoder refuses a date that isn't a finite number, and would then refuse every later save too.
        for (family, history) in data.activations where history.last.map({ !$0.timeIntervalSinceReferenceDate.isFinite }) == true {
            data.activations[family]?.last = nil
        }
        data.missingFontFiles = data.missingFontFiles.filter { $0.value.timeIntervalSinceReferenceDate.isFinite }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(data)
    }
}
