import CiceroCore
import Foundation

enum TemporaryView {
    case active, previous
}

struct PreviousTemporary {
    let key: [Int]
    let families: [Family]
    let byID: [String: Family]
}

extension AppModel {
    var showsPreviousTemporary: Bool {
        selectedItems == [.temporary] && temporaryView == .previous
            && documentList == nil && similarFamilyID == nil && externalSimilar == nil
    }

    var previousTemporary: [Family] { previousTemporaryEntry.families }

    var previousTemporaryByID: [String: Family] { previousTemporaryEntry.byID }

    func previousTemporary(_ id: String) -> Family? { previousTemporaryEntry.byID[id] }

    private var previousTemporaryEntry: PreviousTemporary {
        let library = shownLibrary, key = [library.fingerprint, groupRevision, temporaryHistoryRevision]
        if let cached = previousTemporaryCache, cached.key == key || isShowingPart && cached.key.last == key.last { return cached }
        let entries = temporaryHistory.entries
        var found: [(family: Family, activated: Date)] = []
        if !entries.isEmpty {
            let remembered = library.families.concurrentFilter { family in
                family.faces.contains { face in
                    entries[face.face.path] != nil || face.copies.contains { entries[$0.face.path] != nil }
                }
            }
            for family in remembered where data.lists(family) {
                var chosen = Set<String>()
                var latest = Date.distantPast
                for face in family.faces where !face.isMissingFile {
                    let copies = face.everyCopy
                    guard !copies.contains(where: \.state.isActive),
                          let newest = copies.compactMap({ copy in entries[copy.face.path].map { (path: copy.face.path, activated: $0.activated) } })
                              .max(by: { $0.activated < $1.activated }) else { continue }
                    chosen.insert(newest.path)
                    latest = max(latest, newest.activated)
                }
                guard let off = family.only(where: { chosen.contains($0.face.path) && !$0.state.isActive }) else { continue }
                found.append((off, latest))
            }
        }
        let families = found.indices.sorted {
            found[$0].activated != found[$1].activated ? found[$0].activated > found[$1].activated : $0 < $1
        }.map { found[$0].family }
        let entry = PreviousTemporary(key: key, families: families, byID: Dictionary(families.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }))
        previousTemporaryCache = entry
        return entry
    }

    var lastSessionFaces: [LibraryFace] {
        previousTemporary.flatMap(\.faces).filter { $0.canActivateTemporarily && temporaryHistory.wasOnLastSession($0.face.path) }
    }

    func activateLastSession() {
        activateTemporarily(lastSessionFaces)
    }

    func noteTemporary(since old: ActivationRecords) {
        guard data.records.temporary != old.temporary else { return }
        var history = temporaryHistory
        history.note(from: old.temporary, to: data.records.temporary, quitting: isQuitting, undoing: isRestoringTemporary)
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

    func openTemporaryView() {
        temporaryHistory.prune()
        temporaryView = library.hasFacesOnUntilQuit || previousTemporary.isEmpty ? .active : .previous
    }
}
