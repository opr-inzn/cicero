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
        var local: String?
        public var available: Bool { local == nil }
        public var verified: Bool { Self.digest(local ?? path) == digest }
        public static func digest(_ path: String) -> String? { SharedFontStamp(path)?.digest.base64EncodedString() }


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
            guard items.count > 1, items.allSatisfy({ $0.local == nil }) else { return nil }
            let first = items[0]
            guard items.allSatisfy({ item in
                item.number != nil && item.version?.split(separator: ".").dropFirst().map(\.count) == first.version?.split(separator: ".").dropFirst().map(\.count) &&
                URL(fileURLWithPath: item.path).pathExtension.lowercased() == URL(fileURLWithPath: first.path).pathExtension.lowercased() &&
                item.faces[0].face.formatTitle == first.faces[0].face.formatTitle && item.faces[0].face.axes == first.faces[0].face.axes
            }) else { return nil }
            let sorted = items.sorted { $1.number!.lexicographicallyPrecedes($0.number!) }
            return sorted[0].number == sorted[1].number ? nil : sorted[0]
        }
        public func answer(_ digest: String) -> String { ([digest] + items.map(\.digest)).joined(separator: ",") }
        public var pending: [Item] {
            guard let chosen else { return [] }
            return items.filter { $0.active && $0.digest != chosen.digest && $0.faces[0].state.temporaryScope == nil }
        }
        public var switches: [CopySwitch] {
            guard let target = chosen?.faces.first, !pending.isEmpty else { return [] }
            return [CopySwitch(target: target.state.isActive && target.state.temporaryScope == nil ? nil : target, others: pending.flatMap(\.faces), approvedDigest: chosen?.digest)]
        }
    }

    public private(set) var groups = [Group]()
    public private(set) var hidden = Set<String>()
    public private(set) var paths = Set<String>()
    public private(set) var protected = Set<String>()

    public init() {}

    public init(_ library: Library, decisions: FontDecisions, records: ActivationRecords, previous: Library) {
        let missing = library.unavailableOfficeSources
        var paths = Set(library.sharedPaths.values.lazy.filter { $0.count > 1 }.joined())
        if !missing.isEmpty { paths.formUnion(library.sharedStamps.keys); paths.formUnion(missing) }
        self.init(faces: library.versionFaces(at: paths), stamps: library.sharedStamps, decisions: decisions, records: records, prior: previous.sharedPaths)
        if !library.unreadShared.isEmpty { protected.formUnion(missing); groups = [] }
    }

    init(faces: [LibraryFace], stamps: [String: SharedFontStamp], decisions: FontDecisions, records: ActivationRecords, prior: [String: Set<String>] = [:]) {
        let files = Dictionary(grouping: faces, by: { $0.face.path })
        var styles = [String: [Item]](), collections = Set<String>()
        for (path, faces) in files {
            if faces.count != 1 { collections.formUnion(faces.map { SharedActivation.key($0.face) }); continue }
            let key = SharedActivation.key(faces[0].face)
            if let stamp = stamps[path] {
                styles[key, default: []].append(Item(faces: faces, digest: stamp.digest.base64EncodedString(),
                    modified: Date(timeIntervalSince1970: Double(stamp.attributes.modified) / 1e9)))
            } else if let copy = records.office[path], faces[0].state.isActive {
                styles[key, default: []].append(Item(faces: faces, digest: copy.digest.base64EncodedString(),
                    modified: Date(timeIntervalSince1970: Double(copy.modified) / 1e9), local: copy.path))
            }
        }
        for (key, files) in styles where !collections.contains(key) {
            let answer = decisions.choices[key]?.components(separatedBy: ",") ?? []
            let seen = Set(answer.dropFirst())
            let local = files.filter { $0.local != nil }
            let remote = files.filter { $0.local == nil }
            for item in local where remote.contains(where: { $0.digest != item.digest }) { protected.insert(item.path) }
            let variants = Dictionary(grouping: files, by: \.digest)
            let items = variants.keys.sorted().compactMap { digest in
                let copies = variants[digest]!.sorted { $0.path < $1.path }
                return copies.first(where: { $0.active }) ?? copies.first
            }
            guard items.count > 1 else { continue }
            paths.formUnion(files.map(\.path))
            let choice = Set(variants.keys).isSubset(of: seen) ? answer.first : nil
            if choice == "both" { continue }
            var chosen = remote.first { $0.digest == choice }
            if choice != nil && chosen == nil && remote.count < 2 { continue }
            if let old = local.first, remote.count == 1, answer.isEmpty,
               prior[key] == [old.path] || records.sharedActivations[old.path]?.excluded == [],
               (old.path as NSString).deletingLastPathComponent == (remote[0].path as NSString).deletingLastPathComponent {
                chosen = remote[0]
            }
            if let chosen {
                for item in files where item.digest != chosen.digest && !item.active { hidden.insert(item.path) }
            }
            groups.append(Group(id: key, family: items[0].faces[0].face.familyName, items: items, chosen: chosen))
        }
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
