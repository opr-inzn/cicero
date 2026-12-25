import Foundation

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
    }

    enum Contents {
        case file(SyncFile)
        case damaged
        case newer
    }

    let url: URL

    init(library: URL) { url = library.appendingPathComponent(Self.name, isDirectory: true) }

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

    func read(_ name: String) async -> (contents: Contents, stamp: Stamp)? {
        let path = path(name)
        if Reachability.isOnlineOnly(path), await !Reachability.download([path], progress: { _ in }).isEmpty { return nil }
        guard let stamp = stamp(name), !stamp.onlineOnly, let contents = try? Data(contentsOf: URL(fileURLWithPath: path)) else { return nil }
        do {
            return (.file(try SyncFile(contents)), stamp)
        } catch {
            return (error == .newer ? .newer : .damaged, stamp)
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
        return (try? contents.write(to: URL(fileURLWithPath: path(name)), options: .atomic)) != nil
    }
}
