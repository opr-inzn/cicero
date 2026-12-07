import Foundation

public struct FolderTree: Equatable, Sendable {
    public struct Node: Hashable, Sendable {
        public let name: String
        public let relativePath: String
        public let children: [String]
        public let families: Set<String>
        public let faceCount: Int

        public init(name: String, relativePath: String, children: [String], families: Set<String>, faceCount: Int) {
            self.name = name
            self.relativePath = relativePath
            self.children = children
            self.families = families
            self.faceCount = faceCount
        }
    }

    public let rootChildren: [String]
    public let nodes: [String: Node]

    public init(rootChildren: [String] = [], nodes: [String: Node] = [:]) {
        self.rootChildren = rootChildren
        self.nodes = nodes
    }

    public var isEmpty: Bool { rootChildren.isEmpty }

    public func node(_ relativePath: String) -> Node? { nodes[relativePath] }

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

    public static func hasSubfolders(in folder: WatchedFolder, families: [Family], onlineOnlyFiles: [UUID: [String]] = [:]) -> Bool {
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

    private static func isTreeFolder(_ folder: WatchedFolder) -> Bool {
        folder.id != WatchedFolder.adobeAppsID && folder.id != WatchedFolder.adobeFontsID
            && folder.id != WatchedFolder.addedFilesID && folder.id != WatchedFolder.fontLibraryID
            && folder.id != WatchedFolder.inactiveFolderID
    }

    public static func build(families: [Family], folders: [WatchedFolder], onlineOnlyFiles: [UUID: [String]] = [:],
                             onlineOnlyFamilies: [String: [String]] = [:]) -> [UUID: FolderTree] {
        let watched = folders.filter(isTreeFolder)
        guard !watched.isEmpty else { return [:] }
        struct RawNode: Sendable {
            var name: String
            var relativePath: String
            var parentIndex: Int
            var childIndices: [Int] = []
            var families: Set<String> = []
            var faceCount = 0
            var lastFamily = -1
        }
        struct RootBuilder {
            var id: UUID
            var prefixes: [String]
            var rootChildIndices: [Int] = []
            var indexByPath: [String: Int] = [:]
            var nodes: [RawNode] = []

            mutating func ensureNode(_ rel: Substring) -> Int {
                let key = String(rel)
                if let existing = indexByPath[key] { return existing }
                let parentIndex: Int
                let name: String
                if let slash = rel.utf8.lastIndex(of: UInt8(ascii: "/")) {
                    parentIndex = ensureNode(rel[..<slash])
                    name = String(rel[rel.utf8.index(after: slash)...])
                } else {
                    parentIndex = -1
                    name = key
                }
                let index = nodes.count
                nodes.append(RawNode(name: name, relativePath: key, parentIndex: parentIndex))
                indexByPath[key] = index
                if parentIndex < 0 {
                    rootChildIndices.append(index)
                } else {
                    nodes[parentIndex].childIndices.append(index)
                }
                return index
            }
        }
        var builders = watched.map { RootBuilder(id: $0.id, prefixes: FolderPath.prefixes(of: $0)) }
        let rootCount = builders.count
        var lastDir = [Substring?](repeating: nil, count: rootCount)
        var lastLeaf = [Int](repeating: -1, count: rootCount)
        for familyIndex in families.indices {
            let family = families[familyIndex]
            let familyID = family.id
            if rootCount == 1 {
                if !family.folderIDs.contains(builders[0].id) { continue }
                lastDir[0] = nil
                lastLeaf[0] = -1
            } else {
                for r in 0..<rootCount {
                    lastDir[r] = nil
                    lastLeaf[r] = -1
                }
            }
            for face in family.faces {
                for r in 0..<rootCount where face.folderIDs.contains(builders[r].id) {
                    if face.copies.isEmpty {
                        guard let rel = relativeDirectory(of: face.face.path, prefixes: builders[r].prefixes) else { continue }
                        let leaf: Int
                        if let cached = lastDir[r], cached == rel {
                            leaf = lastLeaf[r]
                        } else {
                            leaf = builders[r].ensureNode(rel)
                            lastDir[r] = rel
                            lastLeaf[r] = leaf
                        }
                        var idx = leaf
                        while idx >= 0 {
                            if builders[r].nodes[idx].lastFamily != familyIndex {
                                builders[r].nodes[idx].lastFamily = familyIndex
                                builders[r].nodes[idx].families.insert(familyID)
                            }
                            builders[r].nodes[idx].faceCount += 1
                            idx = builders[r].nodes[idx].parentIndex
                        }
                    } else {
                        var hit: Set<Int> = []
                        func addPath(_ path: String) {
                            guard let rel = relativeDirectory(of: path, prefixes: builders[r].prefixes) else { return }
                            var idx = builders[r].ensureNode(rel)
                            while idx >= 0 {
                                if hit.insert(idx).inserted {
                                    if builders[r].nodes[idx].lastFamily != familyIndex {
                                        builders[r].nodes[idx].lastFamily = familyIndex
                                        builders[r].nodes[idx].families.insert(familyID)
                                    }
                                    builders[r].nodes[idx].faceCount += 1
                                }
                                idx = builders[r].nodes[idx].parentIndex
                            }
                        }
                        addPath(face.face.path)
                        for copy in face.copies { addPath(copy.face.path) }
                    }
                }
            }
        }
        var namesByPath: [String: [String]] = [:]
        if !onlineOnlyFamilies.isEmpty {
            namesByPath.reserveCapacity(onlineOnlyFamilies.count)
            for (name, paths) in onlineOnlyFamilies {
                for path in paths { namesByPath[path, default: []].append(name) }
            }
        }
        for r in 0..<rootCount {
            for path in onlineOnlyFiles[builders[r].id] ?? [] {
                guard let rel = relativeDirectory(of: path, prefixes: builders[r].prefixes) else { continue }
                let extra = namesByPath[path]
                var idx = builders[r].ensureNode(rel)
                while idx >= 0 {
                    if let extra { builders[r].nodes[idx].families.formUnion(extra) }
                    idx = builders[r].nodes[idx].parentIndex
                }
            }
        }
        var trees: [UUID: FolderTree] = [:]
        trees.reserveCapacity(rootCount)
        for builder in builders where !builder.rootChildIndices.isEmpty {
            let rawNodes = builder.nodes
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
            var nodes: [String: Node] = [:]
            nodes.reserveCapacity(rawNodes.count)
            for i in rawNodes.indices {
                let raw = rawNodes[i]
                let kids = raw.childIndices.count > 1 ? sortedByIndex[i] : raw.childIndices.map { rels[$0] }
                nodes[raw.relativePath] = Node(
                    name: raw.name, relativePath: raw.relativePath, children: kids,
                    families: raw.families, faceCount: raw.faceCount
                )
            }
            trees[builder.id] = FolderTree(rootChildren: sortIndices(builder.rootChildIndices), nodes: nodes)
        }
        return trees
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
    public static func spellings(of path: String) -> Set<String> {
        LibraryScanner.linkedPaths(path).union([path])
    }

    public static func prefixes(of folder: WatchedFolder, relativePath: String? = nil) -> [String] {
        let base = relativePath.map { folder.path + "/" + $0 } ?? folder.path
        let real = LibraryScanner.realPath(base)
        return real == base ? [base + "/"] : [base + "/", real + "/"]
    }

    public static func relationship(between directory: URL, and item: URL) -> FileManager.URLRelationship? {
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
        let dirPath = directory.standardizedFileURL.path
        let itemPath = item.standardizedFileURL.path
        if itemPath.hasPrefix(dirPath + "/") {
            return String(itemPath.dropFirst(dirPath.count + 1))
        }
        let realDir = LibraryScanner.realPath(dirPath)
        let realItem = LibraryScanner.realPath(itemPath)
        if realItem.hasPrefix(realDir + "/") {
            return String(realItem.dropFirst(realDir.count + 1))
        }
        let dirParts = dirPath.split(separator: "/")
        let itemParts = itemPath.split(separator: "/")
        guard itemParts.count > dirParts.count else { return nil }
        let matches = zip(dirParts, itemParts).allSatisfy { String($0).caseInsensitiveCompare(String($1)) == .orderedSame }
        return matches ? itemParts.dropFirst(dirParts.count).joined(separator: "/") : nil
    }
}
