import Foundation

extension ActivationEngine {
    @concurrent
    public func identicalFiles(to files: [String], records: ActivationRecords) async -> [String: String] {
        let sizes = Set(files.compactMap { SharedFontStamp.Attributes($0)?.size }), on = records.inPlace
        let inLibrary = (fontLibrary.map { LibraryScanner.list($0).paths } ?? [])
            .filter { isInFontLibrary($0) && SharedFontStamp.Attributes($0).map { sizes.contains($0.size) } == true }
            .sorted { on.contains($0) != on.contains($1) ? on.contains($0) : $0 < $1 }
        var known: [Data: String] = [:], found: [String: String] = [:]
        for (index, digest) in (inLibrary + files).concurrentMap({ SharedFontStamp($0)?.digest }).enumerated() {
            guard let digest else { continue }
            let path = index < inLibrary.count ? inLibrary[index] : files[index - inLibrary.count]
            if let first = known[digest] { found[path] = first } else { known[digest] = path }
        }
        return found
    }

    @concurrent
    public func otherVersions(of added: [String: [FontFace]], library: Library, sharedRoot: String?) async -> [AddedDuplicate] {
        let families = library.families.compactMap { family -> Family? in
            let faces = family.faces.compactMap { face -> LibraryFace? in
                let copies = face.everyCopy.filter { isInFontLibrary($0.face.path) }.map { FaceCopy($0) }
                return copies.first.map { LibraryFace(face: $0.face, state: $0.state, copies: Array(copies.dropFirst())) }
            }
            return faces.isEmpty ? nil : Family(name: family.id, faces: faces, state: LibraryScanner.familyState(of: faces), folderIDs: [], manufacturer: nil)
        }
        return AddedDuplicates.find(in: added, library: Library(families: families, unreadableFiles: [], activePaths: library.activePaths, fingerprint: 0), sharedRoot: sharedRoot)
    }

    @concurrent
    public func identicalCopies(_ placed: [String: String], new: [String]) async -> [String: String] {
        let kept = placed.filter { isInFontLibrary($0.value) && Self.isIdenticalCopy($0.value, of: $0.key) }
        await discardCopies(Set(new).subtracting(kept.values))
        return kept
    }

    // Deletes for good, so only for files this copy has just made, never for one that was in the Library before.
    @concurrent
    public func discardCopies(_ new: Set<String>) async {
        for path in new where isInFontLibrary(path) {
            try? FileManager.default.removeItem(atPath: path)
            removeEmptyFolders(around: path)
        }
    }
}
