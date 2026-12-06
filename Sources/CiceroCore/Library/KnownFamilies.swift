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
            var seen = Set(local.map(\.face.postScriptName))
            let faces = paths.flatMap { path in (files[path]?.faces ?? []).map { (face: $0, path: path) } }
                .filter { $0.face.familyName == name && seen.insert($0.face.postScriptName).inserted }
            guard !faces.isEmpty else { return nil }
            let order = LibraryScanner.axisOrder(of: faces.map(\.face))
            let known = local + faces.sorted { LibraryScanner.stylePrecedes($0.face, $1.face, axisOrder: order) }.map {
                LibraryFace(face: $0.face, state: .inactive, dateAdded: files[$0.path]?.dateAdded, folderIDs: folderIDs(of: $0.path))
            }
            return Family(name: name, faces: known, state: LibraryScanner.familyState(of: known), folderIDs: known.reduce(into: Set<UUID>()) { $0.formUnion($1.folderIDs) },
                          manufacturer: known.lazy.compactMap { Foundry.normalized($0.face.manufacturer) }.first)
        }, like: listed)
    }
}
