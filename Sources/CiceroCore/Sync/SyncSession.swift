import Foundation

public struct SyncSession: Codable, Sendable {
    public private(set) var device: String
    public private(set) var hardware: String
    public private(set) var state = SyncState()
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

    private func differences(from values: [SyncKey: String]) -> (set: [(SyncKey, String)], deleted: [SyncKey]) {
        let set = values.filter { key, value in
            guard let entry = state.entries[key] else { return true }
            return entry.isDeleted || entry.value != value
        }
        let deleted = state.entries.filter { !$0.value.isDeleted && values[$0.key] == nil && $0.key.kind != nil }.map(\.key)
        return (set.map { ($0.key, $0.value) }, deleted)
    }

    public func changes(in data: UserData) -> Changes {
        let (set, deleted) = differences(from: SyncState.values(of: data))
        return Changes(changed: set.count + deleted.count, removed: deleted.count { $0.kind?.isItem == true },
                       total: state.entries.count { !$0.value.isDeleted && $0.key.kind?.isItem == true })
    }

    @discardableResult
    public mutating func record(_ data: UserData, at date: Date = Date()) -> Bool {
        let values = SyncState.values(of: data)
        let (set, deleted) = differences(from: values)
        let renames = renamedTags(in: data, values: values)
        tags = data.tags
        guard !set.isEmpty || !deleted.isEmpty else { return false }
        let now = Int64(max(0, date.timeIntervalSince1970 * 1_000))
        if now > time { (time, count) = (now, 0) } else { count += 1 }
        let stamp = SyncStamp(time: time, count: count, device: device)
        for (key, value) in set { state.entries[key] = SyncEntry(value: value, stamp: stamp) }
        let new = Set(set.map(\.0))
        for key in SyncState.itemKeys(of: data) where new.contains(key) {
            count += 1
            state.entries[key]!.stamp.count = count
        }
        for key in deleted {
            let renamedTo = key.kind == .tag ? key.parts.first.flatMap { renames[$0] } : nil
            state.entries[key] = SyncEntry(value: state.entries[key]!.value, isDeleted: true, renamedTo: renamedTo, stamp: stamp)
        }
        return true
    }

    private func renamedTags(in data: UserData, values: [SyncKey: String]) -> [String: String] {
        guard tags.count == data.tags.count else { return [:] }
        let before = Set(tags), after = Set(data.tags)
        let pairs = zip(tags, data.tags).filter { $0 != $1 && !after.contains($0) && !before.contains($1) }
        guard !pairs.isEmpty else { return [:] }
        var families: [String: Set<String>] = [:]
        for (key, entry) in state.entries where key.kind == .familyTag && !entry.isDeleted {
            let parts = key.parts
            guard parts.count == 2 else { continue }
            families[parts[1], default: []].insert(parts[0])
        }
        return Dictionary(pairs.filter { old, new in
            state.entries[SyncKey(.tag, old)]?.value == values[SyncKey(.tag, new)] && families[old] ?? [] == data.families(tagged: new)
        }, uniquingKeysWith: { first, _ in first })
    }

    // MARK: Other Macs' changes

    public mutating func receive(_ other: SyncState) {
        state.merge(other)
        guard let latest = other.latest, (latest.time, latest.count) > (time, count) else { return }
        (time, count) = (latest.time, latest.count)
    }

    public static func usualAppPath(bundleID: String, name: String) -> String { "/Applications/\(name).app" }

    // Only after `record` of the same data: what isn't recorded yet is taken for old and lost.
    public mutating func apply(to data: UserData, at date: Date = Date(),
                               appPath: (_ bundleID: String, _ name: String) -> String = SyncSession.usualAppPath) -> UserData {
        let applied = state.applied(to: data, appPath: appPath)
        record(applied, at: date)
        return applied
    }

    public mutating func join(_ library: SyncState, data: UserData, keepingOwn: Bool, at date: Date = Date(),
                              appPath: (_ bundleID: String, _ name: String) -> String = SyncSession.usualAppPath) -> UserData {
        state = SyncState()
        receive(library)
        var joined = state.applied(to: data, appPath: appPath)
        tags = joined.tags
        if keepingOwn { joined.merge(data, exists: { _ in false }) }
        record(joined, at: date)
        return joined
    }
}
