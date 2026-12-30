import Foundation
import Synchronization

public struct FolderTree: Equatable, Sendable {
    public struct Node: Hashable, Sendable {
        public let name: String
        public let children: [String]
        public let families: Set<String>
    }

    public let rootChildren: [String]
    public let nodes: [String: Node]

    public static func ancestors(of relativePath: String) -> [String] {
        let parts = relativePath.split(separator: "/")
        guard parts.count > 1 else { return [] }
        var result: [String] = []
        var current = ""
        for part in parts.dropLast() {
            current = current.isEmpty ? String(part) : current + "/" + part
            result.append(current)
        }
        return result
    }

    static func hasSubfolders(in folder: WatchedFolder, families: [Family], onlineOnlyFiles: [UUID: [String]]) -> Bool {
        guard isTreeFolder(folder) else { return false }
        let prefixes = FolderPath.prefixes(of: folder)
        for family in families where family.folderIDs.contains(folder.id) {
            for face in family.faces where face.folderIDs.contains(folder.id) {
                if relativeDirectory(of: face.face.path, prefixes: prefixes) != nil { return true }
                for copy in face.copies where relativeDirectory(of: copy.face.path, prefixes: prefixes) != nil { return true }
            }
        }
        for path in onlineOnlyFiles[folder.id] ?? [] {
            if relativeDirectory(of: path, prefixes: prefixes) != nil { return true }
        }
        return false
    }

    static func isTreeFolder(_ folder: WatchedFolder) -> Bool {
        !WatchedFolder.builtInIDs.contains(folder.id)
    }

    static func build(in folder: WatchedFolder, families: [Family], onlineOnlyFiles: [String],
                      onlineOnlyFamilies: [String: [String]]) -> FolderTree? {
        struct RawNode: Sendable {
            let name: String
            let relativePath: String
            let parentIndex: Int
            var childIndices: [Int] = []
            var families: Set<String> = []
        }
        let prefixes = FolderPath.prefixes(of: folder)
        var roots: [Int] = []
        var indexByPath: [String: Int] = [:]
        var nodes: [RawNode] = []

        func ensureNode(_ rel: Substring) -> Int {
            let key = String(rel)
            if let existing = indexByPath[key] { return existing }
            let parent: Int
            let name: String
            if let slash = rel.utf8.lastIndex(of: UInt8(ascii: "/")) {
                parent = ensureNode(rel[..<slash])
                name = String(rel[rel.utf8.index(after: slash)...])
            } else {
                parent = -1
                name = key
            }
            let index = nodes.count
            nodes.append(RawNode(name: name, relativePath: key, parentIndex: parent))
            indexByPath[key] = index
            if parent < 0 {
                roots.append(index)
            } else {
                nodes[parent].childIndices.append(index)
            }
            return index
        }

        func add(_ family: String, to leaf: Int) {
            var index = leaf
            while index >= 0, nodes[index].families.insert(family).inserted {
                index = nodes[index].parentIndex
            }
        }

        for family in families where family.folderIDs.contains(folder.id) {
            var lastDirectory: Substring?
            func include(_ path: String) {
                guard let rel = relativeDirectory(of: path, prefixes: prefixes), rel != lastDirectory else { return }
                lastDirectory = rel
                add(family.id, to: ensureNode(rel))
            }
            for face in family.faces where face.folderIDs.contains(folder.id) {
                include(face.face.path)
                for copy in face.copies { include(copy.face.path) }
            }
        }
        if !onlineOnlyFiles.isEmpty {
            var namesByPath: [String: [String]] = [:]
            namesByPath.reserveCapacity(onlineOnlyFamilies.count)
            for (name, paths) in onlineOnlyFamilies {
                for path in paths { namesByPath[path, default: []].append(name) }
            }
            for path in onlineOnlyFiles {
                guard let rel = relativeDirectory(of: path, prefixes: prefixes) else { continue }
                let leaf = ensureNode(rel)
                for name in namesByPath[path] ?? [] { add(name, to: leaf) }
            }
        }
        guard !roots.isEmpty else { return nil }

        let rawNodes = nodes
        let names = rawNodes.map(\.name)
        let rels = rawNodes.map(\.relativePath)
        @Sendable func sortIndices(_ indices: [Int]) -> [String] {
            guard indices.count > 1 else { return indices.map { rels[$0] } }
            return indices.sorted { a, b in
                let order = names[a].localizedStandardCompare(names[b])
                return order == .orderedSame ? rels[a] < rels[b] : order == .orderedAscending
            }.map { rels[$0] }
        }
        let parents = rawNodes.indices.filter { rawNodes[$0].childIndices.count > 1 }
        let sortedParents = parents.concurrentMap { sortIndices(rawNodes[$0].childIndices) }
        var sortedByIndex = [[String]](repeating: [], count: rawNodes.count)
        for (offset, index) in parents.enumerated() { sortedByIndex[index] = sortedParents[offset] }
        var result: [String: Node] = [:]
        result.reserveCapacity(rawNodes.count)
        for (index, raw) in rawNodes.enumerated() {
            let children = raw.childIndices.count > 1 ? sortedByIndex[index] : raw.childIndices.map { rels[$0] }
            result[raw.relativePath] = Node(name: raw.name, children: children, families: raw.families)
        }
        return FolderTree(rootChildren: sortIndices(roots), nodes: result)
    }

    private static func relativeDirectory(of path: String, prefixes: [String]) -> Substring? {
        for prefix in prefixes where path.hasPrefix(prefix) {
            // hasPrefix matches é as one code point against e plus a combining accent, so the byte counts can differ.
            let exact = path.utf8.starts(with: prefix.utf8)
            guard let start = exact ? path.utf8.index(path.utf8.startIndex, offsetBy: prefix.utf8.count)
                : path.index(path.startIndex, offsetBy: prefix.count, limitedBy: path.endIndex) else { return nil }
            let tail = path[start...]
            guard let slash = tail.utf8.lastIndex(of: UInt8(ascii: "/")), slash > start else { return nil }
            return path[start..<slash]
        }
        return nil
    }
}

public enum FolderPath {
    private struct Servers {
        var known: [String: String] = [:]
        var caseSensitive: Set<String> = []
        var mounts = 0
        var revision = 0
    }

    private static let servers = Mutex<Servers?>(nil)

    static var revision: Int { servers.withLock { $0?.revision ?? 0 } }

    // A server that stopped answering holds up whatever asks it anything, and the app needs these paths on the main thread.
    public static func stopAskingServers() { servers.withLock { $0 = $0 ?? Servers() } }

    @discardableResult
    static func learn(_ paths: some Sequence<String>) -> Bool {
        var learned = true
        for path in paths {
            var wasOnServer = false
            while let mounts = servers.withLock({ $0?.mounts }) {
                guard let onServer = Reachability.serverPath(of: path) else {
                    // Its drive went while it was asked, which says nothing about where the path leads.
                    if wasOnServer { learned = false }
                    break
                }
                wasOnServer = true
                let real = LibraryScanner.resolved(path), error = errno
                let isCaseSensitive = real != nil && pathconf(onServer, _PC_CASE_SENSITIVE) == 1
                let isGone = real == nil && (error == ENOENT || error == ENOTDIR) && Reachability.disconnectedVolume(of: onServer) == nil
                let isCurrent = servers.withLock { servers in
                    guard servers?.mounts == mounts else { return false }
                    guard real != nil || isGone else { return true }
                    let former = servers?.known[onServer] ?? onServer, found = real ?? ""
                    servers?.known[onServer] = found
                    if former != found { servers?.revision += 1 }
                    if isCaseSensitive { servers?.caseSensitive.insert(Reachability.mountPoint(of: onServer)) }
                    return true
                }
                guard isCurrent else { continue }
                if real == nil, !isGone { learned = false }
                break
            }
        }
        return learned
    }

    @concurrent public static func lookUp(_ paths: Set<String>) async -> Bool { learn(paths) }

    public static var mounts: Int { servers.withLock { $0?.mounts ?? 0 } }

    public static func onServers(_ paths: some Sequence<String>, unknown: Bool = false) -> Set<String> {
        guard let known = servers.withLock({ $0?.known }) else { return [] }
        return Set(paths).filter { Reachability.serverPath(of: $0).map { !unknown || known[$0] == nil } == true }
    }

    static func forget(_ volume: String) {
        let prefixes = [volume, "/private" + volume].map { $0.lowercased() + "/" }
        func isOn(_ path: String) -> Bool { prefixes.contains(where: (path.lowercased() + "/").hasPrefix) }
        servers.withLock { servers in
            servers?.mounts += 1
            // An empty one led nowhere: the new disk may be where its link leads.
            let known = servers?.known.filter { !$1.isEmpty && !isOn($0) && !isOn($1) } ?? [:]
            let caseSensitive: Set<String> = servers?.caseSensitive.filter { !isOn($0) } ?? []
            servers?.known = known
            servers?.caseSensitive = caseSensitive
        }
    }

    private static func pathOnServer(_ path: String) -> String? {
        guard let known = servers.withLock({ $0?.known }), let onServer = Reachability.serverPath(of: path) else { return nil }
        var folder = onServer
        while folder.count > 1 {
            if let real = known[folder], !real.isEmpty { return real + onServer.dropFirst(folder.count) }
            folder = (folder as NSString).deletingLastPathComponent
        }
        return onServer
    }

    static func realPath(_ path: String) -> String { pathOnServer(path) ?? LibraryScanner.realPath(path) }

    public static func resolvingLinks(_ folder: URL) -> URL {
        pathOnServer(folder.path).map { URL(fileURLWithPath: $0, isDirectory: true) } ?? folder.resolvingSymlinksInPath()
    }

    public static func spellings(of path: String) -> Set<String> {
        pathOnServer(path).map { [path, $0] } ?? LibraryScanner.linkedPaths(path).union([path])
    }

    public static func prefixes(of folder: WatchedFolder, relativePath: String? = nil) -> [String] {
        let base = relativePath.map { folder.path + "/" + $0 } ?? folder.path
        let real = realPath(base)
        return real == base ? [base + "/"] : [base + "/", real + "/"]
    }

    public static func relationship(between directory: URL, and item: URL) -> FileManager.URLRelationship? {
        let servers = [directory, item].map { pathOnServer($0.path).map(Reachability.mountPoint(of:)) }
        if servers[0] != servers[1] {
            let outer = realPath(directory.path), inner = realPath(item.path)
            return inner == outer ? .same : inner.hasPrefix(outer + "/") || item.path.hasPrefix(directory.path + "/") ? .contains : .other
        }
        if let drive = servers[0] {
            let isCaseSensitive = self.servers.withLock { $0?.caseSensitive.contains(drive) == true }
            let places = [directory, item].map { url in
                // As getRelationship does, a link itself is not the folder it leads to.
                let place = (realPath(url.deletingLastPathComponent().path) as NSString).appendingPathComponent(url.lastPathComponent)
                return isCaseSensitive ? place : place.lowercased()
            }
            return places[0] == places[1] ? .same : places[1].hasPrefix(places[0] + "/") ? .contains : .other
        }
        var relationship: FileManager.URLRelationship = .other
        do {
            try FileManager.default.getRelationship(&relationship, ofDirectoryAt: directory.standardizedFileURL, toItemAt: item.standardizedFileURL)
            return relationship
        } catch {
            let a = directory.standardizedFileURL.path
            let b = item.standardizedFileURL.path
            if a == b { return .same }
            if b.hasPrefix(a + "/") { return .contains }
            let ra = LibraryScanner.realPath(a), rb = LibraryScanner.realPath(b)
            if ra == rb { return .same }
            if rb.hasPrefix(ra + "/") { return .contains }
            return nil
        }
    }

    public static func relativePath(of item: URL, inside directory: URL) -> String? {
        guard relationship(between: directory, and: item) == .contains else { return nil }
        return relativePath(of: Place(item), ifInside: Place(directory))
    }

    final class Place {
        private let url: URL
        private(set) lazy var path = url.standardizedFileURL.path
        private(set) lazy var realPath = FolderPath.realPath(path)
        private(set) lazy var parts = path.split(separator: "/").map(String.init)

        init(_ url: URL) {
            self.url = url
        }
    }

    static func relativePath(of item: Place, ifInside directory: Place) -> String? {
        if item.path.hasPrefix(directory.path + "/") {
            return String(item.path.dropFirst(directory.path.count + 1))
        }
        if item.realPath.hasPrefix(directory.realPath + "/") {
            return String(item.realPath.dropFirst(directory.realPath.count + 1))
        }
        guard item.parts.count > directory.parts.count else { return nil }
        let matches = zip(directory.parts, item.parts).allSatisfy { $0.caseInsensitiveCompare($1) == .orderedSame }
        return matches ? item.parts.dropFirst(directory.parts.count).joined(separator: "/") : nil
    }
}
