import Foundation

public struct SyncPlace: Hashable, Sendable {
    public let name: String
    public let url: URL

    public init(name: String, url: URL) {
        self.name = name
        self.url = url
    }

    private static func directories(_ root: URL, limit: Int = .max, local: Bool = false) -> [URL] {
        guard limit > 0, !Task.isCancelled else { return [] }
        let children = try? Reachability.listing {
            try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
        }
        var result = [URL]()
        for child in (children ?? []).prefix(limit) {
            if Task.isCancelled { break }
            if local && !Reachability.isOnLocalDisk(child.path) { continue }
            if directory(child) { result.append(root.appendingPathComponent(child.lastPathComponent, isDirectory: true)) }
        }
        return result
    }

    public static func directory(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
    }

    public static func hasMarker(_ url: URL) -> Bool { directory(SyncFolder(library: url).url) }

    public static func displayPath(_ path: String, home: String = NSHomeDirectory()) -> String {
        let drive = home + "/Library/Mobile Documents/com~apple~CloudDocs/"
        let storage = home + "/Library/CloudStorage/"
        if path == drive.dropLast() || path == drive { return String(localized: "iCloud Drive") }
        if path.hasPrefix(drive) { return String(localized: "iCloud Drive") + "/" + path.dropFirst(drive.count) }
        if path.hasPrefix(storage) { return String(path.dropFirst(storage.count)) }
        if path.hasPrefix(home + "/Dropbox/") { return String(path.dropFirst(home.count + 1)) }
        return (path as NSString).abbreviatingWithTildeInPath
    }

    public static func providerName(for path: String) -> String? {
        if ActivationEngine.cloudService(ofPath: path) == .iCloudDrive { return String(localized: "iCloud Drive") }
        if path.hasPrefix(NSHomeDirectory() + "/Dropbox/") { return "Dropbox" }
        guard let range = path.range(of: "/Library/CloudStorage/"),
              let folder = path[range.upperBound...].split(separator: "/").first else { return nil }
        return ["Dropbox", "Google Drive", "OneDrive", "Box"].first { folder.hasPrefix($0.replacingOccurrences(of: " ", with: "")) }
    }

    public static func services(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [Self] {
        var places: [Self] = []
        let drive = home.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs")
        if directory(drive) { places.append(Self(name: String(localized: "iCloud Drive"), url: drive)) }
        let providers = directories(home.appendingPathComponent("Library/CloudStorage")) + [home.appendingPathComponent("Dropbox")]
        for url in providers where directory(url) {
            let folder = url.lastPathComponent
            let name = providerName(for: url.path) ?? folder
            places.append(Self(name: places.contains(where: { $0.name == name }) ? folder : name, url: url))
        }
        return places
    }

    public static func libraries(in places: [Self], depth: Int = 2, limit: Int = .max, local: Bool = false) -> [Self] {
        var found: [Self] = []
        var visited = [String: Int]()
        var remaining = limit
        func visit(_ folder: URL, name: String, depth: Int) {
            guard !Task.isCancelled else { return }
            let key = folder.path
            guard visited[key, default: -1] < depth else { return }
            visited[key] = depth
            if directory(SyncFolder(library: folder).url) {
                visited[key] = Int.max
                found.append(Self(name: name, url: folder))
            } else if depth > 0 && !Reachability.isOnlineOnly(folder.path) {
                let children = directories(folder, limit: remaining, local: local)
                remaining -= children.count
                for child in children {
                    if Task.isCancelled { break }
                    visit(child, name: name, depth: depth - 1)
                }
            }
        }
        for place in places {
            if Task.isCancelled { break }
            if local && !Reachability.isOnLocalDisk(place.url.path) { continue }
            remaining = limit
            visit(place.url, name: place.name, depth: depth)
        }
        return found.sorted { $0.url.path < $1.url.path }
    }

    @concurrent
    public static func arriving(in root: URL, search: Bool) async -> LibraryArrival {
        var url = root
        if search {
            let places = libraries(in: [Self(name: "", url: root)])
            if places.count > 1 { return .ambiguous }
            if let match = places.first { url = match.url }
        }
        let arrival = ActivationEngine.libraryArrival(in: url, fetch: true)
        guard arrival == .problem(.notDownloaded) else { return arrival }
        let folder = SyncFolder(library: ActivationEngine.sharedLibrary(in: url) ?? url)
        guard let names = try? folder.names() else { return arrival }
        for name in names where Reachability.isOnlineOnly(folder.path(name)) {
            if Task.isCancelled { return .waiting }
            _ = await folder.read(name)
        }
        return ActivationEngine.libraryArrival(in: url, fetch: true)
    }

    public func startFolder(current: URL, service: Bool) -> URL {
        let root = url.resolvingSymlinksInPath().path
        let library = current.resolvingSymlinksInPath().path
        let parent = current.deletingLastPathComponent().resolvingSymlinksInPath().path
        if parent == root || library == root { return current }
        if service, parent.hasPrefix(root + "/") || library.hasPrefix(root + "/") { return current }
        return url
    }

    public func destination(service: Bool) -> URL {
        let folder = ActivationEngine.fontLibraryFolder(in: url)
        if service && folder.path == url.path { return url.appendingPathComponent("Cicero Library", isDirectory: true) }
        return folder
    }

    public func library(current: URL, service: Bool) -> URL {
        let start = startFolder(current: current, service: service)
        return start.path == current.path ? start : destination(service: service)
    }

    @concurrent
    public func details() async -> (count: Int, macs: [String]) {
        let folder = SyncFolder(library: url)
        guard Self.directory(folder.url) else { return (0, []) }
        var macs: [String] = []
        for name in (try? folder.names()) ?? [] where !Reachability.isOnlineOnly(folder.path(name)) {
            if Task.isCancelled { break }
            if case .file(let file) = await folder.read(name)?.contents { macs.append(file.name) }
        }
        let files = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles, .skipsPackageDescendants])
        var count = 0
        while !Task.isCancelled, let child = files?.nextObject() as? URL {
            if child.lastPathComponent == SyncFolder.name { files?.skipDescendants() }
            else if FontFormat.fileExtensions.contains(child.pathExtension.lowercased()) { count += 1 }
        }
        return (count, macs.sorted())
    }
}
