import Foundation

public struct CheckedCopies: Sendable {
    public let copies: [String: String]
    fileprivate let stamps: [String: SharedFontStamp]
}

extension ActivationEngine {
    @concurrent
    public func readFonts(_ files: [String]) async -> [String: [FontFace]] {
        Self.inParts(files) { FontFileReader.faces(atPath: $0) }.filter { !$0.value.isEmpty }
    }

    @concurrent
    public func unlistedFiles(_ files: [String], in library: Library) async -> [String] {
        let known = Set(library.families.flatMap(\.faces).flatMap { [$0.face.path] + $0.otherCopies } + library.onlineOnlyFamilies.values.joined())
        return files.filter { !known.contains($0) }
    }

    @concurrent
    public func firstUnreadable(_ files: [String]) async -> String? { files.first { SharedFontStamp($0) == nil } }

    static func inParts<T: Sendable>(_ paths: [String], read: @Sendable (String) -> T) -> [String: T] {
        var found: [String: T] = [:]
        for start in stride(from: 0, to: paths.count, by: 16) where !Task.isCancelled {
            let part = Array(paths[start..<min(start + 16, paths.count)])
            for (path, value) in zip(part, part.concurrentMap(read)) { found[path] = value }
        }
        return found
    }

    @concurrent
    public func identicalFiles(to files: [String], in library: [String], records: ActivationRecords) async -> [String: String] {
        let on = records.inPlace, inLibrary = library.sorted { on.contains($0) != on.contains($1) ? on.contains($0) : $0 < $1 }
        let wanted = Set(files), bySize = Dictionary(grouping: inLibrary + files) { SharedFontStamp.Attributes($0)?.size ?? -1 }.values
        let read = Self.inParts(bySize.filter { $0.count > 1 && $0.contains(where: wanted.contains) }.flatMap(\.self)) { SharedFontStamp($0)?.digest }
        var known: [Data: String] = [:], found: [String: String] = [:]
        for path in inLibrary { if let digest = read[path] ?? nil, known[digest] == nil { known[digest] = path } }
        for path in files {
            guard let digest = read[path] ?? nil else { continue }
            if let first = known[digest] { found[path] = first } else { known[digest] = path }
        }
        return found
    }

    @concurrent
    public func filesWithOtherVersions(_ added: [String: [FontFace]], library: Library, unlisted: [String: [FontFace]]) async -> Set<String> {
        let listed = library.families.flatMap(\.faces).flatMap(\.everyCopy).map(\.face).filter { isInFontLibrary($0.path) }
        let there = Set((listed + unlisted.values.joined()).map { FaceKey($0) })
        return Set(added.filter { $0.value.contains { there.contains(FaceKey($0)) } }.keys)
    }

    @concurrent
    public func checkCopies(_ copies: [String: String]) async -> CheckedCopies {
        let copies = copies.filter { isInFontLibrary($0.value) }
        let stamps = Self.inParts(Array(Set(copies.keys).union(copies.values))) { SharedFontStamp($0) }.compactMapValues(\.self)
        return CheckedCopies(copies: copies.filter { stamps[$0.key] != nil && stamps[$0.key]?.digest == stamps[$0.value]?.digest }, stamps: stamps)
    }

    @concurrent
    public func unchangedCopies(_ checked: CheckedCopies) async -> [String: String] {
        checked.copies.filter { [$0.key, $0.value].allSatisfy { checked.stamps[$0]?.unchanged(at: $0) == true } }
    }

    @concurrent
    public func stillOn(_ originals: Set<String>, in checked: CheckedCopies, records: ActivationRecords) async -> Set<String> {
        originals.filter { path in
            guard let stamp = checked.stamps[path] else { return false }
            if let copy = records.office[path]?.path, registrar.isActive(Self.url(copy), scope: .persistent) { return SharedFontStamp(copy)?.digest == stamp.digest }
            return registrar.isActive(Self.url(path), scope: .persistent) && stamp.unchanged(at: path)
        }
    }

    // Data loss: another Mac can have put its own file at a new copy’s path, and the original can be gone.
    @concurrent
    public func removeCopies(_ copies: [String: String], progress: @Sendable (Int, Int) -> Void = { _, _ in }) async -> Int {
        let all = Array(copies)
        var stayed = 0
        for start in stride(from: 0, to: all.count, by: 16) {
            progress(start, all.count)
            stayed += Array(all[start..<min(start + 16, all.count)]).concurrentMap { path, original in
                guard isInFontLibrary(path), Self.removeVerifiedDuplicate(path, keeping: original) else { return !Self.isAbsent(path) }
                removeEmptyFolders(around: path)
                return false
            }.count { $0 }
        }
        return stayed
    }

    // Data loss: an original goes to the Trash only while its copy in the Library is a separate file with the same contents.
    @concurrent
    public func trashOriginals(_ originals: Set<String>, in checked: CheckedCopies, records: ActivationRecords) async -> Set<String> {
        let unused = await unchangedCopies(checked).filter { path, _ in
            originals.contains(path) && !Self.isProtected(path) && WatchedFolder.detectAppName(forPath: path) == nil && !isInFontLibrary(path)
                && !records.inPlace.contains(path) && records.temporary[path] == nil && records.office[path] == nil
        }
        guard await cancelTurningOff(unused.keys) else { return [] }
        return Set(unused.filter { path, copy in
            !isOn(path) && Self.isIdenticalCopy(path, of: copy) && [copy, path].allSatisfy { checked.stamps[$0]?.unchanged(at: $0) == true } && didTrash(Self.url(path))
        }.keys)
    }

    @concurrent
    public func partlyOff(_ paths: Set<String>, records: ActivationRecords) async -> Set<String> {
        let used = paths.map { ($0, records.office[$0]?.path ?? $0) }
        let off = listedOff(used.flatMap { [$0, $1] }).filter(isOn)
        return Set(used.filter { off.contains($0) || off.contains($1) }.map(\.0))
    }

    @concurrent
    public static func versions(of files: [String]) async -> [String: [Int64]] {
        // Without the change time: a cloud service moves it when it only touches attributes.
        files.reduce(into: [:]) { $0[$1] = (SharedFontStamp.Attributes($1) ?? SharedFontStamp.Attributes($1, online: true))?.version }
    }

    @concurrent
    public static func everyFontFile(in folder: URL) async -> [String: [Int64]]? {
        guard let paths = list(folder), case let files = await versions(of: paths), files.count == paths.count else { return nil }
        return files
    }

    @concurrent
    public static func adobeFiles(among files: [String], in folder: URL) async -> Set<String> {
        // The location can be a link to a folder around Adobe’s.
        let real = LibraryScanner.realPath(folder.path)
        return Set(files.filter { WatchedFolder.isAdobes($0) || WatchedFolder.isAdobes(real + $0.dropFirst(folder.path.count)) })
    }

    @concurrent
    public func ownFiles(among files: [String], in folder: URL) async -> Set<String> {
        let own = [locations.userFonts, locations.allUsersFonts] + locations.allInactiveFolders + [fontLibrary].compactMap(\.self)
        let real = FolderPath.realPath(folder.path), prefixes = own.flatMap { [$0.path + "/", FolderPath.realPath($0.path) + "/"] }
        return Set(files.filter { file in [file, real + file.dropFirst(folder.path.count)].contains { path in prefixes.contains(where: path.hasPrefix) } })
    }

    @concurrent
    public static func listedPaths(of files: [String], in folder: URL) async -> [String: String] {
        guard let listed = await everyFontFile(in: folder) else { return [:] }
        // By the file, not the path: a placed path can go through a link out of the folder, or have other letter case than the disk.
        let paths = Dictionary(listed.map { ($0.value, $0.key) }) { min($0, $1) }
        return await versions(of: files).reduce(into: [:]) { $0[$1.key] = listed[$1.key] == $1.value ? $1.key : paths[$1.value] }
    }

    private static func list(_ folder: URL) -> [String]? {
        let resolved = LibraryScanner.realPath(folder.path)
        return Reachability.listing {
            var isWhole = true, paths: [String] = []
            let walk = FileManager.default.enumerator(at: URL(fileURLWithPath: resolved, isDirectory: true), includingPropertiesForKeys: [.isRegularFileKey],
                                                      options: [.skipsHiddenFiles, .skipsPackageDescendants]) { _, _ in
                isWhole = false
                return false
            }
            while !Task.isCancelled, let url = walk?.nextObject() as? URL {
                guard FontFormat.isFontFile(url.path) else { continue }
                guard let isRegular = try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile else { return nil }
                guard isRegular else { continue }
                paths.append(folder.path + url.path(percentEncoded: false).dropFirst(resolved.count))
            }
            return walk != nil && isWhole && !Task.isCancelled ? paths : nil
        }
    }
}
