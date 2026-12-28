import Foundation

public struct SharedVersions: Equatable, Sendable {
    public struct Item: Equatable, Sendable {
        public let faces: [LibraryFace]
        public let digest: String
        public let modified: Date
        public var path: String { faces[0].face.path }
        public var active: Bool { faces.contains { $0.state.isActive } }
        public var version: String? {
            guard let first = faces[0].face.version.map(FontFace.displayVersion),
                  faces.allSatisfy({ $0.face.version.map(FontFace.displayVersion) == first }) else { return nil }
            return first
        }
        var local: String?
        public var available: Bool { local == nil }
        public var verified: Bool { Self.digest(local ?? path) == digest }
        public static func digest(_ path: String) -> String? { SharedFontStamp(path)?.digest.base64EncodedString() }

        var number: [Int]? {
            guard let version else { return nil }
            var parts = [Int]()
            for part in version.split(separator: ".", omittingEmptySubsequences: false) {
                guard part.allSatisfy(\.isNumber), let n = Int(part) else { return nil }
                parts.append(n)
            }
            while parts.last == 0 { parts.removeLast() }
            return parts
        }
    }

    public struct Group: Equatable, Sendable, Identifiable {
        public let id: String
        public let family: String
        public let items: [Item]
        public let chosen: Item?
        public internal(set) var previousAnswer: String?
        public var newest: Item? {
            guard items.count > 1, items.allSatisfy({ $0.local == nil }) else { return nil }
            let first = items[0]
            guard items.allSatisfy({ item in
                item.number != nil && item.version?.split(separator: ".").dropFirst().map(\.count) == first.version?.split(separator: ".").dropFirst().map(\.count) &&
                URL(fileURLWithPath: item.path).pathExtension.lowercased() == URL(fileURLWithPath: first.path).pathExtension.lowercased() &&
                item.faces[0].face.formatTitle == first.faces[0].face.formatTitle && item.faces[0].face.axes == first.faces[0].face.axes
            }) else { return nil }
            let sorted = items.sorted { $1.number!.lexicographicallyPrecedes($0.number!) }
            return sorted[0].number == sorted[1].number ? nil : sorted[0]
        }
        public func answer(_ digest: String) -> String { ([digest] + items.map(\.digest)).joined(separator: ",") }
        public var canKeepBoth: Bool { items.allSatisfy(\.available) }
        public func canDiscard(_ item: Item, decisions: FontDecisions) -> Bool {
            guard let chosen, chosen.digest != item.digest, item.available, !item.active,
                  items.contains(where: { $0.path == item.path && $0.digest == item.digest }),
                  let answer = decisions.choices[id]?.components(separatedBy: ",") else { return false }
            return answer.first == chosen.digest && answer.dropFirst().contains(item.digest)
        }
        public var pending: [Item] {
            guard let chosen else { return [] }
            return items.filter { $0.active && $0.digest != chosen.digest && $0.faces[0].state.temporaryScope == nil }
        }
        public var switches: [CopySwitch] {
            guard let target = chosen?.faces.first, !pending.isEmpty else { return [] }
            return [CopySwitch(target: target, others: pending.flatMap(\.faces))]
        }
    }

    public private(set) var groups = [Group]()
    public private(set) var hidden = Set<String>()
    public private(set) var paths = Set<String>()
    public private(set) var renamed = [String: String]()
    public private(set) var protected = Set<String>()

    public init() {}

    public init(_ library: Library, decisions: FontDecisions, records: ActivationRecords, previous: Library) {
        let active = records.inPlace.union(records.temporary.keys).union(records.office.keys)
        let missing = active.filter { library.sharedStamps[$0] == nil }
        var paths = Set(library.sharedPaths.values.lazy.filter { $0.count > 1 }.joined())
        var hold = Set<String>()
        let absent = missing.intersection(records.office.keys).intersection(library.missingOfficeSources)
        var renamed = [String: String]()
        if !absent.isEmpty {
            let origins = Dictionary(grouping: absent, by: { records.office[$0]!.digest })
            let destinations = Dictionary(grouping: library.sharedStamps.keys.filter { origins[library.sharedStamps[$0]!.digest] != nil }, by: { library.sharedStamps[$0]!.digest })
            for (digest, old) in origins where old.count == 1 {
                guard let matches = destinations[digest], matches.count == 1, records.office[matches[0]] == nil, !active.contains(matches[0]) else { continue }
                renamed[old[0]] = matches[0]
                hold.insert(old[0])
            }
        }
        for path in missing {
            let keys = records.sharedActivations[path]?.faces ?? library.missingStyles[path] ?? previous.sharedNames[path] ?? []
            if !library.unreadShared.isEmpty || keys.isEmpty && records.office[path] != nil { hold.insert(path) }
            for key in keys {
                let peers = library.sharedPaths[key] ?? []
                if !peers.isEmpty || library.unavailableStyles[key] != nil { hold.insert(path) }
                paths.formUnion(peers)
            }
        }
        paths.formUnion(missing)
        self.init(faces: library.versionFaces(at: paths), stamps: library.sharedStamps, decisions: decisions, records: records, unavailable: library.unavailableStyles)
        protected.formUnion(hold)
        self.renamed = renamed
    }

    init(faces: [LibraryFace], stamps: [String: SharedFontStamp], decisions: FontDecisions, records: ActivationRecords, prior: [String: Set<String>] = [:], unavailable: [String: Set<String>] = [:]) {
        let known = Dictionary(grouping: faces, by: { SharedActivation.key($0.face) })
        for (key, members) in known {
            let paths = Set(members.map(\.face.path)).union(prior[key] ?? [])
            for path in paths where paths.count > 1 && records.office[path] != nil && stamps[path] == nil { protected.insert(path) }
        }
        let files = Dictionary(grouping: faces, by: { $0.face.path })
        var styles = [String: [Item]](), collections = Set(unavailable.keys)
        for (path, faces) in files {
            if faces.count != 1 { collections.formUnion(faces.map { SharedActivation.key($0.face) }); continue }
            let key = SharedActivation.key(faces[0].face)
            if let stamp = stamps[path] {
                styles[key, default: []].append(Item(faces: faces, digest: stamp.digest.base64EncodedString(),
                    modified: Date(timeIntervalSince1970: Double(stamp.attributes.modified) / 1e9)))
            } else if let copy = records.office[path], faces[0].state.isActive || decisions.choices[key] != nil {
                styles[key, default: []].append(Item(faces: faces, digest: copy.digest.base64EncodedString(),
                    modified: Date(timeIntervalSince1970: Double(copy.modified) / 1e9), local: copy.path))
            }
        }
        for (key, files) in styles where !collections.contains(key) {
            let answer = decisions.choices[key]?.components(separatedBy: ",") ?? []
            let seen = Set(answer.dropFirst())
            let remote = files.filter { $0.local == nil }.sorted { $0.path < $1.path }
            let variants = Dictionary(grouping: files, by: \.digest)
            let items = variants.keys.sorted().compactMap { digest in
                let copies = variants[digest]!.sorted { $0.path < $1.path }
                return copies.first(where: { $0.active }) ?? copies.first
            }
            guard items.count > 1 else { continue }
            paths.formUnion(files.map(\.path))
            let choice = Set(variants.keys).isSubset(of: seen) ? answer.first : nil
            if choice == "both" { continue }
            let chosen = remote.first { $0.digest == choice }
            if choice != nil && chosen == nil && remote.count < 2 { continue }
            if let chosen {
                for item in files where item.digest != chosen.digest && !item.active { hidden.insert(item.path) }
            }
            groups.append(Group(id: key, family: items[0].faces[0].face.familyName, items: items, chosen: chosen, previousAnswer: decisions.choices[key]))
        }
        groups.sort { ($0.family, $0.id) < ($1.family, $1.id) }
    }
}

extension Library {
    func versionFaces(at paths: Set<String>, includingCopies: Bool = false) -> [LibraryFace] {
        guard !paths.isEmpty else { return [] }
        var result = [LibraryFace]()
        let names = Set(paths.flatMap { sharedNames[$0] ?? missingStyles[$0] ?? [] }.map { String($0.prefix { $0 != "\0" }) })
        for family in names.compactMap(family) {
            for face in family.faces {
                if paths.contains(face.face.path) { result.append(face) }
                for copy in face.copies where paths.contains(copy.face.path) {
                    result.append(includingCopies ? copy.libraryFace(among: [FaceCopy(face)] + face.copies) : copy.libraryFace)
                }
            }
        }
        return result
    }

    public func versionItems(at paths: Set<String>) -> [SharedVersions.Item] {
        let files = Dictionary(grouping: versionFaces(at: paths), by: { $0.face.path })
        return files.compactMap { path, faces in
            guard let stamp = sharedStamps[path] else { return nil }
            return SharedVersions.Item(faces: faces, digest: stamp.digest.base64EncodedString(),
                                       modified: Date(timeIntervalSince1970: Double(stamp.attributes.modified) / 1e9))
        }
    }
}

extension ActivationEngine {
    @concurrent public func rebind(_ renamed: [String: String], records: ActivationRecords) async -> ActivationRecords {
        var result = records
        for (old, new) in renamed {
            var info = stat()
            guard let copy = records.office[old], records.inPlace.contains(old), records.office[new] == nil,
                  lstat(old, &info) != 0, errno == ENOENT, SharedFontStamp(new)?.digest == copy.digest else { continue }
            let moved = copy.relocatingSource(to: new, in: locations.userFonts)
            guard moved.origin?.path == new else { continue }
            result.office[old] = nil
            result.office[new] = moved
            result.inPlace.remove(old)
            result.inPlace.insert(new)
            result.installedCopies[new] = result.installedCopies.removeValue(forKey: old)
            result.sharedActivations[new] = result.sharedActivations.removeValue(forKey: old)
        }
        return result
    }


    @concurrent public func recoverVersions(_ groups: [SharedVersions.Group], records: ActivationRecords, only: Set<String>? = nil) async -> ActivationRecords {
        guard records.pendingOffice == nil else { return records }
        var result = records
        for group in groups {
            guard let target = group.chosen, records.unsettled[target.path] == nil else { continue }
            for item in group.items where item.digest != target.digest {
                let path = item.path
                guard only?.contains(path) != false, let copy = records.office[path], copy.sharedDigest == item.digest,
                      records.temporary[path] == nil, records.unsettled[path] == nil,
                      !registrar.isActive(Self.url(copy.path)), !registrar.isActive(Self.url(path)) else { continue }
                if only != nil {
                    guard item.available, target.available, target.verified else { continue }
                } else {
                    guard hasPermanentVersion(target.path, digest: target.digest, records: records) else { continue }
                }
                if item.available {
                    guard item.verified else { continue }
                } else {
                    guard item.local == copy.path, Self.isAbsent(path), copy.owns(copy.path, in: locations.userFonts) else { continue }
                }
                if !Self.isAbsent(copy.path) {
                    if item.available {
                        guard OfficeCopy.recover(copy.path, support: locations.support)?.origin?.path == path,
                              Self.isIdenticalCopy(path, of: copy.path) else { continue }
                    }
                    guard !isOn(path), !isOn(copy.path), copy.owns(copy.path, in: locations.userFonts) else { continue }
                    do { _ = try trash(Self.url(copy.path)) } catch { continue }
                    guard Self.isAbsent(copy.path) else { continue }
                }
                result.office[path] = nil
                result.installedCopies[path] = nil
                result.inPlace.remove(path)
                result.sharedActivations[path] = nil
            }
        }
        return result
    }

    func hasPermanentVersion(_ path: String, digest: String, records: ActivationRecords) -> Bool {
        guard records.inPlace.contains(path), records.temporary[path] == nil,
              SharedVersions.Item.digest(path) == digest else { return false }
        let working = records.office[path]?.path ?? path
        return registrar.isActive(Self.url(working), scope: .persistent) &&
            (working == path || SharedVersions.Item.digest(working) == digest)
    }

    @concurrent public func applyVersion(_ group: SharedVersions.Group, records: ActivationRecords, releasing: Bool) async -> SettleResult {
        let failure = SettleResult(records: records, failed: [group.id])
        guard let target = group.chosen, let change = group.switches.first,
              target.verified, FontFileReader.faces(atPath: target.path).count == 1 else { return failure }
        for old in group.pending {
            let path = old.path
            guard records.inPlace.contains(path), records.temporary[path] == nil,
                  registrar.isActive(Self.url(records.office[path]?.path ?? path), scope: .persistent),
                  FontFileReader.faces(atPath: records.office[path]?.path ?? path).count == 1,
                  SharedVersions.Item.digest(records.office[path]?.path ?? path) == old.digest,
                  old.available ? old.verified : !Self.exists(path) else { return failure }
        }
        let on = hasPermanentVersion(target.path, digest: target.digest, records: records)
        if target.active && records.temporary[target.path] == nil && !on { return failure }
        if !releasing && on { return SettleResult(records: records) }
        var copy = records
        let paths = releasing ? Set(change.others.map(\.face.path)) : [target.path]
        guard paths.isDisjoint(with: records.unsettled.keys), records.pendingOffice == nil else { return failure }
        for path in paths {
            var entry = UnsettledEntry.capture(path, wantOn: !releasing)
            if !releasing { entry.useCopy = true }
            copy.unsettled[path] = entry
        }
        guard releasing ? hasPermanentVersion(target.path, digest: target.digest, records: records) : target.verified else { return failure }
        // Never save a switch as an ordinary activation that could replay without its choice or app checks.
        var result = await settle(paths, records: copy)
        for path in paths { result.records.unsettled[path] = nil }
        if releasing && result.failed.isEmpty {
            result.records = await recoverVersions([group], records: result.records)
        }
        if !releasing && !hasPermanentVersion(target.path, digest: target.digest, records: result.records) {
            result.failed.insert(target.path)
        }
        return result
    }
}
