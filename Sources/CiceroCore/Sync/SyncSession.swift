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

    public struct Changes: Equatable, Sendable {
        public var changed = 0
        public var removed = 0
        public var total = 0

        public var hasChanges: Bool { changed > 0 }
        public var isLargeDeletion: Bool { removed >= 10 && removed * 4 >= total }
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

    public func changes(in data: UserData) -> Changes {
        let (set, deleted) = differences(from: SyncState.values(of: data))
        return Changes(changed: set.count + deleted.count, removed: deleted.count { $0.kind?.isItem == true }, total: shown.keys.count { $0.kind?.isItem == true })
    }

    @discardableResult
    public mutating func record(_ data: UserData, at date: Date = Date()) -> Bool {
        let values = SyncState.values(of: data)
        let differences = differences(from: values)
        let renames = renamedTags(in: data, values: values)
        tags = data.tags
        guard !differences.set.isEmpty || !differences.deleted.isEmpty else { return false }
        var set = Set(differences.set), deleted = Set(differences.deleted)
        addRelated(to: &set, &deleted, values: values)
        let now = Int64(max(0, date.timeIntervalSince1970 * 1_000))
        if now > time { (time, count) = (now, 0) } else { count += 1 }
        let stamp = SyncStamp(time: time, count: count, device: device)
        for key in set { state.entries[key] = SyncEntry(value: values[key]!, stamp: stamp) }
        for key in SyncState.itemKeys(of: data) where set.contains(key) {
            count += 1
            state.entries[key]!.stamp.count = count
        }
        for key in deleted {
            let renamedTo = key.kind == .tag ? key.parsed.flatMap { renames[$0.parts[0]] } : nil
            state.entries[key] = SyncEntry(value: state.entries[key]?.value ?? shown[key] ?? "", isDeleted: true, renamedTo: renamedTo, stamp: stamp)
        }
        shown = values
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
        guard receive(others) else { return data }
        return apply(to: data, appPath: appPath)
    }

    public mutating func join(_ library: SyncState, data: UserData, keepingOwn: Bool, at date: Date = Date(),
                              appPath: (_ bundleID: String, _ name: String) -> String = SyncSession.usualAppPath) -> UserData {
        state = SyncState()
        receive([library])
        var joined = apply(to: data, appPath: appPath)
        if keepingOwn {
            joined.merge(data, exists: { _ in false })
            record(joined, at: date)
        }
        return joined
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
        return applied
    }
}

extension SyncSession: Codable {
    private enum CodingKeys: String, CodingKey { case version, device, hardware, state, tags, time, count }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        device = try c.decode(String.self, forKey: .device)
        hardware = try c.decodeIfPresent(String.self, forKey: .hardware) ?? ""
        state = try c.decode(SyncState.self, forKey: .state)
        tags = try c.decodeIfPresent([String].self, forKey: .tags) ?? []
        time = try c.decodeIfPresent(Int64.self, forKey: .time) ?? 0
        count = try c.decodeIfPresent(Int.self, forKey: .count) ?? 0
        shown = SyncState.values(of: state.applied(to: UserData(), appPath: Self.usualAppPath))
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(1, forKey: .version)
        try c.encode(device, forKey: .device)
        try c.encode(hardware, forKey: .hardware)
        try c.encode(state, forKey: .state)
        try c.encode(tags, forKey: .tags)
        try c.encode(time, forKey: .time)
        try c.encode(count, forKey: .count)
    }
}
