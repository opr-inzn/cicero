import Foundation

private struct SyncedRules: Codable {
    var matchAll: Bool
    var rules: [SmartRule]
}

private func json(_ value: some Encodable) -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    return (try? encoder.encode(value)).map { String(decoding: $0, as: UTF8.self) } ?? ""
}

private func decoded<T: Decodable>(_ type: T.Type, _ text: String) -> T? {
    try? JSONDecoder().decode(type, from: Data(text.utf8))
}

extension SyncState {
    static func syncs(order list: String) -> Bool {
        list == "sets" || list.hasPrefix("sets.") || list == "tags" || list == "classifications"
    }

    public static func values(of data: UserData) -> [SyncKey: String] {
        var values: [SyncKey: String] = [:]
        for set in data.sets {
            let id = set.id.uuidString
            values[SyncKey(.setName, id)] = set.name
            if let parent = set.parentID { values[SyncKey(.setParent, id)] = parent.uuidString }
            for family in set.families { values[SyncKey(.setFamily, id, family)] = "" }
            for (family, styles) in set.styles { for style in styles { values[SyncKey(.setStyle, id, family, style)] = "" } }
            for app in set.apps { values[SyncKey(.setApp, id, app.bundleID)] = app.name }
        }
        for smart in data.smartSets {
            let id = smart.id.uuidString
            values[SyncKey(.smartName, id)] = smart.name
            if let parent = smart.parentID { values[SyncKey(.smartParent, id)] = parent.uuidString }
            values[SyncKey(.smartRules, id)] = json(SyncedRules(matchAll: smart.matchAll, rules: smart.rules))
        }
        for tag in data.tags { values[SyncKey(.tag, tag)] = data.tagColors[tag]?.rawValue ?? "" }
        let tags = Set(data.tags)
        for (family, names) in data.familyTags { for name in names where tags.contains(name) { values[SyncKey(.familyTag, family, name)] = "" } }
        for (family, rating) in data.familyRatings { values[SyncKey(.rating, family)] = String(rating) }
        for (family, note) in data.familyNotes { values[SyncKey(.note, family)] = note }
        for (family, name) in data.foundryOverrides { values[SyncKey(.foundry, family)] = name }
        for (raw, name) in data.foundryRenames { values[SyncKey(.foundryName, raw)] = name }
        for name in data.classifications { values[SyncKey(.classification, name)] = "" }
        for (family, name) in data.classificationOverrides { values[SyncKey(.familyClassification, family)] = name }
        for (raw, name) in data.classificationRenames { values[SyncKey(.classificationName, raw)] = name }
        for set in data.customCharacterSets { values[SyncKey(.characterSet, set.id.uuidString)] = json([set.name, set.characters]) }
        for (list, keys) in data.sidebar.order where syncs(order: list) && !keys.isEmpty { values[SyncKey(.order, list)] = json(keys) }
        return values
    }

    static func itemKeys(of data: UserData) -> [SyncKey] {
        data.sets.map { SyncKey(.setName, $0.id.uuidString) } + data.smartSets.map { SyncKey(.smartName, $0.id.uuidString) }
            + data.tags.map { SyncKey(.tag, $0) } + data.classifications.map { SyncKey(.classification, $0) }
            + data.customCharacterSets.map { SyncKey(.characterSet, $0.id.uuidString) }
    }

    func applied(to data: UserData, appPath: (_ bundleID: String, _ name: String) -> String) -> UserData {
        var data = data
        var names: [UUID: String] = [:], formerNames: [UUID: String] = [:], parents: [UUID: UUID] = [:]
        var families: [UUID: Set<String>] = [:], styles: [UUID: [String: Set<String>]] = [:], apps: [UUID: [String: String]] = [:]
        var smartNames: [UUID: String] = [:], formerSmartNames: [UUID: String] = [:], smartParents: [UUID: UUID] = [:]
        var smartRules: [UUID: SyncedRules] = [:], formerSmartRules: [UUID: SyncedRules] = [:]
        var tags: [String: String] = [:], tagged: [String: Set<String>] = [:]
        var ratings: [String: Int] = [:], notes: [String: String] = [:], foundries: [String: String] = [:], foundryNames: [String: String] = [:]
        var classifications = Set<String>(), classified: [String: String] = [:], classificationNames: [String: String] = [:]
        var characterSets: [UUID: [String]] = [:], order: [String: [String]] = [:]

        for (key, entry) in entries {
            guard let kind = key.kind else { continue }
            let parts = key.parts
            guard let first = parts.first else { continue }
            let id = UUID(uuidString: first)
            if entry.isDeleted {
                switch kind {
                case .setName: if let id { formerNames[id] = entry.value }
                case .smartName: if let id { formerSmartNames[id] = entry.value }
                case .smartRules: if let id { formerSmartRules[id] = decoded(SyncedRules.self, entry.value) }
                default: break
                }
                continue
            }
            switch kind {
            case .setName: if let id { names[id] = entry.value }
            case .setParent: if let id { parents[id] = UUID(uuidString: entry.value) }
            case .setFamily: if let id, parts.count == 2 { families[id, default: []].insert(parts[1]) }
            case .setStyle: if let id, parts.count == 3 { styles[id, default: [:]][parts[1], default: []].insert(parts[2]) }
            case .setApp: if let id, parts.count == 2 { apps[id, default: [:]][parts[1]] = entry.value }
            case .smartName: if let id { smartNames[id] = entry.value }
            case .smartParent: if let id { smartParents[id] = UUID(uuidString: entry.value) }
            case .smartRules: if let id { smartRules[id] = decoded(SyncedRules.self, entry.value) }
            case .tag: tags[first] = entry.value
            case .familyTag: if parts.count == 2 { tagged[first, default: []].insert(parts[1]) }
            case .rating: ratings[first] = Int(entry.value).flatMap { (1...5).contains($0) ? $0 : nil }
            case .note: notes[first] = entry.value.isEmpty ? nil : entry.value
            case .foundry: foundries[first] = entry.value
            case .foundryName: foundryNames[first] = entry.value
            case .classification: classifications.insert(first)
            case .familyClassification: classified[first] = entry.value
            case .classificationName: classificationNames[first] = entry.value
            case .characterSet: if let id { characterSets[id] = decoded([String].self, entry.value).flatMap { $0.count == 2 ? $0 : nil } }
            case .order: if Self.syncs(order: first) { order[first] = decoded([String].self, entry.value) }
            }
        }

        func current(_ tag: String) -> String {
            var tag = tag, seen: Set = [tag]
            while tags[tag] == nil, let next = entries[SyncKey(.tag, tag)]?.renamedTo, seen.insert(next).inserted { tag = next }
            return tag
        }
        var renamed: [String: String] = [:]
        for name in Set(tagged.values.joined()) {
            let now = current(name)
            renamed[name] = now
            if tags[now] == nil { tags[now] = entries[SyncKey(.tag, now)]?.value ?? "" }
        }
        tagged = tagged.mapValues { Set($0.map { renamed[$0] ?? $0 }) }

        // Sorted by ID while the hierarchy is repaired, so every Mac cuts a circle at the same folder.
        var repaired = UserData()
        let setIDs = Set(names.keys).union(families.keys).union(styles.keys).union(apps.keys)
        repaired.sets = setIDs.sorted { $0.uuidString < $1.uuidString }.map { id in
            FontSet(id: id, name: names[id] ?? formerNames[id] ?? "?", parentID: parents[id])
        }
        let smartIDs = Set(smartNames.keys).union(smartRules.keys)
        repaired.smartSets = smartIDs.sorted { $0.uuidString < $1.uuidString }.map { id in
            let rules = smartRules[id] ?? formerSmartRules[id]
            var smart = SmartSet(id: id, name: smartNames[id] ?? formerSmartNames[id] ?? "?", parentID: smartParents[id],
                                 matchAll: rules?.matchAll ?? true, rules: rules?.rules ?? [])
            smart.updateRules { rule in if rule.field == .tag { rule.value = current(rule.value) } }
            return smart
        }
        let ownApps = Dictionary(data.sets.flatMap(\.apps).map { ($0.bundleID, $0) }, uniquingKeysWith: { first, _ in first })
        let ownSets = Dictionary(data.sets.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for index in repaired.sets.indices {
            let id = repaired.sets[index].id, own = ownSets[id]
            let whole = families[id] ?? []
            repaired.sets[index].families = Self.arranged(whole, like: own?.families ?? [])
            repaired.sets[index].styles = (styles[id] ?? [:]).filter { !whole.contains($0.key) }
                .reduce(into: [:]) { $0[$1.key] = Self.arranged($1.value, like: own?.styles[$1.key] ?? []) }
            let linked = apps[id] ?? [:]
            repaired.sets[index].apps = Self.arranged(Set(linked.keys), like: own?.apps.map(\.bundleID) ?? []).map { bundleID in
                let name = linked[bundleID]!
                return LinkedApp(bundleID: bundleID, name: name, path: ownApps[bundleID]?.path ?? appPath(bundleID, name))
            }
        }
        repaired.repairHierarchy()
        data.sets = arranged(repaired.sets, like: data.sets, id: \.id) { SyncKey(.setName, $0.uuidString) }
        data.smartSets = arranged(repaired.smartSets, like: data.smartSets, id: \.id) { SyncKey(.smartName, $0.uuidString) }

        data.tags = arranged(tags.keys.sorted(), like: data.tags, id: \.self) { SyncKey(.tag, $0) }
        data.tagColors = tags.compactMapValues(TagColor.init(rawValue:))
        data.familyTags = tagged.reduce(into: [:]) { $0[$1.key] = Self.arranged($1.value, like: data.familyTags[$1.key] ?? []) }
        data.familyRatings = ratings
        data.familyNotes = notes
        data.foundryOverrides = foundries
        data.foundryRenames = foundryNames
        // Two Macs can each give a classification the same new name.
        var used = classifications
        for classification in Classification.allCases {
            let raw = classification.rawValue
            if let name = classificationNames[raw], used.contains(name) { classificationNames[raw] = nil }
            used.insert(classificationNames[raw] ?? raw)
        }
        classified = classified.mapValues { used.contains($0) ? $0 : classificationNames[$0] ?? $0 }
        classifications.formUnion(Set(classified.values).subtracting(used))
        data.classifications = arranged(classifications.sorted(), like: data.classifications, id: \.self) { SyncKey(.classification, $0) }
        data.classificationOverrides = classified
        data.classificationRenames = classificationNames
        data.customCharacterSets = arranged(characterSets.map { CustomCharacterSet(id: $0, name: $1[0], characters: $1[1]) }
            .sorted { $0.id.uuidString < $1.id.uuidString }, like: data.customCharacterSets, id: \.id) { SyncKey(.characterSet, $0.uuidString) }
        for list in Set(data.sidebar.order.keys.filter(Self.syncs(order:))).union(order.keys) {
            if let keys = order[list], !keys.isEmpty {
                data.sidebar.order[list] = keys
            } else if data.sidebar.order[list]?.isEmpty == false {
                data.sidebar.order[list] = nil
            }
        }
        return data
    }

    private static func arranged(_ items: Set<String>, like own: [String]) -> [String] {
        guard items.count != own.count || !own.allSatisfy(items.contains) || Set(own).count != own.count else { return own }
        let known = Set(own)
        var seen = Set<String>()
        return own.filter { items.contains($0) && seen.insert($0).inserted } + items.subtracting(known).sorted()
    }

    private func arranged<Item, ID: Hashable>(_ items: [Item], like own: [Item], id: (Item) -> ID, key: (ID) -> SyncKey) -> [Item] {
        let rank = Dictionary(own.enumerated().map { (id($1), $0) }, uniquingKeysWith: min)
        let known = items.filter { rank[id($0)] != nil }.sorted { rank[id($0)]! < rank[id($1)]! }
        let new = items.filter { rank[id($0)] == nil }.map { (item: $0, stamp: entries[key(id($0))]?.stamp) }.enumerated().sorted { a, b in
            guard let first = a.element.stamp, let second = b.element.stamp, first != second else { return a.offset < b.offset }
            return first < second
        }
        return known + new.map(\.element.item)
    }
}
