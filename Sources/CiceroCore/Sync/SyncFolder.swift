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
    }

    enum Contents {
        case file(SyncFile)
        case damaged
        case newer
        case notHere
    }

    let url: URL

    init(library: URL) { url = library.appendingPathComponent(Self.name, isDirectory: true) }

    func path(_ name: String) -> String { url.appendingPathComponent(name, isDirectory: false).path }

    func names() throws(Problem) -> [String] {
        do {
            return try Reachability.listing { try FileManager.default.contentsOfDirectory(atPath: url.path) }
                .filter { !$0.hasPrefix(".") && ($0 as NSString).pathExtension == Self.fileExtension }.sorted()
        } catch CocoaError.fileReadNoSuchFile {
            throw .missing
        } catch CocoaError.fileNoSuchFile {
            throw .missing
        } catch {
            throw .noAccess
        }
    }

    func stamp(_ name: String) -> Stamp? {
        var info = stat()
        guard stat(path(name), &info) == 0 else { return nil }
        return Stamp(modified: Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1e9, size: Int64(info.st_size), file: UInt64(info.st_ino))
    }

    func read(_ name: String) async -> Contents {
        let path = path(name)
        if Reachability.isOnlineOnly(path), await !Reachability.download([path], progress: { _ in }).isEmpty { return .notHere }
        guard let contents = try? Data(contentsOf: URL(fileURLWithPath: path)) else { return .notHere }
        do {
            return .file(try SyncFile(contents))
        } catch {
            return error == .newer ? .newer : .damaged
        }
    }

    func write(_ file: SyncFile, as name: String, create: Bool = true) -> Bool {
        guard let contents = try? file.encoded() else { return false }
        if create { try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: false) }
        return (try? contents.write(to: URL(fileURLWithPath: path(name)), options: .atomic)) != nil
    }
}
