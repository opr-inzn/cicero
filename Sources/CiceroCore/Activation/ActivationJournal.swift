import CryptoKit
import Foundation
import Synchronization

public struct ActivationJournal: Codable, Equatable, Sendable {
    public struct Entry: Codable, Equatable, Sendable {
        public var path: String
        public var digest: String?
    }

    public var turningOn: Bool
    public var entries: [Entry]

    public init(turningOn: Bool, paths: [String]) {
        self.turningOn = turningOn
        var seen = Set<String>()
        entries = paths.filter { seen.insert($0).inserted }.map { path in
            let needsDigest = !turningOn && WatchedFolder.detectAppName(forPath: path) != nil
            return Entry(path: path, digest: needsDigest ? Self.digest(of: path) : nil)
        }
    }

    public static func url(support: URL) -> URL {
        support.appendingPathComponent("command-activation.json", isDirectory: false)
    }

    public static func read(support: URL) -> ActivationJournal? {
        (try? Data(contentsOf: url(support: support))).flatMap { try? JSONDecoder().decode(ActivationJournal.self, from: $0) }
    }

    public static func remove(support: URL) {
        try? FileManager.default.removeItem(at: url(support: support))
    }

    public func repair(_ records: ActivationRecords, registrar: any FontRegistrar, locations: Locations) -> ActivationRecords {
        var records = records
        let fm = FileManager.default
        let pending = ActivationEngine(locations: locations, registrar: registrar).officeEntries(excluding: records)
        let fontsFolders = [locations.userFonts.path + "/", locations.allUsersFonts.path + "/"]
        let inactive = locations.inactiveFolders
        for entry in entries {
            let path = entry.path
            if let origin = records.appFolderOrigins[path] {
                if !fm.fileExists(atPath: path), fm.fileExists(atPath: origin) {
                    records.appFolderOrigins[path] = nil
                    if turningOn, registrar.isActive(URL(fileURLWithPath: origin, isDirectory: false), scope: .persistent) { records.inPlace.insert(origin) }
                }
                continue
            }
            if fontsFolders.contains(where: path.hasPrefix) { continue }
            let exists = fm.fileExists(atPath: path)
            if !turningOn, !exists, WatchedFolder.detectAppName(forPath: path) != nil, let digest = entry.digest {
                let known = Set(records.appFolderOrigins.keys)
                let moved = inactive.lazy.flatMap { folder in Self.files(in: folder) }.first { candidate in
                    !known.contains(candidate) && Self.digest(of: candidate) == digest
                }
                if let moved {
                    records.appFolderOrigins[moved] = path
                    records.inPlace.remove(path)
                    records.temporary[path] = nil
                }
                continue
            }
            guard exists || records.office[path] != nil || pending[path] != nil else { continue }
            let file = URL(fileURLWithPath: path, isDirectory: false)
            var on = registrar.isActive(file, scope: .persistent)
            if let copy = pending[path] ?? records.office[path], copy.owns(copy.path), registrar.isActive(URL(fileURLWithPath: copy.path, isDirectory: false), scope: .persistent) {
                if turningOn { records.office[path] = copy }
                on = true
            }
            if turningOn, on {
                records.inPlace.insert(path)
            } else if !turningOn, !on {
                records.inPlace.remove(path)
                if !registrar.isActive(file, scope: .session) { records.temporary[path] = nil }
            }
        }
        return records
    }

    static func digest(of path: String) -> String? {
        guard !Reachability.isOnlineOnly(path),
              let data = try? Data(contentsOf: URL(fileURLWithPath: path, isDirectory: false), options: .mappedIfSafe)
        else { return nil }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func files(in folder: URL) -> [String] {
        guard let walker = FileManager.default.enumerator(atPath: folder.path) else { return [] }
        return walker.compactMap { ($0 as? String).map { folder.appendingPathComponent($0).path } }
    }
}

public struct AppFolderMoves: Codable, Sendable {
    private static let lock = Mutex(())

    struct Move: Codable, Sendable {
        var moved: String
        var origin: String
        var digest: String?
    }

    var moves: [Move] = []

    static func url(support: URL) -> URL {
        support.appendingPathComponent("moved-out-of-app-folders.json", isDirectory: false)
    }

    private static func read(_ url: URL) throws -> AppFolderMoves {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch CocoaError.fileReadNoSuchFile { return AppFolderMoves() }
        do {
            return try JSONDecoder().decode(AppFolderMoves.self, from: data)
        } catch is DecodingError {
            let folder = url.deletingLastPathComponent()
            let name = url.deletingPathExtension().lastPathComponent
            var number = 1
            while true {
                let kept = folder.appendingPathComponent("\(name).unreadable-\(number).json")
                do {
                    try FileManager.default.moveItem(at: url, to: kept)
                    return AppFolderMoves()
                } catch CocoaError.fileWriteFileExists { number += 1 }
            }
        }
    }

    static func note(_ entries: [(moved: String, origin: String)], support: URL) throws {
        guard !entries.isEmpty else { return }
        try lock.withLock { _ in
            let url = url(support: support)
            var list = try read(url)
            for entry in entries {
                list.moves.append(Move(moved: entry.moved, origin: entry.origin, digest: ActivationJournal.digest(of: entry.origin)))
            }
            try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
            try JSONEncoder().encode(list).write(to: url, options: .atomic)
            _ = UserDataStore.syncToDisk(url)
        }
    }

    public static func exists(support: URL) -> Bool {
        FileManager.default.fileExists(atPath: url(support: support).path)
    }

    public static func recover(_ records: ActivationRecords, support: URL) -> ActivationRecords {
        guard let list = lock.withLock({ _ in try? read(url(support: support)) }) else { return records }
        var records = records
        let fm = FileManager.default
        for move in list.moves where records.appFolderOrigins[move.moved] == nil && fm.fileExists(atPath: move.moved) {
            // The Inactive folder has other files too, set aside by Replace or a restore, which may have taken the same name since.
            guard let digest = move.digest, ActivationJournal.digest(of: move.moved) == digest else { continue }
            records.appFolderOrigins[move.moved] = move.origin
        }
        return records
    }

    public static func remove(recorded: [String: String], support: URL) {
        lock.withLock { _ in
            let url = url(support: support)
            guard var list = try? read(url) else { return }
            let count = list.moves.count
            list.moves.removeAll { recorded[$0.moved] == $0.origin }
            guard list.moves.count != count else { return }
            if list.moves.isEmpty {
                try? FileManager.default.removeItem(at: url)
            } else if let encoded = try? JSONEncoder().encode(list) {
                try? encoded.write(to: url, options: .atomic)
                _ = UserDataStore.syncToDisk(url)
            }
        }
    }
}
