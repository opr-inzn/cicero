import CiceroCore
import Foundation

struct TemporaryLists {
    let key: [Int]
    let all: [Family]
    let allByID: [String: Family]
    let onByID: [String: Family]
    let earlier: [Family]
    let earlierByID: [String: Family]
}

enum LastActive {
    case now, lastSession, day(String)

    var text: String {
        switch self {
        case .now: String(localized: "temporary.now", defaultValue: "Now")
        case .lastSession: String(localized: "Last Session")
        case .day(let day): day
        }
    }
}

extension AppModel {
    var showsTemporary: Bool {
        selectedItems == [.temporary] && documentList == nil && similarFamilyID == nil && externalSimilar == nil
    }

    var temporaryLists: TemporaryLists {
        let library = library, key = [library.fingerprint, groupRevision, temporaryHistoryRevision]
        if let cached = temporaryListsCache, cached.key == key { return cached }
        let entries = temporaryHistory.entries
        var on: [Family] = [], all: [Family] = []
        var earlier: [(family: Family, whole: Family, activated: Date)] = []
        if library.hasFacesOnUntilQuit || !entries.isEmpty {
            let candidates = library.families.concurrentFilter { family in
                family.faces.contains { face in
                    face.isOnUntilQuit || entries[face.face.path] != nil || face.copies.contains { entries[$0.face.path] != nil }
                }
            }
            for family in candidates where data.lists(family) {
                let active = Set(family.faces.filter(\.isOnUntilQuit).map(\.id))
                var off = Set<FaceID>()
                var latest = Date.distantPast
                for face in family.faces where !face.isMissingFile {
                    let copies = face.everyCopy
                    guard !copies.contains(where: \.state.isActive),
                          let newest = copies.compactMap({ copy in entries[copy.face.path].map { (id: copy.id, activated: $0.activated) } })
                              .max(by: { $0.activated < $1.activated }) else { continue }
                    off.insert(newest.id)
                    latest = max(latest, newest.activated)
                }
                guard let whole = family.only(where: { active.contains($0.face.id) || off.contains($0.face.id) }) else { continue }
                if let family = family.only(where: { active.contains($0.face.id) }) {
                    on.append(family)
                    all.append(whole)
                }
                if let family = family.only(where: { off.contains($0.face.id) }) { earlier.append((family, whole, latest)) }
            }
        }
        let onByID = Dictionary(on.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let order = earlier.indices.sorted {
            earlier[$0].activated != earlier[$1].activated ? earlier[$0].activated > earlier[$1].activated : $0 < $1
        }
        all += order.map { earlier[$0].whole }.filter { onByID[$0.id] == nil }
        let sorted = order.map { earlier[$0].family }
        let lists = TemporaryLists(key: key, all: all, allByID: Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }),
                                   onByID: onByID, earlier: sorted,
                                   earlierByID: Dictionary(sorted.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }))
        temporaryListsCache = lists
        return lists
    }

    func temporaryGroups(_ families: [Family]) -> [FamilyGroup] {
        let lists = temporaryLists, on = families.compactMap { lists.onByID[$0.id] }
        let earlier: [Family]
        if shownSort == nil {
            let ids = Set(families.map(\.id))
            earlier = lists.earlier.filter { ids.contains($0.id) }
        } else {
            earlier = families.compactMap { lists.earlierByID[$0.id] }
        }
        guard !earlier.isEmpty else { return [FamilyGroup(title: nil, families: on[...])] }
        let last = FamilyGroup(title: String(localized: "Last 7 Days"), families: earlier[...], repeated: Set(on.map(\.id)), isEarlier: true)
        return on.isEmpty ? [last] : [FamilyGroup(title: String(localized: "Active"), families: on[...]), last]
    }

    func temporaryStarts(_ groups: [FamilyGroup]) -> [Int] {
        guard groups.count > 1, groups[1].families.contains(where: { !groups[1].repeated.contains($0.id) }) else { return [] }
        return [0, groups[0].families.count]
    }

    func temporaryRows(_ rows: [FontRow], families: [Family]) -> (rows: [FontRow], headers: [Int: FamilyGroup]) {
        let known = Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var shown: [FontRow] = []
        var headers: [Int: FamilyGroup] = [:]
        for group in temporaryGroups(families) {
            if group.title != nil { headers[shown.count] = group }
            for family in group.families {
                guard var row = known[family.id] else { continue }
                row.slice = family
                row.itemID = group.itemID(of: family)
                row.position = shown.count
                shown.append(row)
            }
        }
        return (shown, headers)
    }

    var lastSessionFamilies: [[LibraryFace]] {
        temporaryLists.earlier.map { family in
            family.faces.filter { $0.canActivateTemporarily && temporaryHistory.wasOnLastSession($0.face.path) }
        }.filter { !$0.isEmpty }
    }

    func activateLastSession() {
        activateTemporarily(lastSessionFamilies.flatMap(\.self))
    }

    func lastActive(of faces: [LibraryFace]) -> LastActive? {
        if faces.contains(where: \.isOnUntilQuit) { return .now }
        if faces.contains(where: { temporaryHistory.wasOnLastSession($0.face.path) }) { return .lastSession }
        let entries = faces.compactMap { temporaryHistory.entries[$0.face.path] }
        guard !entries.isEmpty else { return nil }
        let ended = entries.compactMap(\.ended).max() ?? .now, calendar = Calendar.current
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: ended), to: calendar.startOfDay(for: .now)).day ?? 0
        return switch days {
        case ...0: .day(String(localized: "Today"))
        case 1: .day(String(localized: "Yesterday"))
        default: .day(String(localized: "\(days.plain) days ago"))
        }
    }

    func noteTemporary(since old: ActivationRecords) {
        guard data.records.temporary != old.temporary else { return }
        var history = temporaryHistory
        history.note(from: old.temporary, to: data.records.temporary, quitting: isQuitting, undoing: isRestoringTemporary && !isQuitting)
        guard history != temporaryHistory else { return }
        temporaryHistory = history
        temporaryHistoryFile.save(history)
    }

    func restoringTemporary(_ change: () -> Void) {
        let former = isRestoringTemporary
        isRestoringTemporary = true
        change()
        isRestoringTemporary = former
    }

    func moveTemporaryHistory(from old: String?, to new: String) {
        guard let old, old != new else { return }
        setTemporaryHistory { $0.move(from: old, to: new) }
    }

    func setTemporaryHistory(_ change: (inout TemporaryHistory) -> Void) {
        var history = temporaryHistory
        change(&history)
        guard history != temporaryHistory else { return }
        temporaryHistory = history
        temporaryHistoryFile.save(history)
    }
}
