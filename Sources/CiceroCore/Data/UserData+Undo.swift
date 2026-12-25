import Foundation

extension UserData {
    public mutating func undoChange(from before: UserData, to after: UserData) {
        folders = Self.undone(folders, from: before.folders, to: after.folders, by: \.id)
        folderNames = Self.undone(folderNames, from: before.folderNames, to: after.folderNames)
        sets = Self.undone(sets, from: before.sets, to: after.sets, by: \.id)
        smartSets = Self.undone(smartSets, from: before.smartSets, to: after.smartSets, by: \.id) { now, before, after in
            var set = now
            set.rules = Self.undone(now.rules, from: before.rules, to: after.rules)
            return set
        }
        tags = Self.undone(tags, from: before.tags, to: after.tags, by: \.self)
        familyTags = Self.undone(familyTags, from: before.familyTags, to: after.familyTags) { now, before, after in
            let tags = Self.undone(now ?? [], from: before ?? [], to: after ?? [], by: \.self)
            return tags.isEmpty ? nil : tags
        }
        tagColors = Self.undone(tagColors, from: before.tagColors, to: after.tagColors)
        sidebar.hidden = Self.undone(sidebar.hidden, from: before.sidebar.hidden, to: after.sidebar.hidden)
        sidebar.collapsed = Self.undone(sidebar.collapsed, from: before.sidebar.collapsed, to: after.sidebar.collapsed)
        sidebar.expanded = Self.undone(sidebar.expanded, from: before.sidebar.expanded, to: after.sidebar.expanded)
        sidebar.order = Self.undone(sidebar.order, from: before.sidebar.order, to: after.sidebar.order) { now, before, after in
            if now == nil, after != nil { return nil }
            return Self.undone(now ?? [], from: before ?? [], to: after ?? [], by: \.self)
        }
        repairHierarchy()
    }

    private static func undone(_ now: [SmartRule], from before: [SmartRule], to after: [SmartRule]) -> [SmartRule] {
        undone(now, from: before, to: after, by: \.id) { now, before, after in
            var rule = now
            rule.rules = undone(now.rules, from: before.rules, to: after.rules)
            return rule
        }
    }

    private static func undone<Item: Equatable, ID: Hashable>(_ now: [Item], from before: [Item], to after: [Item], by id: (Item) -> ID,
                                                              merging: (Item, Item, Item) -> Item = { now, _, _ in now }) -> [Item] {
        guard before != after else { return now }
        guard now != after else { return before }
        let old = Dictionary(before.map { (id($0), $0) }, uniquingKeysWith: { first, _ in first })
        let new = Dictionary(after.map { (id($0), $0) }, uniquingKeysWith: { first, _ in first })
        var result = now.compactMap { item -> Item? in
            guard let changed = new[id(item)] else { return item }
            guard let original = old[id(item)] else { return nil }
            return item == changed ? original : merging(item, original, changed)
        }
        var present = Set(result.map(id))
        var previous: ID?
        for item in before {
            if new[id(item)] == nil, present.insert(id(item)).inserted {
                let index = previous.flatMap { previous in result.firstIndex { id($0) == previous } }.map { $0 + 1 } ?? 0
                result.insert(item, at: index)
            }
            if present.contains(id(item)) { previous = id(item) }
        }
        return result
    }

    private static func undone<Value: Equatable>(_ now: [String: Value], from before: [String: Value], to after: [String: Value],
                                                 merging: (Value?, Value?, Value?) -> Value? = { now, _, _ in now }) -> [String: Value] {
        var result = now
        for key in Set(before.keys).union(after.keys) where before[key] != after[key] {
            result[key] = now[key] == after[key] ? before[key] : merging(now[key], before[key], after[key])
        }
        return result
    }

    private static func undone(_ now: Set<String>, from before: Set<String>, to after: Set<String>) -> Set<String> {
        now.subtracting(after.subtracting(before)).union(before.subtracting(after))
    }
}
