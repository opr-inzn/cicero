import CryptoKit
import Foundation
import Synchronization

public struct VersionCapture: Sendable {
    struct Entry: Codable, Equatable, Sendable {
        let key: FaceKey
        var path: String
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

    func unchanged(_ path: String) -> Bool {
        guard let stamp = read.withLock({ $0[path] }) else { return false }
        return SharedFontStamp.Attributes(path)?.version == stamp.attributes.version
    }
}

struct RememberedVersions: Sendable {
    var signature: UInt64 = 0
    var entries = [FaceKey: VersionCapture.Entry]()

    func path(for face: FontFace, attributes: (String) -> SharedFontStamp.Attributes?) -> String? {
        guard let entry = entries[FaceKey(face)], !ActiveSource.isAdobeFonts(entry.path), entry.matches(attributes(entry.path)) else { return nil }
        return entry.path
    }
}

struct LastActiveVersions: @unchecked Sendable {
    private static let key = "lastActiveVersions"
    private static let read = Mutex((data: Data(), versions: RememberedVersions()))
    private static let lock = NSLock()
    let defaults: UserDefaults

    var isEmpty: Bool { defaults.object(forKey: Self.key) == nil }

    var entries: [VersionCapture.Entry] { defaults.data(forKey: Self.key).map(Self.entries) ?? [] }

    private static func entries(in data: Data) -> [VersionCapture.Entry] {
        (try? PropertyListDecoder().decode([VersionCapture.Entry].self, from: data)) ?? []
    }

    var remembered: RememberedVersions {
        guard let data = defaults.data(forKey: Self.key) else { return RememberedVersions() }
        return Self.read.withLock { read in
            if read.data != data {
                let signature = SHA256.hash(data: data).withUnsafeBytes { $0.loadUnaligned(as: UInt64.self) }
                read = (data, RememberedVersions(signature: signature, entries: Dictionary(Self.entries(in: data).map { ($0.key, $0) }, uniquingKeysWith: { _, latest in latest })))
            }
            return read.versions
        }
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
}

extension ActivationEngine {
    @concurrent public func captureVersions(_ faces: [LibraryFace], records: ActivationRecords) async -> VersionCapture {
        var result = VersionCapture()
        guard let lastActive, remembersOff else { return result }
        let saved = Set(lastActive.entries.map(\.key))
        func hasCopies(_ face: LibraryFace) -> Bool { !face.copies.isEmpty || onlineOnlyFamilies[face.face.familyName] != nil || saved.contains(FaceKey(face.face)) }
        guard faces.contains(where: hasCopies) else { return result }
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
        for face in faces where face.state.isActive && face.state.temporaryScope == nil && hasCopies(face) {
            let key = FaceKey(face.face)
            let path = sources[face.face.path] ?? face.face.path
            if face.copies.contains(where: { $0.state.isActive && (sources[$0.face.path] ?? $0.face.path) != path }) {
                result.ambiguous.insert(key)
                continue
            }
            guard saved.contains(key) || onlineOnlyFamilies[face.face.familyName] != nil || face.copies.contains(where: {
                      (sources[$0.face.path] ?? $0.face.path) != path && (attributes($0.face.path) != nil || Reachability.isOnlineOnly($0.face.path))
                  }), seen.insert(key).inserted else { continue }
            guard let file = attributes(path) else {
                result.ambiguous.insert(key)
                continue
            }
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

    @concurrent public func rememberVersions(_ before: VersionCapture, confirmed: Set<String>, moved: [String: String] = [:]) async {
        guard let lastActive, !before.isEmpty, !confirmed.isEmpty else { return }
        var additions = before.entries.filter { confirmed.contains($0.path) && !before.ambiguous.contains($0.key) }
        for index in additions.indices { additions[index].path = moved[additions[index].path] ?? additions[index].path }
        let replaced = before.ambiguous.union(additions.map(\.key))
        lastActive.update { saved in
            saved.removeAll { replaced.contains($0.key) }
            saved.append(contentsOf: additions)
        }
    }

    public mutating func configureVersions(_ library: Library) {
        onlineOnlyFamilies = library.onlineOnlyFamilies
        libraryStamps = library.sharedStamps
    }

    public var remembersVersions: Bool { !versionChoices.isEmpty || lastActive?.isEmpty == false }

    public func choosesVersions(of faces: [LibraryFace]) -> Bool {
        remembersVersions && faces.contains { !$0.copies.isEmpty } || sharesFile(faces)
    }

    private func sharesFile(_ faces: [LibraryFace]) -> Bool {
        let copied = faces.filter { !$0.copies.isEmpty }
        guard !copied.isEmpty, faces.count > 1 else { return false }
        let files = Set(faces.map(\.face.path))
        return copied.contains { face in face.copies.contains { $0.face.path != face.face.path && files.contains($0.face.path) } }
    }

    private func sharingFiles(_ versions: [LibraryFace]) -> [LibraryFace] {
        guard sharesFile(versions) else { return versions }
        var result = versions, going = Dictionary(grouping: versions.indices) { versions[$0].face.path }
        for path in going.keys.sorted(by: { (going[$0]!.count, $0) < (going[$1]!.count, $1) }) {
            let styles = going[path]!
            let shared = styles.compactMap { index in
                result[index].copy { copy in
                    let other = copy.face.path
                    return other != path && going[other] != nil && allowedVersionPaths?.contains(other) != false && copy.libraryFace.canActivate
                }
            }
            guard shared.count == styles.count, !styles.contains(where: { result[$0].state.isActive }) else { continue }
            going[path] = nil
            for (index, face) in zip(styles, shared) {
                result[index] = face
                going[face.face.path]!.append(index)
            }
        }
        return result
    }

    @concurrent public func lastActiveVersions(of faces: [LibraryFace]) async -> [LibraryFace] {
        preferredVersions(faces)
    }

    func preferredVersions(_ faces: [LibraryFace]) -> [LibraryFace] {
        let faces = faces.map { $0.first { allowedVersionPaths?.contains($0.face.path) != false } }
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
        var previous: [FaceID]
        repeat {
            previous = result.map(\.id)
            let left = Set(zip(faces, result).flatMap { face, version in ([face.face.path] + face.otherCopies).filter { $0 != version.face.path } })
            result = zip(faces, result).map { left.contains($1.face.path) ? $0 : $1 }
            let going = Set(result.map(\.face.path))
            result = zip(faces, result).map { going.contains($0.face.path) ? $0 : $1 }
        } while result.map(\.id) != previous
        if !invalid.isEmpty { lastActive?.update { $0.removeAll { invalid[$0.key] == $0 } } }
        return sharingFiles(result)
    }
}

extension ActivationResult {
    public mutating func follow(_ faces: [LibraryFace], as versions: [LibraryFace]) {
        for (face, version) in zip(faces, versions) where face.id != version.id {
            switched[face.id] = switched[version.id] ?? version.face.path
        }
    }
}
