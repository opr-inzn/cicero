import CiceroCore
import Foundation

extension AppModel {
    func newTag(for families: [Family] = []) {
        let request = NewTagRequest(families: families, color: TagColor.next(after: data.tagColors.values))
        ask { $0.newTagRequest = request }
    }

    func addTag(named name: String, color: TagColor?, to families: [Family] = []) {
        data.addTag(named: name, color: color, to: families.map(\.id))
    }

    func renameTag(_ old: String, to new: String) {
        let trimmed = new.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != old, data.tags.contains(old) else { return }
        guard !data.tags.contains(trimmed) else { return showToast(String(localized: "There’s already a tag called “\(trimmed)”")) }
        data.renameTag(old, to: trimmed, recording: syncOn || UserDefaults.standard.bool(forKey: "sync.hasRecord"))
        if selectedItems.contains(.tag(old)) {
            selectSidebarItems(Set(selectedItems.map { $0 == .tag(old) ? .tag(trimmed) : $0 }))
        }
        renameSearchPlace(.tag(old), to: .tag(trimmed))
    }

    func deleteTags(_ names: Set<String>) {
        data.deleteTags(names)
        deselect { if case .tag(let name) = $0 { names.contains(name) } else { false } }
    }

    func setColor(_ color: TagColor?, forTags names: [String]) {
        var data = data
        for name in names { data.tagColors[name] = color }
        self.data = data
    }

    func hasTag(_ tag: String, _ family: Family) -> Bool {
        data.familyTags[family.id]?.contains(tag) ?? false
    }

    func setTag(_ tag: String, _ isOn: Bool, for families: [Family]) {
        data.setTag(tag, isOn, for: families.map(\.id))
    }

    func removeTags(from families: [Family]) {
        var data = data
        for family in families { data.familyTags[family.id] = nil }
        self.data = data
    }

    func tagDots(of family: Family) -> [TagDot] {
        tagDots[family.id] ?? []
    }

    // MARK: Ratings

    func rating(of family: Family) -> Int? {
        data.familyRatings[family.id]
    }

    func setRating(_ stars: Int?, for families: [Family]) {
        let stars = stars.flatMap { (1...5).contains($0) ? $0 : nil }
        var data = data
        for family in families { data.familyRatings[family.id] = stars }
        self.data = data
    }

    func note(of family: Family) -> String? {
        data.familyNotes[family.id]
    }

    func setNote(_ note: String, for family: Family) {
        let note = note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : note
        guard data.familyNotes[family.id] != note else { return }
        data.familyNotes[family.id] = note
    }
}
