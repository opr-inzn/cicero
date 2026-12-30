import Foundation
import IOKit

public struct StoredSync: Codable, Sendable {
    static let currentVersion = 1

    var version = Self.currentVersion
    var library: UUID
    var isOn = true
    var removedHere: Bool?
    var removalNotice: Bool?
    var missingOnRemoval: Int?
    var damagedBaseline: Set<String>?
    var awaitingActive: [String: SyncStamp]?
    var approvedActive: [String: SyncStamp]?
    var activeDisabled: Bool?
    var seenActive: [String: SyncStamp]?
    var needsJoin = false
    var hasWritten = false
    var chosenLibrary: UUID?
    var pausedRemovals: Set<String>?

    func needsReview(_ data: UserData) -> Bool {
        let changes = session.changes(in: data, excluding: heldRemovals ?? [])
        if changes.isLargeDeletion { return true }
        guard let pausedRemovals, changes.removed + changes.removedMembers > 0 else { return false }
        return !pausedRemovals.isDisjoint(with: session.removedKeys(in: data))
    }

    var heldRemovals: Set<String>?
    var omittedFonts: [String: Data]?
    var leavingFrom: String?
    var lastFolder: String?
    var pendingUpload: UUID?
    var needsUploadConfirmation: Bool?
    var syncCommit: UUID?
    var pendingIdentity: String?

    static func identity(_ path: String) -> String? {
        var info = stat()
        guard stat(path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { return nil }
        return "\(info.st_dev):\(info.st_ino)"
    }

    func matches(_ data: UserData) -> Bool {
        if let syncCommit, let saved = data.syncCommit { guard saved == syncCommit else { return false } }
        else if session.changes(in: data).hasChanges { return false }
        guard let lastFolder else { return false }
        guard let root = data.fontLibrary?.url else { return false }
        if let pendingIdentity, let current = Self.identity(root.path) { return pendingIdentity == current }
        return SyncPlace.sameFolder(root, URL(fileURLWithPath: lastFolder, isDirectory: true))
    }
    var session: SyncSession

    func ownFile(in folder: URL) -> String? {
        guard UUID(uuidString: session.device) != nil else { return nil }
        if let lastFolder, !SyncPlace.sameFolder(URL(fileURLWithPath: lastFolder, isDirectory: true), folder) { return nil }
        return session.device + "." + SyncFolder.fileExtension
    }
}

public enum SyncStore {
    static let fileName = "sync.cicerosync"
    static let pendingName = "sync-pending.cicerosync"

    enum Loaded {
        case none
        case session(SyncSession, StoredSync)
        case damaged
        case newer
    }

    private struct Version: Decodable {
        struct Session: Decodable { var version: Int }
        var session: Session?
        var version: Int
    }

    private static func url(_ name: String, _ support: URL) -> URL { support.appendingPathComponent(name, isDirectory: false) }

    private static func read(_ name: String, support: URL) -> Loaded {
        let file = url(name, support)
        guard FileManager.default.fileExists(atPath: file.path) else { return .none }
        guard let contents = try? Data(contentsOf: file) else { return .damaged }
        do {
            let text = try SyncFile.unpacked(contents)
            guard let version = try? JSONDecoder().decode(Version.self, from: text) else { return .damaged }
            guard version.version <= StoredSync.currentVersion, (version.session?.version ?? 0) <= SyncSession.version else { return .newer }
            guard let stored = try? JSONDecoder().decode(StoredSync.self, from: text) else { return .damaged }
            return .session(stored.session, stored)
        } catch {
            return error == .newer ? .newer : .damaged
        }
    }

    // A pending one is left when Cicero stopped while it saved what arrived. It counts only when the library has that already.
    static func load(for data: UserData, support: URL) -> Loaded {
        var saved = read(fileName, support: support)
        let pending = read(pendingName, support: support)
        if case .newer = saved { return saved }
        if case .newer = pending { return pending }
        if case .session(let session, var record) = saved, let old = record.leavingFrom {
            let stayed = data.fontLibrary?.path == old
            record.isOn = stayed && record.removedHere != true
            if !stayed {
                record.removedHere = nil
                record.resetActive()
            }
            if !record.isOn {
                record.lastFolder = old
                record.heldRemovals = nil
                record.omittedFonts = nil
            }
            record.leavingFrom = nil
            saved = .session(session, record)
            save(record, support: support)
        }
        if case .none = pending { return saved }
        guard case .session(let session, var stored) = pending, stored.matches(data) else {
            removePending(support: support)
            return saved
        }
        stored.pendingIdentity = nil
        stored.lastFolder = data.fontLibrary?.path
        save(stored, support: support)
        return .session(session, stored)
    }

    @discardableResult
    static func save(_ stored: StoredSync, support: URL, pending: Bool = false) -> Bool {
        var stored = stored
        stored.pendingIdentity = pending ? stored.lastFolder.flatMap(StoredSync.identity) : nil
        let file = url(pending ? pendingName : fileName, support)
        guard let text = try? JSONEncoder().encode(stored), let packed = try? SyncFile.packed(text),
              (try? packed.write(to: file, options: .atomic)) != nil, UserDataStore.syncToDisk(file) else { return false }
        if !pending { removePending(support: support) }
        return true
    }

    static func removePending(support: URL) {
        try? FileManager.default.removeItem(at: url(pendingName, support))
    }

    static func quitDate(_ support: URL) -> Date? {
        guard let data = try? Data(contentsOf: url("sync-edit", support)) else { return nil }
        return try? JSONDecoder().decode(Date.self, from: data)
    }

    static func rememberEdit(_ date: Date, support: URL) {
        try? JSONEncoder().encode(date).write(to: url("sync-edit", support), options: .atomic)
    }

    static func forgetEdit(_ support: URL) {
        try? FileManager.default.removeItem(at: url("sync-edit", support))
    }

    public static func hasRecord(support: URL) -> Bool {
        [fileName, pendingName].contains { FileManager.default.fileExists(atPath: url($0, support).path) }
    }

    public static func isShared(support: URL, data: UserData) -> Bool {
        guard let root = data.fontLibrary?.url else { return false }
        if isOn(support: support, data: data) { return true }
        var own: String?
        if case .session(_, let record) = read(fileName, support: support) { own = record.ownFile(in: root) }
        return SyncPlace.isShared(root, ownFile: own)
    }

    public static func removalPending(support: URL) -> Bool {
        guard case .session(_, let record) = read(fileName, support: support) else { return false }
        return record.removedHere == true
    }

    public static func versionChoices(for data: UserData, support: URL) -> [String: String] {
        guard case .session(let session, let record) = load(for: data, support: support), record.isOn else { return [:] }
        return session.state.fontDecisions.choices
    }

    public static func decisions(for data: UserData, support: URL) -> FontDecisions? {
        guard isOn(support: support, data: data) else { return nil }
        if case .session(let session, let pending) = read(pendingName, support: support), pending.matches(data) { return session.state.fontDecisions }
        guard case .session(let session, _) = read(fileName, support: support) else { return nil }
        return session.state.fontDecisions
    }

    public static func isOn(support: URL, data: UserData? = nil) -> Bool {
        let next = read(pendingName, support: support)
        let saved = read(fileName, support: support)
        if case .newer = saved { return false }
        if case .newer = next { return false }
        if case .session(_, let pending) = next,
           data.map(pending.matches) ?? true { return pending.isOn }
        guard case .session(_, let record) = saved else { return false }
        if let old = record.leavingFrom { return data == nil || data?.fontLibrary?.path == old }
        return record.isOn
    }

    public static func prepareSyncFolder(_ root: URL, support: URL, data: UserData) -> Bool {
        let folder = SyncFolder(library: root).url
        let madeRoot = mkdir(root.path, 0o755) == 0
        defer { if madeRoot { _ = rmdir(root.path) } }
        let madeFolder = mkdir(folder.path, 0o755) == 0
        defer { if madeFolder { _ = rmdir(folder.path) } }
        var info = stat()
        guard lstat(folder.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
              (try? SyncFolder(library: root).names()) == [] else { return false }
        let record = url(fileName, support)
        if lstat(record.path, &info) == 0 && info.st_mode & S_IFMT != S_IFREG { return false }
        if case .newer = read(fileName, support: support) { return false }
        var trial = StoredSync(library: UUID(), session: SyncSession())
        trial.lastFolder = root.path
        trial.session.record(data)
        do {
            let bytes = try SyncFile.packed(JSONEncoder().encode(trial))
            let probe = ".check-" + UUID().uuidString
            let local = url(probe, support)
            try bytes.write(to: local, options: .withoutOverwriting)
            defer { try? FileManager.default.removeItem(at: local) }
            guard UserDataStore.syncToDisk(local) else { return false }
            let remote = url(probe, folder)
            try Data(count: bytes.count).write(to: remote, options: .withoutOverwriting)
            defer { try? FileManager.default.removeItem(at: remote) }
            return UserDataStore.syncToDisk(remote)
        } catch { return false }
    }

    public static func prepareForReplace(_ data: UserData, support: URL) -> Bool {
        switch load(for: data, support: support) {
        case .none, .damaged: return true
        case .newer: return false
        case .session(_, var record):
            record.needsJoin = true
            record.heldRemovals = nil
            record.omittedFonts = nil
            record.isOn = false
            return save(record, support: support)
        }
    }

    public static func record(_ data: UserData, before: UserData? = nil, modified: Date? = nil, support: URL, at date: Date = Date()) {
        guard case .session(_, var stored) = load(for: before ?? data, support: support), !stored.needsJoin else { return }
        let held = stored.heldRemovals ?? []
        if let before, let edit = quitDate(support) ?? modified {
            if stored.needsReview(before) { rememberEdit(edit, support: support) }
            else { stored.session.record(before, at: edit, keepingRemoved: held) }
        }
        if stored.needsReview(data) {
            stored.pausedRemovals = stored.session.removedKeys(in: data)
            save(stored, support: support)
            return
        }
        stored.pausedRemovals = nil
        stored.session.record(data, at: date, keepingRemoved: held)
        if save(stored, support: support) { forgetEdit(support) }
    }
}

public enum ThisMac {
    public static var hardware: String {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPlatformExpertDevice"))
        guard service != 0 else { return "" }
        defer { IOObjectRelease(service) }
        return IORegistryEntryCreateCFProperty(service, "IOPlatformUUID" as CFString, nil, 0)?.takeRetainedValue() as? String ?? ""
    }
}

extension SyncStore {
    static func hasHistory(_ support: URL) -> Bool {
        !ActivationEngine.isAbsent(url("sync-return", support).path)
    }

    static func history(_ support: URL) -> StoredSync? {
        guard case .session(_, let record) = read("sync-return", support: support), record.removalNotice == true else { return nil }
        return record
    }

    static func archive(_ support: URL) -> Bool {
        removePending(support: support)
        return rename(url(fileName, support).path, url("sync-return", support).path) == 0
    }

    static func forgetHistory(_ support: URL) {
        try? FileManager.default.removeItem(at: url("sync-return", support))
    }
}
