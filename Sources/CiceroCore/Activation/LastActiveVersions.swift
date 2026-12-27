import Foundation

public struct VersionCapture: Sendable {
    struct Entry: Codable, Equatable, Sendable {
        let key: FaceKey
        let path: String
        let attributes: SharedFontStamp.Attributes

        func matches(_ current: SharedFontStamp.Attributes?) -> Bool {
            guard let current else { return false }
            return attributes.sameFile(as: current)
        }
    }

    var entries = [Entry]()
    var ambiguous = Set<FaceKey>()
}

struct LastActiveVersions: @unchecked Sendable {
    private static let key = "lastActiveVersions"
    private static let lock = NSLock()
    let defaults: UserDefaults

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
        guard !done.isEmpty, defaults.object(forKey: Self.key) != nil else { return }
        let keys = Set(versions.compactMap { done.contains($0.face.path) ? FaceKey($0.face) : nil })
        update { $0.removeAll { keys.contains($0.key) } }
    }

    @concurrent func forgetFiles(_ paths: Set<String>) async {
        guard !paths.isEmpty, defaults.object(forKey: Self.key) != nil else { return }
        let keys = Set(paths.flatMap { FontFileReader.faces(atPath: $0).map(FaceKey.init) })
        update { $0.removeAll { keys.contains($0.key) } }
    }
}

extension ActivationEngine {
    @concurrent public func captureVersions(_ faces: [LibraryFace], records: ActivationRecords) async -> VersionCapture {
        var result = VersionCapture()
        guard lastActive != nil, faces.contains(where: { !$0.copies.isEmpty }) else { return result }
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
        for face in faces where face.state.isActive && !face.copies.isEmpty {
            let key = FaceKey(face.face)
            let path = sources[face.face.path] ?? face.face.path
            if face.copies.contains(where: { $0.state.isActive && (sources[$0.face.path] ?? $0.face.path) != path }) {
                result.ambiguous.insert(key)
                continue
            }
            guard face.copies.contains(where: { (sources[$0.face.path] ?? $0.face.path) != path && attributes($0.face.path) != nil }),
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

    @concurrent public func lastActiveVersions(of faces: [LibraryFace]) async -> [LibraryFace] {
        preferredVersions(faces)
    }

    func preferredVersions(_ faces: [LibraryFace]) -> [LibraryFace] {
        guard faces.contains(where: { !$0.copies.isEmpty }) else { return faces }
        let saved = Dictionary((lastActive?.entries ?? []).map { ($0.key, $0) }, uniquingKeysWith: { _, latest in latest })
        guard !saved.isEmpty || !versionChoices.isEmpty else { return faces }
        var invalid = [FaceKey: VersionCapture.Entry]()
        var digests = [String: String]()
        let result = faces.map { face in
            guard !face.state.isActive, !face.copies.isEmpty else { return face }
            if let answer = versionChoices[SharedActivation.key(face.face)],
               let digest = answer.split(separator: ",").first, digest != "both" {
                let chosen = face.copy { copy in
                    let path = copy.face.path
                    guard allowedVersionPaths?.contains(path) != false, copy.libraryFace.canActivate, !copy.state.isActive, isInFontLibrary(path) else { return false }
                    if digests[path] == nil { digests[path] = SharedVersions.Item.digest(path) ?? "" }
                    return digests[path] == String(digest)
                }
                if let chosen, chosen.canActivate { return chosen }
            }
            let key = FaceKey(face.face)
            guard let entry = saved[key], allowedVersionPaths?.contains(entry.path) != false,
                  let choice = face.copy(where: { $0.face.path == entry.path }),
                  choice.canActivate, !choice.state.isActive else { return face }
            guard entry.matches(SharedFontStamp.Attributes(entry.path)) else {
                invalid[key] = entry
                return face
            }
            return choice
        }
        if !invalid.isEmpty { lastActive?.update { $0.removeAll { invalid[$0.key] == $0 } } }
        return result
    }
}
