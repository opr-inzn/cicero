import Foundation

public enum LibraryArrival: Equatable, Sendable {
    case ordinary, possible, ambiguous, waiting, downloadFolder, ready(URL), problem(LibrarySync.Problem)
}

extension ActivationEngine {
    public static func libraryArrival(in folder: URL, onlineOnly: (String) -> Bool = Reachability.isOnlineOnly) -> LibraryArrival {
        let fm = FileManager.default
        func children(_ url: URL) -> [URL]? {
            guard isFolder(url.path), !onlineOnly(url.path) else { return nil }
            return try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)
        }
        func ready(_ root: URL) -> LibraryArrival {
            let folder = SyncFolder(library: root).url
            guard let files = children(folder) else { return onlineOnly(folder.path) ? .problem(.notDownloaded) : .waiting }
            var valid = false, downloading = false, damaged = false
            for file in files where file.lastPathComponent.hasPrefix(".") && file.lastPathComponent.hasSuffix(".cicerosync.icloud") {
                downloading = true
                let name = String(file.deletingPathExtension().lastPathComponent.dropFirst())
                try? fm.startDownloadingUbiquitousItem(at: file.deletingLastPathComponent().appendingPathComponent(name))
            }
            for file in files where file.pathExtension == SyncFolder.fileExtension && !file.lastPathComponent.hasPrefix(".") {
                if onlineOnly(file.path) {
                    downloading = true
                    try? fm.startDownloadingUbiquitousItem(at: file)
                    continue
                }
                var info = stat()
                guard lstat(file.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
                      info.st_size <= 256 << 20 else { return .problem(.noAccess) }
                if onlineOnly(file.path) { return .problem(.notDownloaded) }
                let bytes: Data
                do { bytes = try Reachability.listing { try Data(contentsOf: file) } }
                catch { return .problem(onlineOnly(file.path) ? .notDownloaded : .noAccess) }
                do {
                    _ = try SyncFile(bytes)
                    valid = true
                } catch {
                    if error == .newer { return .problem(.newerVersion) }
                    damaged = true
                }
            }
            if downloading { return .problem(.notDownloaded) }
            if valid { return .ready(root) }
            if damaged { return .problem(.damagedFile) }
            return .waiting
        }
        func hasMarker(_ url: URL) -> Bool { SyncPlace.hasMarker(url) }
        func possible(_ url: URL) -> Bool {
            let file = url.pathExtension == "icloud" ? url.deletingPathExtension() : url
            return file.lastPathComponent == "Cicero Library" || FontFormat.fileExtensions.contains(file.pathExtension.lowercased())
        }
        var info = stat()
        guard lstat(folder.path, &info) == 0 else { return .problem(errno == ENOENT ? .folderMissing : .noAccess) }
        guard !onlineOnly(folder.path) else { return hasMarker(folder) ? .problem(.notDownloaded) : .downloadFolder }
        guard let items = children(folder) else { return .problem(.noAccess) }
        if hasMarker(folder) { return ready(folder) }
        let folders = items.filter { !$0.lastPathComponent.hasPrefix(".") && isFolder($0.path) }
        let matches = folders.filter { !onlineOnly($0.path) && hasMarker($0) }
        if matches.count > 1 { return .ambiguous }
        if let match = matches.first { return ready(folder.appendingPathComponent(match.lastPathComponent, isDirectory: true)) }
        if possible(folder) || items.contains(where: possible) { return .possible }
        for child in folders {
            if let contents = children(child), contents.contains(where: possible) { return .possible }
        }
        return .ordinary
    }
}
