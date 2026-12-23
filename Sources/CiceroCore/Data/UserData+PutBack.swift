extension UserData {
    public mutating func putBack(from before: UserData, removedIn after: UserData) {
        Self.putBack(&sets, from: before.sets, removedIn: after.sets, id: \.id)
        Self.putBack(&smartSets, from: before.smartSets, removedIn: after.smartSets, id: \.id)
        let old = Dictionary(before.smartSets.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let changed = Dictionary(after.smartSets.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for index in smartSets.indices where smartSets[index] == changed[smartSets[index].id] {
            if let old = old[smartSets[index].id] { smartSets[index] = old }
        }

        let removedTags = Set(before.tags).subtracting(after.tags)
        for tag in removedTags where !tags.contains(tag) { tagColors[tag] = before.tagColors[tag] }
        Self.putBack(&tags, from: before.tags, removedIn: after.tags, id: \.self)
        for (family, names) in before.familyTags where names.contains(where: removedTags.contains) {
            let now = familyTags[family] ?? []
            let back = names.filter { removedTags.contains($0) || now.contains($0) }
            familyTags[family] = back + now.filter { !back.contains($0) }
        }

        let added = Set(after.folders.map(\.id)).subtracting(before.folders.map(\.id))
        folders.removeAll { added.contains($0.id) }
        Self.putBack(&folders, from: before.folders, removedIn: after.folders, id: \.id)
        for (id, name) in before.folderNames where after.folderNames[id] == nil && folderNames[id] == nil { folderNames[id] = name }

        sidebar.putBack(from: before.sidebar, removedIn: after.sidebar)
        repairHierarchy()
    }

    static func putBack<Item, ID: Hashable>(_ items: inout [Item], from before: [Item], removedIn after: [Item], id: (Item) -> ID) {
        let left = Set(after.map(id))
        var present = Set(items.map(id))
        var previous: ID?
        for item in before {
            let key = id(item)
            if !left.contains(key), present.insert(key).inserted {
                let index = previous.flatMap { previous in items.firstIndex { id($0) == previous } }.map { $0 + 1 } ?? 0
                items.insert(item, at: index)
            }
            if present.contains(key) { previous = key }
        }
    }
}

extension SidebarPreferences {
    mutating func putBack(from before: SidebarPreferences, removedIn after: SidebarPreferences) {
        for keys in [\SidebarPreferences.hidden, \.collapsed, \.expanded] {
            self[keyPath: keys].subtract(after[keyPath: keys].subtracting(before[keyPath: keys]))
            self[keyPath: keys].formUnion(before[keyPath: keys].subtracting(after[keyPath: keys]))
        }
        for list in Set(before.order.keys).union(after.order.keys) {
            if order[list] == after.order[list] {
                order[list] = before.order[list]
            } else if var keys = order[list] {
                UserData.putBack(&keys, from: before.order[list] ?? [], removedIn: after.order[list] ?? [], id: \.self)
                order[list] = keys
            }
        }
    }
}
