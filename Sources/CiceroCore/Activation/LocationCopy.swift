import Foundation

extension ActivationEngine {
    @concurrent
    public func readFonts(_ files: [String]) async -> [String: [FontFace]] {
        Self.inParts(files) { FontFileReader.faces(atPath: $0) }.filter { !$0.value.isEmpty }
    }

    private func digests(_ paths: [String]) -> [String: String] {
        Self.inParts(paths) { readStamps.digest($0, known: nil) }.compactMapValues(\.self)
    }

    private static func inParts<T: Sendable>(_ paths: [String], read: @Sendable (String) -> T) -> [String: T] {
        var found: [String: T] = [:]
        for start in stride(from: 0, to: paths.count, by: 16) where !Task.isCancelled {
            let part = Array(paths[start..<min(start + 16, paths.count)])
            for (path, value) in zip(part, part.concurrentMap(read)) { found[path] = value }
        }
        return found
    }

    @concurrent
    public func identicalFiles(to files: [String], records: ActivationRecords) async -> [String: String] {
        let sizes = Set(files.compactMap { SharedFontStamp.Attributes($0)?.size }), on = records.inPlace
        let inLibrary = (fontLibrary.map { LibraryScanner.list($0).paths } ?? [])
            .filter { isInFontLibrary($0) && SharedFontStamp.Attributes($0).map { sizes.contains($0.size) } == true }
            .sorted { on.contains($0) != on.contains($1) ? on.contains($0) : $0 < $1 }
        let read = digests(inLibrary + files)
        var known: [String: String] = [:], found: [String: String] = [:]
        for path in inLibrary { if let digest = read[path], known[digest] == nil { known[digest] = path } }
        for path in files {
            guard let digest = read[path] else { continue }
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
    public func identicalCopies(_ placed: [String: String]) async -> [String: String] {
        let read = digests(Array(Set(placed.keys).union(placed.values)))
        return placed.filter { isInFontLibrary($0.value) && read[$0.key] != nil && read[$0.key] == read[$0.value] }
    }

    @concurrent
    public func unchangedCopies(_ placed: [String: String]) async -> [String: String] {
        placed.filter { readStamps.unchanged($0.key) && readStamps.unchanged($0.value) }
    }

    // Data loss: another Mac can have put its own file at a new copy’s path, and the original can be gone.
    @concurrent
    public func removeCopies(_ copies: [String: String], progress: @Sendable (Int, Int) -> Void = { _, _ in }) async -> Int {
        let all = Array(copies)
        var stayed = 0
        for start in stride(from: 0, to: all.count, by: 16) {
            progress(start, all.count)
            stayed += all[start..<min(start + 16, all.count)].map { $0 }.concurrentMap { path, original in
                guard isInFontLibrary(path), Self.removeVerifiedDuplicate(path, keeping: original) else { return !Self.isAbsent(path) }
                removeEmptyFolders(around: path)
                return false
            }.count { $0 }
        }
        return stayed
    }

    @concurrent
    public func partlyOffCollections(_ paths: Set<String>) async -> Set<String> {
        listedOff(paths.filter { ["ttc", "otc"].contains(($0 as NSString).pathExtension.lowercased()) }.sorted())
    }

    @concurrent
    public func afterSwitch(_ faces: [LibraryFace], records: ActivationRecords) async -> [LibraryFace] {
        let linked = Dictionary(records.installedCopies.filter { isInFontLibrary($0.key) && records.inPlace.contains($0.key) }.map { ($0.value, $0.key) }) { min($0, $1) }
        guard !linked.isEmpty else { return faces }
        return faces.map { face in
            let path = face.face.path
            guard let copy = linked[path], !records.inPlace.contains(path), records.temporary[path] == nil, !isOn(path) else { return face }
            return LibraryFace(face: face.face.at(copy), state: .active(.inPlace),
                               copies: [FaceCopy(face: face.face, state: .inactive)] + face.copies.filter { $0.face.path != copy })
        }
    }
}
