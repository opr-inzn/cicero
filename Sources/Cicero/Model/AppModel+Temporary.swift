import CiceroCore
import Foundation

enum TemporaryView {
    case active, previous
}

extension AppModel {
    var showsPreviousTemporary: Bool {
        selectedItems == [.temporary] && temporaryView == .previous
            && documentList == nil && similarFamilyID == nil && externalSimilar == nil
    }

    var previousTemporary: [Family] {
        let library = shownLibrary, key = [library.fingerprint, groupRevision, temporaryHistoryRevision]
        if let cached = previousTemporaryCache, cached.key == key { return cached.families }
        let entries = temporaryHistory.entries
        var found: [(family: Family, activated: Date)] = []
        if !entries.isEmpty {
            for family in library.families {
                guard family.faces.contains(where: { face in
                    entries[face.face.path] != nil || face.copies.contains { entries[$0.face.path] != nil }
                }), data.lists(family) else { continue }
                var hidden = Set<String>()
                for face in family.faces where face.isMissingFile || face.everyCopy.contains(where: \.state.isActive) {
                    hidden.formUnion(face.everyCopy.map(\.face.path))
                }
                guard let off = family.only(where: { entries[$0.face.path] != nil && !hidden.contains($0.face.path) }),
                      let activated = off.faces.compactMap({ entries[$0.face.path]?.activated }).max() else { continue }
                found.append((off, activated))
            }
        }
        let families = found.indices.sorted {
            found[$0].activated != found[$1].activated ? found[$0].activated > found[$1].activated : $0 < $1
        }.map { found[$0].family }
        previousTemporaryCache = (key, families)
        return families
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

    func openTemporaryView() {
        temporaryHistory.prune()
        temporaryView = library.hasFacesOnUntilQuit || previousTemporary.isEmpty ? .active : .previous
    }
}
