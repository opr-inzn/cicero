import Foundation

public struct FollowedLocation: Codable, Equatable, Sendable {
    struct File: Codable, Equatable, Sendable {
        var digest: Data
        var version: [Int64]
        var copy: String
    }

    var files: [String: File] = [:]
    var declined: [String: Data] = [:]
    public var updates: Bool?
    public var deletes: Bool?
    public var isEmpty: Bool { files.isEmpty }

    public var copies: [String] { files.values.map(\.copy) }

    public init() {}

    public mutating func forgetDeclined() { declined = [:] }

    public mutating func decline(_ changes: LocationChanges) { declined.merge(changes.pending) { $1 } }

    public mutating func forget(_ originals: Set<String>, in folder: String) {
        for path in originals where path.hasPrefix(folder + "/") { files[String(path.dropFirst(folder.count + 1))] = nil }
    }
}

public struct LocationChanges: Sendable {
    public struct Update: Sendable {
        public let original: String
        public let replacement: FileReplacement
        public let families: [String]
        let digest: Data
    }

    public struct Deletion: Sendable {
        public let copy: String
        public let families: [String]
        let original: String
        let stamp: SharedFontStamp
    }

    public let files: [String: [Int64]]
    public let inLibrary: [String: [Int64]]
    public var followed: FollowedLocation
    public internal(set) var new: [String] = []
    public internal(set) var changed: [Update] = []
    public internal(set) var conflicts: [Update] = []
    public internal(set) var deleted: [Deletion] = []
    public internal(set) var leftOut: [String] = []
    var pending: [String: Data] = [:]
    var unsafe = false

    public var hasUpdates: Bool { !new.isEmpty || !changed.isEmpty }
    public var isDeclined: Bool { pending.allSatisfy { followed.declined[$0.key] == $0.value } }
    public var asksAboutDeletions: Bool { deleted.count > 10 || unsafe }

    public mutating func decline() { followed.decline(self) }

    public mutating func keepLibraryVersions() {
        for update in conflicts { followed.files[update.original]?.digest = update.digest }
        conflicts = []
    }

    public mutating func keepDeleted() {
        for deletion in deleted { followed.files[deletion.original] = nil }
        deleted = []
    }
}

public final class FollowedLocationsFile: Sendable {
    private let support: URL
    private let queue = DispatchQueue(label: "cicero.followed-locations", qos: .utility)
    private var url: URL { support.appendingPathComponent("followed-locations.json", isDirectory: false) }

    public init(support: URL) { self.support = support }

    public func load() -> [UUID: FollowedLocation] {
        guard let data = try? Data(contentsOf: url), let saved = try? JSONDecoder().decode([String: FollowedLocation].self, from: data) else { return [:] }
        return Dictionary(saved.compactMap { id, location in UUID(uuidString: id).map { ($0, location) } }, uniquingKeysWith: { first, _ in first })
    }

    public func save(_ locations: [UUID: FollowedLocation]) {
        let saved = Dictionary(uniqueKeysWithValues: locations.map { ($0.key.uuidString, $0.value) })
        queue.async { [support, url] in
            guard let data = try? JSONEncoder().encode(saved) else { return }
            _ = UserDataStore.writeAtomically(data, to: url, in: support, syncDirectory: false)
        }
    }

    public func flush() { queue.sync {} }
}

extension ActivationEngine {
    @concurrent
    public func following(_ copies: [String: String], in folder: String, adding followed: FollowedLocation?) async -> FollowedLocation {
        var followed = followed ?? FollowedLocation()
        guard let root = fontLibrary?.path else { return followed }
        let copies = copies.filter { $0.key.hasPrefix(folder + "/") && $0.value.hasPrefix(root + "/") }
        let stamps = Self.inParts(Array(Set(copies.keys).union(copies.values))) { SharedFontStamp($0) }.compactMapValues(\.self)
        for (path, copy) in copies {
            guard let stamp = stamps[path], stamps[copy]?.digest == stamp.digest else { continue }
            let name = String(path.dropFirst(folder.count + 1))
            followed.files[name] = .init(digest: stamp.digest, version: stamp.attributes.version, copy: String(copy.dropFirst(root.count + 1)))
            followed.declined[name] = nil
        }
        return followed
    }

    @concurrent
    public func changes(in folder: String, files: [String: [Int64]], inLibrary: [String: [Int64]], since before: FollowedLocation,
                        usedElsewhere: Set<String>, locations folders: [String], library: Library) async -> LocationChanges? {
        guard let root = fontLibrary?.path else { return nil }
        var changes = LocationChanges(files: files, inLibrary: inLibrary, followed: before)
        let present = Dictionary(uniqueKeysWithValues: files.map { (String($0.key.dropFirst(folder.count + 1)), $0.key) })
        let toRead = present.filter { before.files[$0.key]?.version != files[$0.value] }
        let stamps = Self.inParts(toRead.values.sorted()) { SharedFontStamp($0) }.compactMapValues(\.self)
        var gone = before.files.filter { present[$0.key] == nil }
        changes.unsafe = gone.count > 1 && gone.count == before.files.count

        var altered: [String: String] = [:], added: [String] = []
        for (name, path) in toRead.sorted(by: { $0.key < $1.key }) {
            guard let stamp = stamps[path] else { continue }
            if let file = before.files[name] {
                if file.digest == stamp.digest { changes.followed.files[name]?.version = stamp.attributes.version } else { altered[name] = name }
            } else if let old = gone.filter({ $0.value.digest == stamp.digest }).keys.min(), let file = gone.removeValue(forKey: old) {
                changes.followed.files[old] = nil
                changes.followed.files[name] = .init(digest: file.digest, version: stamp.attributes.version, copy: file.copy)
            } else {
                added.append(name)
            }
        }

        let bySize = Dictionary(grouping: inLibrary.keys, by: { inLibrary[$0]?[2] ?? -1 })
        var known: [String: SharedFontStamp] = [:]
        func stamp(_ path: String) -> SharedFontStamp? {
            if let read = known[path] { return read }
            guard inLibrary[path] != nil, let read = SharedFontStamp(path, previous: library.sharedStamps[path]) else { return nil }
            known[path] = read
            return read
        }
        func find(_ digest: Data, size: Int64?) -> String? {
            guard let size else { return nil }
            return bySize[size, default: []].sorted().first { stamp($0)?.digest == digest }
        }
        func copy(of file: FollowedLocation.File) -> (path: String, stamp: SharedFontStamp)? {
            let path = root + "/" + file.copy
            if let there = stamp(path) { return (path, there) }
            guard let moved = find(file.digest, size: file.version.count > 2 ? file.version[2] : nil), let there = stamp(moved) else { return nil }
            return (moved, there)
        }

        var faces: [String: [FontFace]] = [:]
        func read(_ path: String) -> [FontFace] {
            if let known = faces[path] { return known }
            let found = FontFileReader.faces(atPath: path)
            faces[path] = found
            return found
        }
        var newcomers: [String] = []
        for name in added {
            guard let path = present[name], let stamp = stamps[path] else { continue }
            if let same = find(stamp.digest, size: stamp.size) {
                changes.followed.files[name] = .init(digest: stamp.digest, version: stamp.attributes.version, copy: String(same.dropFirst(root.count + 1)))
                continue
            }
            let keys = Set(read(path).map { FaceKey($0) })
            guard !keys.isEmpty else { continue }
            let old = gone.keys.sorted().first { name in
                gone[name].flatMap(copy).map { Set(read($0.path).map { FaceKey($0) }) == keys } == true
            }
            if let old {
                gone[old] = nil
                altered[name] = old
            } else {
                newcomers.append(name)
            }
        }

        let wanted = Dictionary(grouping: altered.keys, by: { before.files[altered[$0]!]!.copy })
        for (name, old) in altered.sorted(by: { $0.key < $1.key }) {
            guard !Task.isCancelled else { return nil }
            guard let path = present[name], let stamp = stamps[path], var file = before.files[old], !read(path).isEmpty else { continue }
            func follow(_ copy: String) {
                changes.followed.files[old] = nil
                file.digest = stamp.digest
                file.version = stamp.attributes.version
                file.copy = copy
                changes.followed.files[name] = file
            }
            guard let target = copy(of: file) else { continue }
            if target.stamp.digest == stamp.digest {
                follow(String(target.path.dropFirst(root.count + 1)))
                continue
            }
            let rivals = wanted[file.copy, default: []].compactMap { present[$0].flatMap { stamps[$0]?.digest } }
            let stays = changes.followed.files.contains { $0.key != name && $0.key != old && $0.value.copy == file.copy && present[$0.key] != nil && altered[$0.key] == nil }
            guard Set(rivals).count == 1, !stays, !usedElsewhere.contains(file.copy) else { continue }
            var replacement = FileReplacement(old: target.path, added: path)
            replacement.stamp = target.stamp
            if old != name {
                changes.followed.files[old] = nil
                changes.followed.files[name] = .init(digest: file.digest, version: [], copy: file.copy)
            }
            let update = LocationChanges.Update(original: name, replacement: replacement, families: Self.names(read(target.path) + read(path)), digest: stamp.digest)
            if target.stamp.digest == file.digest {
                if !changes.changed.contains(where: { $0.replacement.old == target.path }) { changes.changed.append(update) }
                changes.pending[name] = stamp.digest
            } else if !changes.conflicts.contains(where: { $0.replacement.old == target.path }) {
                changes.conflicts.append(update)
            }
        }

        let families = Set(newcomers.flatMap { read(present[$0]!).map(\.familyName) })
        let unlisted = await unlistedFiles(inLibrary.keys.sorted(), in: library) + library.filesToCheck(for: families).filter { inLibrary[$0] != nil }
        let others = await filesWithOtherVersions(Dictionary(uniqueKeysWithValues: newcomers.map { (present[$0]!, read(present[$0]!)) }), library: library,
                                                  unlisted: await readFonts(newcomers.isEmpty ? [] : unlisted))
        for name in newcomers {
            guard let path = present[name], let stamp = stamps[path] else { continue }
            if others.contains(path) {
                guard before.declined[name] != stamp.digest else { continue }
                changes.leftOut += Self.names(read(path))
                changes.followed.declined[name] = stamp.digest
            } else {
                changes.new.append(path)
                changes.pending[name] = stamp.digest
            }
        }

        for (name, file) in gone.sorted(by: { $0.key < $1.key }) {
            guard !Task.isCancelled else { return nil }
            guard !usedElsewhere.contains(file.copy), !changes.followed.files.contains(where: { $0.value.copy == file.copy && present[$0.key] != nil }) else {
                changes.followed.files[name] = nil
                continue
            }
            guard let target = copy(of: file), target.stamp.digest == file.digest else { continue }
            let held = read(target.path), keys = Set(held.map { FaceKey($0) })
            let copies = Set(held.map(\.familyName)).compactMap(library.family).flatMap(\.faces).flatMap(\.everyCopy).map(\.face).filter { keys.contains(FaceKey($0)) }
            let isKept = copies.contains { face in
                !isInFontLibrary(face.path) && folders.contains { face.path.hasPrefix($0 + "/") } && SharedFontStamp(face.path)?.digest == file.digest
            }
            if isKept {
                changes.followed.files[name] = nil
            } else if !changes.deleted.contains(where: { $0.copy == target.path }) {
                changes.deleted.append(.init(copy: target.path, families: Self.names(held), original: name, stamp: target.stamp))
            }
        }
        return changes
    }

    private static func names(_ faces: [FontFace]) -> [String] {
        Set(faces.map(\.familyName)).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    public func trashPlan(for deletions: [LocationChanges.Deletion], title: String, in library: Library, office: [String: OfficeCopy]) -> TrashPlan {
        let paths = deletions.map(\.copy), set = Set(paths)
        let removed = Set(deletions.flatMap(\.families)).filter { name in
            (library.family(name)?.faces.flatMap(\.everyCopy).allSatisfy { set.contains($0.face.path) } ?? false)
                && (library.onlineOnlyFamilies[name] ?? []).allSatisfy(set.contains)
        }
        var plan = TrashPlan(title: title, paths: paths, otherFamilies: [], protectedCount: 0, removedFamilies: removed.sorted(), includesCopies: false)
        prepareTrash(&plan, in: library, office: office)
        // Data loss: only the version that was compared may go, not one another Mac put there since.
        for deletion in deletions {
            plan.stamps[deletion.copy] = deletion.stamp
            plan.unstamped[deletion.copy] = nil
            plan.placeholders[deletion.copy] = nil
        }
        return plan
    }
}
