import Foundation
import IOKit

public struct StoredSync: Codable, Sendable {
    static let currentVersion = 1

    var version = Self.currentVersion
    var library: UUID
    var isOn = true
    var needsJoin = false
    var hasWritten = false
    var session: SyncSession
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
            guard version.version <= StoredSync.currentVersion else { return .newer }
            guard let stored = try? JSONDecoder().decode(StoredSync.self, from: text) else { return .damaged }
            return .session(stored.session, stored)
        } catch {
            return error == .newer ? .newer : .damaged
        }
    }

    // A pending one is left when Cicero stopped while it saved what arrived. It counts only when the library has that already.
    static func load(for data: UserData, support: URL) -> Loaded {
        let saved = read(fileName, support: support)
        guard case .session(let session, let stored) = read(pendingName, support: support) else { return saved }
        switch saved {
        case .newer: return saved
        case .session(let earlier, _) where earlier.changes(in: data).changed < session.changes(in: data).changed: return saved
        default: return .session(session, stored)
        }
    }

    @discardableResult
    static func save(_ stored: StoredSync, support: URL, pending: Bool = false) -> Bool {
        let file = url(pending ? pendingName : fileName, support)
        guard let text = try? JSONEncoder().encode(stored), let packed = try? SyncFile.packed(text),
              (try? packed.write(to: file, options: .atomic)) != nil, UserDataStore.syncToDisk(file) else { return false }
        if !pending { removePending(support: support) }
        return true
    }

    static func removePending(support: URL) {
        try? FileManager.default.removeItem(at: url(pendingName, support))
    }

    public static func record(_ data: UserData, support: URL, at date: Date = Date()) {
        guard case .session(_, var stored) = load(for: data, support: support), !stored.needsJoin,
              !stored.session.changes(in: data).isLargeDeletion, stored.session.record(data, at: date) else { return }
        save(stored, support: support)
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
