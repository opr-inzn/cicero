import Foundation

public struct VersionCapture: Sendable {
    struct Entry: Codable, Equatable, Sendable {
        let key: FaceKey
        let path: String
        let attributes: SharedFontStamp.Attributes

        func matches(_ current: SharedFontStamp.Attributes?) -> Bool {
            current.map(attributes.sameFile) ?? false
        }
    }

    var entries = [Entry]()
    var ambiguous = Set<FaceKey>()
}

struct LastActiveVersions: @unchecked Sendable {
    private static let key = "lastActiveVersions"
    private static let lock = NSLock()
    let defaults: UserDefaults

    var isEmpty: Bool { defaults.object(forKey: Self.key) == nil }

    var entries: [VersionCapture.Entry] {
        guard let data = defaults.data(forKey: Self.key) else { return [] }
        return (try? PropertyListDecoder().decode([VersionCapture.Entry].self, from: data)) ?? []
    }

    func update(_ change: (inout [VersionCapture.Entry]) -> Void) {
        Self.lock.withLock {
            let before = entries
            var saved = before
            change(&saved)
            guard saved != before else { return }
            if saved.isEmpty {
                defaults.removeObject(forKey: Self.key)
            } else {
                let encoder = PropertyListEncoder()
                encoder.outputFormat = .binary
                guard let data = try? encoder.encode(Array(saved.suffix(5000))) else { return }
                defaults.set(data, forKey: Self.key)
            }
        }
    }

    func forget(_ versions: [LibraryFace], done: Set<String>) {
        guard !done.isEmpty, !isEmpty else { return }
        let keys = Set(versions.compactMap { done.contains($0.face.path) ? FaceKey($0.face) : nil })
        update { $0.removeAll { keys.contains($0.key) } }
    }

    @concurrent func forgetFiles(_ paths: Set<String>) async {
        guard !paths.isEmpty, !isEmpty else { return }
        let paths = Array(paths)
        var keys = Set<FaceKey>(), saved = Set(entries.map(\.key))
        for start in stride(from: 0, to: paths.count, by: 64) where !saved.isEmpty {
            let read = Array(paths[start..<min(start + 64, paths.count)]).concurrentMap { path in
                Reachability.isOnlineOnly(path) ? [] : FontFileReader.faces(atPath: path).map(FaceKey.init)
            }
            keys.formUnion(read.joined())
            saved.subtract(keys)
        }
        update { $0.removeAll { keys.contains($0.key) } }
    }
}

extension ActivationEngine {
    @concurrent public func captureVersions(_ faces: [LibraryFace], records: ActivationRecords) async -> VersionCapture {
        var result = VersionCapture()
        func hasCopies(_ face: LibraryFace) -> Bool { !face.copies.isEmpty || onlineOnlyFamilies[face.face.familyName] != nil }
        guard lastActive != nil, faces.contains(where: hasCopies) else { return result }
        var sources = [String: String]()
        for (source, copy) in records.office { sources[copy.path] = source }
        var files = [String: SharedFontStamp.Attributes]()
        func attributes(_ path: String) -> SharedFontStamp.Attributes? {
            if let cached = files[path] { return cached }
            let value = SharedFontStamp.Attributes(path)
            files[path] = value
            return value
        }
        var seen = Set<FaceKey>()
        for face in faces where face.state.isActive && hasCopies(face) {
            let key = FaceKey(face.face)
            let path = sources[face.face.path] ?? face.face.path
            if face.copies.contains(where: { $0.state.isActive && (sources[$0.face.path] ?? $0.face.path) != path }) {
                result.ambiguous.insert(key)
                continue
            }
            guard onlineOnlyFamilies[face.face.familyName] != nil || face.copies.contains(where: {
                      (sources[$0.face.path] ?? $0.face.path) != path && (attributes($0.face.path) != nil || Reachability.isOnlineOnly($0.face.path))
                  }),
                  let file = attributes(path), seen.insert(key).inserted else { continue }
            if let office = records.office[path],
               office.sourceInode.map({ $0 != file.inode }) == true ||
               office.sourceVolume.map({ $0 != file.volume }) == true ||
               office.sourceModified.map({ $0 != file.modified }) == true {
                result.ambiguous.insert(key)
                continue
            }
            result.entries.append(.init(key: key, path: path, attributes: file))
        }
        return result
    }

    @concurrent public func rememberVersions(_ before: VersionCapture, confirmed: Set<String>) async {
        guard let lastActive, !before.entries.isEmpty || !before.ambiguous.isEmpty else { return }
        let additions = before.entries.filter { confirmed.contains($0.path) && !before.ambiguous.contains($0.key) }
        let replaced = before.ambiguous.union(additions.map(\.key))
        lastActive.update { saved in
            saved.removeAll { replaced.contains($0.key) }
            saved.append(contentsOf: additions)
        }
    }

    @concurrent public func forgetVersions(_ faces: [LibraryFace], confirmed: Set<String>) async {
        lastActive?.forget(faces, done: confirmed)
    }

    public func choosesVersions(of faces: [LibraryFace]) -> Bool {
        (!versionChoices.isEmpty || lastActive?.isEmpty == false) && faces.contains { !$0.copies.isEmpty }
    }

    @concurrent public func lastActiveVersions(of faces: [LibraryFace]) async -> [LibraryFace] {
        preferredVersions(faces)
    }

    func preferredVersions(_ faces: [LibraryFace]) -> [LibraryFace] {
        guard choosesVersions(of: faces) else { return faces }
        let saved = Dictionary((lastActive?.entries ?? []).map { ($0.key, $0) }, uniquingKeysWith: { _, latest in latest })
        var invalid = [FaceKey: VersionCapture.Entry]()
        var digests = [String: String]()
        func digest(_ path: String) -> String {
            if let known = digests[path] { return known }
            let read = SharedVersions.Item.digest(path) ?? ""
            digests[path] = read
            return read
        }
        func remembered(_ face: LibraryFace) -> LibraryFace? {
            let key = FaceKey(face.face)
            guard let entry = saved[key], allowedVersionPaths?.contains(entry.path) != false,
                  let choice = face.copy(where: { $0.face.path == entry.path }),
                  choice.canActivate, !choice.state.isActive else { return nil }
            if entry.matches(SharedFontStamp.Attributes(entry.path)) { return choice }
            if !entry.matches(SharedFontStamp.Attributes(entry.path, online: true)) { invalid[key] = entry }
            return nil
        }
        let result = faces.map { face in
            guard !face.state.isActive, !face.copies.isEmpty else { return face }
            let version = remembered(face) ?? face
            guard isInFontLibrary(version.face.path),
                  let answer = versionChoices[SharedActivation.key(face.face)]?.components(separatedBy: ","), answer[0] != "both" else { return version }
            let seen = Set(answer.dropFirst())
            guard ([face.face.path] + face.otherCopies).filter(isInFontLibrary).allSatisfy({ seen.contains(digest($0)) }) else { return version }
            let shared = face.copy { copy in
                let path = copy.face.path
                return allowedVersionPaths?.contains(path) != false && copy.libraryFace.canActivate && !copy.state.isActive
                    && isInFontLibrary(path) && digest(path) == answer[0]
            }
            return shared.flatMap { $0.canActivate ? $0 : nil } ?? version
        }
        if !invalid.isEmpty { lastActive?.update { $0.removeAll { invalid[$0.key] == $0 } } }
        return result
    }
}

extension ActivationResult {
    public mutating func follow(_ faces: [LibraryFace], as versions: [LibraryFace]) {
        for (face, version) in zip(faces, versions) where face.id != version.id {
            switched[face.id] = switched[version.id] ?? version.face.path
        }
    }
}
