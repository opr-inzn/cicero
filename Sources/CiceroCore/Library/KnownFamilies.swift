import Foundation

public enum KnownFamilies {
    public static func of(_ onlineOnly: [String: [String]], caches: URL, listed: [Family] = [], folders: [WatchedFolder] = [],
                          addedFiles: Set<String> = []) -> [Family] {
        guard !onlineOnly.isEmpty,
              let data = try? Data(contentsOf: caches.appendingPathComponent("faces.cache", isDirectory: false), options: .mappedIfSafe),
              let files = FaceCache.decode(data)
        else { return [] }
        let roots = folders.map { ($0.id, FolderPath.prefixes(of: $0)) }
        let listedByID = Dictionary(listed.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        func folderIDs(of path: String) -> Set<UUID> {
            var ids = Set(roots.filter { $0.1.contains(where: path.hasPrefix) }.map(\.0))
            if addedFiles.contains(path) { ids.insert(WatchedFolder.addedFilesID) }
            return ids
        }
        return LibraryScanner.unifyingManufacturerCase(onlineOnly.sorted { $0.key < $1.key }.compactMap { name, paths in
            let local = listedByID[name]?.faces ?? []
            struct Style: Hashable { let name: String, italic: Bool }
            var seen = Set(local.map { Style(name: $0.face.postScriptName, italic: $0.face.isItalic) })
            var copiesIn = Set<UUID>(), earliest: [Style: Date] = [:]
            let faces = paths.flatMap { path in (files[path]?.faces ?? []).map { (face: $0, path: path) } }.filter { found in
                guard found.face.familyName == name else { return false }
                let style = Style(name: found.face.postScriptName, italic: found.face.isItalic)
                if let added = files[found.path]?.dateAdded { earliest[style] = min(earliest[style] ?? added, added) }
                if seen.insert(style).inserted { return true }
                copiesIn.formUnion(folderIDs(of: found.path))
                return false
            }
            func added(_ face: FontFace, _ own: Date?) -> Date? {
                [own, earliest[Style(name: face.postScriptName, italic: face.isItalic)]].compactMap(\.self).min()
            }
            guard !faces.isEmpty || !copiesIn.isEmpty || !earliest.isEmpty else { return nil }
            let merged = local.map {
                LibraryFace(face: $0.face, state: $0.state, otherCopies: $0.otherCopies, copies: $0.copies, dateAdded: added($0.face, $0.dateAdded),
                            app: $0.app, folderIDs: $0.folderIDs)
            } + faces.map {
                LibraryFace(face: $0.face, state: .inactive, dateAdded: added($0.face, nil), folderIDs: folderIDs(of: $0.path))
            }
            let order = LibraryScanner.axisOrder(of: merged.map(\.face))
            let known = merged.sorted { LibraryScanner.stylePrecedes($0.face, $1.face, axisOrder: order) }
            return Family(name: name, faces: known, state: LibraryScanner.familyState(of: known), folderIDs: known.reduce(into: copiesIn) { $0.formUnion($1.folderIDs) },
                          manufacturer: known.lazy.compactMap { Foundry.normalized($0.face.manufacturer) }.first)
        }, like: listed)
    }
}
