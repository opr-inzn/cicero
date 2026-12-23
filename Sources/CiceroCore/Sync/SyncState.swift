import Foundation

public struct SyncStamp: Codable, Comparable, Hashable, Sendable {
    public var time: Int64
    public var count: Int
    public var device: String

    public static func < (a: SyncStamp, b: SyncStamp) -> Bool {
        (a.time, a.count, a.device) < (b.time, b.count, b.device)
    }
}

public struct SyncEntry: Codable, Equatable, Sendable {
    // Kept when deleted: a folder that comes back because another Mac added a font to it needs its name.
    public var value: String
    public var isDeleted = false
    public var renamedTo: String?
    public var stamp: SyncStamp

    var rank: (SyncStamp, Int, String) { (stamp, isDeleted ? 1 : 0, value) }

    init(value: String, isDeleted: Bool = false, renamedTo: String? = nil, stamp: SyncStamp) {
        self.value = value
        self.isDeleted = isDeleted
        self.renamedTo = renamedTo
        self.stamp = stamp
    }

    public init(from decoder: any Decoder) throws {
        var c = try decoder.unkeyedContainer()
        stamp = SyncStamp(time: try c.decode(Int64.self), count: try c.decode(Int.self), device: try c.decode(String.self))
        value = try c.decode(String.self)
        isDeleted = try c.decodeIfPresent(Bool.self) ?? false
        renamedTo = c.isAtEnd ? nil : try c.decodeIfPresent(String.self)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.unkeyedContainer()
        try c.encode(stamp.time)
        try c.encode(stamp.count)
        try c.encode(stamp.device)
        try c.encode(value)
        guard isDeleted else { return }
        try c.encode(isDeleted)
        if let renamedTo { try c.encode(renamedTo) }
    }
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
    }

    let text: String

    init(text: String) { self.text = text }

    init(_ kind: Kind, _ parts: String...) {
        text = ([kind.rawValue] + parts.map(Self.escaped)).joined(separator: "/")
    }

    var kind: Kind? { Kind(rawValue: String(text.prefix { $0 != "/" })) }

    var parts: [String] {
        text.utf8.split(separator: UInt8(ascii: "/"), omittingEmptySubsequences: false).dropFirst().map { part in
            let part = String(part)!
            return part.utf8.contains(UInt8(ascii: "%")) ? part.replacing("%2F", with: "/").replacing("%25", with: "%") : part
        }
    }

    private static func escaped(_ part: String) -> String {
        guard part.utf8.contains(where: { $0 == UInt8(ascii: "/") || $0 == UInt8(ascii: "%") }) else { return part }
        return part.replacing("%", with: "%25").replacing("/", with: "%2F")
    }
}

public struct SyncState: Equatable, Sendable {
    public internal(set) var entries: [SyncKey: SyncEntry] = [:]

    public init() {}

    public var isEmpty: Bool { entries.isEmpty }
    var latest: SyncStamp? { entries.values.lazy.map(\.stamp).max() }

    public mutating func merge(_ other: SyncState) {
        entries.merge(other.entries) { own, theirs in own.rank < theirs.rank ? theirs : own }
    }
}

extension SyncState: Codable {
    public init(from decoder: any Decoder) throws {
        let saved = try decoder.singleValueContainer().decode([String: SyncEntry].self)
        entries = Dictionary(uniqueKeysWithValues: saved.map { (SyncKey(text: $0.key), $0.value) })
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(Dictionary(uniqueKeysWithValues: entries.map { ($0.key.text, $0.value) }))
    }
}
