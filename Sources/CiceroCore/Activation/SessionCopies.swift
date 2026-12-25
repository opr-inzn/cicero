import CoreText
import CryptoKit
import Foundation
import Synchronization

struct SessionCopies: Sendable {
    private static let registered = Mutex<[String: URL]>([:])
    private let folder: URL

    init(support: URL) {
        folder = support.appendingPathComponent("Session Fonts", isDirectory: true)
    }

    private func file(_ path: String) -> URL {
        let name = SHA256.hash(data: Data(path.utf8)).map { String(format: "%02x", $0) }.joined()
        return folder.appendingPathComponent(name).appendingPathExtension((path as NSString).pathExtension)
    }

    private var safe: Bool {
        var info = stat()
        return lstat(folder.path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
    }

    func existing(_ path: String) -> URL? {
        let url = file(path)
        return safe && SharedFontStamp.Attributes(url.path) != nil ? url : nil
    }

    func prepare(_ path: String) throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard safe, let stamp = SharedFontStamp(path) else { throw CocoaError(.fileReadUnknown) }
        let target = file(path)
        if let old = existing(path), SharedFontStamp(old.path)?.digest == stamp.digest { return old }
        let staged = folder.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: staged) }
        try fm.copyItem(at: URL(fileURLWithPath: path), to: staged)
        guard SharedFontStamp(staged.path)?.digest == stamp.digest, SharedFontStamp.Attributes(path) == stamp.attributes,
              rename(staged.path, target.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
        return target
    }

    func restore(_ backup: URL, for path: String) throws -> URL {
        let target = file(path)
        guard safe, rename(backup.path, target.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
        return target
    }

    func remove(_ path: String) {
        if let url = existing(path) { try? FileManager.default.removeItem(at: url) }
    }

    static func pin(_ path: String, to url: URL) {
        registered.withLock { $0[path] = url }
    }

    static func copy(of url: URL) -> URL? {
        registered.withLock { $0[url.path(percentEncoded: false)] }
    }

    static func originals() -> [String: String] {
        registered.withLock { Dictionary(uniqueKeysWithValues: $0.map { ($0.value.path, $0.key) }) }
    }

    static func release(_ urls: [URL]) {
        for url in urls {
            guard let copy = copy(of: url), !CoreTextRegistrar().isActive(copy) else { continue }
            registered.withLock { $0[url.path] = nil }
            SessionCopies(support: copy.deletingLastPathComponent().deletingLastPathComponent()).remove(url.path)
        }
    }
}
