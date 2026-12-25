import Foundation

public struct SyncStamp: Comparable, Hashable, Sendable {
    public var time: Int64
    public var count: Int
    public var device: String
    // Raised by what follows from this change on any Mac, like a tag renamed in a rule. Never enough to beat the device's next change.
    public var step = 0

    public static func < (a: SyncStamp, b: SyncStamp) -> Bool {
        (a.time, a.count, a.device, a.step) < (b.time, b.count, b.device, b.step)
    }

    var next: SyncStamp { SyncStamp(time: time, count: count, device: device, step: min(step + 1, 1 << 30)) }
}

enum SyncField: Codable, Equatable, Sendable {
    case null, boolean(Bool), number(Decimal), string(String), array([Self]), object([String: Self])

    init(from decoder: any Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let value = try? c.decode(Bool.self) { self = .boolean(value) }
        else if let value = try? c.decode(String.self) { self = .string(value) }
        else if let value = try? c.decode(Decimal.self) { self = .number(value) }
        else if let value = try? c.decode([Self].self) { self = .array(value) }
        else { self = .object(try c.decode([String: Self].self)) }
    }

    func encode(to encoder: any Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .boolean(let value): try c.encode(value)
        case .number(let value): try c.encode(value)
        case .string(let value): try c.encode(value)
        case .array(let value): try c.encode(value)
        case .object(let value): try c.encode(value)
        }
    }
}

public struct SyncEntry: Equatable, Sendable {
    // Kept when deleted: a folder that comes back because another Mac added a font to it needs its name.
    public var value: String
    public var isDeleted = false
    public var renamedTo: String?
    public var stamp: SyncStamp
    var extra: [SyncField] = []

    var rank: (SyncStamp, Int, String, String) { (stamp, isDeleted ? 1 : 0, value, renamedTo ?? "") }

    var shown: String? { isDeleted ? nil : value }
}

public struct SyncKey: Hashable, Sendable {
    enum Kind: String, CaseIterable {
        case setName, setParent, setFamily, setStyle, setApp
        case smartName, smartParent, smartRules
        case tag, familyTag, fontOrigin, fontChoice
        case rating, note, foundry, foundryName
        case classification, familyClassification, classificationName
        case characterSet, order

        var isItem: Bool {
            switch self {
            case .setName, .smartName, .tag, .rating, .note, .classification, .characterSet: true
            default: false
            }
        }

        // Nothing else is needed to bring a thing back, so a deleted note's text doesn't stay in the files.
        var keepsValue: Bool {
            switch self {
            case .setName, .smartName, .smartRules, .tag: true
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
        guard parts.allSatisfy({ !$0.isEmpty }), ([kind.rawValue] + parts.map(Self.escaped)).joined(separator: "/") == text,
              !kind.hasID || UUID(uuidString: parts[0])?.uuidString == parts[0] else { return nil }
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
    var shown: [SyncKey: String] { entries.filter { !$0.value.isDeleted && $0.key.parsed != nil }.mapValues(\.value) }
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
        var needed = Set<SyncKey>(), tagged: [(key: SyncKey, family: String, tag: String)] = []
        for (key, entry) in entries where !entry.isDeleted {
            guard let (kind, parts) = key.parsed else { continue }
            switch kind {
            case .setFamily, .setStyle, .setApp: needed.insert(SyncKey(.setName, parts[0]))
            case .smartName: needed.insert(SyncKey(.smartRules, parts[0]))
            case .smartRules: needed.insert(SyncKey(.smartName, parts[0]))
            case .familyClassification: if !entry.value.isEmpty { needed.insert(SyncKey(.classification, entry.value)) }
            case .familyTag: tagged.append((key, parts[0], parts[1]))
            default: break
            }
        }
        bringBack(needed)

        var targets: [String: String] = [:]
        for tag in Set(tagged.map(\.tag)) { targets[tag] = current(tag) }
        var used = Set<SyncKey>()
        for (key, family, tag) in tagged.sorted(by: { $0.key.text < $1.key.text }) {
            let target = targets[tag]!, to = SyncKey(.familyTag, family, target)
            if target != tag {
                let old = entries[key]!
                entries[key] = SyncEntry(value: "", isDeleted: true, stamp: old.stamp.next)
                let new = SyncEntry(value: old.value, stamp: old.stamp)
                if entries[to].map({ $0.rank < new.rank }) ?? true { entries[to] = new }
            }
            if entries[to]?.isDeleted == false { used.insert(SyncKey(.tag, target)) }
        }
        bringBack(used)

        for (key, entry) in entries where !entry.isDeleted && key.kind == .smartRules && key.parsed != nil {
            if let renamed = SyncedRules.renamingTags(in: entry.value, current) { entries[key] = SyncEntry(value: renamed, stamp: entry.stamp.next) }
        }
    }

    private mutating func bringBack(_ keys: Set<SyncKey>) {
        for key in keys {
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
        var step: Int
        var value: String
        var isDeleted = false
        var renamedTo: String?

        var extra: [SyncField] = []

        init(_ entry: SyncEntry, device: Int) {
            extra = entry.extra
            (time, count, self.device, step) = (entry.stamp.time, entry.stamp.count, device, entry.stamp.step)
            (value, isDeleted, renamedTo) = (entry.value, entry.isDeleted, entry.renamedTo)
        }

        init(from decoder: any Decoder) throws {
            var c = try decoder.unkeyedContainer()
            time = try c.decode(Int64.self)
            count = try c.decode(Int.self)
            device = try c.decode(Int.self)
            step = try c.decode(Int.self)
            value = try c.decode(String.self)
            isDeleted = try c.isAtEnd ? false : c.decode(Bool.self)
            renamedTo = try c.isAtEnd ? nil : c.decodeIfPresent(String.self)
            while !c.isAtEnd { extra.append(try c.decode(SyncField.self)) }
            guard renamedTo == nil || isDeleted && renamedTo != "" else {
                throw DecodingError.dataCorruptedError(in: c, debugDescription: "")
            }
        }

        func encode(to encoder: any Encoder) throws {
            var c = encoder.unkeyedContainer()
            try c.encode(time)
            try c.encode(count)
            try c.encode(device)
            try c.encode(step)
            try c.encode(value)
            guard isDeleted || !extra.isEmpty else { return }
            try c.encode(isDeleted)
            if renamedTo != nil || !extra.isEmpty { try c.encode(renamedTo) }
            for field in extra { try c.encode(field) }
        }
    }

    static let times: ClosedRange<Int64> = 0...253_402_300_799_999
    private static let counts = 0...Int(Int32.max)

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let devices = try c.decode([String].self, forKey: .devices)
        for (key, saved) in try c.decode([String: Saved].self, forKey: .entries) {
            guard Self.times.contains(saved.time), Self.counts.contains(saved.count), (0...(1 << 30)).contains(saved.step), devices.indices.contains(saved.device) else {
                throw DecodingError.dataCorruptedError(forKey: .entries, in: c, debugDescription: "")
            }
            let stamp = SyncStamp(time: saved.time, count: saved.count, device: devices[saved.device], step: saved.step)
            entries[SyncKey(text: key)] = SyncEntry(value: saved.value, isDeleted: saved.isDeleted, renamedTo: saved.renamedTo, stamp: stamp, extra: saved.extra)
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
