import Foundation

public struct VersionCapture: Sendable {
    struct Entry: Codable, Sendable {
        let path: String
        let digest: Data
        let modified: Int64
    }

    var entries = [FaceKey: Entry]()
    var ambiguous = Set<FaceKey>()
}

struct LastActiveVersions: @unchecked Sendable {
    private static let key = "lastActiveVersions"
    let defaults: UserDefaults

    var entries: [FaceKey: VersionCapture.Entry] {
        get {
            guard let data = defaults.data(forKey: Self.key) else { return [:] }
            return (try? PropertyListDecoder().decode([FaceKey: VersionCapture.Entry].self, from: data)) ?? [:]
        }
        nonmutating set {
            if newValue.isEmpty {
                defaults.removeObject(forKey: Self.key)
            } else if let data = try? PropertyListEncoder().encode(newValue) {
                defaults.set(data, forKey: Self.key)
            }
        }
    }

    func forget(_ versions: [LibraryFace], done: Set<String>) {
        guard !done.isEmpty else { return }
        var saved = entries
        guard !saved.isEmpty else { return }
        let count = saved.count
        for face in versions where done.contains(face.face.path) {
            saved[FaceKey(face.face)] = nil
        }
        if saved.count != count { entries = saved }
    }
}

extension ActivationEngine {
    @concurrent public func captureVersions(_ faces: [LibraryFace], records: ActivationRecords) async -> VersionCapture {
        var result = VersionCapture()
        guard lastActive != nil, faces.contains(where: { !$0.copies.isEmpty }) else { return result }
        var sources = [String: String]()
        for (source, copy) in records.office { sources[copy.path] = source }
        var files = [String: SharedFontStamp]()
        for face in faces where face.state.isActive && !face.copies.isEmpty {
            let key = FaceKey(face.face)
            let path = sources[face.face.path] ?? face.face.path
            if face.copies.contains(where: { $0.state.isActive && (sources[$0.face.path] ?? $0.face.path) != path }) {
                result.ambiguous.insert(key)
                continue
            }
            guard face.copies.contains(where: { (sources[$0.face.path] ?? $0.face.path) != path && SharedFontStamp.Attributes($0.face.path) != nil }),
                  let stamp = files[path] ?? SharedFontStamp(path),
                  records.office[path].map({ $0.digest == stamp.digest }) ?? true else { continue }
            files[path] = stamp
            result.entries[key] = .init(path: path, digest: stamp.digest, modified: stamp.attributes.modified)
        }
        return result
    }

    @concurrent public func rememberVersions(_ before: VersionCapture, confirmed: Set<String>) async {
        guard let lastActive, !before.entries.isEmpty || !before.ambiguous.isEmpty else { return }
        var saved = lastActive.entries
        for (key, entry) in before.entries where confirmed.contains(entry.path) { saved[key] = entry }
        for key in before.ambiguous { saved[key] = nil }
        lastActive.entries = saved.filter { SharedFontStamp.Attributes($0.value.path)?.modified == $0.value.modified }
    }

    @concurrent public func forgetVersions(_ faces: [LibraryFace], confirmed: Set<String>) async {
        lastActive?.forget(faces, done: confirmed)
    }

    func preferredVersions(_ faces: [LibraryFace]) -> [LibraryFace] {
        guard faces.contains(where: { !$0.copies.isEmpty }) else { return faces }
        var saved = lastActive?.entries ?? [:]
        guard !saved.isEmpty || !versionChoices.isEmpty else { return faces }
        let count = saved.count
        var stamps = [String: SharedFontStamp]()
        let result = faces.map { face in
            guard !face.state.isActive, !face.copies.isEmpty else { return face }
            if let answer = versionChoices[SharedActivation.key(face.face)],
               let digest = answer.split(separator: ",").first, digest != "both" {
                let chosen = face.copy { copy in
                    isInFontLibrary(copy.face.path) && SharedVersions.Item.digest(copy.face.path) == String(digest)
                }
                return chosen.map { FaceCopy($0).libraryFace } ?? face
            }
            let key = FaceKey(face.face)
            guard let entry = saved[key] else { return face }
            guard let choice = face.copy(where: { $0.face.path == entry.path }),
                  choice.canActivate, !choice.state.isActive,
                  let stamp = stamps[entry.path] ?? SharedFontStamp(entry.path),
                  stamp.digest == entry.digest else {
                saved[key] = nil
                return face
            }
            stamps[entry.path] = stamp
            return FaceCopy(choice).libraryFace
        }
        if saved.count != count { lastActive?.entries = saved }
        return result
    }
}
