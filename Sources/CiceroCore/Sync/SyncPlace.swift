import Foundation

public struct SyncPlace: Hashable, Sendable {
    public let name: String
    public let url: URL

    public init(name: String, url: URL) {
        self.name = name
        self.url = url
    }

    private static func directories(_ root: URL, limit: Int = .max, local: Bool = false) -> [URL] {
        listDirectories(root, limit: limit, local: local).folders
    }

    private static func listDirectories(_ root: URL, limit: Int, local: Bool) -> (folders: [URL], isComplete: Bool) {
        guard limit > 0, !SearchStop.isStopped else { return ([], false) }
        let children: [URL]
        do {
            children = try Reachability.listing {
                try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
            }
        } catch {
            return ([], false)
        }
        var result = [URL](), isComplete = true
        for child in children {
            if SearchStop.isStopped { return (result, false) }
            var info = stat()
            if lstat(child.path, &info) != 0, errno != ENOENT { isComplete = false }
            guard directory(child), !local || Reachability.isOnLocalDisk(child.path) else { continue }
            if result.count == limit { return (result, false) }
            result.append(root.appendingPathComponent(child.lastPathComponent, isDirectory: true))
        }
        return (result, isComplete)
    }

    public static func directory(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
    }

    public static func fetchNames(in folder: URL, until deadline: ContinuousClock.Instant) {
        FolderNames.fetch([folder.path], until: deadline)
    }

    private static func isUnchecked(_ folder: URL) -> Bool {
        var info = stat()
        return Reachability.isOnlineOnly(folder.path) || lstat(SyncFolder(library: folder).url.path, &info) != 0 && errno != ENOENT
    }

    static func serviceRoot(of path: String) -> String? {
        let path = path + "/"
        for part in ["/Library/CloudStorage/", "/Library/Mobile Documents/"] {
            guard let range = path.range(of: part), let end = path[range.upperBound...].firstIndex(of: "/") else { continue }
            return String(path[..<end])
        }
        let dropbox = NSHomeDirectory() + "/Dropbox"
        return path.hasPrefix(dropbox + "/") ? dropbox : nil
    }

    private static func isCloud(_ folder: URL) -> Bool {
        serviceRoot(of: folder.path) != nil || ActivationEngine.cloudService(syncing: folder) != nil
    }

    public static func hasMarker(_ url: URL) -> Bool {
        directory(SyncFolder(library: url).url) && isShared(url, ownFile: nil)
    }

    public static func isShared(_ library: URL, ownFile: String?) -> Bool {
        Reachability.listing {
            let folder = SyncFolder(library: library)
            var info = stat()
            guard lstat(folder.url.path, &info) == 0 else {
                guard ownFile != nil else { return false }
                return errno != ENOENT || !directory(library.resolvingSymlinksInPath()) || Reachability.isOnlineOnly(library.path)
            }
            guard info.st_mode & S_IFMT == S_IFDIR else { return true }
            guard !Reachability.isOnlineOnly(folder.url.path),
                  let entries = try? FileManager.default.contentsOfDirectory(atPath: folder.url.path) else { return true }
            for entry in entries {
                guard entry == ownFile || entry == ".DS_Store",
                      lstat(folder.path(entry), &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return true }
            }
            return false
        }
    }

    private static let personal = Set(["my drive", "meine ablage", "mi unidad", "mon drive", "il mio drive", "meu drive", "mijn drive", "マイドライブ"])
    private static let shared = Set(["shared drives", "geteilte ablagen", "unidades compartidas", "drives partagés", "drive condivisi", "drives compartilhados", "gedeelde drives", "共有ドライブ"])
    private static let computers = Set(["computers", "computer", "ordenadores", "computadoras", "ordinateurs", "computadores", "パソコン"])

    private static func googleFolder(_ root: URL) -> URL? {
        let folders = directories(root).filter {
            let name = $0.lastPathComponent.lowercased()
            return !shared.contains(name) && !computers.contains(name) && FileManager.default.isWritableFile(atPath: $0.path)
        }.sorted { $0.path < $1.path }
        return folders.first { personal.contains($0.lastPathComponent.lowercased()) } ?? folders.first
    }

    private static func accountFolder(_ path: String) -> String? {
        guard let range = path.range(of: "/Library/CloudStorage/"),
              let folder = path[range.upperBound...].split(separator: "/").first else { return nil }
        return String(folder)
    }

    public static func account(for path: String, among paths: [String]) -> String? {
        guard let folder = accountFolder(path), let split = folder.firstIndex(of: "-"),
              let provider = providerName(for: path), ["Google Drive", "OneDrive", "Box"].contains(provider),
              paths.contains(where: { providerName(for: $0) == provider && accountFolder($0) != folder }) else { return nil }
        return String(folder[folder.index(after: split)...])
    }

    public static func displayPath(_ path: String, home: String = NSHomeDirectory()) -> String {
        let drive = home + "/Library/Mobile Documents/com~apple~CloudDocs/"
        let storage = home + "/Library/CloudStorage/"
        if path == drive.dropLast() || path == drive { return String(localized: "iCloud Drive") }
        if path.hasPrefix(drive) { return String(localized: "iCloud Drive") + "/" + path.dropFirst(drive.count) }
        if path.hasPrefix(storage) {
            let relative = path.dropFirst(storage.count)
            guard let name = providerName(for: path), ["Google Drive", "OneDrive", "Box"].contains(name) else { return String(relative) }
            var parts = relative.split(separator: "/").dropFirst()
            if name == "Google Drive", let first = parts.first, personal.contains(first.lowercased()) { parts = parts.dropFirst() }
            return ([name] + parts.map(String.init)).joined(separator: "/")
        }
        if path.hasPrefix(home + "/Dropbox/") { return String(path.dropFirst(home.count + 1)) }
        return (path as NSString).abbreviatingWithTildeInPath
    }

    static func uploadResult(_ answer: Bool?, for path: String) -> Bool? {
        if answer == nil, path.hasPrefix(NSHomeDirectory() + "/Dropbox/") { return true }
        return answer
    }

    public static func isOnVolume(_ volume: String, library: String, resolved: String) -> Bool {
        func matches(_ path: String, _ root: String) -> Bool {
            path == root || path.hasPrefix(root + "/")
        }
        return matches(library, volume) || matches(resolved, volume)
    }

    public static func libraryTitle(_ path: String) -> String {
        if let service = providerName(for: path) { return service }
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        let parent = folder.deletingLastPathComponent()
        if folder.lastPathComponent == "Cicero Library", parent.path != "/" { return parent.lastPathComponent }
        return folder.lastPathComponent
    }

    public static func providerName(for path: String) -> String? {
        if ActivationEngine.cloudService(ofPath: path) == .iCloudDrive { return String(localized: "iCloud Drive") }
        if path.hasPrefix(NSHomeDirectory() + "/Dropbox/") { return "Dropbox" }
        guard let folder = accountFolder(path) else { return nil }
        return ["Dropbox", "Google Drive", "OneDrive", "Box"].first {
            let base = $0.replacingOccurrences(of: " ", with: "")
            return folder == base || folder.hasPrefix(base + "-")
        }
    }

    public static func serviceRoots(home: URL = FileManager.default.homeDirectoryForCurrentUser, containing library: URL? = nil, includeStorage: Bool = true) -> [Self] {
        let drive = home.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs", isDirectory: true)
        let storage = home.appendingPathComponent("Library/CloudStorage", isDirectory: true)
        let dropbox = home.appendingPathComponent("Dropbox", isDirectory: true)
        let providers: [URL]
        if let library {
            let path = library.standardizedFileURL.path + "/"
            if path.hasPrefix(storage.path + "/"), let account = accountFolder(path) {
                providers = [storage.appendingPathComponent(account, isDirectory: true)]
            } else {
                providers = [drive, dropbox].filter { path.hasPrefix($0.path + "/") }
            }
        } else {
            let accounts = includeStorage ? try? FileManager.default.contentsOfDirectory(at: storage, includingPropertiesForKeys: nil, options: .skipsHiddenFiles) : nil
            providers = [drive] + (accounts ?? []).map { storage.appendingPathComponent($0.lastPathComponent, isDirectory: true) } + [dropbox]
        }
        return providers.map { Self(name: providerName(for: $0.path) ?? $0.lastPathComponent, url: $0) }
    }

    public func serviceFolder() -> Self? {
        guard Self.directory(url) else { return nil }
        guard name == "Google Drive" else { return self }
        return Self.googleFolder(url).map { Self(name: name, url: $0) }
    }

    public static func libraries(in place: Self, limit: Int, local: Bool = false) -> [Self] {
        search(in: place, limit: limit, local: local).found
    }

    public static func search(in place: Self, limit: Int, local: Bool = false, opening: Duration = .seconds(2), everywhere: Bool = false) -> (found: [Self], isComplete: Bool) {
        var found: [Self] = []
        guard !local || Reachability.isOnLocalDisk(place.url.path) else { return (found, true) }
        let deadline = ContinuousClock.now + opening
        let isCloud = isCloud(place.url)
        var isComplete = true
        var visited = [String: Int]()
        var level = [place.url]
        let parent = place.url.deletingLastPathComponent()
        if parent.lastPathComponent.hasPrefix("GoogleDrive-"), parent.deletingLastPathComponent().lastPathComponent == "CloudStorage" {
            FolderNames.fetch([parent.path], until: .now + opening / 4)
            if Reachability.isOnlineOnly(parent.path) {
                isComplete = false
            } else {
                let (drives, isWhole) = listDirectories(parent, limit: .max, local: local)
                if !isWhole { isComplete = false }
                level += drives.filter { shared.contains($0.lastPathComponent.lowercased()) }
            }
        }
        let depth = 2
        var left = depth
        walk: while !level.isEmpty && !SearchStop.isStopped {
            var next = [URL]()
            let named = level.filter { $0.lastPathComponent.lowercased() == "cicero library" }
            level = named + level.filter { $0.lastPathComponent.lowercased() != "cicero library" }
            FolderNames.fetch(level.map(\.path), until: .now + max(.zero, deadline - .now) / (left + 1))
            for folder in level {
                if SearchStop.isStopped { break }
                if isCloud, ContinuousClock.now > deadline + .seconds(2) {
                    isComplete = false
                    break walk
                }
                guard visited[folder.path, default: -1] < left else { continue }
                visited[folder.path] = left
                if hasMarker(folder) {
                    visited[folder.path] = .max
                    found.append(Self(name: place.name, url: folder))
                } else if Reachability.isOnlineOnly(folder.path) || isCloud && isUnchecked(folder) {
                    isComplete = false
                } else if left > 0, isCloud, next.count > 5000 {
                    isComplete = false
                } else if left > 0 {
                    let (listed, isWhole) = listDirectories(folder, limit: left == depth || isCloud && everywhere ? limit : min(limit, 16), local: local)
                    if !isWhole, isCloud { isComplete = false }
                    let standard = folder.appendingPathComponent("Cicero Library", isDirectory: true)
                    let isListed = listed.contains {
                        $0.lastPathComponent.lowercased() == "cicero library" && StoredSync.identity($0.path) == StoredSync.identity(standard.path)
                    }
                    if !isListed, directory(standard), !local || Reachability.isOnLocalDisk(standard.path) { next.append(standard) }
                    next += listed
                }
            }
            level = next
            left -= 1
        }
        return (found.sorted { $0.url.path < $1.url.path }, isComplete && !SearchStop.isStopped)
    }

    public static func holdsNamedLibrary(_ place: URL) -> Bool {
        func named(_ folder: URL) -> Bool { directory(folder.appendingPathComponent("Cicero Library", isDirectory: true)) }
        return named(place) || directories(place, limit: 600, local: false).contains { !Reachability.isOnlineOnly($0.path) && named($0) }
    }

    public static func sameFolder(_ first: URL, _ second: URL) -> Bool {
        first.path == second.path || first.resolvingSymlinksInPath().path == second.resolvingSymlinksInPath().path
    }

    @concurrent
    public static func searching(in place: Self, limit: Int, opening: Duration) async -> (found: [Self], isComplete: Bool) {
        await SearchStop.offPool { search(in: place, limit: limit, opening: opening, everywhere: true) }
    }

    @concurrent
    public static func arriving(in root: URL, search: Bool, waitForDownloads: Bool = true) async -> LibraryArrival {
        var url = root.resolvingSymlinksInPath()
        if search {
            let place = Self(name: "", url: url)
            let places = await SearchStop.offPool { Self.search(in: place, limit: 600, opening: .seconds(waitForDownloads ? 5 : 3), everywhere: waitForDownloads).found }
            if places.count > 1 { return .ambiguous }
            if let match = places.first { url = match.url }
        }
        var arrival = ActivationEngine.libraryArrival(in: url)
        if !search, [.downloadFolder, .possible, .ordinary].contains(arrival), isCloud(url) {
            let folder = url
            let (opened, isWhole) = await SearchStop.offPool {
                let deadline = ContinuousClock.now + .seconds(4)
                let wasUnopened = FolderNames.fetch([folder.path], until: deadline)
                guard !Reachability.isOnlineOnly(folder.path) else { return (wasUnopened, false) }
                let (children, isWhole) = listDirectories(folder, limit: 600, local: false)
                let opened = FolderNames.fetch(children.map(\.path), until: deadline)
                return (opened || wasUnopened, isWhole && !children.contains(where: isUnchecked))
            }
            if opened { arrival = ActivationEngine.libraryArrival(in: url) }
            if arrival == .ordinary, !isWhole { arrival = .possible }
        }
        guard waitForDownloads, arrival == .problem(.notDownloaded) else { return arrival }
        let folder = SyncFolder(library: ActivationEngine.sharedLibrary(in: url) ?? url)
        await SearchStop.offPool { fetchNames(in: folder.url, until: .now + .seconds(3)) }
        guard !Reachability.isOnlineOnly(folder.url.path), let names = try? folder.names() else { return arrival }
        for name in names where Reachability.isOnlineOnly(folder.path(name)) {
            if SearchStop.isStopped { return .waiting }
            _ = await folder.read(name)
        }
        return ActivationEngine.libraryArrival(in: url)
    }

    public func startFolder(current: URL?, service: Bool, askingServers: Bool = true) -> URL {
        guard let current else { return url }
        func path(_ folder: URL) -> String {
            askingServers ? folder.resolvingSymlinksInPath().path : Reachability.followingLinks(folder.path)
        }
        let root = path(url)
        let library = path(current)
        let parent = path(current.deletingLastPathComponent())
        if parent == root || library == root { return current }
        if service, parent.hasPrefix(root + "/") || library.hasPrefix(root + "/") { return current }
        return url
    }

    public func destination(service: Bool) -> URL {
        let folder = ActivationEngine.fontLibraryFolder(in: url)
        if service && folder.path == url.path { return url.appendingPathComponent("Cicero Library", isDirectory: true) }
        return folder
    }

    public func library(current: URL?, service: Bool, askingServers: Bool = true) -> URL {
        guard let current else { return destination(service: service) }
        let start = startFolder(current: current, service: service, askingServers: askingServers)
        return start.path == current.path ? start : destination(service: service)
    }

    public struct Details: Sendable, Equatable {
        public var count: Int? { total == 0 ? nil : total }
        fileprivate let total: Int?
        fileprivate let stable: Bool
        public let macs: [String]
        fileprivate let stamps: [String: SyncFolder.Stamp]
    }

    public func localDetails(reusing previous: Details?, countFonts: Bool) -> Details {
        let folder = SyncFolder(library: url)
        let empty = Details(total: nil, stable: false, macs: [], stamps: [:])
        guard Self.directory(folder.url), !Reachability.isOnlineOnly(folder.url.path),
              let names = try? FileManager.default.contentsOfDirectory(atPath: folder.url.path) else { return empty }
        var stamps = [String: SyncFolder.Stamp]()
        for name in names {
            if name.hasSuffix(".cicerosync.icloud") { return empty }
            guard !name.hasPrefix("."), (name as NSString).pathExtension == SyncFolder.fileExtension else { continue }
            guard let stamp = folder.stamp(name), !stamp.onlineOnly,
                  FileManager.default.isReadableFile(atPath: folder.path(name)) else { return empty }
            stamps[name] = stamp
        }
        guard !stamps.isEmpty, !SearchStop.isStopped else { return empty }
        let cached = previous?.stamps == stamps ? previous : nil
        if countFonts, let cached, cached.stable { return cached }
        let macs = cached?.macs ?? Self.localMacs(in: folder, stamps: stamps)
        guard !macs.isEmpty else { return empty }
        let total = countFonts ? fontCount() : nil
        return Details(total: total, stable: total != nil && total == cached?.total, macs: macs, stamps: stamps)
    }

    private static func localMacs(in folder: SyncFolder, stamps: [String: SyncFolder.Stamp]) -> [String] {
        var peers = [UUID: [SyncFile]]()
        for (name, stamp) in stamps {
            if SearchStop.isStopped { return [] }
            var info = stat()
            guard lstat(folder.path(name), &info) == 0, info.st_mode & S_IFMT == S_IFREG,
                  let data = try? Data(contentsOf: folder.url.appendingPathComponent(name)),
                  folder.stamp(name) == stamp, var file = try? SyncFile(data) else { return [] }
            file.state.entries = file.state.entries.filter { $0.key.text.hasPrefix("removed/") }
            peers[file.library, default: []].append(file)
        }
        let macs = peers.values.flatMap { group in
            let removed = SyncState.acceptedRemovals(group.map { ($0.device, $0.state) })
            return Dictionary(grouping: group, by: \.device).compactMap { device, files -> String? in
                guard removed[device] == nil else { return nil }
                return files.max { ($0.checkedIn ?? .distantPast) < ($1.checkedIn ?? .distantPast) }?.name
            }
        }
        return macs.sorted()
    }

    private func fontCount() -> Int? {
        var complete = true
        let files = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [], options: [.skipsHiddenFiles, .skipsPackageDescendants]) { _, _ in
            complete = false
            return false
        }
        guard let files else { return nil }
        var count = 0
        while !SearchStop.isStopped, let child = files.nextObject() as? URL {
            if child.lastPathComponent == SyncFolder.name { files.skipDescendants() }
            else if FontFormat.fileExtensions.contains(child.pathExtension.lowercased()) { count += 1 }
        }
        return complete && !SearchStop.isStopped ? count : nil
    }
}
