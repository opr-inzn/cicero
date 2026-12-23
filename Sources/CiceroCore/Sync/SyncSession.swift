import Foundation

public struct SyncSession: Sendable {
    public private(set) var device: String
    public private(set) var hardware: String
    public private(set) var state = SyncState()
    // What this Mac's library held last. Not the same as the state: repairs, like a circle of folders cut open, show but are no edits, or they'd beat an edit made on another Mac.
    private var shown: [SyncKey: String] = [:]
    private var tags: [String] = []
    private var time: Int64 = 0
    private var count = 0
    // A change here can end a repair, and what it hid has to show here too.
    private var needsApply = false

    public struct Changes: Equatable, Sendable {
        public var changed = 0
        public var removed = 0
        public var total = 0
        public var removedMembers = 0
        public var totalMembers = 0

        public var hasChanges: Bool { changed > 0 }
        public var isLargeDeletion: Bool {
            removed >= 10 && removed * 4 >= total || removedMembers >= 100 && removedMembers * 4 >= totalMembers
        }
    }

    public struct Differences: Equatable, Sendable {
        public var ratings = 0
        public var notes = 0
        public var others = 0

        public var any: Bool { ratings + notes + others > 0 }
    }

    public init(device: String = UUID().uuidString, hardware: String = "") {
        self.device = device
        self.hardware = hardware
    }

    // Migration Assistant copies this file to a new Mac: two Macs of one name would write over each other's file.
    public mutating func checkHardware(_ current: String) -> Bool {
        guard hardware != current else { return false }
        hardware = current
        device = UUID().uuidString
        return true
    }

    // MARK: This Mac's changes

    private func differences(from values: [SyncKey: String]) -> (set: [SyncKey], deleted: [SyncKey]) {
        (values.filter { shown[$0.key] != $0.value }.map(\.key), shown.keys.filter { values[$0] == nil })
    }

    func removals(in data: UserData, excluding held: Set<String> = []) -> [String: Int] {
        let deleted = differences(from: SyncState.values(of: data)).deleted
        var counts: [String: Int] = [:]
        for key in deleted where !held.contains(key.text) {
            guard let kind = key.kind, kind.isItem || [.setFamily, .setStyle, .familyTag].contains(kind) else { continue }
            counts[kind.rawValue, default: 0] += 1
        }
        return counts
    }

    public func changes(in data: UserData, excluding held: Set<String> = []) -> Changes {
        let (set, missing) = differences(from: SyncState.values(of: data))
        let deleted = held.isEmpty ? missing : missing.filter { !held.contains($0.text) }
        let total = held.isEmpty ? Array(shown.keys) : shown.keys.filter { !held.contains($0.text) }
        func isMember(_ key: SyncKey) -> Bool { [.setFamily, .setStyle, .familyTag].contains(key.kind) }
        return Changes(changed: set.count + deleted.count, removed: deleted.count { $0.kind?.isItem == true }, total: total.count { $0.kind?.isItem == true },
                       removedMembers: deleted.count(where: isMember), totalMembers: total.count(where: isMember))
    }

    @discardableResult
    public mutating func record(_ data: UserData, at date: Date = Date(), keepingRemoved: Set<String> = []) -> Bool {
        var values = SyncState.values(of: data)
        for text in keepingRemoved {
            let key = SyncKey(text: text)
            if values[key] == nil { values[key] = shown[key] }
        }
        let differences = differences(from: values)
        let renames = renamedTags(in: data, values: values)
        tags = data.tags
        guard !differences.set.isEmpty || !differences.deleted.isEmpty else { return false }
        var set = Set(differences.set), deleted = Set(differences.deleted)
        addRelated(to: &set, &deleted, values: values)
        // At most the year 5000, and a new millisecond long before the count runs out: a file someone made can hold any time and count.
        let now = Int64(min(max(0, date.timeIntervalSince1970 * 1_000), Double(SyncFile.latestTime)))
        if now > time {
            (time, count) = (now, 0)
        } else if count < 1 << 30 {
            count += 1
        } else {
            (time, count) = (time + 1, 0)
        }
        let stamp = SyncStamp(time: time, count: count, device: device)
        for key in set { state.entries[key] = SyncEntry(value: values[key]!, stamp: stamp) }
        for key in SyncState.itemKeys(of: data) where set.contains(key) {
            count += 1
            state.entries[key]!.stamp.count = count
        }
        for key in deleted {
            let renamedTo = key.kind == .tag ? key.parsed.flatMap { renames[$0.parts[0]] } : nil
            let value = key.kind?.keepsValue == true ? state.entries[key]?.value ?? shown[key] ?? "" : ""
            state.entries[key] = SyncEntry(value: value, isDeleted: true, renamedTo: renamedTo, stamp: stamp)
        }
        shown = values
        needsApply = true
        return true
    }

    // A folder that's renamed, moved or deleted takes along what a repair hides of it, or that would show again.
    private func addRelated(to set: inout Set<SyncKey>, _ deleted: inout Set<SyncKey>, values: [SyncKey: String]) {
        for key in set.union(deleted) {
            guard let (kind, parts) = key.parsed else { continue }
            let pair: [SyncKey.Kind] = switch kind {
            case .setName, .setParent: [.setName, .setParent]
            case .smartName, .smartParent: [.smartName, .smartParent]
            default: []
            }
            for other in pair.map({ SyncKey($0, parts[0]) }) where state.entries[other]?.shown != values[other] {
                if values[other] != nil { set.insert(other) } else { deleted.insert(other) }
            }
        }
        let folders = Set(deleted.compactMap { key in key.kind == .setName ? key.parsed?.parts[0] : nil })
        let families = Set(deleted.compactMap { key in key.kind == .setFamily ? key.parsed?.parts : nil })
        guard !folders.isEmpty || !families.isEmpty else { return }
        for (key, entry) in state.entries where !entry.isDeleted && values[key] == nil {
            guard let (kind, parts) = key.parsed else { continue }
            switch kind {
            case .setParent, .setFamily, .setApp: if folders.contains(parts[0]) { deleted.insert(key) }
            case .setStyle: if folders.contains(parts[0]) || families.contains(Array(parts.prefix(2))) { deleted.insert(key) }
            default: break
            }
        }
    }

    private func renamedTags(in data: UserData, values: [SyncKey: String]) -> [String: String] {
        guard tags.count == data.tags.count, tags != data.tags else { return [:] }
        let before = Set(tags), after = Set(data.tags)
        let pairs = zip(tags, data.tags).filter { $0 != $1 && !after.contains($0) && !before.contains($1) }
        guard !pairs.isEmpty else { return [:] }
        var families: [String: Set<String>] = [:]
        for key in shown.keys where key.kind == .familyTag {
            guard let parts = key.parsed?.parts else { continue }
            families[parts[1], default: []].insert(parts[0])
        }
        // Never a tag no font has: one deleted and another made in its place look the same.
        return Dictionary(pairs.filter { old, new in
            guard let families = families[old] else { return false }
            return shown[SyncKey(.tag, old)] == values[SyncKey(.tag, new)] && families == data.families(tagged: new)
        }, uniquingKeysWith: { first, _ in first })
    }

    // MARK: Other Macs' changes

    public static func usualAppPath(bundleID: String, name: String) -> String { "/Applications/\(name).app" }

    // The library is saved to the disk before the session: the other way round, a stop in between makes what just arrived look deleted here.
    public mutating func sync(_ data: UserData, with others: [SyncState], at date: Date = Date(),
                              appPath: (_ bundleID: String, _ name: String) -> String = SyncSession.usualAppPath) -> UserData {
        record(data, at: date)
        guard receive(others) || needsApply else { return data }
        return apply(to: data, appPath: appPath)
    }

    func removedKeys(in data: UserData) -> Set<String> {
        Set(differences(from: SyncState.values(of: data)).deleted.map(\.text))
    }

    mutating func recover(_ data: UserData, keeping: Set<String>, from remote: SyncState, at date: Date, appPath: (String, String) -> String) -> UserData {
        record(data, at: date, keepingRemoved: keeping)
        receive([remote])
        return apply(to: data, appPath: appPath)
    }

    public mutating func join(_ library: SyncState, data: UserData, prefersOwn: Bool, at date: Date = Date(),
                              appPath: (_ bundleID: String, _ name: String) -> String = SyncSession.usualAppPath) -> UserData {
        state = SyncState()
        receive([library])
        var joined = apply(to: data, appPath: appPath)
        Self.mergeForJoin(&joined, data, prefersOwn)
        record(joined, at: date)
        return apply(to: joined, appPath: appPath)
    }

    private static func mergeForJoin(_ joined: inout UserData, _ local: UserData, _ prefersOwn: Bool) {
        if prefersOwn {
            let apps = Dictionary(local.sets.map { ($0.id, $0.apps) }, uniquingKeysWith: { first, _ in first })
            for i in joined.sets.indices where joined.sets[i].apps.isEmpty {
                joined.sets[i].apps = apps[joined.sets[i].id] ?? []
            }
        }
        joined.merge(local, prefersOther: prefersOwn, exists: { _ in false })
    }

    public static func differences(joining library: SyncState, data: UserData) -> Differences {
        var session = SyncSession(device: "")
        session.receive([library])
        let there = session.apply(to: data, appPath: usualAppPath), own = SyncState.values(of: data), theirs = session.shown
        func joined(_ prefersOwn: Bool) -> [SyncKey: String] {
            var joined = there
            Self.mergeForJoin(&joined, data, prefersOwn)
            return SyncState.values(of: joined)
        }
        let first = joined(false), second = joined(true)
        var differences = Differences(), others = Set<SyncKey>()
        for key in Set(first.keys).union(second.keys) where first[key] != second[key] {
            guard let (kind, parts) = key.parsed else { continue }
            switch kind {
            case .rating: differences.ratings += 1
            case .note: differences.notes += 1
            case .setName, .setParent: others.insert(SyncKey(.setName, parts[0]))
            case .smartName, .smartParent, .smartRules: others.insert(SyncKey(.smartName, parts[0]))
            case .foundry, .familyClassification:
                guard let here = own[key], let there = theirs[key] else { continue }
                let names = kind == .foundry ? data.foundryRenames : data.classificationRenames
                let field: SyncKey.Kind = kind == .foundry ? .foundryName : .classificationName
                if !names.contains(where: { $0.value == here && theirs[SyncKey(field, $0.key)] == there }) { others.insert(key) }
            case .order: break
            default: others.insert(key)
            }
        }
        differences.others = others.count
        return differences
    }

    @discardableResult
    private mutating func receive(_ others: [SyncState]) -> Bool {
        var changed = false
        for other in others where state.merge(other) { changed = true }
        guard changed else { return false }
        state.settle()
        if let latest = state.latest, (latest.time, latest.count) > (time, count) { (time, count) = (latest.time, latest.count) }
        return true
    }

    private mutating func apply(to data: UserData, appPath: (_ bundleID: String, _ name: String) -> String) -> UserData {
        let applied = state.applied(to: data, appPath: appPath)
        shown = SyncState.values(of: applied)
        tags = applied.tags
        needsApply = false
        return applied
    }
}

extension SyncSession: Codable {
    static let version = 1

    private enum CodingKeys: String, CodingKey { case version, device, hardware, state, repairs, tags, time, count, needsApply }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guard try c.decode(Int.self, forKey: .version) <= Self.version else {
            throw DecodingError.dataCorruptedError(forKey: .version, in: c, debugDescription: "")
        }
        device = try c.decode(String.self, forKey: .device)
        hardware = try c.decode(String.self, forKey: .hardware)
        state = try c.decode(SyncState.self, forKey: .state)
        tags = try c.decode([String].self, forKey: .tags)
        time = try c.decode(Int64.self, forKey: .time)
        count = try c.decode(Int.self, forKey: .count)
        needsApply = try c.decode(Bool.self, forKey: .needsApply)
        shown = state.shown
        // Saved, not worked out again: a later version may repair differently, and its repairs would look like edits.
        for (key, value) in try c.decode([String: String?].self, forKey: .repairs) { shown[SyncKey(text: key)] = value }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(Self.version, forKey: .version)
        try c.encode(device, forKey: .device)
        try c.encode(hardware, forKey: .hardware)
        try c.encode(state, forKey: .state)
        let plain = state.shown
        var repairs: [String: String?] = [:]
        for (key, value) in shown where plain[key] != value { repairs[key.text] = value }
        for key in plain.keys where shown[key] == nil { repairs.updateValue(nil, forKey: key.text) }
        try c.encode(repairs, forKey: .repairs)
        try c.encode(tags, forKey: .tags)
        try c.encode(time, forKey: .time)
        try c.encode(count, forKey: .count)
        try c.encode(needsApply, forKey: .needsApply)
    }
}
