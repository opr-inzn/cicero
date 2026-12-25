import Foundation

private struct SyncedCoverage: Codable {
    let name: String
    let characters: String
}

struct SyncedRules: Codable {
    var matchAll: Bool
    var rules: [SmartRule]

    static func renamingTags(in value: String, _ name: (String) -> String) -> String? {
        guard value.contains("\"tag\""), var rules = decoded(SyncedRules.self, value) else { return nil }
        var changed = false
        for index in rules.rules.indices {
            rules.rules[index].updateLeaves { rule in
                guard rule.field == .tag, case let new = name(rule.value), new != rule.value else { return }
                rule.value = new
                changed = true
            }
        }
        return changed ? json(rules) : nil
    }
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
        for (key, value) in data.fontOrigins { values[SyncKey(.fontOrigin, key)] = value }
        for (key, value) in data.fontChoices { values[SyncKey(.fontChoice, key)] = value }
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
        for set in data.customCharacterSets { values[SyncKey(.characterSet, set.id.uuidString)] = json(SyncedCoverage(name: set.name, characters: set.characters)) }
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
        data.fontChoices = [:]
        data.fontOrigins = [:]
        var names: [UUID: String] = [:], parents: [UUID: UUID] = [:]
        var families: [UUID: Set<String>] = [:], styles: [UUID: [String: Set<String>]] = [:], apps: [UUID: [String: String]] = [:]
        var smartNames: [UUID: String] = [:], smartParents: [UUID: UUID] = [:], smartRules: [UUID: SyncedRules] = [:]
        var tags: [String: String] = [:], tagged: [String: Set<String>] = [:]
        var ratings: [String: Int] = [:], notes: [String: String] = [:], foundries: [String: String] = [:], foundryNames: [String: String] = [:]
        var classifications = Set<String>(), classified: [String: String] = [:], classificationNames: [String: String] = [:]
        var characterSets: [UUID: [String]] = [:], order: [String: [String]] = [:]

        for (key, entry) in entries {
            guard !entry.isDeleted, let (kind, parts) = key.parsed else { continue }
            let first = parts[0], id = kind.hasID ? UUID(uuidString: first) : nil
            switch kind {
            case .setName: if let id { names[id] = entry.value }
            case .setParent: if let id { parents[id] = UUID(uuidString: entry.value) }
            case .setFamily: if let id { families[id, default: []].insert(parts[1]) }
            case .setStyle: if let id { styles[id, default: [:]][parts[1], default: []].insert(parts[2]) }
            case .setApp: if let id { apps[id, default: [:]][parts[1]] = entry.value }
            case .smartName: if let id { smartNames[id] = entry.value }
            case .smartParent: if let id { smartParents[id] = UUID(uuidString: entry.value) }
            case .smartRules:
                if let id, var rules = decoded(SyncedRules.self, entry.value) {
                    rules.rules.removeAll { $0.field == .group && $0.rules.isEmpty }
                    smartRules[id] = rules
                }
            case .tag: tags[first] = entry.value
            case .fontOrigin: data.fontOrigins[first] = entry.value
            case .fontChoice: data.fontChoices[first] = entry.value
            case .familyTag: tagged[first, default: []].insert(parts[1])
            case .rating: ratings[first] = Int(entry.value).flatMap { (1...5).contains($0) ? $0 : nil }
            case .note: notes[first] = entry.value.isEmpty ? nil : entry.value
            case .foundry: foundries[first] = entry.value
            case .foundryName: foundryNames[first] = entry.value
            case .classification: classifications.insert(first)
            case .familyClassification: classified[first] = entry.value
            case .classificationName: classificationNames[first] = entry.value
            case .characterSet:
                if let id {
                    characterSets[id] = decoded(SyncedCoverage.self, entry.value).map { [$0.name, $0.characters] }
                        ?? decoded([String].self, entry.value).flatMap { $0.count == 2 ? $0 : nil }
                }
            case .order: if Self.syncs(order: first) { order[first] = decoded([String].self, entry.value) }
            }
        }

        tagged = tagged.compactMapValues { names in
            let known = names.filter { tags[$0] != nil }
            return known.isEmpty ? nil : known
        }

        // Sorted by ID while the hierarchy is repaired, so every Mac cuts a circle at the same folder.
        var repaired = UserData()
        repaired.sets = names.sorted { $0.key.uuidString < $1.key.uuidString }.map { FontSet(id: $0, name: $1, parentID: parents[$0]) }
        repaired.smartSets = smartNames.sorted { $0.key.uuidString < $1.key.uuidString }.compactMap { id, name in
            smartRules[id].map { SmartSet(id: id, name: name, parentID: smartParents[id], matchAll: $0.matchAll, rules: $0.rules) }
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
        let builtIn = Classification.allCases.map(\.rawValue)
        while let raw = builtIn.first(where: { raw in
            guard let name = classificationNames[raw] else { return false }
            return classifications.contains(name) || builtIn.contains { $0 != raw && (classificationNames[$0] ?? $0) == name }
        }) { classificationNames[raw] = nil }
        classifications.subtract(builtIn.map { classificationNames[$0] ?? $0 })
        let used = classifications.union(builtIn.map { classificationNames[$0] ?? $0 })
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
            switch (a.element.stamp, b.element.stamp) {
            case (let first?, let second?) where first != second: first < second
            case (nil, _?): false
            case (_?, nil): true
            default: a.offset < b.offset
            }
        }
        return known + new.map(\.element.item)
    }
}
