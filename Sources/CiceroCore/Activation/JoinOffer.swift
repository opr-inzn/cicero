import Foundation

public struct JoinOffer: Codable, Equatable, Sendable {
    struct Interrupted: Error {}
    @TaskLocal static var checkpoint: @Sendable (String) throws -> Void = { _ in }

    public let root: URL
    public let former: String?
    public private(set) var paths: Set<String>
    public private(set) var readFailure: Bool?
    struct Group: Codable, Equatable, Sendable {
        let name: String
        let paths: Set<String>
    }

    var groups: [Group]?
    private var deleted: Set<String>?
    public var hasDeleted: Bool { deleted?.isEmpty == false }
    private enum Reason: String, Codable {
        case activation, locked, duplicate
    }
    private var reasons: [String: Reason]?
    private mutating func note(_ reason: Reason, for path: String) {
        if reasons == nil { reasons = [:] }
        reasons?[path] = reason
    }

    public struct Failure: Sendable {
        public let name: String
        public let reason: String
    }

    public var failedFamilies: [String] { failures.map(\.name) }
    public var failures: [Failure] {
        let failed = leftOut.subtracting(deleted ?? [])
        return groups?.compactMap { group in
            guard let path = group.paths.first(where: failed.contains) else { return nil }
            let reason: String = switch reasons?[path] {
            case .activation: String(localized: "The font’s activation changed.")
            case .locked: String(localized: "Cicero couldn’t move the original file.")
            case .duplicate: String(localized: "An identical copy is already in use or would have to go to the Trash.")
            case nil: String(localized: "The file changed or couldn’t be read.")
            }
            return Failure(name: group.name, reason: reason)
        } ?? []
    }
    public var sharedFamilies: [String] {
        let remaining = leftOut.union(paths)
        return groups?.compactMap { $0.paths.isDisjoint(with: remaining) ? $0.name : nil } ?? []
    }

    public mutating func nameLeftOut(in library: Library) {
        guard groups == nil else { return }
        let left = leftOut.subtracting(deleted ?? [])
        guard !left.isEmpty else { return }
        var families: [String: Set<String>] = [:]
        for family in library.families {
            let paths = left.intersection(family.faces.flatMap { [$0.face.path] + $0.otherCopies })
            if !paths.isEmpty { families[family.name] = paths }
        }
        for path in left.subtracting(families.values.joined()) { families[(path as NSString).lastPathComponent, default: []].insert(path) }
        groups = families.sorted { $0.key.localizedStandardCompare($1.key) == .orderedAscending }.map { Group(name: $0.key, paths: $0.value) }
    }

    private var skipped: Set<String>?
    private var downloads: Set<String>?
    private var completed: Int?
    private var trashed: Int?
    public private(set) var cacheID: UUID?
    private(set) var shareID: UUID?
    private var groupDay: String?
    public var ending: Bool?
    public var shouldResume: Bool { ending == true || !paused }
    public var done: Int { sharedCount + movedToTrash + leftOut.count }
    public var total: Int { done + paths.count }

    func group(in support: URL) -> URL? {
        guard let shareID else { return nil }
        let parent = support.appendingPathComponent("Cicero Duplicates " + shareID.uuidString, isDirectory: true)
        guard let groupDay, groupDay.count == 10, groupDay.allSatisfy({ $0.isNumber || $0 == "-" }) else { return parent }
        return parent.appendingPathComponent("Cicero Duplicates " + groupDay, isDirectory: true)
    }

    public mutating func beginSharing() {
        guard shareID == nil else { return }
        shareID = UUID()
        groupDay = Date().formatted(Date.ISO8601FormatStyle(timeZone: .current).year().month().day())
    }

    private static func cache(_ support: URL, id: UUID) -> URL {
        support.appendingPathComponent("share-" + id.uuidString + ".json")
    }

    public func forgetCache(in support: URL) {
        if let cacheID { try? FileManager.default.removeItem(at: Self.cache(support, id: cacheID)) }
        if let group = group(in: support) {
            try? FileManager.default.removeItem(at: group.appendingPathExtension("count"))
            let parent = group.deletingLastPathComponent()
            if parent.deletingLastPathComponent().path == support.path { rmdir(parent.path) }
        }
    }
    public var leftOut: Set<String> { skipped ?? [] }
    public var unmatched: Set<String> { paths.subtracting(matches.keys) }
    public var matchedPaths: Set<String> { Set(matches.values) }
    public var needed: Set<String> { downloads ?? [] }
    public var maximumTrash: Int { paths.subtracting(active).count }
    public var sharedCount: Int { completed ?? 0 }
    public var movedToTrash: Int { trashed ?? 0 }
    public var paused = false
    public var approved = false
    private(set) var identicalOnly: Bool?
    public var reusedCount: Int? { identicalOnly == true ? sharedCount + movedToTrash : nil }
    public var libraryID: UUID?
    public private(set) var waiting = false
    public private(set) var trashCount = 0
    private let folderID: String
    private var sources: [String: SharedFontStamp.Attributes] = [:]
    private var active: Set<String>
    var aliases: [String: String] = [:]
    public internal(set) var matches: [String: String] = [:]
    var reads = 0
    var bytesRead: Int64 = 0

    public static func files(in root: URL, local: Bool = false) throws -> [String] {
        let resolved = root.resolvingSymlinksInPath()
        let keys: [URLResourceKey] = [.isHiddenKey, .isDirectoryKey, .isRegularFileKey, .isPackageKey, .isSymbolicLinkKey]
        var error: Error?
        guard let walk = FileManager.default.enumerator(at: resolved, includingPropertiesForKeys: keys, options: [.skipsPackageDescendants], errorHandler: { _, cause in
            if local { return true }
            error = cause
            return false
        }) else { throw CocoaError(.fileReadUnknown) }
        var result = [String]()
        for case let file as URL in walk {
            try Task.checkCancellation()
            let name = file.lastPathComponent
            guard let values = try? file.resourceValues(forKeys: Set(keys)) else {
                if local { walk.skipDescendants(); continue }
                throw CocoaError(.fileReadUnknown)
            }
            if values.isDirectory == true {
                if values.isHidden == true || values.isPackage == true || name.hasPrefix(".") || name == SyncFolder.name { walk.skipDescendants() }
                continue
            }
            guard values.isRegularFile == true, values.isSymbolicLink != true else { continue }
            let placeholder = name.hasPrefix(".") && name.hasSuffix(".icloud")
            let font = placeholder ? String(name.dropFirst().dropLast(7)) : name
            guard !font.hasPrefix("."), FontFormat.isFontFile(font), placeholder || values.isHidden != true else { continue }
            result.append(file.pathComponents.suffix(walk.level).joined(separator: "/"))
        }
        if let error { throw error }
        return result
    }

    public init(paths: Set<String>, former: String?, root: URL, active: Set<String>, library: Library? = nil, support: URL? = nil, previous: JoinOffer? = nil, libraryID: UUID? = nil) throws {
        self.libraryID = libraryID ?? previous?.libraryID
        self.paths = paths
        self.former = former
        self.root = root
        self.active = paths.intersection(active)
        guard let id = StoredSync.identity(root.path) else { throw CocoaError(.fileReadUnknown) }
        folderID = id
        var pending: [Data: [String]] = [:]
        var sizes = Set<Int64>(), names = Set<String>()
        var excluded = Set<String>(), hashes = [String: Data]()
        reasons = previous?.reasons
        groups = previous?.groups
        deleted = previous?.deleted
        shareID = previous?.shareID
        groupDay = previous?.groupDay
        cacheID = previous?.cacheID ?? UUID()
        let cache = support.flatMap { directory in cacheID.map { Self.cache(directory, id: $0) } }
        let cachedHashes = cache.flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode([String: Data].self, from: $0) } ?? [:]
        let saved = support.flatMap { Self.originals(in: $0, former: former, root: root, id: self.libraryID) } ?? [:]
        for path in paths.sorted() {
            try Task.checkCancellation()
            var info = stat()
            guard FontFormat.isFontFile(path), !(path as NSString).lastPathComponent.hasPrefix("."),
                  previous == nil || previous?.active.contains(path) == active.contains(path),
                  lstat(path, &info) == 0, info.st_flags & UInt32(UF_IMMUTABLE | UF_APPEND | SF_IMMUTABLE | SF_APPEND) == 0,
                  access(path, R_OK) == 0, access((path as NSString).deletingLastPathComponent, W_OK) == 0,
                  let attributes = SharedFontStamp.Attributes(path),
                  previous == nil || previous?.sources[path]?.inode == attributes.inode else { readFailure = true; excluded.insert(path); continue }
            let cached = library?.sharedStamps[path]
            let stamp: SharedFontStamp
            if let digest = cachedHashes[path], digest.count == 32, previous?.sources[path] == attributes {
                stamp = SharedFontStamp(attributes: attributes, digest: digest)
            } else {
                guard let current = SharedFontStamp(path, previous: cached) else { readFailure = true; excluded.insert(path); continue }
                if let previous, previous.sources[path] != attributes {
                    guard cachedHashes[path] == current.digest || previous.sources[path]?.modified == attributes.modified &&
                            previous.sources[path]?.size == attributes.size && cachedHashes[path] == nil else { excluded.insert(path); continue }
                }
                stamp = current
                if cached?.attributes != stamp.attributes { reads += 1; bytesRead += stamp.size }
            }
            if active.contains(path), pending[stamp.digest]?.contains(where: active.contains) == true {
                note(.duplicate, for: path)
                excluded.insert(path)
                continue
            }
            hashes[path] = stamp.digest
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
            if name.hasSuffix(".icloud") || Reachability.isOnlineOnly(path) {
                let font = name.hasSuffix(".icloud") ? (path as NSString).deletingLastPathComponent + "/" + String(name.dropFirst().dropLast(7)) : path
                if downloads == nil { downloads = [] }
                downloads?.insert(font)
                waiting = true
                continue
            }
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
        if pending.isEmpty { waiting = false; downloads = nil }
        if !waiting {
            for (hash, paths) in pending {
                let kept = paths.filter { saved[$0] != hash }
                if kept.count != paths.count {
                    let removed = Set(paths).subtracting(kept)
                    if deleted == nil { deleted = [] }
                    deleted?.formUnion(removed)
                    excluded.formUnion(removed)
                }
                pending[hash] = kept
            }
        }
        skipped = excluded.union(previous?.leftOut ?? [])
        self.paths.subtract(excluded)
        self.active.subtract(excluded)
        sources = sources.filter { self.paths.contains($0.key) }
        if let cache, cachedHashes != hashes {
            try? JSONEncoder().encode(hashes).write(to: cache, options: .atomic)
        }
        completed = previous?.completed
        trashed = previous?.trashed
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
        if previous?.identicalOnly == true {
            let approved = self.paths
            keepIdentical()
            skipped?.formUnion(approved.subtracting(self.paths))
        }
    }

    public mutating func keepIdentical() {
        identicalOnly = true
        waiting = false
        downloads = nil
        guard let former else { restrict(to: []); return }
        restrict(to: Set(matches.keys.filter { $0.hasPrefix(former + "/") }))
    }

    struct OriginalFiles: Codable {
        let folder: String
        let root: String
        let hashes: [String: Data]

        static func file(_ support: URL, _ id: UUID?) -> URL {
            support.appendingPathComponent(id.map { "private-copy-" + $0.uuidString + ".json" } ?? "private-copy.json")
        }
    }

    private static func originals(in support: URL, former: String?, root: URL, id: UUID?) -> [String: Data]? {
        guard let former else { return nil }
        let file = OriginalFiles.file(support, id)
        let keyed = id != nil && FileManager.default.fileExists(atPath: file.path)
        guard let bytes = try? Data(contentsOf: keyed ? file : OriginalFiles.file(support, nil)),
              let saved = try? JSONDecoder().decode(OriginalFiles.self, from: bytes),
              saved.folder == StoredSync.identity(former), keyed || saved.root == root.path else { return nil }
        return saved.hashes
    }

    public mutating func limitTrash(to approved: Self) {
        guard !approved.waiting else { return }
        let allowed = Set(approved.matches.keys).union(approved.aliases.keys).subtracting(approved.active)
        let extra = Set(matches.keys).union(aliases.keys).subtracting(active).subtracting(allowed)
        guard !extra.isEmpty else { return }
        for path in extra { note(.duplicate, for: path) }
        skipped = leftOut.union(extra)
        restrict(to: paths.subtracting(extra))
    }

    public func checked(active now: Set<String>, records: ActivationRecords) -> Self {
        var next = self
        var omitted = Set<String>()
        for path in paths {
            guard active.contains(path) == now.contains(path) else {
                next.note(.activation, for: path)
                omitted.insert(path)
                continue
            }
            guard let current = SharedFontStamp.Attributes(path),
                  current == sources[path], access(path, R_OK) == 0 else { omitted.insert(path); continue }
            var info = stat()
            guard lstat(path, &info) == 0, info.st_flags & UInt32(UF_IMMUTABLE | UF_APPEND | SF_IMMUTABLE | SF_APPEND) == 0 else {
                next.note(.locked, for: path)
                omitted.insert(path)
                continue
            }
            if let match = matches[path] {
                if active.contains(path) && (records.office[match] != nil || now.contains(match) || records.temporary[match] != nil) {
                    next.note(.duplicate, for: path)
                    omitted.insert(path)
                    continue
                }
                guard let own = SharedFontStamp(path), SharedFontStamp(match) == own,
                      LibraryScanner.isListed(match, in: root, includingHidden: false) else { omitted.insert(path); continue }
            }
        }
        for (alias, first) in aliases where omitted.contains(first) { omitted.insert(alias) }
        next.skipped = leftOut.union(omitted)
        next.restrict(to: paths.subtracting(omitted))
        return next
    }

    public func batch() -> Self {
        var next = self
        let keys = paths.sorted { a, b in
            if (aliases[a] == nil) != (aliases[b] == nil) { return aliases[a] == nil }
            return a < b
        }
        next.restrict(to: Set(keys.prefix(200)))
        return next
    }

    private mutating func restrict(to selected: Set<String>) {
        paths = selected
        sources = sources.filter { selected.contains($0.key) }
        matches = matches.filter { selected.contains($0.key) }
        aliases = aliases.filter { selected.contains($0.key) }
        active.formIntersection(selected)
        trashCount = identicalOnly == true ? matches.count : Set(matches.keys).union(aliases.keys).subtracting(active).count
    }

    public func remaining(after batch: Self, placed: [String: String] = [:]) -> Self {
        var rest = self
        var omitted = batch.leftOut
        for (alias, first) in aliases where omitted.contains(first) { omitted.insert(alias) }
        rest.reasons = batch.reasons
        rest.skipped = leftOut.union(omitted)
        rest.restrict(to: paths.subtracting(batch.paths).subtracting(omitted))
        for (file, first) in rest.aliases {
            if let target = placed[first] {
                rest.matches[file] = target
                rest.aliases[file] = nil
            }
        }
        rest.completed = sharedCount + batch.paths.count - batch.trashCount
        rest.trashed = movedToTrash + batch.trashCount
        return rest
    }

    public static func identity(in root: URL) async -> UUID? {
        let folder = SyncFolder(library: root)
        guard let names = try? folder.names() else { return nil }
        for name in names {
            if let result = await folder.read(name), case .file(let file) = result.contents { return file.library }
        }
        return nil
    }

    @concurrent public func downloadsChanged() async -> Bool {
        for file in needed {
            if SharedFontStamp.Attributes(file) != nil { return true }
            let url = URL(fileURLWithPath: file)
            let placeholder = url.deletingLastPathComponent().appendingPathComponent("." + url.lastPathComponent + ".icloud")
            if !FileManager.default.fileExists(atPath: file), !FileManager.default.fileExists(atPath: placeholder.path) { return true }
        }
        return false
    }

    public var sameFolder: Bool { folderID == StoredSync.identity(root.path) }

    public func stillCurrent(active: Set<String>) -> Bool {
        folderID == StoredSync.identity(root.path) && self.active == paths.intersection(active)
            && sources.allSatisfy { SharedFontStamp.Attributes($0.key) == $0.value }
    }
}

extension JoinOffer {
    func digests(in support: URL, paths: Set<String>) throws -> [String: Data] {
        let saved = cacheID.flatMap { try? Data(contentsOf: Self.cache(support, id: $0)) }
        let cached = saved.flatMap { try? JSONDecoder().decode([String: Data].self, from: $0) } ?? [:]
        var result = [String: Data]()
        for path in paths {
            guard let digest = cached[path] ?? SharedFontStamp(path)?.digest else { throw CocoaError(.fileReadUnknown) }
            result[path] = digest
        }
        return result
    }

    func inactiveCount(in selected: Set<String>) -> Int { selected.subtracting(active).count }

    func selecting(_ selected: Set<String>) -> Self {
        var next = self
        next.skipped = nil
        next.restrict(to: selected)
        var replacements = [String: String]()
        for (alias, first) in next.aliases.sorted(by: { $0.key < $1.key }) where !selected.contains(first) {
            next.aliases[alias] = replacements[first]
            if replacements[first] == nil { replacements[first] = alias }
        }
        next.trashCount = next.aliases.count
        next.approved = true
        next.beginSharing()
        return next
    }
}
