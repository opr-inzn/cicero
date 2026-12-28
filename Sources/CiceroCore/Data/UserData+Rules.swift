import Foundation

extension UserData {
    // MARK: Foundries

    public func foundryNamer() -> @Sendable (Family) -> String? {
        let overrides = foundryOverrides
        let renames = foundryRenames
        return { family in
            if let override = overrides[family.id] { return override }
            guard let raw = family.manufacturer else { return nil }
            return renames[raw] ?? raw
        }
    }

    public func foundryName(of face: FontFace, in family: Family) -> String? {
        faceFoundryNamer()(face, family)?.name
    }

    public func faceFoundryNamer() -> (FontFace, Family) -> (name: String, key: String)? {
        let overrides = foundryOverrides, renames = foundryRenames
        var normalized: [String: String?] = [:]
        var keys: [String: String] = [:]
        func key(_ name: String) -> String {
            if let known = keys[name] { return known }
            let key = Self.foundryKey(name)
            keys[name] = key
            return key
        }
        func foundry(_ manufacturer: String) -> String? {
            if let known = normalized[manufacturer] { return known }
            let name = Foundry.normalized(manufacturer)
            normalized[manufacturer] = .some(name)
            return name
        }
        return { face, family in
            if let override = overrides[family.id] { return (override, key(override)) }
            guard let raw = face.manufacturer.flatMap(foundry) else { return nil }
            let own = family.manufacturer.flatMap { key($0) == key(raw) ? $0 : nil } ?? raw
            let name = renames[own] ?? own
            return (name, key(name))
        }
    }

    public static func foundryKey(_ name: String) -> String {
        FontMatcher.letters(name)
    }

    // MARK: Classifications

    public func name(of classification: Classification) -> String {
        classificationRenames[classification.rawValue] ?? classification.rawValue
    }

    public var classificationNames: [String] {
        Classification.allCases.map(name(of:)) + classifications
    }

    public func classificationNamer(guess: @escaping @Sendable (Family) -> Classification? = { _ in nil }) -> @Sendable (Family) -> String {
        let overrides = classificationOverrides
        let renames = classificationRenames
        return { family in
            if let override = overrides[family.id] { return override }
            let classification = guess(family) ?? family.classification
            return renames[classification.rawValue] ?? classification.rawValue
        }
    }

    // MARK: Tags

    public func families(tagged tag: String) -> Set<String> {
        Set(familyTags.filter { $0.value.contains(tag) }.keys)
    }

    @discardableResult
    public mutating func addTag(named name: String, color: TagColor?, to families: [String] = []) -> String? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if !tags.contains(trimmed) {
            tagRenames?[trimmed] = nil
            tags.append(trimmed)
            tagColors[trimmed] = color
            sidebar.hidden.remove(SidebarPreferences.tagsSectionKey)
        }
        setTag(trimmed, true, for: families)
        return trimmed
    }

    public mutating func setTag(_ tag: String, _ isOn: Bool, for families: [String]) {
        for family in families {
            var tags = familyTags[family] ?? []
            if isOn, !tags.contains(tag) { tags.append(tag) }
            if !isOn { tags.removeAll { $0 == tag } }
            familyTags[family] = tags.isEmpty ? nil : tags
        }
    }

    @discardableResult
    public mutating func renameTag(_ old: String, to new: String, recording: Bool = true) -> Bool {
        let trimmed = new.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != old, !tags.contains(trimmed), let index = tags.firstIndex(of: old) else { return false }
        var renames = tagRenames ?? [:]
        renames[trimmed] = nil
        for (original, target) in renames where target == old { renames[original] = trimmed }
        renames[old] = trimmed
        tagRenames = recording ? renames : nil
        tags[index] = trimmed
        let color = tagColors.removeValue(forKey: old)
        tagColors[trimmed] = color
        for (family, names) in familyTags where names.contains(old) {
            familyTags[family] = names.map { $0 == old ? trimmed : $0 }
        }
        for set in smartSets.indices {
            smartSets[set].updateRules { rule in
                if rule.field == .tag && rule.value == old { rule.value = trimmed }
            }
        }
        sidebar.rename("tag.\(old)", to: "tag.\(trimmed)")
        return true
    }

    public mutating func deleteTags(_ names: Set<String>) {
        tagRenames = tagRenames?.filter { !names.contains($0.value) }
        tags.removeAll(where: names.contains)
        for (family, tags) in familyTags where tags.contains(where: names.contains) {
            let left = tags.filter { !names.contains($0) }
            familyTags[family] = left.isEmpty ? nil : left
        }
        for index in smartSets.indices {
            smartSets[index].removeRules { $0.field == .tag && names.contains($0.value) }
        }
        for name in names {
            tagColors[name] = nil
            sidebar.forget("tag.\(name)")
        }
    }

    // MARK: Folders (sets)

    @discardableResult
    public mutating func addSet(named name: String, parentID: UUID? = nil, families: [String] = [], styles: [String: [String]] = [:]) -> UUID? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let parentID, !canHoldFolders(parentID) { return nil }
        let set = FontSet(name: trimmed, parentID: parentID, families: families, styles: styles)
        sets.append(set)
        sidebar.hidden.remove(SidebarPreferences.setsSectionKey)
        if let parentID { sidebar.collapsed.remove("set.\(parentID)") }
        return set.id
    }

    @discardableResult
    public mutating func setMembership(_ member: Bool, for families: [String], in setID: UUID) -> Bool {
        guard let index = sets.firstIndex(where: { $0.id == setID }) else { return false }
        if member {
            sets[index].add(families: families)
        } else {
            sets[index].remove(families: Set(families))
        }
        return true
    }

    @discardableResult
    public mutating func renameSet(_ id: UUID, to name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let index = sets.firstIndex(where: { $0.id == id }) else { return false }
        sets[index].name = trimmed
        return true
    }

    public func descendants(ofSet id: UUID) -> Set<UUID> {
        var result = Set<UUID>()
        var queue = [id]
        while let current = queue.popLast() {
            for set in sets where set.parentID == current && result.insert(set.id).inserted {
                queue.append(set.id)
            }
        }
        return result
    }

    public func subtreeSets(of id: UUID) -> [FontSet] {
        var ids = descendants(ofSet: id)
        ids.insert(id)
        return sets.filter { ids.contains($0.id) }
    }

    public func subtreeSmartSets(of id: UUID) -> Set<UUID> {
        var parents = descendants(ofSet: id)
        parents.insert(id)
        return Set(smartSets.filter { $0.parentID.map(parents.contains) == true }.map(\.id))
    }

    public func members(ofSet id: UUID) -> (families: Set<String>, styles: [String: Set<String>]) {
        var families = Set<String>()
        var styles: [String: Set<String>] = [:]
        for set in subtreeSets(of: id) {
            families.formUnion(set.families)
            for (family, names) in set.styles where !names.isEmpty {
                styles[family, default: []].formUnion(names)
            }
        }
        for family in families { styles[family] = nil }
        return (families.union(styles.keys), styles)
    }

    public func lookup(ofSetSubtree id: UUID) -> FontSet.Lookup {
        let members = members(ofSet: id)
        return FontSet.Lookup(families: members.families.subtracting(members.styles.keys), styles: members.styles)
    }

    public func ancestorIDs(ofSet id: UUID) -> [UUID] {
        var byID: [UUID: FontSet] = [:]
        for set in sets { byID[set.id] = set }
        return Self.ancestorIDs(ofSet: id, in: byID)
    }

    private static func ancestorIDs(ofSet id: UUID, in byID: [UUID: FontSet]) -> [UUID] {
        var chain: [UUID] = []
        var seen: Set<UUID> = [id]
        var current = byID[id]?.parentID
        while let parent = current, seen.insert(parent).inserted, let node = byID[parent] {
            chain.insert(parent, at: 0)
            current = node.parentID
        }
        return chain
    }

    public func path(ofSet id: UUID) -> String {
        guard let set = sets.first(where: { $0.id == id }) else { return "" }
        let byID = Dictionary(sets.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        let names = ancestorIDs(ofSet: id).compactMap { byID[$0] } + [set.name]
        return names.joined(separator: " / ")
    }

    public static let folderLevels = 5

    public func canHoldFolders(_ id: UUID) -> Bool {
        guard sets.first(where: { $0.id == id })?.apps.isEmpty == true else { return false }
        return ancestorIDs(ofSet: id).count + 1 < Self.folderLevels
    }

    public func levels(inSet id: UUID) -> Int {
        var children: [UUID: [UUID]] = [:]
        for set in sets { if let parent = set.parentID { children[parent, default: []].append(set.id) } }
        let holdingSmart = Set(smartSets.compactMap(\.parentID))
        var deepest = 1
        var queue = [(id, 1)]
        var seen: Set<UUID> = [id]
        while let (current, level) = queue.popLast() {
            deepest = max(deepest, holdingSmart.contains(current) ? level + 1 : level)
            for child in children[current] ?? [] where seen.insert(child).inserted { queue.append((child, level + 1)) }
        }
        return deepest
    }

    public func canLinkApps(toSet id: UUID) -> Bool {
        guard let set = sets.first(where: { $0.id == id }) else { return false }
        return set.parentID == nil && !sets.contains { $0.parentID == id } && !smartSets.contains { $0.parentID == id }
    }

    public func canMove(set id: UUID, into parentID: UUID?) -> Bool {
        guard let parentID else { return true }
        guard parentID != id, sets.first(where: { $0.id == id })?.apps.isEmpty == true,
              sets.first(where: { $0.id == parentID })?.apps.isEmpty == true else { return false }
        let above = ancestorIDs(ofSet: parentID)
        return !above.contains(id) && above.count + 1 + levels(inSet: id) <= Self.folderLevels
    }

    public func folderDestinations(for items: [SidebarItem], among folders: [UUID]) -> [(id: UUID, path: String)] {
        let byID = Dictionary(sets.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var moving = Set<UUID>(), parents = Set<UUID?>(), levels = 1
        for item in items {
            switch item {
            case .set(let id):
                guard let set = byID[id], set.apps.isEmpty else { return [] }
                moving.insert(id)
                parents.insert(set.parentID)
                levels = max(levels, self.levels(inSet: id))
            case .smartSet(let id):
                guard let smart = smartSets.first(where: { $0.id == id }) else { return [] }
                parents.insert(smart.parentID)
            default:
                return []
            }
        }
        return folders.compactMap { id in
            guard let set = byID[id], set.apps.isEmpty, !moving.contains(id), parents.contains(where: { $0 != id }) else { return nil }
            let above = Self.ancestorIDs(ofSet: id, in: byID)
            guard moving.isDisjoint(with: above), above.count + 1 + levels <= Self.folderLevels else { return nil }
            return (id, (above.compactMap { byID[$0]?.name } + [set.name]).joined(separator: " / "))
        }
    }

    public mutating func moveSets(_ ids: Set<UUID>, to parentID: UUID?) {
        if let parentID, !sets.contains(where: { $0.id == parentID }) { return }
        for index in sets.indices where ids.contains(sets[index].id) && canMove(set: sets[index].id, into: parentID) {
            sets[index].parentID = parentID
        }
        if let parentID { sidebar.collapsed.remove("set.\(parentID)") }
    }

    public mutating func moveSmartSets(_ ids: Set<UUID>, to parentID: UUID?) {
        if let parentID, !canHoldFolders(parentID) { return }
        for index in smartSets.indices where ids.contains(smartSets[index].id) {
            smartSets[index].parentID = parentID
        }
        if let parentID { sidebar.collapsed.remove("set.\(parentID)") }
    }

    public mutating func addSmartSet(_ smartSet: SmartSet) {
        smartSets.append(smartSet)
        sidebar.hidden.remove(SidebarPreferences.setsSectionKey)
        if let parent = smartSet.parentID { sidebar.collapsed.remove("set.\(parent)") }
    }

    public mutating func deleteSmartSets(_ ids: Set<UUID>) {
        smartSets.removeAll { ids.contains($0.id) }
        for id in ids { sidebar.forget("smartset.\(id)") }
    }

    @discardableResult
    public mutating func deleteSets(_ ids: Set<UUID>) -> (sets: Set<UUID>, smartSets: Set<UUID>) {
        var allSets = ids
        var allSmartSets = Set<UUID>()
        for id in ids {
            allSets.formUnion(descendants(ofSet: id))
            allSmartSets.formUnion(subtreeSmartSets(of: id))
        }
        let values = Set(allSets.map(\.uuidString))
        sets.removeAll { allSets.contains($0.id) }
        smartSets.removeAll { allSmartSets.contains($0.id) }
        for id in allSets { sidebar.forget("set.\(id)") }
        for id in allSmartSets { sidebar.forget("smartset.\(id)") }
        for index in smartSets.indices {
            smartSets[index].removeRules { $0.field == .set && values.contains($0.value) }
        }
        return (allSets, allSmartSets)
    }

    public mutating func repairHierarchy() {
        let valid = Set(sets.map(\.id))
        for index in sets.indices {
            if let parent = sets[index].parentID, !valid.contains(parent) || parent == sets[index].id {
                sets[index].parentID = nil
            }
        }
        var parentByID = Dictionary(sets.map { ($0.id, $0.parentID) }, uniquingKeysWith: { first, _ in first })
        for index in sets.indices {
            var seen: Set<UUID> = [sets[index].id]
            var current = sets[index].parentID
            while let parent = current {
                if !seen.insert(parent).inserted {
                    sets[index].parentID = nil
                    parentByID[sets[index].id] = nil
                    break
                }
                current = parentByID[parent] ?? nil
            }
        }
        let appFolders = Set(sets.filter { !$0.apps.isEmpty }.map(\.id))
        for index in sets.indices where sets[index].parentID != nil {
            if !sets[index].apps.isEmpty || appFolders.contains(sets[index].parentID!) { sets[index].parentID = nil }
        }
        for index in smartSets.indices {
            if let parent = smartSets[index].parentID, !valid.contains(parent) || appFolders.contains(parent) {
                smartSets[index].parentID = nil
            }
        }
        flattenDeepFolders()
    }

    private mutating func flattenDeepFolders() {
        let names = Dictionary(sets.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        let last = Self.folderLevels - 1
        func moved(name: String, chain: [UUID]) -> (parent: UUID, name: String)? {
            guard chain.count > last else { return nil }
            let tail = chain[last...].compactMap { names[$0] } + [name]
            return (chain[last - 1], tail.joined(separator: " / "))
        }
        let setMoves = sets.indices.compactMap { index in
            moved(name: sets[index].name, chain: ancestorIDs(ofSet: sets[index].id)).map { (index, $0) }
        }
        let smartMoves = smartSets.indices.compactMap { index in
            smartSets[index].parentID.flatMap { parent in
                moved(name: smartSets[index].name, chain: ancestorIDs(ofSet: parent) + [parent]).map { (index, $0) }
            }
        }
        for (index, move) in setMoves {
            sets[index].parentID = move.parent
            sets[index].name = move.name
        }
        for (index, move) in smartMoves {
            smartSets[index].parentID = move.parent
            smartSets[index].name = move.name
        }
    }

    // MARK: Locations

    public func showsSubfolders(for folder: WatchedFolder) -> Bool {
        if let explicit = folder.showsSubfolders { return explicit }
        if WatchedFolder.builtInIDs.contains(folder.id) { return false }
        return folder.id != fontLibraryLocation?.id
    }

    public mutating func absorbNestedFolders() {
        guard folders.count > 1 else { return }
        let libraryID = fontLibraryLocation?.id
        var removed = Set<UUID>()
        let indices = folders.indices.sorted { folders[$0].path.count < folders[$1].path.count }
        let absorbable = folders.indices.filter {
            let id = folders[$0].id
            return id != libraryID && folderNames[id.uuidString] == nil && !sidebar.hidden.contains("folder.\(id)")
        }
        var places: [Int: FolderPath.Place?] = [:]
        func localPlace(_ index: Int) -> FolderPath.Place? {
            if let known = places[index] { return known }
            let place = Reachability.isOnLocalDisk(folders[index].path) ? FolderPath.Place(folders[index].url) : nil
            places.updateValue(place, forKey: index)
            return place
        }
        for outerIndex in indices {
            let outer = folders[outerIndex]
            guard !removed.contains(outer.id), outer.id != libraryID else { continue }
            for innerIndex in absorbable {
                let inner = folders[innerIndex]
                guard inner.id != outer.id, !removed.contains(inner.id), inner.isSwitched(like: outer) else { continue }
                let rel: String?
                if inner.path.hasPrefix(outer.path + "/") {
                    rel = String(inner.path.dropFirst(outer.path.count + 1))
                } else if let outerPlace = localPlace(outerIndex), let innerPlace = localPlace(innerIndex),
                          let inside = FolderPath.relativePath(of: innerPlace, ifInside: outerPlace),
                          FolderPath.relationship(between: outer.url, and: inner.url) == .contains {
                    rel = inside
                } else {
                    rel = nil
                }
                guard let rel else { continue }
                absorb(inner, into: outerIndex, relativePath: rel)
                removed.insert(inner.id)
            }
        }
        guard !removed.isEmpty else { return }
        folders.removeAll { removed.contains($0.id) }
        for id in removed {
            folderNames[id.uuidString] = nil
            sidebar.forget("folder.\(id)")
        }
    }

    public mutating func absorb(_ inner: WatchedFolder, into outerIndex: Int, relativePath rel: String) {
        let outerID = folders[outerIndex].id
        let innerPrefix = inner.id.uuidString + "/"
        let innerExact = inner.id.uuidString
        if inner.inOffice == true || folders[outerIndex].inOffice == nil { folders[outerIndex].inOffice = inner.inOffice }
        for setIndex in smartSets.indices {
            smartSets[setIndex].updateRules { rule in
                guard rule.field == .folder else { return }
                if rule.value == innerExact {
                    rule.value = "\(outerID.uuidString)/\(rel)"
                } else if rule.value.hasPrefix(innerPrefix) {
                    rule.value = "\(outerID.uuidString)/\(rel)/\(rule.value.dropFirst(innerPrefix.count))"
                }
            }
        }
    }

    public mutating func endOfficeChoices(since old: UserData) {
        let chosen = Set(old.folders.filter { $0.inOffice != nil }.map(\.path))
        for index in folders.indices where folders[index].inOffice == nil && chosen.contains(folders[index].path) { folders[index].inOffice = false }
    }

    // MARK: After an activation

    public mutating func forgetPlacedFiles(_ copies: [String: String], retaining failed: Set<String>) {
        fontFiles.removeAll { copies[$0] != nil && !failed.contains($0) }
    }

    public mutating func forgetInstalledAddedFiles() {
        let installed = Set(records.installedCopies.values)
        guard fontFiles.contains(where: installed.contains) else { return }
        fontFiles.removeAll(where: installed.contains)
    }
}

extension SidebarPreferences {
    public static let tagsSectionKey = "section.tags"
    public static let setsSectionKey = "section.sets"
}
