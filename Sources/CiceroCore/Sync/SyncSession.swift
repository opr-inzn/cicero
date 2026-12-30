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
        public enum Kind: Int, Sendable {
            case rating, note, folder, smart, tag, foundry, classification, coverage
        }

        public struct Value: Equatable, Sendable {
            public let text: String
            public var rules: [SmartRule] = []
            public var matchAll = true
            var ids: [String] = []
        }

        public struct Row: Identifiable, Equatable, Sendable {
            public let id: String
            public let kind: Kind
            public let name: String
            public let local: Value
            public let synced: Value
            public let source: String?
        }

        public fileprivate(set) var rows: [Row] = []
        public var any: Bool { !rows.isEmpty }
        public var ratings: Int { rows.count { $0.kind == .rating } }
        public var notes: Int { rows.count { $0.kind == .note } }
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
        let deleted = removedKeys(from: SyncState.values(of: data), of: data)
        var counts: [String: Int] = [:]
        for key in deleted where !held.contains(key.text) {
            guard let kind = key.kind, kind.isItem || [.setFamily, .setStyle, .familyTag].contains(kind) else { continue }
            counts[kind.rawValue, default: 0] += 1
        }
        return counts
    }

    public func changes(in data: UserData, excluding held: Set<String> = []) -> Changes {
        let values = SyncState.values(of: data)
        let (set, missing) = differences(from: values)
        let gone = removedKeys(missing, from: values, of: data)
        let deleted = held.isEmpty ? gone : gone.filter { !held.contains($0.text) }
        let renamed = missing.count - gone.count
        let total = held.isEmpty ? Array(shown.keys) : shown.keys.filter { !held.contains($0.text) }
        func isMember(_ key: SyncKey) -> Bool { [.setFamily, .setStyle, .familyTag].contains(key.kind) }
        return Changes(changed: set.count + deleted.count + renamed, removed: deleted.count { $0.kind?.isItem == true }, total: total.count { $0.kind?.isItem == true },
                       removedMembers: deleted.count(where: isMember), totalMembers: total.count(where: isMember))
    }

    @discardableResult
    public mutating func record(_ data: UserData, at date: Date = Date(), keepingRemoved: Set<String> = []) -> Bool {
        var values = SyncState.values(of: data)
        for text in keepingRemoved {
            let key = SyncKey(text: text)
            if values[key] == nil { values[key] = shown[key] }
        }
        if !keepingRemoved.isEmpty { keepRules(about: keepingRemoved, in: &values) }
        let differences = differences(from: values)
        let renames = renamedTags(in: data, values: values)
        tags = data.tags
        guard !differences.set.isEmpty || !differences.deleted.isEmpty else { return false }
        var set = Set(differences.set), deleted = Set(differences.deleted)
        addRelated(to: &set, &deleted, values: values)
        // At most the year 5000, and a new millisecond long before the count runs out: a file someone made can hold any time and count.
        let stamp = tick(date)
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

    private func keepRules(about kept: Set<String>, in values: inout [SyncKey: String]) {
        func isKept(_ rule: SmartRule) -> Bool {
            switch rule.field {
            case .tag: kept.contains(SyncKey(.tag, rule.value).text)
            case .set: kept.contains(SyncKey(.setName, rule.value).text) || kept.contains(SyncKey(.smartName, rule.value).text)
            case .classification: kept.contains(SyncKey(.classification, rule.value).text)
            case .characterSet: rule.value.hasPrefix("custom.") && kept.contains(SyncKey(.characterSet, String(rule.value.dropFirst(7))).text)
            default: false
            }
        }
        for (key, value) in values where key.kind == .smartRules {
            guard let before = shown[key], before != value, let synced = SyncedRules(value: before), var now = SyncedRules(value: value) else { continue }
            let left = SmartSet.removing(synced.rules, where: isKept)
            guard left != synced.rules else { continue }
            now.rules = UserData.undone(now.rules, from: synced.rules, to: left)
            values[key] = now.rules == synced.rules && now.matchAll == synced.matchAll ? before : now.value
        }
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
        let before = Set(tags), after = Set(data.tags)
        let explicit = data.tagRenames?.filter { before.contains($0.key) && !after.contains($0.key) && after.contains($0.value) } ?? [:]
        if !explicit.isEmpty { return explicit }
        guard tags.count == data.tags.count, tags != data.tags else { return [:] }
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
        Set(removedKeys(from: SyncState.values(of: data), of: data).map(\.text))
    }

    private func removedKeys(from values: [SyncKey: String], of data: UserData) -> [SyncKey] {
        removedKeys(differences(from: values).deleted, from: values, of: data)
    }

    private func removedKeys(_ deleted: [SyncKey], from values: [SyncKey: String], of data: UserData) -> [SyncKey] {
        guard deleted.contains(where: { $0.kind == .tag }), case let renames = renamedTags(in: data, values: values), !renames.isEmpty else { return deleted }
        return deleted.filter { key in
            guard let (kind, parts) = key.parsed else { return true }
            switch kind {
            case .tag: return renames[parts[0]] == nil
            case .familyTag: return renames[parts[1]].map { values[SyncKey(.familyTag, parts[0], $0)] == nil } ?? true
            default: return true
            }
        }
    }

    mutating func recover(_ data: UserData, keeping: Set<String>, from remote: SyncState, at date: Date, appPath: (String, String) -> String) -> UserData {
        record(data, at: date, keepingRemoved: keeping)
        receive([remote])
        return apply(to: data, appPath: appPath)
    }

    public mutating func join(_ library: SyncState, data: UserData, prefersOwn: Bool, ownRows: Set<Differences.Row.ID> = [], at date: Date = Date(),
                              appPath: (_ bundleID: String, _ name: String) -> String = SyncSession.usualAppPath) -> UserData {
        let prefers = prefersOwn ? { _ in true } : Self.preference(ownRows, joining: library, data: data)
        state = SyncState()
        receive([library])
        let there = apply(to: data, appPath: appPath)
        var joined = there
        Self.mergeForJoin(&joined, data, prefers)
        if !prefersOwn && !ownRows.isEmpty { Self.followFoundries(&joined, data, there, prefers) }
        record(joined, at: date)
        return apply(to: joined, appPath: appPath)
    }

    private static func preference(_ ownRows: Set<Differences.Row.ID>, joining library: SyncState, data: UserData) -> UserData.Preference {
        guard !ownRows.isEmpty else { return { _ in nil } }
        let rows = Set(differences(joining: library, data: data).rows.map(\.id))
        return !rows.isEmpty && rows.isSubset(of: ownRows) ? { _ in true } : { rows.contains($0.text) ? ownRows.contains($0.text) : nil }
    }

    private static func mergeForJoin(_ joined: inout UserData, _ local: UserData, _ prefersOwn: UserData.Preference) {
        let apps = Dictionary(local.sets.map { ($0.id, $0.apps) }, uniquingKeysWith: { first, _ in first })
        for i in joined.sets.indices {
            let id = joined.sets[i].id
            guard let own = apps[id], own.isEmpty || joined.sets[i].apps.isEmpty, prefersOwn(SyncKey(.setName, id.uuidString)) == true else { continue }
            joined.sets[i].apps = own
        }
        joined.merge(local, joining: true, prefersOther: prefersOwn, exists: { _ in false })
    }

    // Two foundries can share one name, so the name alone doesn't say which one's row a font without a row of its own follows.
    private static func followFoundries(_ joined: inout UserData, _ local: UserData, _ there: UserData, _ prefersOwn: UserData.Preference) {
        let raws = Set(local.foundryRenames.keys).union(there.foundryRenames.keys).sorted()
        for (family, here) in local.foundryOverrides where prefersOwn(SyncKey(.foundry, family)) == nil {
            guard let theirs = there.foundryOverrides[family] else { continue }
            if let raw = raws.first(where: { (local.foundryRenames[$0] ?? $0) == here && (there.foundryRenames[$0] ?? $0) == theirs }) {
                joined.foundryOverrides[family] = joined.foundryRenames[raw] ?? raw
            } else if here == theirs {
                joined.foundryOverrides[family] = here
            }
        }
    }

    public static func differences(joining library: SyncState, data: UserData) -> Differences {
        var session = SyncSession(device: "")
        session.receive([library])
        let there = session.apply(to: data, appPath: usualAppPath), own = SyncState.values(of: data), theirs = session.shown
        func joined(_ prefersOwn: Bool) -> JoinPreview {
            var joined = there
            Self.mergeForJoin(&joined, data) { _ in prefersOwn ? true : nil }
            return JoinPreview(joined)
        }
        let synced = joined(false), local = joined(true)
        var items: [SyncKey: Differences.Kind] = [:]
        var sources: [SyncKey: SyncStamp] = [:]
        var linked = Set<SyncKey>()
        for key in Set(local.values.keys).union(synced.values.keys) where local.values[key] != synced.values[key] {
            guard let (kind, parts) = key.parsed else { continue }
            var row = key
            switch kind {
            case .rating: items[key] = .rating
            case .note: items[key] = .note
            case .tag: items[key] = .tag
            case .setName, .setParent, .setApp:
                row = SyncKey(.setName, parts[0])
                items[row] = .folder
                if kind == .setApp { linked.insert(row) }
            case .smartName, .smartParent, .smartRules:
                row = SyncKey(.smartName, parts[0])
                items[row] = .smart
            case .characterSet: items[key] = .coverage
            case .foundryName: items[key] = .foundry
            case .classificationName, .classification: items[key] = .classification
            case .foundry, .familyClassification:
                guard let here = own[key], let there = theirs[key] else { continue }
                let names = kind == .foundry ? data.foundryRenames : data.classificationRenames
                let field: SyncKey.Kind = kind == .foundry ? .foundryName : .classificationName
                if !names.contains(where: { $0.value == here && theirs[SyncKey(field, $0.key)] == there }) {
                    items[key] = kind == .foundry ? .foundry : .classification
                }
            case .order, .setFamily, .setStyle, .familyTag: continue
            }
            if let stamp = session.state.entries[key]?.stamp { sources[row] = max(sources[row] ?? stamp, stamp) }
        }
        if !linked.isEmpty {
            for (key, entry) in session.state.entries where key.kind == .setApp {
                guard let id = key.parsed?.parts[0], case let row = SyncKey(.setName, id), linked.contains(row) else { continue }
                sources[row] = max(sources[row] ?? entry.stamp, entry.stamp)
            }
        }
        var result = Differences()
        for (key, kind) in items.sorted(by: { $0.key.text < $1.key.text }) {
            guard let id = key.parsed?.parts.first else { continue }
            let entry = session.state.entries[key].flatMap { $0.isDeleted ? nil : $0 }
            let source = entry == nil && [.folder, .smart].contains(kind) ? nil : sources[key] ?? entry?.stamp
            let name: String
            switch kind {
            case .folder, .smart: name = local.values[key] ?? synced.values[key] ?? "–"
            case .coverage: name = local.coverage[id]?.name ?? synced.coverage[id]?.name ?? "–"
            default: name = id
            }
            result.rows.append(.init(id: key.text, kind: kind, name: name, local: local.value(key, id), synced: synced.value(key, id), source: source?.device))
        }
        result.rows.sort {
            if $0.kind != $1.kind { return $0.kind.rawValue < $1.kind.rawValue }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
        return result
    }

    private struct JoinPreview {
        let values: [SyncKey: String]
        let smart: [String: SmartSet]
        let coverage: [String: CustomCharacterSet]
        let apps: [String: [LinkedApp]]

        init(_ data: UserData) {
            values = SyncState.values(of: data)
            smart = Dictionary(data.smartSets.map { ($0.id.uuidString, $0) }, uniquingKeysWith: { first, _ in first })
            coverage = Dictionary(data.customCharacterSets.map { ($0.id.uuidString, $0) }, uniquingKeysWith: { first, _ in first })
            apps = Dictionary(data.sets.map { ($0.id.uuidString, $0.apps) }, uniquingKeysWith: { first, _ in first })
        }

        func folderPath(_ id: String, smart: Bool = false, ids: inout [String]) -> String? {
            ids.append(id)
            guard let name = values[SyncKey(smart ? .smartName : .setName, id)] else { return nil }
            var names = [name], seen: Set<String> = [id]
            var parent = values[SyncKey(smart ? .smartParent : .setParent, id)]
            while let next = parent, seen.insert(next).inserted, let name = values[SyncKey(.setName, next)] {
                names.append(name)
                ids.append(next)
                parent = values[SyncKey(.setParent, next)]
            }
            return names.reversed().joined(separator: " › ")
        }

        func value(_ key: SyncKey, _ id: String) -> Differences.Value {
            guard let text = values[key] else { return .init(text: key.kind == .classificationName ? Classification.localizedName(id) : "") }
            switch key.kind {
            case .setName, .smartName:
                var ids: [String] = []
                let path = folderPath(id, smart: key.kind == .smartName, ids: &ids) ?? text
                guard key.kind == .smartName, var set = smart[id] else {
                    let apps = apps[id] ?? []
                    return .init(text: ([path] + apps.map(\.name)).joined(separator: " · "), ids: ids + apps.map(\.bundleID))
                }
                set.updateRules { rule in
                    if rule.field == .set { rule.value = folderPath(rule.value, ids: &ids) ?? "–" }
                    if rule.field == .characterSet, rule.value.hasPrefix("custom.") {
                        ids.append(rule.value)
                        rule.value = coverage[String(rule.value.dropFirst(7))]?.name ?? "–"
                    }
                }
                return .init(text: path, rules: set.rules, matchAll: set.matchAll, ids: ids)
            case .characterSet:
                guard let set = coverage[id] else { return .init(text: "") }
                return .init(text: set.name + " · " + set.characters)
            case .classification: return .init(text: id)
            default: return .init(text: text)
            }
        }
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

    mutating func receiveLater(_ other: SyncState) {
        if receive([other]) { needsApply = true }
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

public struct FontDecisions: Equatable, Sendable {
    public var choices = [String: String]()
    public var origins = [String: String]()
    public init() {}
}

extension SyncState {
    var fontDecisions: FontDecisions {
        var result = FontDecisions()
        for (key, entry) in entries where !entry.isDeleted {
            if key.text.hasPrefix("fontChoice/") { result.choices[String(key.text.dropFirst(11))] = entry.value }
            if key.text.hasPrefix("fontOrigin/") { result.origins[String(key.text.dropFirst(11))] = entry.value }
        }
        return result
    }
}

extension SyncSession {
    private mutating func tick(_ date: Date) -> SyncStamp {
        let stamp = activeClock.reserving(at: date)
        (time, count) = (stamp.time, stamp.count)
        return stamp
    }

    mutating func choose(_ answers: [String: String], at date: Date, origins: Set<String> = []) {
        var edits = SyncState()
        let stamp = tick(date)
        for (key, answer) in answers {
            let field = SyncKey(text: "fontChoice/" + key)
            edits.entries[field] = SyncEntry(value: answer, stamp: stamp)
        }
        for hash in origins {
            let key = SyncKey(text: "fontOrigin/" + hash)
            if state.entries[key] == nil { edits.entries[key] = SyncEntry(value: device, stamp: stamp) }
        }
        state.merge(edits)
    }
}

extension SyncSession {
    mutating func removeMac(_ device: String) {
        let stamp = tick(Date())
        state.entries[SyncKey(text: "removed/" + device)] = SyncEntry(value: "1", stamp: stamp)
    }

    var activeClock: SyncStamp { SyncStamp(time: time, count: count, device: device) }

    func accepts(_ click: ActiveClick) -> Bool {
        guard let stamp = click.stamp else { return true }
        return stamp.device == device && click.styles.allSatisfy {
            guard let entry = state.entries[SyncKey(text: "active/" + $0)] else { return true }
            return entry.stamp <= stamp
        }
    }

    mutating func setActive(_ values: [String: Bool], at date: Date, stamp reserved: SyncStamp? = nil) {
        let stamp = reserved ?? tick(date)
        guard stamp.device == device else { return }
        if activeClock < stamp { (time, count) = (stamp.time, stamp.count) }
        for (style, on) in values {
            let key = SyncKey(text: "active/" + style)
            if let prior = state.entries[key], prior.stamp >= stamp { continue }
            state.entries[key] = SyncEntry(value: on ? "1" : "0", stamp: stamp)
        }
    }
}

extension SyncSession {
    mutating func leave() {
        device = UUID().uuidString
        state.entries = state.entries.filter { $0.key.kind != nil }
    }

    mutating func acceptRemovals(_ accepted: [String: SyncEntry]) -> Bool {
        let previous = state
        state.setRemovals(accepted)
        return state.entries != previous.entries
    }
}
