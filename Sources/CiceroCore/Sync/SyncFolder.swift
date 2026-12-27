import Foundation
import Synchronization

struct SyncFolder {
    static let name = "Cicero Sync"
    static let fileExtension = "cicerosync"

    enum Problem: Error {
        case missing
        case noAccess
    }

    struct Stamp: Equatable {
        var modified: Double
        var size: Int64
        var file: UInt64
        var onlineOnly: Bool

        func sameVersion(as other: Stamp?) -> Bool {
            file == other?.file && modified == other?.modified && size == other?.size
        }
    }

    struct Header: Decodable, Sendable {
        let device: String
        let library: UUID
    }

    enum Contents {
        case unreadable(Header, SyncFile.Failure)
        case file(SyncFile)
        case damaged
        case newer
    }

    let url: URL

    init(library: URL) { url = library.appendingPathComponent(Self.name, isDirectory: true) }

    func hide() {
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
              info.st_flags & (UInt32(SF_DATALESS) | UInt32(UF_HIDDEN)) == 0 else { return }
        var folder = url
        var values = URLResourceValues()
        values.isHidden = true
        try? folder.setResourceValues(values)
    }

    func path(_ name: String) -> String { url.appendingPathComponent(name, isDirectory: false).path }

    static func uploaded(_ path: String) -> Bool? {
        guard let values = try? URL(fileURLWithPath: path, isDirectory: false).resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemIsUploadedKey]),
              values.isUbiquitousItem == true else { return nil }
        return values.ubiquitousItemIsUploaded
    }

    func names() throws(Problem) -> [String] {
        do {
            let files = try Reachability.listing { try FileManager.default.contentsOfDirectory(atPath: url.path) }
            var names = Set<String>()
            for file in files {
                if file.hasPrefix(".") && file.hasSuffix(".cicerosync.icloud") {
                    let name = String(file.dropFirst().dropLast(".icloud".count))
                    try? FileManager.default.startDownloadingUbiquitousItem(at: url.appendingPathComponent(name))
                    names.insert(name)
                } else if !file.hasPrefix(".") && (file as NSString).pathExtension == Self.fileExtension {
                    names.insert(file)
                }
            }
            return names.sorted()
        } catch CocoaError.fileReadNoSuchFile {
            throw .missing
        } catch CocoaError.fileNoSuchFile {
            throw .missing
        } catch {
            throw .noAccess
        }
    }

    @TaskLocal static var fileInfo: @Sendable (String) -> stat? = { path in
        var info = stat()
        return stat(path, &info) == 0 ? info : nil
    }

    func stamp(_ name: String) -> Stamp? {
        guard let info = Self.fileInfo(path(name)) else { return nil }
        return Stamp(modified: Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1e9, size: Int64(info.st_size), file: UInt64(info.st_ino),
                     onlineOnly: info.st_flags & UInt32(SF_DATALESS) != 0)
    }

    private func coordinate<T: Sendable>(_ name: String, replacing: Bool, access: @escaping @Sendable (URL) -> T?) async -> T? {
        let target = URL(fileURLWithPath: path(name), isDirectory: false)
        let info = Self.fileInfo
        return await withCheckedContinuation { continuation in
            let waiting = Mutex<CheckedContinuation<T?, Never>?>(continuation)
            let queue = DispatchQueue.global(qos: .userInitiated)
            queue.async {
                queue.asyncAfter(deadline: .now() + 10) {
                    waiting.withLock { pending in
                        pending?.resume(returning: nil)
                        pending = nil
                    }
                }
                let coordinator = NSFileCoordinator()
                var error: NSError?
                var result: T?
                func use(_ url: URL) {
                    guard url.lastPathComponent == target.lastPathComponent,
                          SyncPlace.sameFolder(url.deletingLastPathComponent(), target.deletingLastPathComponent()),
                          waiting.withLock({ $0 != nil }) else { return }
                    result = Self.$fileInfo.withValue(info) { access(url) }
                }
                if replacing {
                    coordinator.coordinate(writingItemAt: target, options: .forReplacing, error: &error, byAccessor: use)
                } else {
                    coordinator.coordinate(readingItemAt: target, options: [], error: &error, byAccessor: use)
                }
                waiting.withLock { pending in
                    pending?.resume(returning: result)
                    pending = nil
                }
            }
        }
    }

    func read(_ name: String) async -> (contents: Contents, stamp: Stamp)? {
        let result: (Data, Stamp)? = await coordinate(name, replacing: false) { url in
            guard let data = try? Reachability.listing({ try Data(contentsOf: url) }),
                  let stamp = stamp(name), !stamp.onlineOnly else { return nil }
            return (data, stamp)
        }
        guard let (data, stamp) = result else { return nil }
        do {
            return (.file(try SyncFile(data)), stamp)
        } catch {
            if let text = try? SyncFile.unpacked(data), let header = try? JSONDecoder().decode(Header.self, from: text) {
                return (.unreadable(header, error), stamp)
            }
            return (error == .newer ? .newer : .damaged, stamp)
        }
    }

    func replace(_ file: SyncFile, as name: String, expected: Stamp?, create: Bool) async -> Stamp? {
        guard let contents = try? file.encoded() else { return nil }
        if create { try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: false) }
        return await coordinate(name, replacing: true) { target in
            let current = stamp(name)
            guard current == expected || current?.sameVersion(as: expected) == true else { return nil }
            do { try contents.write(to: target, options: .atomic) } catch { return nil }
            if create { hide() }
            return stamp(name)
        }
    }

    func retire(_ old: StoredSync) {
        let device = old.session.device
        guard old.hasWritten, UUID(uuidString: device) != nil else { return }
        let name = device + "." + Self.fileExtension
        let file = path(name)
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
              lstat(file, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              let expected = stamp(name), !expected.onlineOnly,
              let data = try? Data(contentsOf: URL(fileURLWithPath: file)),
              let contents = try? SyncFile(data), contents.library == old.library, contents.device == device,
              let entries = try? FileManager.default.contentsOfDirectory(atPath: url.path),
              entries.allSatisfy({ $0 == name || $0 == ".DS_Store" }) else { return }
        if entries.contains(".DS_Store") {
            let metadata = path(".DS_Store")
            guard lstat(metadata, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
                  unlink(metadata) == 0 else { return }
        }
        guard (try? FileManager.default.contentsOfDirectory(atPath: url.path)) == [name],
              stamp(name) == expected, unlink(file) == 0 else { return }
        _ = rmdir(url.path)
    }

    func write(_ file: SyncFile, as name: String, create: Bool = true) -> Bool {
        guard let contents = try? file.encoded() else { return false }
        if create { try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: false) }
        guard (try? contents.write(to: URL(fileURLWithPath: path(name)), options: .atomic)) != nil else { return false }
        if create { hide() }
        return true
    }
}
