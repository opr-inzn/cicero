import Foundation

public struct FollowedLibrary: Equatable, Sendable {
    public let path: String
    public let shared: UUID?

    public init(path: String, shared: UUID?) { (self.path, self.shared) = (path, shared) }

    @concurrent public static func read(at root: URL, expecting expected: UUID?) async -> Self? {
        let folder = SyncFolder(library: root), names: [String]
        do {
            names = try folder.names()
        } catch {
            // Data loss: sync files that can’t be read are no proof that the library isn’t shared.
            guard error == .missing, FileManager.default.fileExists(atPath: root.path) else { return nil }
            names = []
        }
        var found: UUID?
        for name in names {
            let id: UUID? = switch await folder.read(name)?.contents {
            case .file(let file): file.library
            case .unreadable(let header, _): header.library
            default: nil
            }
            found = found ?? id
            if let id, expected == nil || id == expected { return Self(path: root.path, shared: id) }
        }
        return names.isEmpty || found != nil ? Self(path: root.path, shared: found) : nil
    }
}

public struct FollowedLocation: Codable, Equatable, Sendable {
    struct File: Codable, Equatable, Sendable {
        var digest: Data
        var version: [Int64]
        var copy: String
        var fonts: Set<FaceKey>
        var isOwnCopy: Bool
    }

    var files: [String: File] = [:]
    var declined: [String: Data] = [:]
    var leftOut: [String: Data] = [:]
    public var updates: Bool?
    public var deletes: Bool?
    public var library: String?
    public var sharedLibrary: UUID?

    public var isEmpty: Bool { files.isEmpty }
    public var copies: [String] { files.values.map(\.copy) }

    public init() {}

    public mutating func forgetDeclined() { (declined, leftOut) = ([:], [:]) }

    // Data loss: an “Always” given for one library must never delete or replace fonts in another without a question.
    public func counting(in library: FollowedLibrary) -> Self {
        guard self.library != library.path || sharedLibrary != library.shared else { return self }
        var followed = self
        (followed.library, followed.sharedLibrary) = (library.path, library.shared)
        (followed.updates, followed.deletes) = (nil, nil)
        followed.forgetDeclined()
        for name in files.keys { followed.files[name]?.isOwnCopy = false }
        return followed
    }

    public func matches(_ present: [String: [Int64]], in folder: String) -> Bool {
        present.count == files.count && present.allSatisfy { files[String($0.key.dropFirst(folder.count + 1))]?.version == $0.value }
    }

    public mutating func decline(_ changes: LocationChanges) { declined.merge(changes.pending) { $1 } }

    public mutating func follow(_ updates: [LocationChanges.Update], placed: [String: String], in root: String) {
        for update in updates {
            guard var file = files[update.original] else { continue }
            file.digest = update.digest
            file.version = update.version
            file.fonts = update.fonts
            file.copy = String((placed[update.replacement.old] ?? update.replacement.old).dropFirst(root.count + 1))
            files[update.original] = file
            declined[update.original] = nil
        }
    }

    public mutating func keepLibraryVersions(of updates: [LocationChanges.Update]) {
        for update in updates {
            files[update.original]?.digest = update.digest
            files[update.original]?.version = update.version
        }
    }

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
        let version: [Int64]
        let fonts: Set<FaceKey>
    }

    public struct Deletion: Sendable {
        public let copy: String
        public let families: [String]
        var originals: [String]
        let stamp: SharedFontStamp
        var isOwnCopy: Bool
    }

    public let files: [String: [Int64]]
    public let inLibrary: [String: [Int64]]
    public var followed: FollowedLocation
    public internal(set) var new: [String] = []
    public internal(set) var twins: [String: String] = [:]
    public internal(set) var changed: [Update] = []
    public internal(set) var conflicts: [Update] = []
    public internal(set) var deleted: [Deletion] = []
    public internal(set) var leftOut: [String] = []
    var pending: [String: Data] = [:]
    var allGone = false

    public var hasUpdates: Bool { !new.isEmpty || !changed.isEmpty }
    public var isDeclined: Bool { pending.allSatisfy { followed.declined[$0.key] == $0.value } }
    public func replacesMore(than asked: Self) -> Bool {
        !Set(changed.map { [$0.original, $0.replacement.old] }).isSubset(of: asked.changed.map { [$0.original, $0.replacement.old] })
    }

    public var asksAboutDeletions: Bool { deleted.count > 10 || allGone || deleted.contains { !$0.isOwnCopy } }

    public mutating func decline() { followed.decline(self) }

    public mutating func keepLibraryVersions() {
        followed.keepLibraryVersions(of: conflicts)
        conflicts = []
    }

    public mutating func keepDeleted(except failed: Set<String> = []) {
        for original in deleted.filter({ !failed.contains($0.copy) }).flatMap(\.originals) { followed.files[original] = nil }
        deleted = []
    }

    public mutating func skipDeleted(_ copies: Set<String>) { deleted.removeAll { copies.contains($0.copy) } }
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
    public func following(_ copies: [String: String], in folder: String, new: Set<String>, adding followed: FollowedLocation?) async -> FollowedLocation {
        var followed = followed ?? FollowedLocation()
        guard let root = fontLibrary?.path else { return followed }
        let copies = copies.filter { $0.key.hasPrefix(folder + "/") && $0.value.hasPrefix(root + "/") }
        let stamps = Self.inParts(Array(Set(copies.keys).union(copies.values))) { SharedFontStamp($0) }.compactMapValues(\.self)
        for (path, copy) in copies {
            guard let stamp = stamps[path], stamps[copy]?.digest == stamp.digest else { continue }
            let name = String(path.dropFirst(folder.count + 1)), place = String(copy.dropFirst(root.count + 1)), before = followed.files[name]
            let isKnown = before?.copy == place && before?.digest == stamp.digest && before?.isOwnCopy == true
            followed.files[name] = .init(digest: stamp.digest, version: stamp.attributes.version, copy: place, fonts: Self.keys(path),
                                         isOwnCopy: new.contains(copy) || isKnown)
            followed.declined[name] = nil
        }
        return followed
    }

    @concurrent
    public func changes(in folder: String, files: [String: [Int64]], inLibrary: [String: [Int64]], since before: FollowedLocation,
                        usedElsewhere: Set<String>, locations folders: [String], library: Library) async -> LocationChanges? {
        guard let root = fontLibrary?.path else { return nil }
        let inLibrary = inLibrary.filter { isInFontLibrary($0.key) }
        var changes = LocationChanges(files: files, inLibrary: inLibrary, followed: before)
        let present = Dictionary(uniqueKeysWithValues: files.map { (String($0.key.dropFirst(folder.count + 1)), $0.key) })
        let toRead = present.filter { before.files[$0.key]?.version != files[$0.value] }
        let stamps = Self.inParts(toRead.values.sorted()) { SharedFontStamp($0) }.compactMapValues(\.self)
        var gone = before.files.filter { present[$0.key] == nil }
        changes.allGone = !gone.isEmpty && gone.count == before.files.count
        // Data loss: a file a cloud service hasn’t downloaded yet can be the renamed one that looks deleted.
        let isWhole = toRead.allSatisfy { stamps[$0.value] != nil }

        var differs: [(name: String, stamp: SharedFontStamp)] = []
        for (name, path) in toRead.sorted(by: { $0.key < $1.key }) {
            guard let stamp = stamps[path] else { continue }
            if before.files[name]?.digest == stamp.digest { changes.followed.files[name]?.version = stamp.attributes.version } else { differs.append((name, stamp)) }
        }
        // Data loss: two files that swapped names, or one saved under the name of another font, look like a new version of that font.
        for (name, stamp) in differs {
            guard let path = present[name], let file = before.files[name] else { continue }
            let isMoved = before.files.contains { other, moved in other != name && moved.digest == stamp.digest && (gone[other] != nil || differs.contains { $0.name == other }) }
            let fonts = Self.keys(path)
            guard isMoved || !fonts.isEmpty && fonts.isDisjoint(with: file.fonts) else { continue }
            var replaced = name + "\0"
            while changes.followed.files[replaced] != nil { replaced += "\0" }
            gone[replaced] = file
            changes.followed.files[replaced] = file
            changes.followed.files[name] = nil
        }
        var altered = Set<String>(), added: [String] = []
        for (name, stamp) in differs {
            if changes.followed.files[name] != nil {
                altered.insert(name)
            } else if let old = gone.filter({ $0.value.digest == stamp.digest }).keys.min(), var file = gone.removeValue(forKey: old) {
                file.version = stamp.attributes.version
                changes.followed.files[old] = nil
                changes.followed.files[name] = file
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
                changes.followed.files[name] = .init(digest: stamp.digest, version: stamp.attributes.version, copy: String(same.dropFirst(root.count + 1)),
                                                     fonts: Self.keys(path), isOwnCopy: false)
                continue
            }
            let keys = Set(read(path).map { FaceKey($0) })
            guard !keys.isEmpty else { continue }
            if let old = gone.keys.sorted().first(where: { gone[$0]?.fonts == keys }), let file = gone.removeValue(forKey: old) {
                changes.followed.files[old] = nil
                changes.followed.files[name] = file
                changes.followed.files[name]?.version = []
                altered.insert(name)
            } else {
                newcomers.append(name)
            }
        }

        let wanted = Dictionary(grouping: altered, by: { changes.followed.files[$0]!.copy })
        for name in altered.sorted() {
            guard !Task.isCancelled else { return nil }
            guard let path = present[name], let stamp = stamps[path], var file = changes.followed.files[name], !read(path).isEmpty else { continue }
            func follow(_ copy: String) {
                file.digest = stamp.digest
                file.version = stamp.attributes.version
                file.copy = copy
                file.fonts = Set(read(path).map { FaceKey($0) })
                changes.followed.files[name] = file
            }
            guard let target = copy(of: file) else { continue }
            if target.stamp.digest == stamp.digest {
                follow(String(target.path.dropFirst(root.count + 1)))
                continue
            }
            let rivals = wanted[file.copy, default: []].compactMap { present[$0].flatMap { stamps[$0]?.digest } }
            let stays = changes.followed.files.contains { $0.key != name && $0.value.copy == file.copy && present[$0.key] != nil && !altered.contains($0.key) }
            guard Set(rivals).count == 1, !stays, !usedElsewhere.contains(String(target.path.dropFirst(root.count + 1))) else { continue }
            var replacement = FileReplacement(old: target.path, added: path)
            replacement.stamp = target.stamp
            replacement.incoming = stamp.digest
            let update = LocationChanges.Update(original: name, replacement: replacement, families: Self.names(read(target.path) + read(path)), digest: stamp.digest,
                                                version: stamp.attributes.version, fonts: Set(read(path).map { FaceKey($0) }))
            if target.stamp.digest == file.digest {
                if !changes.changed.contains(where: { $0.replacement.old == target.path }) { changes.changed.append(update) }
                changes.pending[name] = stamp.digest
            } else if !changes.conflicts.contains(where: { $0.replacement.old == target.path }) {
                changes.conflicts.append(update)
            }
        }

        let unlisted = newcomers.isEmpty ? [] : await unlistedFiles(inLibrary.keys.sorted(), in: library)
        // A Library file that isn’t downloaded can hold another version of a new font, and can’t be read to find out.
        let isKnown = unlisted.allSatisfy { SharedFontStamp.Attributes($0) != nil }
        newcomers.removeAll { name in !isKnown || library.filesToCheck(for: Set(read(present[name]!).map(\.familyName))).contains { inLibrary[$0] != nil } }
        let others = newcomers.isEmpty ? [] : await filesWithOtherVersions(Dictionary(uniqueKeysWithValues: newcomers.map { (present[$0]!, read(present[$0]!)) }), library: library,
                                                  unlisted: await readFonts(unlisted))
        for name in newcomers {
            guard let path = present[name], let stamp = stamps[path] else { continue }
            if others.contains(path) {
                guard before.leftOut[name] != stamp.digest else { continue }
                changes.leftOut += Self.names(read(path))
                changes.followed.leftOut[name] = stamp.digest
            } else {
                changes.followed.leftOut[name] = nil
                if let first = changes.new.first(where: { stamps[$0]?.digest == stamp.digest }) { changes.twins[path] = first } else { changes.new.append(path) }
                changes.pending[name] = stamp.digest
            }
        }

        changes.leftOut = Set(changes.leftOut).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        guard isWhole else { return changes }
        for (name, file) in gone.sorted(by: { $0.key < $1.key }) {
            guard !Task.isCancelled else { return nil }
            guard !usedElsewhere.contains(file.copy), !changes.followed.files.contains(where: { $0.value.copy == file.copy && present[$0.key] != nil }) else {
                changes.followed.files[name] = nil
                continue
            }
            let path = root + "/" + file.copy
            guard let there = stamp(path), there.digest == file.digest else {
                if name.hasSuffix("\0"), Self.isAbsent(path) { changes.followed.files[name] = nil }
                continue
            }
            let held = read(path), keys = Set(held.map { FaceKey($0) })
            let copies = Set(held.map(\.familyName)).compactMap(library.family).flatMap(\.faces).flatMap(\.everyCopy).map(\.face).filter { keys.contains(FaceKey($0)) }
            let isKept = copies.contains { face in
                !isInFontLibrary(face.path) && folders.contains { face.path.hasPrefix($0 + "/") } && SharedFontStamp(face.path)?.digest == file.digest
            }
            if isKept {
                changes.followed.files[name] = nil
            } else if let index = changes.deleted.firstIndex(where: { $0.copy == path }) {
                changes.deleted[index].originals.append(name)
                changes.deleted[index].isOwnCopy = changes.deleted[index].isOwnCopy && file.isOwnCopy
            } else {
                changes.deleted.append(.init(copy: path, families: Self.names(held), originals: [name], stamp: there, isOwnCopy: file.isOwnCopy))
            }
        }
        return changes
    }

    private static func keys(_ path: String) -> Set<FaceKey> { Set(FontFileReader.faces(atPath: path).map { FaceKey($0) }) }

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
