import Foundation

extension UserData {
    public mutating func putBack(from before: UserData, removedIn after: UserData) {
        var before = before
        for folder in before.folders where !after.folders.contains(where: { $0.id == folder.id }) {
            let path = folder.url.standardizedFileURL.path
            guard let again = folders.first(where: { $0.id != folder.id && $0.url.standardizedFileURL.path == path }) else { continue }
            before.replace(folder, with: again.id)
        }
        Self.putBack(&sets, from: before.sets, removedIn: after.sets, id: \.id)
        Self.putBack(&smartSets, from: before.smartSets, removedIn: after.smartSets, id: \.id)
        for index in smartSets.indices {
            guard let old = before.smartSets.first(where: { $0.id == smartSets[index].id }),
                  let changed = after.smartSets.first(where: { $0.id == old.id }) else { continue }
            smartSets[index].rules = Self.undone(smartSets[index].rules, from: old.rules, to: changed.rules)
            if smartSets[index].parentID == changed.parentID { smartSets[index].parentID = old.parentID }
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
        for id in added { folderNames[id.uuidString] = nil }
        Self.putBack(&folders, from: before.folders, removedIn: after.folders, id: \.id)
        for (id, name) in before.folderNames where after.folderNames[id] == nil && folderNames[id] == nil { folderNames[id] = name }

        sidebar.putBack(from: before.sidebar, removedIn: after.sidebar)
        for id in added { sidebar.forget("folder.\(id)") }
        repairHierarchy()
        absorbNestedFolders()
    }

    private mutating func replace(_ folder: WatchedFolder, with id: UUID) {
        folders.removeAll { $0.id == folder.id }
        folderNames[folder.id.uuidString] = nil
        sidebar.forget("folder.\(folder.id)")
        for index in smartSets.indices {
            smartSets[index].updateRules { rule in
                guard rule.field == .folder, rule.value == folder.id.uuidString || rule.value.hasPrefix(folder.id.uuidString + "/") else { return }
                rule.value = id.uuidString + rule.value.dropFirst(folder.id.uuidString.count)
            }
        }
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
