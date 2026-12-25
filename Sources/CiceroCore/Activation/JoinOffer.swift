import Foundation

public struct JoinOffer: Codable, Equatable, Sendable {
    struct Interrupted: Error {}
    @TaskLocal static var checkpoint: @Sendable (String) throws -> Void = { _ in }

    public let root: URL
    public let former: String?
    public let paths: Set<String>
    public var paused = false
    public var approved = false
    public var libraryID: UUID?
    public private(set) var waiting = false
    public private(set) var trashCount = 0
    private let folderID: String
    private var sources: [String: SharedFontStamp.Attributes] = [:]
    private var active: Set<String>
    var aliases: [String: String] = [:]
    var matches: [String: String] = [:]
    var reads = 0
    var bytesRead: Int64 = 0

    public static func files(in root: URL) throws -> [String] {
        let resolved = root.resolvingSymlinksInPath()
        let keys: [URLResourceKey] = [.isHiddenKey, .isDirectoryKey, .isRegularFileKey, .isPackageKey, .isSymbolicLinkKey]
        var error: Error?
        guard let walk = FileManager.default.enumerator(at: resolved, includingPropertiesForKeys: keys, options: [.skipsPackageDescendants], errorHandler: { _, cause in
            error = cause
            return false
        }) else { throw CocoaError(.fileReadUnknown) }
        var result = [String]()
        for case let file as URL in walk {
            try Task.checkCancellation()
            let name = file.lastPathComponent
            let values = try file.resourceValues(forKeys: Set(keys))
            if values.isDirectory == true {
                if values.isHidden == true || values.isPackage == true || name.hasPrefix(".") || name == SyncFolder.name { walk.skipDescendants() }
                continue
            }
            guard values.isRegularFile == true, values.isSymbolicLink != true else { continue }
            let placeholder = name.hasPrefix(".") && name.hasSuffix(".icloud")
            let font = placeholder ? String(name.dropFirst().dropLast(7)) : name
            guard !font.hasPrefix("."), FontFormat.isFontFile(font), placeholder || values.isHidden != true else { continue }
            result.append(String(file.path.dropFirst(resolved.path.count + 1)))
        }
        if let error { throw error }
        return result
    }

    public init(paths: Set<String>, former: String?, root: URL, active: Set<String>, library: Library? = nil) throws {
        self.paths = paths
        self.former = former
        self.root = root
        self.active = paths.intersection(active)
        guard let id = StoredSync.identity(root.path) else { throw CocoaError(.fileReadUnknown) }
        folderID = id
        var pending: [Data: [String]] = [:]
        var sizes = Set<Int64>(), names = Set<String>()
        for path in paths {
            try Task.checkCancellation()
            guard let stamp = SharedFontStamp(path, previous: library?.sharedStamps[path]) else { throw CocoaError(.fileReadUnknown) }
            reads += 1
            bytesRead += stamp.size
            sources[path] = stamp.attributes
            sizes.insert(stamp.size)
            names.insert((path as NSString).lastPathComponent)
            pending[stamp.digest, default: []].append(path)
        }
        let files = try Reachability.listing { try Self.files(in: root) }
        var first: [String] = [], rest: [String] = []
        for relative in files {
            if relative.hasPrefix(SyncFolder.name + "/") { continue }
            let name = (relative as NSString).lastPathComponent
            let path = root.appendingPathComponent(relative, isDirectory: false).path
            if name.hasSuffix(".icloud") || Reachability.isOnlineOnly(path) { waiting = true; continue }
            guard FontFormat.isFontFile(name), !name.hasPrefix(".") else { continue }
            if names.contains(name) { first.append(path) } else { rest.append(path) }
        }
        for path in first.sorted() + rest.sorted() {
            if pending.isEmpty { break }
            try Task.checkCancellation()
            guard let attributes = SharedFontStamp.Attributes(path) else { waiting = true; continue }
            guard sizes.contains(attributes.size) else { continue }
            let cached = library?.sharedStamps[path]
            guard let stamp = SharedFontStamp(path, previous: cached) else { waiting = true; continue }
            if cached?.attributes != stamp.attributes { reads += 1; bytesRead += stamp.size }
            guard let same = pending.removeValue(forKey: stamp.digest) else { continue }
            for source in same {
                matches[source] = path
                if !active.contains(source) { trashCount += 1 }
            }
        }
        if pending.isEmpty { waiting = false }
        if !waiting {
            for group in pending.values where group.count > 1 {
                let paths = group.sorted()
                guard let first = paths.first(where: active.contains) ?? paths.first else { continue }
                for path in paths where path != first && !active.contains(path) {
                    aliases[path] = first
                    trashCount += 1
                }
            }
        }
    }

    public static func identity(in root: URL) async -> UUID? {
        let folder = SyncFolder(library: root)
        guard let names = try? folder.names() else { return nil }
        for name in names {
            if let result = await folder.read(name), case .file(let file) = result.contents { return file.library }
        }
        return nil
    }

    public func stillCurrent(active: Set<String>) -> Bool {
        folderID == StoredSync.identity(root.path) && self.active == paths.intersection(active)
            && sources.allSatisfy { SharedFontStamp.Attributes($0.key) == $0.value }
    }

    public func covers(_ other: Self) -> Bool {
        let own = Set(matches.keys).union(aliases.keys).subtracting(active)
        let next = Set(other.matches.keys).union(other.aliases.keys).subtracting(other.active)
        return next.isSubset(of: own)
    }

    public func sameSources(as other: Self) -> Bool {
        sources == other.sources && active == other.active && folderID == other.folderID
    }
}
