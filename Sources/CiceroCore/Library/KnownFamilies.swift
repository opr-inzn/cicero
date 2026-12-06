import Foundation

public enum KnownFamilies {
    public static func of(_ onlineOnly: [String: [String]], caches: URL, listed: [Family] = []) -> [Family] {
        guard !onlineOnly.isEmpty,
              let data = try? Data(contentsOf: caches.appendingPathComponent("faces.cache", isDirectory: false), options: .mappedIfSafe),
              let files = FaceCache.decode(data)
        else { return [] }
        return LibraryScanner.unifyingManufacturerCase(onlineOnly.sorted { $0.key < $1.key }.compactMap { name, paths in
            var seen = Set<FaceID>()
            let faces = paths.flatMap { files[$0]?.faces ?? [] }.filter { $0.familyName == name && seen.insert($0.id).inserted }
            guard !faces.isEmpty else { return nil }
            let order = LibraryScanner.axisOrder(of: faces)
            let known = faces.sorted { LibraryScanner.stylePrecedes($0, $1, axisOrder: order) }.map { LibraryFace(face: $0, state: .inactive) }
            return Family(name: name, faces: known, state: .inactive, folderIDs: [],
                          manufacturer: known.lazy.compactMap { Foundry.normalized($0.face.manufacturer) }.first)
        }, like: listed)
    }
}
