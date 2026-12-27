import Foundation
import Synchronization

public struct VersionCapture: Sendable {
    struct Entry: Codable, Equatable, Sendable {
        let key: FaceKey
        let path: String
        let inode: UInt64
        let size: Int64
        let modified: Int64

        // Without the volume’s device number: macOS gives a volume a new one after a restart or a reconnect.
        init(key: FaceKey, path: String, attributes: SharedFontStamp.Attributes) {
            (self.key, self.path) = (key, path)
            (inode, size, modified) = (attributes.inode, attributes.size, attributes.modified)
        }

        func matches(_ current: SharedFontStamp.Attributes?) -> Bool {
            guard let current else { return false }
            return inode == current.inode && size == current.size && modified / 100 == current.modified / 100
        }
    }

    var entries = [Entry]()
    var ambiguous = Set<FaceKey>()
    var isEmpty: Bool { entries.isEmpty && ambiguous.isEmpty }
}

final class VersionStamps: Sendable {
    private let read = Mutex([String: SharedFontStamp]())

    func digest(_ path: String, known: SharedFontStamp?) -> String? {
        let stamps = [known, read.withLock { $0[path] }].compactMap(\.self)
        guard let current = SharedFontStamp.Attributes(path) else { return nil }
        if let stamp = stamps.first(where: { $0.attributes == current }) { return stamp.digest.base64EncodedString() }
        guard let stamp = SharedFontStamp(path) else { return nil }
        read.withLock { $0[path] = stamp }
        return stamp.digest.base64EncodedString()
    }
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

    @concurrent func forgetFiles(_ paths: Set<String>) async {
        guard !paths.isEmpty else { return }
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
               office.sourceModified.map({ $0 != file.modified }) == true {
                result.ambiguous.insert(key)
                continue
            }
            result.entries.append(.init(key: key, path: path, attributes: file))
        }
        return result
    }

    @concurrent public func rememberVersions(_ before: VersionCapture, confirmed: Set<String>) async {
        guard let lastActive, !before.isEmpty else { return }
        let additions = before.entries.filter { confirmed.contains($0.path) && !before.ambiguous.contains($0.key) }
        let replaced = before.ambiguous.union(additions.map(\.key))
        lastActive.update { saved in
            saved.removeAll { replaced.contains($0.key) }
            saved.append(contentsOf: additions)
        }
    }

    @concurrent public func forgetVersions(_ faces: [LibraryFace], confirmed: Set<String>) async {
        guard let lastActive, !confirmed.isEmpty, !lastActive.isEmpty else { return }
        let keys = Set(faces.compactMap { confirmed.contains($0.face.path) ? FaceKey($0.face) : nil })
        lastActive.update { $0.removeAll { keys.contains($0.key) } }
    }

    public mutating func configureVersions(_ library: Library) {
        onlineOnlyFamilies = library.onlineOnlyFamilies
        libraryStamps = library.sharedStamps
    }

    public var remembersVersions: Bool { !versionChoices.isEmpty || lastActive?.isEmpty == false }

    public func choosesVersions(of faces: [LibraryFace]) -> Bool {
        remembersVersions && faces.contains { !$0.copies.isEmpty }
    }

    @concurrent public func lastActiveVersions(of faces: [LibraryFace]) async -> [LibraryFace] {
        preferredVersions(faces)
    }

    func preferredVersions(_ faces: [LibraryFace]) -> [LibraryFace] {
        guard choosesVersions(of: faces) else { return faces }
        let saved = Dictionary((lastActive?.entries ?? []).map { ($0.key, $0) }, uniquingKeysWith: { _, latest in latest })
        var invalid = [FaceKey: VersionCapture.Entry]()
        func remembered(_ face: LibraryFace) -> LibraryFace? {
            let key = FaceKey(face.face)
            guard let entry = saved[key], allowedVersionPaths?.contains(entry.path) != false,
                  let choice = face.copy(where: { $0.face.path == entry.path }),
                  choice.canActivate, !choice.state.isActive else { return nil }
            if entry.matches(SharedFontStamp.Attributes(entry.path)) { return choice }
            if !entry.matches(SharedFontStamp.Attributes(entry.path, online: true)) { invalid[key] = entry }
            return nil
        }
        var result = faces, answers = [Int: (answer: [String], paths: [String])]()
        for (index, face) in faces.enumerated() where !face.state.isActive && !face.copies.isEmpty {
            let version = remembered(face) ?? face
            result[index] = version
            guard isInFontLibrary(version.face.path),
                  let answer = versionChoices[SharedActivation.key(face.face)]?.components(separatedBy: ","), answer[0] != "both" else { continue }
            answers[index] = (answer, ([face.face.path] + face.otherCopies).filter(isInFontLibrary))
        }
        let paths = Array(Set(answers.values.flatMap(\.paths)))
        let digests = Dictionary(uniqueKeysWithValues: paths.concurrentMap { ($0, readStamps.digest($0, known: libraryStamps[$0])) })
        for (index, (answer, paths)) in answers {
            let face = faces[index], seen = Set(answer.dropFirst())
            guard paths.allSatisfy({ digests[$0]?.map(seen.contains) == true }) else { continue }
            let shared = face.copy { copy in
                let path = copy.face.path
                return allowedVersionPaths?.contains(path) != false && copy.libraryFace.canActivate && !copy.state.isActive
                    && isInFontLibrary(path) && digests[path] == answer[0]
            }
            if let shared, shared.canActivate { result[index] = shared }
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
