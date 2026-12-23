import Foundation

public struct SyncStamp: Comparable, Hashable, Sendable {
    public var time: Int64
    public var count: Int
    public var device: String

    public static func < (a: SyncStamp, b: SyncStamp) -> Bool {
        (a.time, a.count, a.device) < (b.time, b.count, b.device)
    }

    var next: SyncStamp { SyncStamp(time: time, count: count + 1, device: device) }
}

public struct SyncEntry: Equatable, Sendable {
    // Kept when deleted: a folder that comes back because another Mac added a font to it needs its name.
    public var value: String
    public var isDeleted = false
    public var renamedTo: String?
    public var stamp: SyncStamp

    var rank: (SyncStamp, Int, String, String) { (stamp, isDeleted ? 1 : 0, value, renamedTo ?? "") }

    var shown: String? { isDeleted ? nil : value }
}

public struct SyncKey: Hashable, Sendable {
    enum Kind: String, CaseIterable {
        case setName, setParent, setFamily, setStyle, setApp
        case smartName, smartParent, smartRules
        case tag, familyTag
        case rating, note, foundry, foundryName
        case classification, familyClassification, classificationName
        case characterSet, order

        var isItem: Bool {
            switch self {
            case .setName, .smartName, .tag, .rating, .note, .classification, .characterSet: true
            default: false
            }
        }

        var hasID: Bool {
            switch self {
            case .setName, .setParent, .setFamily, .setStyle, .setApp, .smartName, .smartParent, .smartRules, .characterSet: true
            default: false
            }
        }

        var partCount: Int {
            switch self {
            case .setStyle: 3
            case .setFamily, .setApp, .familyTag: 2
            default: 1
            }
        }

        static let named = Dictionary(uniqueKeysWithValues: allCases.map { ($0.rawValue, $0) })
    }

    private static let slash = UInt8(ascii: "/"), percent = UInt8(ascii: "%")

    let text: String

    init(text: String) { self.text = text }

    init(_ kind: Kind, _ first: String) {
        text = kind.rawValue + "/" + Self.escaped(first)
    }

    init(_ kind: Kind, _ first: String, _ second: String) {
        text = kind.rawValue + "/" + Self.escaped(first) + "/" + Self.escaped(second)
    }

    init(_ kind: Kind, _ first: String, _ second: String, _ third: String) {
        text = kind.rawValue + "/" + Self.escaped(first) + "/" + Self.escaped(second) + "/" + Self.escaped(third)
    }

    var kind: Kind? { Kind.named[String(decoding: text.utf8.prefix { $0 != Self.slash }, as: UTF8.self)] }

    // Nil for a key this version doesn't know or that isn't written its one way: two spellings of a key would differ from Mac to Mac.
    var parsed: (kind: Kind, parts: [String])? {
        let pieces = text.utf8.split(separator: Self.slash, omittingEmptySubsequences: false)
        guard let kind = Kind.named[String(decoding: pieces[0], as: UTF8.self)], pieces.count == kind.partCount + 1 else { return nil }
        let parts = pieces.dropFirst().map(Self.unescaped)
        guard !parts[0].isEmpty, !kind.hasID || UUID(uuidString: parts[0])?.uuidString == parts[0] else { return nil }
        return (kind, parts)
    }

    // By bytes: as characters, a slash with a combining mark after it isn't a slash.
    private static func escaped(_ part: String) -> String {
        guard part.utf8.contains(where: { $0 == slash || $0 == percent }) else { return part }
        var bytes: [UInt8] = []
        for byte in part.utf8 {
            switch byte {
            case slash: bytes += Array("%2F".utf8)
            case percent: bytes += Array("%25".utf8)
            default: bytes.append(byte)
            }
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    private static func unescaped(_ part: Substring.UTF8View) -> String {
        guard part.contains(percent) else { return String(Substring(part)) }
        let source = Array(part)
        var bytes: [UInt8] = []
        var index = 0
        while index < source.count {
            let code = source[index...].prefix(3)
            if code.elementsEqual("%2F".utf8) { bytes.append(slash); index += 3 }
            else if code.elementsEqual("%25".utf8) { bytes.append(percent); index += 3 }
            else { bytes.append(source[index]); index += 1 }
        }
        return String(decoding: bytes, as: UTF8.self)
    }
}

public struct SyncState: Equatable, Sendable {
    public internal(set) var entries: [SyncKey: SyncEntry] = [:]

    public init() {}

    public var isEmpty: Bool { entries.isEmpty }
    var latest: SyncStamp? { entries.values.lazy.map(\.stamp).max() }

    @discardableResult
    public mutating func merge(_ other: SyncState) -> Bool {
        var changed = false
        for (key, theirs) in other.entries {
            if let own = entries[key], own.rank >= theirs.rank { continue }
            entries[key] = theirs
            changed = true
        }
        return changed
    }

    // MARK: Things that come back

    // Every Mac does the same to the same entries and stamps it right after what it follows from, so it never beats an edit made later.
    mutating func settle() {
        var alive = Set<SyncKey>(), tagged: [(key: SyncKey, family: String, tag: String)] = [], rules: [(key: SyncKey, id: String)] = []
        for (key, entry) in entries where !entry.isDeleted {
            guard let (kind, parts) = key.parsed else { continue }
            switch kind {
            case .setFamily, .setStyle, .setApp: alive.insert(SyncKey(.setName, parts[0]))
            case .smartName: alive.insert(SyncKey(.smartRules, parts[0]))
            case .smartRules:
                alive.insert(SyncKey(.smartName, parts[0]))
                rules.append((key, parts[0]))
            case .familyTag: tagged.append((key, parts[0], parts[1]))
            default: break
            }
        }
        var moved: [(key: SyncKey, to: SyncKey)] = []
        var targets: [String: String] = [:]
        for (key, family, tag) in tagged {
            let target = targets[tag] ?? current(tag)
            targets[tag] = target
            alive.insert(SyncKey(.tag, target))
            if target != tag { moved.append((key, SyncKey(.familyTag, family, target))) }
        }
        for (key, _) in rules {
            if let value = entries[key]!.shown, let renamed = SyncedRules.renamingTags(in: value, current) {
                entries[key] = SyncEntry(value: renamed, stamp: entries[key]!.stamp.next)
            }
        }
        for (key, to) in moved.sorted(by: { $0.key.text < $1.key.text }) {
            let old = entries[key]!
            entries[key] = SyncEntry(value: old.value, isDeleted: true, stamp: old.stamp.next)
            let new = SyncEntry(value: old.value, stamp: old.stamp)
            if entries[to].map({ $0.rank < new.rank }) ?? true { entries[to] = new }
        }
        for key in alive {
            if let entry = entries[key], entry.isDeleted { entries[key] = SyncEntry(value: entry.value, stamp: entry.stamp.next) }
        }
    }

    private func current(_ tag: String) -> String {
        var name = tag, seen: Set = [tag]
        while let entry = entries[SyncKey(.tag, name)], entry.isDeleted, let next = entry.renamedTo {
            guard seen.insert(next).inserted else { return seen.min()! }
            name = next
        }
        return name
    }
}

// MARK: Saving

extension SyncState: Codable {
    private enum CodingKeys: String, CodingKey { case devices, entries }

    private struct Saved: Codable {
        var time: Int64
        var count: Int
        var device: Int
        var value: String
        var isDeleted = false
        var renamedTo: String?

        init(_ entry: SyncEntry, device: Int) {
            (time, count, self.device) = (entry.stamp.time, entry.stamp.count, device)
            (value, isDeleted, renamedTo) = (entry.value, entry.isDeleted, entry.renamedTo)
        }

        init(from decoder: any Decoder) throws {
            var c = try decoder.unkeyedContainer()
            time = try c.decode(Int64.self)
            count = try c.decode(Int.self)
            device = try c.decode(Int.self)
            value = try c.decode(String.self)
            isDeleted = try c.isAtEnd ? false : c.decode(Bool.self)
            renamedTo = try c.isAtEnd ? nil : c.decode(String.self)
        }

        func encode(to encoder: any Encoder) throws {
            var c = encoder.unkeyedContainer()
            try c.encode(time)
            try c.encode(count)
            try c.encode(device)
            try c.encode(value)
            guard isDeleted else { return }
            try c.encode(isDeleted)
            if let renamedTo { try c.encode(renamedTo) }
        }
    }

    // Up to the year 9999: a later time in a file would leave no room for the next edit's stamp.
    private static let times: ClosedRange<Int64> = 0...253_402_300_799_999
    private static let counts = 0...Int(Int32.max)

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let devices = try c.decode([String].self, forKey: .devices)
        for (key, saved) in try c.decode([String: Saved].self, forKey: .entries) {
            guard Self.times.contains(saved.time), Self.counts.contains(saved.count), devices.indices.contains(saved.device) else {
                throw DecodingError.dataCorruptedError(forKey: .entries, in: c, debugDescription: "")
            }
            let stamp = SyncStamp(time: saved.time, count: saved.count, device: devices[saved.device])
            entries[SyncKey(text: key)] = SyncEntry(value: saved.value, isDeleted: saved.isDeleted, renamedTo: saved.renamedTo, stamp: stamp)
        }
    }

    public func encode(to encoder: any Encoder) throws {
        let devices = Set(entries.values.map(\.stamp.device)).sorted()
        let index = Dictionary(uniqueKeysWithValues: devices.enumerated().map { ($1, $0) })
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(devices, forKey: .devices)
        try c.encode(Dictionary(uniqueKeysWithValues: entries.map { ($0.key.text, Saved($0.value, device: index[$0.value.stamp.device]!)) }), forKey: .entries)
    }
}
