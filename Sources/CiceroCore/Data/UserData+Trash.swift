import Foundation

extension UserData {
    public mutating func restoreTrashed(_ names: [String], from before: UserData, keeping: Set<String> = []) {
        guard !names.isEmpty else { return }
        let restored = Set(names)
        func returning(in families: [String]) -> Set<String> {
            names.count < 10 ? restored.filter(families.contains) : restored.intersection(families)
        }
        var present = sets.map { returning(in: $0.families) }
        let folders = before.sets.compactMap { old in
            sets.firstIndex { $0.id == old.id }.map { (index: $0, families: returning(in: old.families), styles: old.styles) }
        }
        for name in names {
            if activations[name] == nil { activations[name] = before.activations[name] }
            if keeping.contains(name) { continue }
            for old in folders {
                let index = old.index
                if old.families.contains(name), present[index].insert(name).inserted { sets[index].families.append(name) }
                if let styles = old.styles[name] {
                    let present = sets[index].styles[name] ?? []
                    sets[index].styles[name] = present + styles.filter { !present.contains($0) }
                }
            }
            if let tags = before.familyTags[name] {
                let present = familyTags[name] ?? []
                familyTags[name] = present + tags.filter { !present.contains($0) }
            }
            if familyRatings[name] == nil { familyRatings[name] = before.familyRatings[name] }
            if familyNotes[name] == nil { familyNotes[name] = before.familyNotes[name] }
            if foundryOverrides[name] == nil { foundryOverrides[name] = before.foundryOverrides[name] }
            if classificationOverrides[name] == nil { classificationOverrides[name] = before.classificationOverrides[name] }
        }
    }

    public mutating func forgetTrashed(_ names: [String], keeping: Set<String>) {
        guard !names.isEmpty else { return }
        let removed = Set(names).subtracting(keeping)
        for index in sets.indices { sets[index].remove(families: removed) }
        for name in names { activations[name] = nil }
        for name in removed {
            familyTags[name] = nil
            familyRatings[name] = nil
            familyNotes[name] = nil
            foundryOverrides[name] = nil
            classificationOverrides[name] = nil
        }
    }
}
