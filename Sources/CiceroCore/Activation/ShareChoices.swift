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
    public private(set) var selected: Set<String>
    public private(set) var selectedCount: Int
    public let offer: JoinOffer
    private let hashes: [String: Data]

    public var omissions: [String: Data] { hashes.filter { !selected.contains($0.key) } }
    public var trashCount: Int { offer.waiting ? 0 : selected.count - Set(selected.compactMap { hashes[$0] }).count }
    public var maximumTrash: Int { offer.inactiveCount(in: selected) }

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
            if faces.isEmpty { faces = [((path as NSString).lastPathComponent, "")] }
            for (name, style) in faces {
                let key = Key(name: name, earlier: earlier)
                files[key, default: []].insert(path)
                families[path, default: []].insert(key)
                styles[key, default: []].insert(style)
            }
        }
        var result = [Row](), selected = Set<String>(), checked = 0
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
            if !earlier && omitted.isEmpty {
                selected.formUnion(group)
                checked += 1
            }
            let names = keys.map(\.name).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            result.append(Row(id: group.min() ?? first, names: names, styles: keys.reduce(0) { $0 + styles[$1, default: []].count },
                              earlier: earlier, ignored: omitted.count == group.count, paths: group))
        }
        rows = result.sorted {
            if $0.ignored != $1.ignored { return !$0.ignored }
            let order = $0.names[0].localizedStandardCompare($1.names[0])
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
        pendingCount = rows.count { !$0.ignored }
        self.selected = selected
        selectedCount = checked
    }

    public mutating func toggle(_ row: Row) {
        if selected.contains(row.id) {
            selected.subtract(row.paths)
            selectedCount -= 1
        } else {
            selected.formUnion(row.paths)
            selectedCount += 1
        }
    }

    public func approvedOffer() -> JoinOffer? {
        selected.isEmpty ? nil : offer.selecting(selected)
    }
}
