import CryptoKit
import Foundation

extension UserData {
    public struct MergeSummary: Equatable, Sendable {
        public var sets = 0
        public var smartSets = 0
        public var tags = 0
        public var characterSets = 0
        public var locations = 0
        public var fontFiles = 0
        public var changed = false

        public init() {}
    }

    public var hasSetup: Bool {
        !sets.isEmpty || !smartSets.isEmpty || !tags.isEmpty || !customCharacterSets.isEmpty || !folders.isEmpty || !fontFiles.isEmpty
            || !familyRatings.isEmpty || !familyNotes.isEmpty || !classifications.isEmpty || !classificationOverrides.isEmpty
            || !classificationRenames.isEmpty || !foundryOverrides.isEmpty || !foundryRenames.isEmpty
    }

    @discardableResult
    public mutating func merge(_ other: UserData, prefersOther: Bool = false, joining: Bool = false, exists: (String) -> Bool) -> MergeSummary {
        merge(other, joining: joining, prefersOther: { _ in prefersOther ? true : nil }, exists: exists)
    }

    typealias Preference = (SyncKey) -> Bool?

    @discardableResult
    mutating func merge(_ other: UserData, joining: Bool, prefersOther: Preference, exists: (String) -> Bool) -> MergeSummary {
        let before = self
        let foundryNames = mergeFoundries(other, prefersOther)
        let classificationNames = mergeClassifications(other, prefersOther)
        mergeFamilies(other, prefersOther)
        let locationIDs = mergeLocations(other, exists: exists)
        let characterSetIDs = mergeCharacterSets(other, prefersOther)
        let setIDs = mergeSets(other, prefersOther)
        let smartIDs = mergeSmartSets(other, prefersOther, setIDs: setIDs) { rule in
            switch rule.field {
            case .set:
                if let id = UUID(uuidString: rule.value).flatMap({ setIDs[$0] }) { rule.value = id.uuidString }
            case .folder:
                let parts = rule.value.split(separator: "/", maxSplits: 1).map(String.init)
                if let id = parts.first.flatMap(UUID.init(uuidString:)).flatMap({ locationIDs[$0] }) {
                    rule.value = ([id.uuidString] + parts.dropFirst()).joined(separator: "/")
                }
            case .characterSet:
                if let id = characterSetIDs[rule.value] { rule.value = id }
            case .foundry where rule.comparison != .contains:
                rule.value = foundryNames[rule.value] ?? rule.value
            case .classification:
                rule.value = classificationNames[rule.value] ?? rule.value
            default:
                break
            }
        }
        repairHierarchy()
        if joining {
            for (list, order) in other.sidebar.order where SyncState.syncs(order: list) {
                func mapped(_ key: String) -> String {
                    guard let dot = key.firstIndex(of: "."), ["set", "sets", "smartset"].contains(String(key[..<dot])),
                          let id = UUID(uuidString: String(key[key.index(after: dot)...])), let target = (key.hasPrefix("smartset.") ? smartIDs : setIDs)[id] else { return key }
                    return String(key[...dot]) + target.uuidString
                }
                var seen = Set<String>()
                let key = mapped(list)
                let own = sidebar.order[key] ?? [], incoming = order.map(mapped)
                sidebar.order[key] = (prefersOther(SyncKey(.order, key)) == true ? incoming + own : own + incoming).filter { seen.insert($0).inserted }
            }
        } else {
            mergeOrder(of: other, setIDs: setIDs, before: before)
        }
        absorbNestedFolders()

        func added<ID: Hashable>(_ new: [ID], _ old: [ID]) -> Int { Set(new).subtracting(old).count }
        var summary = MergeSummary()
        summary.sets = added(sets.map(\.id), before.sets.map(\.id))
        summary.smartSets = added(smartSets.map(\.id), before.smartSets.map(\.id))
        summary.tags = added(tags, before.tags)
        summary.characterSets = added(customCharacterSets.map(\.id), before.customCharacterSets.map(\.id))
        summary.locations = added(folders.map(\.id), before.folders.map(\.id))
        summary.fontFiles = added(fontFiles, before.fontFiles)
        for (count, section) in [(summary.sets + summary.smartSets, "sets"), (summary.tags, "tags"), (summary.characterSets, "characterSets"),
                                 (summary.locations + summary.fontFiles, "folders"), (added(classifications, before.classifications), "classifications")] where count > 0 {
            sidebar.hidden.remove("section.\(section)")
        }
        if summary.fontFiles > 0 { sidebar.hidden.remove("folder.\(WatchedFolder.addedFilesID)") }
        summary.changed = self != before
        return summary
    }

    // MARK: Names

    private static func names(from other: [String: String], to own: [String: String], of raws: some Sequence<String>) -> [String: String] {
        var names: [String: String] = [:]
        var kept = Set<String>()
        for raw in raws.sorted() {
            let theirs = other[raw] ?? raw, ours = own[raw] ?? raw
            if theirs == ours { kept.insert(ours) } else if names[theirs] == nil { names[theirs] = ours }
        }
        return names.filter { !kept.contains($0.key) }
    }

    private mutating func rename(_ field: SmartRule.Field, _ names: [String: String], in overrides: WritableKeyPath<UserData, [String: String]>) {
        guard !names.isEmpty else { return }
        self[keyPath: overrides] = self[keyPath: overrides].mapValues { names[$0] ?? $0 }
        for index in smartSets.indices {
            smartSets[index].updateRules { rule in
                if rule.field == field, rule.comparison != .contains, let name = names[rule.value] { rule.value = name }
            }
        }
        let keys = Dictionary(uniqueKeysWithValues: names.map { ("\(field.rawValue).\($0.key)", "\(field.rawValue).\($0.value)") })
        sidebar.hidden = Set(sidebar.hidden.map { keys[$0] ?? $0 })
        sidebar.order = sidebar.order.mapValues { $0.map { keys[$0] ?? $0 } }
    }

    private mutating func mergeFoundries(_ other: UserData, _ prefersOther: Preference) -> [String: String] {
        let inUse = Set(foundryRenames.values)
        let new = other.foundryRenames.filter { raw, name in
            foundryRenames[raw].map { prefersOther(SyncKey(.foundryName, raw)) == true && $0 != name } ?? !inUse.contains(raw)
        }
        rename(.foundry, Dictionary(new.sorted { $0.key < $1.key }.map { (foundryRenames[$0.key] ?? $0.key, $0.value) }, uniquingKeysWith: { first, _ in first }),
               in: \.foundryOverrides)
        foundryRenames.merge(new) { _, theirs in theirs }
        let names = Self.names(from: other.foundryRenames, to: foundryRenames, of: Set(foundryRenames.keys).union(other.foundryRenames.keys))
        Self.merge(&foundryOverrides, other.foundryOverrides.mapValues { names[$0] ?? $0 }, .foundry, prefersOther)
        return names
    }

    private mutating func mergeClassifications(_ other: UserData, _ prefersOther: Preference) -> [String: String] {
        let before = classificationRenames
        func takes(_ raw: String, _ name: String) -> Bool {
            let prefers = prefersOther(SyncKey(.classificationName, raw))
            guard let own = classificationRenames[raw] else { return prefers != false }
            return prefers == true && own != name
        }
        while let (raw, name) = Classification.allCases.lazy.compactMap({ kind in other.classificationRenames[kind.rawValue].map { (kind.rawValue, $0) } })
            .first(where: { takes($0.0, $0.1) && !classificationNames.contains($0.1) }) {
            classificationRenames[raw] = name
        }
        rename(.classification, Dictionary(classificationRenames.filter { before[$0.key] != $0.value }.sorted { $0.key < $1.key }.map { (before[$0.key] ?? $0.key, $0.value) },
                                           uniquingKeysWith: { first, _ in first }), in: \.classificationOverrides)
        for name in other.classifications where !classificationNames.contains(name) { classifications.append(name) }
        let names = Self.names(from: other.classificationRenames, to: classificationRenames, of: Classification.allCases.map(\.rawValue))
        Self.merge(&classificationOverrides, other.classificationOverrides.mapValues { names[$0] ?? $0 }, .familyClassification, prefersOther)
        return names
    }

    // MARK: Families

    private static func merge<Value>(_ own: inout [String: Value], _ theirs: [String: Value], _ kind: SyncKey.Kind, _ prefersOther: Preference) {
        for (name, value) in theirs where own[name] == nil || prefersOther(SyncKey(kind, name)) == true { own[name] = value }
    }

    private mutating func mergeFamilies(_ other: UserData, _ prefersOther: Preference) {
        for tag in other.orderedTags where prefersOther(SyncKey(.tag, tag)) == true || !tags.contains(tag) {
            if !tags.contains(tag) { tags.append(tag) }
            tagColors[tag] = other.tagColors[tag]
        }
        for (family, names) in other.familyTags where !names.isEmpty {
            var own = familyTags[family] ?? []
            for name in names where !own.contains(name) { own.append(name) }
            familyTags[family] = own
        }
        Self.merge(&familyRatings, other.familyRatings, .rating, prefersOther)
        Self.merge(&familyNotes, other.familyNotes, .note, prefersOther)
        activations.merge(other.activations) { own, theirs in
            ActivationHistory(count: max(own.count, theirs.count), last: [own.last, theirs.last].compactMap { $0 }.max())
        }
    }

    // MARK: Locations and coverage sets

    private mutating func mergeLocations(_ other: UserData, exists: (String) -> Bool) -> [UUID: UUID] {
        func standard(_ path: String) -> String { URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL.path }
        var ids: [UUID: UUID] = [:]
        for folder in other.folders {
            if let own = folders.first(where: { standard($0.path) == standard(folder.path) }) {
                ids[folder.id] = own.id
            } else if let library = fontLibrary, standard(library.path) == standard(folder.path) {
                ids[folder.id] = library.id
            } else if let library = fontLibrary, standard(folder.path).hasPrefix(standard(library.path) + "/") {
                continue
            } else if exists(folder.path) {
                var new = folder
                if folders.contains(where: { $0.id == new.id }) { new.id = UUID() }
                folders.append(new)
                if let name = other.folderNames[folder.id.uuidString] { folderNames[new.id.uuidString] = name }
                ids[folder.id] = new.id
            }
        }
        if fontLibrary == nil, let library = other.fontLibrary, let own = folders.first(where: { standard($0.path) == standard(library.path) }) {
            ids[library.id] = own.id
        }
        for path in other.fontFiles where !fontFiles.contains(path) && exists(path) { fontFiles.append(path) }
        return ids
    }

    private mutating func mergeCharacterSets(_ other: UserData, _ prefersOther: Preference) -> [String: String] {
        var ids: [String: String] = [:]
        var replaced = Set<UUID>()
        for set in other.customCharacterSets where prefersOther(SyncKey(.characterSet, set.id.uuidString)) == true {
            guard let index = customCharacterSets.firstIndex(where: { $0.id == set.id }), customCharacterSets[index] != set else { continue }
            customCharacterSets[index] = set
            replaced.insert(set.id)
        }
        // Only now, or a set could match one that is replaced after it, and be lost.
        for set in other.customCharacterSets where !customCharacterSets.contains(where: { $0.id == set.id }) {
            if let own = customCharacterSets.first(where: { !replaced.contains($0.id) && $0.name == set.name && $0.characters == set.characters }) {
                ids[set.setID] = own.setID
            } else {
                customCharacterSets.append(set)
            }
        }
        return ids
    }

    // MARK: Folders

    private mutating func mergeSets(_ other: UserData, _ prefersOther: Preference) -> [UUID: UUID] {
        let theirs = Dictionary(other.sets.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var taken = Set(theirs.keys)
        var ids: [UUID: UUID] = [:]
        for set in other.sets {
            for step in other.ancestorIDs(ofSet: set.id).compactMap({ theirs[$0] }) + [set] where ids[step.id] == nil {
                let parent = step.parentID.flatMap { ids[$0] }
                let apps = Set(step.apps.map(\.bundleID))
                let sameID = sets.firstIndex { $0.id == step.id }
                let compatible = sameID.flatMap { index in
                    let links = sets[index].apps
                    return links.isEmpty || apps.isEmpty || Set(links.map(\.bundleID)) == apps ? index : nil
                }
                let index = compatible ?? sets.firstIndex {
                    !taken.contains($0.id) && $0.parentID == parent && $0.name == step.name && Set($0.apps.map(\.bundleID)) == apps
                }
                guard let index else {
                    var new = step
                    if sameID != nil {
                        var key = step.id.uuidString + apps.sorted().joined(separator: "\0")
                        repeat {
                            let digest = SHA256.hash(data: Data(key.utf8))
                            new.id = digest.withUnsafeBytes { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)) }
                            key += "\0"
                        } while taken.contains(new.id) || sets.contains { $0.id == new.id }
                    }
                    new.parentID = parent
                    sets.append(new)
                    ids[step.id] = new.id
                    taken.insert(new.id)
                    continue
                }
                taken.insert(sets[index].id)
                ids[step.id] = sets[index].id
                if prefersOther(SyncKey(.setName, sets[index].id.uuidString)) == true { (sets[index].name, sets[index].parentID) = (step.name, parent) }
                sets[index].add(families: step.families)
                let whole = Set(sets[index].families)
                for (family, styles) in step.styles where !whole.contains(family) && !styles.isEmpty {
                    let own = sets[index].styles[family] ?? []
                    var seen = Set(own)
                    sets[index].styles[family] = own + styles.filter { seen.insert($0).inserted }
                }
            }
        }
        return ids
    }

    private mutating func mergeSmartSets(_ other: UserData, _ prefersOther: Preference, setIDs: [UUID: UUID], rules change: (inout SmartRule) -> Void) -> [UUID: UUID] {
        var mapped = [UUID: UUID]()
        var taken = Set(other.smartSets.map(\.id))
        for smart in other.smartSets {
            var new = smart
            new.parentID = smart.parentID.flatMap { setIDs[$0] }
            new.updateRules(change)
            let index = smartSets.firstIndex { $0.id == smart.id }
                ?? smartSets.firstIndex { !taken.contains($0.id) && $0.parentID == new.parentID && $0.name == new.name }
            guard let index else {
                smartSets.append(new)
                continue
            }
            mapped[smart.id] = smartSets[index].id
            taken.insert(smartSets[index].id)
            guard prefersOther(SyncKey(.smartName, smartSets[index].id.uuidString)) == true else { continue }
            new.id = smartSets[index].id
            smartSets[index] = new
        }
        return mapped
    }

    private mutating func mergeOrder(of other: UserData, setIDs: [UUID: UUID], before: UserData) {
        func key(_ key: String) -> String {
            guard key.hasPrefix("set."), let id = UUID(uuidString: String(key.dropFirst(4))).flatMap({ setIDs[$0] }) else { return key }
            return "set.\(id)"
        }
        for parent in [UUID?.none] + setIDs.keys.map(Optional.some) {
            let own = parent.flatMap { setIDs[$0] }, list = own.map { "sets.\($0)" } ?? "sets"
            guard sidebar.order[list]?.isEmpty ?? true, sets.contains(where: { $0.parentID == own }) || smartSets.contains(where: { $0.parentID == own }),
                  !before.sets.contains(where: { $0.parentID == own }), !before.smartSets.contains(where: { $0.parentID == own }),
                  let order = other.sidebar.order[parent.map { "sets.\($0)" } ?? "sets"] else { continue }
            sidebar.order[list] = order.map(key)
        }
    }
}
