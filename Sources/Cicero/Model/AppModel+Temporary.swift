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

extension Family {
    var earlierID: String { AppModel.earlierID(id) }
}

extension AppModel {
    var showsTemporary: Bool {
        selectedItems == [.temporary] && documentList == nil && similarFamilyID == nil && externalSimilar == nil
    }

    var temporaryStamp: [Int] { [temporaryHistoryRevision, Int(Date.now.timeIntervalSinceReferenceDate / 3600)] }

    var temporaryLists: TemporaryLists {
        let library = library, key = [library.fingerprint, groupRevision] + temporaryStamp
        if let cached = temporaryListsCache, cached.key == key { return cached }
        var history = temporaryHistory
        history.prune()
        let entries = history.entries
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
                guard let whole = family.only(exact: true, where: { active.contains($0.face.id) || off.contains($0.face.id) }) else { continue }
                if let family = family.only(exact: true, where: { active.contains($0.face.id) }) {
                    on.append(family)
                    all.append(whole)
                }
                if let family = family.only(exact: true, where: { off.contains($0.face.id) }) { earlier.append((family, whole, latest)) }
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

    nonisolated static func earlierID(_ id: String) -> String { id + "\u{0}" }
    nonisolated static func familyID(ofItem id: String) -> String { id.hasSuffix("\u{0}") ? String(id.dropLast()) : id }

    func itemID(of id: String) -> String {
        showsTemporary && temporaryLists.onByID[id] == nil ? Self.earlierID(id) : id
    }

    var temporaryRows: [FontRow] {
        fontRows(sortedBy: shownSort.map(sortOrder) ?? [], coverageColumns: shownSort.flatMap { $0.isCoverage ? [$0] : nil } ?? []).rows
    }

    func temporaryGroups(_ rows: [FontRow]) -> [FamilyGroup] {
        let families = rows.map(\.family), split = rows.firstIndex(where: \.isEarlier) ?? rows.count
        let on = FamilyGroup(title: split < rows.count ? String(localized: "Active") : nil, families: families[..<split], temporary: .on)
        let earlier = FamilyGroup(title: String(localized: "Last 7 Days"), families: families[split...], temporary: .earlier)
        return [on, earlier].filter { !$0.families.isEmpty }
    }

    func temporaryHeaders(_ rows: [FontRow]) -> [Int: FamilyGroup] {
        Dictionary(uniqueKeysWithValues: temporaryGroups(rows).filter { $0.title != nil }.map { ($0.families.startIndex, $0) })
    }

    func temporarySlices(_ families: [Family]) -> (on: [Family], earlier: [Family]) {
        let lists = temporaryLists, ids = Set(families.map(\.id))
        return (families.compactMap { lists.onByID[$0.id] }, lists.earlier.filter { ids.contains($0.id) })
    }

    var lastSessionFamilies: [[LibraryFace]] {
        temporaryLists.earlier.map { family in
            family.faces.filter { $0.canActivateTemporarily && temporaryHistory.wasOnLastSession($0.face.path) }
        }.filter { !$0.isEmpty }
    }

    func activateLastSession() {
        temporaryHistory.prune()
        activateTemporarily(lastSessionFamilies.flatMap(\.self), places: [.temporary])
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

    func finishReplacing(_ files: Set<String>, records: ActivationRecords, placed: [String: String]) {
        let former = Dictionary(data.records.temporary.map { (placed[$0.key] ?? $0.key, $0.value) }, uniquingKeysWith: { first, _ in first })
        var history = temporaryHistory
        history.move(placed: placed, replacing: files)
        history.note(from: former, to: records.temporary)
        var changed = data, seen = Set<String>()
        changed.records = records
        changed.fontFiles = changed.fontFiles.compactMap { path in
            guard let new = placed[path] else { return path }
            return engine.isInFontLibrary(new) ? nil : new
        }.filter { seen.insert($0).inserted }
        data = changed
        setTemporaryHistory { $0 = history }
    }

    func setTemporaryHistory(_ change: (inout TemporaryHistory) -> Void) {
        var history = temporaryHistory
        change(&history)
        guard history != temporaryHistory else { return }
        temporaryHistory = history
        temporaryHistoryFile.save(history)
    }
}
