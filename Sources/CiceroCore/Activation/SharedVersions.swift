import Foundation

public struct SharedVersions: Sendable {
    public struct Item: Sendable {
        public let faces: [LibraryFace]
        public let digest: String
        public let modified: Date
        public var path: String { faces[0].face.path }
        public var active: Bool { faces.contains { $0.state.isActive } }
        public var version: String? {
            guard let first = faces[0].face.version.map(FontFace.displayVersion),
                  faces.allSatisfy({ $0.face.version.map(FontFace.displayVersion) == first }) else { return nil }
            return first
        }
        public var verified: Bool { Self.digest(path) == digest }
        public static func digest(_ path: String) -> String? { SharedFontStamp(path)?.digest.base64EncodedString() }
        var keys: Set<String> { Set(faces.map { SharedActivation.key($0.face) }) }

        var number: [Int]? {
            guard let version else { return nil }
            var parts = [Int]()
            for part in version.split(separator: ".", omittingEmptySubsequences: false) {
                guard part.allSatisfy(\.isNumber), let n = Int(part) else { return nil }
                parts.append(n)
            }
            while parts.last == 0 { parts.removeLast() }
            return parts
        }
    }

    public struct Group: Sendable, Identifiable {
        public let id: String
        public let family: String
        public let items: [Item]
        public let chosen: Item?
        public var newest: Item? {
            guard items.count > 1 else { return nil }
            let first = items[0]
            guard items.allSatisfy({ item in
                item.number != nil && item.faces.count == first.faces.count &&
                URL(fileURLWithPath: item.path).pathExtension.lowercased() == URL(fileURLWithPath: first.path).pathExtension.lowercased() &&
                zip(first.faces, item.faces).allSatisfy { a, b in
                    SharedActivation.key(a.face) == SharedActivation.key(b.face) &&
                    a.face.formatTitle == b.face.formatTitle && a.face.axes == b.face.axes
                }
            }) else { return nil }
            let sorted = items.sorted { $1.number!.lexicographicallyPrecedes($0.number!) }
            return sorted[0].number == sorted[1].number ? nil : sorted[0]
        }
        public var pending: [Item] {
            guard let chosen else { return [] }
            return items.filter { $0.active && $0.digest != chosen.digest && $0.keys.isSubset(of: chosen.keys) }
        }
        public var switches: [CopySwitch] {
            guard let chosen else { return [] }
            let old = pending.flatMap(\.faces).filter { $0.state.isActive }
            return chosen.faces.compactMap { target in
                let others = old.filter { SharedActivation.key($0.face) == SharedActivation.key(target.face) }
                return others.isEmpty ? nil : CopySwitch(target: target.state.isActive ? nil : target, others: others)
            }
        }
    }

    public private(set) var groups = [Group]()
    public private(set) var hidden = Set<String>()
    public private(set) var paths = Set<String>()

    public init() {}

    public init(_ library: Library, data: UserData) {
        guard !library.sharedStamps.isEmpty else { self.init(); return }
        var paths = Set(library.sharedPaths.values.lazy.filter { $0.count > 1 }.joined())
        let missing = Self.missingChoices(data)
        if !missing.isEmpty {
            let remaining = Set(missing.flatMap { $0.split(separator: ",").map(String.init) })
            for (path, stamp) in library.sharedStamps where remaining.contains(stamp.digest.base64EncodedString()) {
                paths.insert(path)
            }
        }
        let faces = library.versionFaces(at: paths)
        self.init(faces: faces, stamps: library.sharedStamps, data: data)
    }

    private static func missingChoices(_ data: UserData) -> [String] {
        data.fontChoices.compactMap { key, digest in
            key.contains(",") && data.fontChoices["deleted/" + digest] != nil ? key : nil
        }
    }

    init(faces: [LibraryFace], stamps: [String: SharedFontStamp], data: UserData) {
        let files = Dictionary(grouping: faces.filter { stamps[$0.face.path] != nil }, by: { $0.face.path })
        var styles = [String: [Item]]()
        for (path, faces) in files {
            guard let stamp = stamps[path] else { continue }
            let item = Item(faces: faces.sorted { SharedActivation.key($0.face) < SharedActivation.key($1.face) },
                            digest: stamp.digest.base64EncodedString(), modified: Date(timeIntervalSince1970: Double(stamp.attributes.modified) / 1e9))
            for key in item.keys { styles[key, default: []].append(item) }
        }
        var used = Set<String>(), seen = Set<String>()
        for (key, files) in styles {
            guard files.count > 1 else { used.insert(files[0].path); continue }
            let variants = Dictionary(grouping: files, by: { $0.digest })
            var items = [Item]()
            for copies in variants.values {
                let ordered = copies.sorted { $0.path < $1.path }
                items.append(ordered.first(where: { $0.active }) ?? ordered[0])
            }
            items.sort { $0.digest < $1.digest }
            guard items.count > 1 else { used.formUnion(files.map(\.path)); continue }
            let id = items.map(\.digest).joined(separator: ",")
            let choice = data.fontChoices[id]
            let chosen = items.first { $0.digest == choice }
            for item in files {
                if chosen == nil || chosen?.digest == item.digest || item.active { used.insert(item.path) }
                else { hidden.insert(item.path) }
            }
            paths.formUnion(items.map(\.path))
            guard choice != "both", seen.insert(id).inserted,
                  let face = items[0].faces.first(where: { SharedActivation.key($0.face) == key }) else { continue }
            groups.append(Group(id: id, family: face.face.familyName, items: items, chosen: chosen))
        }
        let missing = Self.missingChoices(data)
        if !missing.isEmpty {
            let all = Dictionary(grouping: styles.values.joined(), by: \.digest)
            for id in missing.sorted() where !seen.contains(id) {
                guard let choice = data.fontChoices[id], all[choice] == nil else { continue }
                let available = id.split(separator: ",").compactMap { all[String($0)]?.min { $0.path < $1.path } }
                guard let first = available.first, available.count == 1, paths.insert(first.path).inserted else { continue }
                groups.append(Group(id: id, family: first.faces[0].face.familyName, items: available, chosen: nil))
            }
        }
        hidden.subtract(used)
        groups.sort { ($0.family, $0.id) < ($1.family, $1.id) }
    }
}

extension Library {
    func versionFaces(at paths: Set<String>) -> [LibraryFace] {
        guard !paths.isEmpty else { return [] }
        var result = [LibraryFace]()
        for family in families {
            for face in family.faces {
                if paths.contains(face.face.path) { result.append(face) }
                for copy in face.copies where paths.contains(copy.face.path) { result.append(copy.libraryFace) }
            }
        }
        return result
    }

    public func versionItems(at paths: Set<String>) -> [SharedVersions.Item] {
        let files = Dictionary(grouping: versionFaces(at: paths), by: { $0.face.path })
        return files.compactMap { path, faces in
            guard let stamp = sharedStamps[path] else { return nil }
            return SharedVersions.Item(faces: faces, digest: stamp.digest.base64EncodedString(),
                                       modified: Date(timeIntervalSince1970: Double(stamp.attributes.modified) / 1e9))
        }
    }
}
