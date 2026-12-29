import CryptoKit
import Foundation
import Synchronization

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

    private static func digest(of path: String) -> String? {
        guard !Reachability.isOnlineOnly(path),
              let data = try? Data(contentsOf: URL(fileURLWithPath: path, isDirectory: false), options: .mappedIfSafe)
        else { return nil }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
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
                list.moves.append(Move(moved: entry.moved, origin: entry.origin, digest: digest(of: entry.origin)))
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
            guard let digest = move.digest, Self.digest(of: move.moved) == digest else { continue }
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
