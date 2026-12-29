import Foundation

public struct ShareChoices: Sendable {
    public struct Row: Identifiable, Sendable {
        public let id: String
        public let names: [String]
        public let styles: Int
        public let earlier: Bool
        public let ignored: Bool
        let paths: Set<String>
    }

    public let rows: [Row]
    public let pendingCount: Int
    public private(set) var selected = Set<String>()
    public private(set) var selectedCount = 0
    public let hasEarlier: Bool
    private var copies = [Data: Int]()
    public let offer: JoinOffer
    private let hashes: [String: Data]

    @concurrent public static func keepingLocal(_ paths: Set<String>) async throws -> [String: Data] {
        var result = [String: Data]()
        for path in paths {
            try Task.checkCancellation()
            guard let stamp = SharedFontStamp(path) else { throw CocoaError(.fileReadUnknown) }
            result[path] = stamp.digest
        }
        return result
    }

    public var omissions: [String: Data] { hashes.filter { !selected.contains($0.key) } }
    public private(set) var trashCount = 0
    public private(set) var maximumTrash = 0

    public init(offer: JoinOffer, support: URL, ignored: [String: Data], library: Library? = nil,
                describe: ((String) -> [(String, String)])? = nil) throws {
        self.offer = offer
        let paths = offer.unmatched
        let hashes = try offer.digests(in: support, paths: paths)
        self.hashes = hashes
        var known = [String: [(String, String)]]()
        if let library {
            for family in library.families {
                for face in family.faces {
                    for path in [face.face.path] + face.otherCopies where paths.contains(path) {
                        known[path, default: []].append((family.name, face.face.styleName))
                    }
                }
            }
        }
        struct Key: Hashable {
            let name: String
            let earlier: Bool
        }
        var files = [Key: Set<String>]()
        var families = [String: Set<Key>]()
        var styles = [Key: Set<String>]()
        for path in paths {
            try Task.checkCancellation()
            let earlier = offer.former.map { path.hasPrefix($0 + "/") } ?? false
            var faces = describe?(path) ?? known[path] ?? FontNames.fonts(inFiles: [path]).map { ($0.family, $0.style) }
            if faces.isEmpty { faces = [(String(localized: "Unknown family"), "")] }
            for (name, style) in faces {
                let key = Key(name: name, earlier: earlier)
                files[key, default: []].insert(path)
                families[path, default: []].insert(key)
                styles[key, default: []].insert(style)
            }
        }
        var result = [Row]()
        var remaining = paths
        while let first = remaining.popFirst() {
            var group = Set([first]), queue = [first], keys = Set<Key>()
            while let path = queue.popLast() {
                for key in families[path, default: []] where keys.insert(key).inserted {
                    for linked in files[key, default: []] where remaining.remove(linked) != nil {
                        group.insert(linked)
                        queue.append(linked)
                    }
                }
            }
            let earlier = offer.former.map { first.hasPrefix($0 + "/") } ?? false
            let omitted = group.filter { ignored[$0] == hashes[$0] }
            let names = keys.map(\.name).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            result.append(Row(id: group.min() ?? first, names: names, styles: keys.reduce(0) { $0 + styles[$1, default: []].count },
                              earlier: earlier, ignored: !omitted.isEmpty, paths: group))
        }
        rows = result.sorted {
            if $0.ignored != $1.ignored { return !$0.ignored }
            let order = $0.names[0].localizedStandardCompare($1.names[0])
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
        pendingCount = rows.count { !$0.ignored }
        hasEarlier = rows.contains(where: \.earlier)
        for row in rows where !row.ignored && !row.earlier { toggle(row) }
    }

    public mutating func toggle(_ row: Row) {
        let delta = selected.contains(row.id) ? -1 : 1
        if delta > 0 { selected.formUnion(row.paths) }
        else { selected.subtract(row.paths) }
        selectedCount += delta
        maximumTrash += delta * offer.inactiveCount(in: row.paths)
        guard !offer.waiting else { return }
        for path in row.paths {
            guard let digest = hashes[path] else { continue }
            let before = copies[digest, default: 0]
            copies[digest] = before + delta
            if before > 0 && before + delta > 0 { trashCount += delta }
        }
    }

    public func approvedOffer() -> JoinOffer? {
        guard !selected.isEmpty else { return nil }
        return naming(offer.selecting(selected), rows.filter { selected.contains($0.id) })
    }

    public func namedOffer() -> JoinOffer { naming(offer, rows) }

    private func naming(_ offer: JoinOffer, _ rows: [Row]) -> JoinOffer {
        var result = offer
        result.groups = rows.map { JoinOffer.Group(name: $0.names.listed(), paths: $0.paths) }
        return result
    }
}
