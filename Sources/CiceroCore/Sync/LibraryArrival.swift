import Foundation

public enum LibraryArrival: Equatable, Sendable {
    case ordinary, possible, ambiguous, waiting, ready(URL), problem(LibrarySync.Problem)
}

extension ActivationEngine {
    public static func libraryArrival(in folder: URL, fetch: Bool = false) -> LibraryArrival {
        let fm = FileManager.default
        func children(_ url: URL) -> [URL]? {
            guard isFolder(url.path), !Reachability.isOnlineOnly(url.path) else { return nil }
            return try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)
        }
        func ready(_ root: URL) -> LibraryArrival {
            guard let files = children(SyncFolder(library: root).url) else { return .waiting }
            var valid = false, downloading = false, damaged = false
            for file in files where file.lastPathComponent.hasPrefix(".") && file.lastPathComponent.hasSuffix(".cicerosync.icloud") {
                downloading = true
                let name = String(file.deletingPathExtension().lastPathComponent.dropFirst())
                if fetch { try? fm.startDownloadingUbiquitousItem(at: file.deletingLastPathComponent().appendingPathComponent(name)) }
            }
            for file in files where file.pathExtension == SyncFolder.fileExtension && !file.lastPathComponent.hasPrefix(".") {
                if Reachability.isOnlineOnly(file.path) {
                    downloading = true
                    if fetch { try? fm.startDownloadingUbiquitousItem(at: file) }
                    continue
                }
                var info = stat()
                guard lstat(file.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
                      !Reachability.isOnlineOnly(file.path), info.st_size <= 256 << 20,
                      let bytes = try? Data(contentsOf: file) else { return .problem(.noAccess) }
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
            if damaged && fetch { return .problem(.damagedFile) }
            return .waiting
        }
        func hasMarker(_ url: URL) -> Bool { isFolder(SyncFolder(library: url).url.path) }
        func possible(_ url: URL) -> Bool {
            url.lastPathComponent == "Cicero Library" || url.pathExtension == "icloud" ||
            FontFormat.fileExtensions.contains(url.pathExtension.lowercased()) || Reachability.isOnlineOnly(url.path)
        }
        var info = stat()
        guard lstat(folder.path, &info) == 0 else { return .problem(errno == ENOENT ? .folderMissing : .noAccess) }
        guard !Reachability.isOnlineOnly(folder.path) else { return .waiting }
        guard let items = children(folder) else { return .problem(.noAccess) }
        if hasMarker(folder) { return ready(folder) }
        let folders = items.filter { !$0.lastPathComponent.hasPrefix(".") && isFolder($0.path) }
        let matches = folders.filter { !Reachability.isOnlineOnly($0.path) && hasMarker($0) }
        if matches.count > 1 { return .ambiguous }
        if let match = matches.first { return ready(folder.appendingPathComponent(match.lastPathComponent, isDirectory: true)) }
        if possible(folder) || items.contains(where: possible) { return .possible }
        for child in folders {
            guard let contents = children(child), !contents.contains(where: possible) else { return .possible }
        }
        return .ordinary
    }
}
