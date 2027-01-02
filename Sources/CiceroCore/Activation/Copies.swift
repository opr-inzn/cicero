import Foundation

public struct FaceCopy: Hashable, Sendable {
    public let face: FontFace
    public let state: FaceState
    public let app: String?

    public init(face: FontFace, state: FaceState, app: String? = nil) {
        self.face = face
        self.state = state
        self.app = app
    }

    public init(_ face: LibraryFace) {
        self.init(face: face.face, state: face.state, app: face.app)
    }

    public var libraryFace: LibraryFace { LibraryFace(face: face, state: state, app: app) }

    func libraryFace(among all: [FaceCopy]) -> LibraryFace {
        LibraryFace(face: face, state: state, copies: all.filter { $0.face.path != face.path }, app: app)
    }
}

public struct CopySource: Identifiable, Hashable, Sendable {
    public struct Choice: Hashable, Sendable {
        public let style: LibraryFace
        public let copy: FaceCopy
        public let isInUse: Bool
    }

    public let id: String
    public let location: [String]
    public let name: String
    public let choices: [Choice]
    public var isInUse: Bool { choices.allSatisfy(\.isInUse) }
    public var version: String? {
        choices.compactMap(\.copy.face.version).max { FontVersion.precedes($0, $1) }.map(FontFace.displayVersion)
    }
}

public struct CopySwitch: Sendable {
    public var target: LibraryFace?
    public var others: [LibraryFace]
    public var chosen: LibraryFace?
    public var leavesOtherCopiesOn = false
    var replacesPermanent: Bool { others.contains { $0.state.isActive && $0.state.temporaryScope == nil } }
}

public struct CopySwitchPlan: Sendable {
    public var switches: [CopySwitch]
    public var styles: [LibraryFace]
    public var alsoTurnsOff: [String]

    public var leavesOtherCopiesOn: Bool { switches.contains(where: \.leavesOtherCopiesOn) }
    public var isEmpty: Bool { switches.allSatisfy { $0.target == nil && $0.others.isEmpty } }
}

public struct LocationSwitchPlan: Sendable {
    public var switches: [CopySwitch]
    public var styles: [LibraryFace]
    public var others: [LibraryFace]
    public var alsoTurnsOff: [String]
    public var sharedFiles: Set<String>
    public var locked: [(face: LibraryFace, copies: [FaceCopy])]
}

public enum CopyChooser {
    public static func sources(of styles: [LibraryFace], folders: [WatchedFolder], records: ActivationRecords, locations: Locations) -> [CopySource] {
        struct Candidate {
            var style: LibraryFace
            var copy: FaceCopy
            var folder: String
            var isInUse: Bool
            var place = Place(key: "", location: [])
        }
        var candidates: [Candidate] = []
        for style in styles {
            let all = [FaceCopy(style)] + style.copies
            let installedFrom = Set(all.compactMap { $0.state.isActive ? records.installedCopies[$0.face.path] : nil })
            for copy in all {
                let path = copy.face.path
                let origin = records.installedCopies[path]
                guard isChoosable(copy, installedFrom: origin, locations: locations) else { continue }
                let folder = ((origin ?? path) as NSString).deletingLastPathComponent
                candidates.append(Candidate(style: style, copy: copy, folder: folder, isInUse: copy.state.isActive || installedFrom.contains(path)))
            }
        }
        let placed = places(of: candidates.map { ($0.style.id, $0.folder) }, folders: folders, locations: locations)
        for index in candidates.indices { candidates[index].place = placed[index] }
        func key(_ candidate: Candidate) -> String { candidate.place.key }

        let byStyle = Dictionary(grouping: candidates, by: \.style.id)
        let keys = Set(byStyle.values.filter { Set($0.map(key)).count > 1 }.flatMap { $0.map(key) })
        guard !keys.isEmpty else { return [] }
        let found = Dictionary(grouping: candidates.filter { keys.contains(key($0)) }, by: key)
        var sources = found.map { key, members in
            let choices = styles.compactMap { style -> CopySource.Choice? in
                guard let best = members.filter({ $0.style.id == style.id }).min(by: { better($0, than: $1) }) else { return nil }
                return CopySource.Choice(style: style, copy: best.copy, isInUse: best.isInUse)
            }
            let location = members[0].place.location
            return CopySource(id: key, location: location, name: location.last ?? "", choices: choices)
        }
        for (_, same) in Dictionary(grouping: sources.indices, by: { sources[$0].name }) where same.count > 1 {
            let paths = same.map { sources[$0].id.split(separator: "/").map(String.init).dropLast() }
            var above = paths.map { _ in "" }
            for level in 1...Swift.max(1, paths.map(\.count).max() ?? 1) {
                let names = paths.map { $0.count >= level ? $0[$0.count - level] : "" }
                if Set(names).count == names.count {
                    above = names
                    break
                }
            }
            for (index, name) in zip(same, above) where !name.isEmpty {
                let source = sources[index]
                sources[index] = CopySource(id: source.id, location: source.location, name: "\(source.name) (\(name))", choices: source.choices)
            }
        }
        return sources.sorted { a, b in
            let order = a.name.localizedStandardCompare(b.name)
            return order == .orderedSame ? a.id < b.id : order == .orderedAscending
        }

        func better(_ a: Candidate, than b: Candidate) -> Bool {
            if a.copy.state.isActive != b.copy.state.isActive { return a.copy.state.isActive }
            if a.isInUse != b.isInUse { return a.isInUse }
            let (va, vb) = (a.copy.face.version ?? "", b.copy.face.version ?? "")
            if va != vb { return FontVersion.precedes(vb, va) }
            return a.copy.face.id < b.copy.face.id
        }
    }

    public static func plan(_ source: CopySource, records: ActivationRecords, library: Library) -> CopySwitchPlan {
        var switches: [CopySwitch] = []
        var leaving = Set<String>()
        for choice in source.choices {
            let all = [FaceCopy(choice.style)] + choice.style.copies
            let chosen = choice.copy.face.path
            let staying = Set([chosen] + all.filter { $0.state.isActive && records.installedCopies[$0.face.path] == chosen }.map(\.face.path))
            var others: [LibraryFace] = []
            var leavesOtherCopiesOn = false
            for copy in all where copy.state.isActive && !staying.contains(copy.face.path) {
                if isManaged(copy, records: records) {
                    others.append(copy.libraryFace(among: all))
                    leaving.insert(copy.face.path)
                } else {
                    leavesOtherCopiesOn = true
                }
            }
            var change = CopySwitch(target: choice.copy.libraryFace, others: others, chosen: choice.copy.libraryFace, leavesOtherCopiesOn: leavesOtherCopiesOn)
            let becomesPermanent = choice.copy.state.temporaryScope != nil && change.replacesPermanent
            if choice.isInUse, !becomesPermanent { change.target = nil }
            switches.append(change)
        }
        let styles = source.choices.map(\.style)
        let (alsoTurnsOff, _) = affectedStyles(moving: styles, leaving: leaving, library: library)
        return CopySwitchPlan(switches: switches, styles: styles, alsoTurnsOff: alsoTurnsOff)
    }

    public static func canSwapOff(_ copy: FaceCopy) -> Bool {
        guard copy.app == nil, !ActiveSource.isAdobeFonts(copy.face.path) else { return false }
        switch copy.state.source {
        case .inPlace, .fontsFolder, .temporary(.untilQuit): return true
        default: return false
        }
    }

    public static func locationSwitchPlan(for faces: [LibraryFace], records: ActivationRecords, library: Library) -> LocationSwitchPlan? {
        var switches: [CopySwitch] = []
        var styles: [LibraryFace] = []
        var others: [LibraryFace] = []
        var locked: [(face: LibraryFace, copies: [FaceCopy])] = []
        var leaving = Set<String>()
        for face in faces {
            let chosen = face.face.path
            let otherActive = face.state.isActive ? [] : face.copies.filter { $0.state.isActive && records.installedCopies[$0.face.path] != chosen }
            guard !otherActive.isEmpty else {
                switches.append(CopySwitch(target: face, others: []))
                styles.append(face)
                continue
            }
            let blocked = otherActive.filter { !canSwapOff($0) }
            if !blocked.isEmpty {
                locked.append((face, blocked))
                continue
            }
            let all = [FaceCopy(face)] + face.copies
            let deactivating = otherActive.map { $0.libraryFace(among: all) }
            switches.append(CopySwitch(target: face, others: deactivating))
            styles.append(face)
            others += deactivating
            leaving.formUnion(deactivating.map(\.face.path))
        }
        guard !others.isEmpty || !locked.isEmpty else { return nil }
        let (alsoTurnsOff, sharedFiles) = affectedStyles(moving: styles, leaving: leaving, library: library)
        return LocationSwitchPlan(switches: switches, styles: styles, others: others, alsoTurnsOff: alsoTurnsOff, sharedFiles: sharedFiles, locked: locked)
    }

    private static func affectedStyles(moving styles: [LibraryFace], leaving: Set<String>, library: Library) -> ([String], Set<String>) {
        let moving = Set(styles.flatMap { [$0.id] + $0.copies.map(\.face.id) })
        var alsoTurnsOff: [String] = []
        var sharedFiles = Set<String>()
        for family in library.families {
            for face in family.faces where face.state.isActive && !moving.contains(face.id) && leaving.contains(face.face.path) {
                alsoTurnsOff.append("\(family.name) \(face.face.styleName)")
                sharedFiles.insert(face.face.path)
            }
        }
        return (alsoTurnsOff, sharedFiles)
    }

    static func isChoosable(_ copy: FaceCopy, installedFrom origin: String?, locations: Locations) -> Bool {
        let path = copy.face.path
        guard copy.app == nil, !ActivationEngine.isProtected(path) else { return false }
        switch copy.state {
        case .active(.fontsFolder): return origin != nil
        case .active(.inPlace), .active(.temporary): return true
        case .inactive:
            if path.hasPrefix(locations.userFonts.path + "/") { return origin != nil }
            return !path.hasPrefix(locations.allUsersFonts.path + "/")
        default: return false
        }
    }

    static func isManaged(_ copy: FaceCopy, records: ActivationRecords) -> Bool {
        guard copy.app == nil else { return false }
        switch copy.state.source {
        case .inPlace, .temporary(.untilQuit): return true
        case .fontsFolder: return records.installedCopies[copy.face.path] != nil
        default: return false
        }
    }

    public struct Place: Hashable, Sendable {
        public let key: String
        public let location: [String]
    }

    public static func places(of copies: [(style: FaceID, folder: String)], folders: [WatchedFolder], locations: Locations) -> [Place] {
        let located = copies.map { location(of: $0.folder, folders: folders, locations: locations) }
        var below = Array(repeating: [String](), count: copies.count)
        for (_, indices) in Dictionary(grouping: copies.indices, by: { located[$0].root }) {
            let parting = Dictionary(grouping: indices, by: { copies[$0].style }).values
                .filter { Set($0.map { located[$0].below }).count > 1 }
                .flatMap { $0.map { located[$0].below } }
            guard let first = parting.first else { continue }
            let common = parting.dropFirst().reduce(first) { common, below in Array(zip(common, below).prefix { $0 == $1 }.map(\.0)) }
            for index in indices { below[index] = Array(located[index].below.prefix(common.count + 1)) }
        }
        return copies.indices.map { index in
            Place(key: ([located[index].root] + below[index]).joined(separator: "/"), location: [located[index].name] + below[index])
        }
    }

    struct Location {
        var root: String
        var name: String
        var below: [String]
    }

    static func location(of folder: String, folders: [WatchedFolder], locations: Locations) -> Location {
        if locations.isInInactiveFolder(folder + "/") { return Location(root: locations.inactiveFolder.path, name: String(localized: "Inactive"), below: []) }
        let root = folders.filter { folder == $0.path || folder.hasPrefix($0.path + "/") }.min { $0.path.count < $1.path.count }
        guard let root else { return Location(root: folder, name: (folder as NSString).lastPathComponent, below: []) }
        return Location(root: root.path, name: root.localizedDisplayName, below: folder.dropFirst(root.path.count).split(separator: "/").map(String.init))
    }
}

enum FontVersion {
    static func number(_ version: String) -> [Double] {
        let parts = version.drop { !$0.isNumber }.prefix { $0.isNumber || $0 == "." }.split(separator: ".")
        guard let major = parts.first else { return [] }
        return [Double(parts.count > 1 ? "\(major).\(parts[1])" : String(major)) ?? 0] + parts.dropFirst(2).compactMap { Double($0) }
    }

    static func trimmed(_ number: [Double]) -> [Double] {
        Array(number.prefix((number.lastIndex { $0 != 0 } ?? 0) + 1))
    }

    static func precedes(_ a: String, _ b: String) -> Bool {
        number(a).lexicographicallyPrecedes(number(b))
    }
}

extension FontFace {
    func at(_ path: String) -> FontFace {
        FontFace(
            id: FaceID(path: path, index: id.index), postScriptName: postScriptName, familyName: familyName, styleName: styleName,
            fullName: fullName, weight: weight, isItalic: isItalic, isMonospaced: isMonospaced, isColor: isColor, familyClass: familyClass,
            panose: panose, letterShape: letterShape, manufacturer: manufacturer, version: version, designer: designer, vendorID: vendorID, weightAxis: weightAxis,
            width: width, axes: axes, isAtOrigin: isAtOrigin, year: year, embedding: embedding, features: features, figures: figures,
            localizedFamilyNames: localizedFamilyNames, outlines: outlines, isInCollection: isInCollection
        )
    }
}

extension Family {
    public func face(matching id: FaceID) -> LibraryFace? {
        faces.first { $0.id == id } ?? faces.first { $0.copies.contains { $0.face.id == id } }
    }

    public func only(exact: Bool = false, where matches: (FaceCopy) -> Bool) -> Family? {
        var changed = false
        var projected: [LibraryFace] = []
        projected.reserveCapacity(faces.count)
        for face in faces {
            guard let copy = !exact && face.isPreferred && matches(FaceCopy(face)) ? face : face.copy(where: matches) else {
                changed = true
                continue
            }
            if copy.id != face.id || copy.isPreferred != face.isPreferred { changed = true }
            projected.append(copy)
        }
        guard !projected.isEmpty else { return nil }
        guard changed else { return self }
        return Family(name: id, faces: projected, state: LibraryScanner.familyState(of: projected), folderIDs: folderIDs, manufacturer: manufacturer)
    }

    public var rows: [LibraryFace] { faces.map { $0.first() } }

    public func inactiveWithoutFile() -> Family {
        let projected = faces.map { face in
            LibraryFace(
                face: face.face, state: .inactive,
                copies: [FaceCopy(face)] + face.copies,
                dateAdded: face.dateAdded, app: nil, folderIDs: face.folderIDs, isMissingFile: true
            )
        }
        return Family(name: id, faces: projected, state: .inactive, folderIDs: folderIDs, manufacturer: manufacturer)
    }
}

extension LibraryFace {
    public func hasID(_ id: FaceID) -> Bool {
        self.id == id || copies.contains { $0.face.id == id }
    }

    public func first(where matches: ((FaceCopy) -> Bool)? = nil) -> LibraryFace {
        guard isPreferred else { return self }
        let all = ([FaceCopy(self)] + copies).sorted(by: Self.precedes)
        let row = LibraryFace(face: all[0].face, state: all[0].state, copies: Array(all.dropFirst()), dateAdded: dateAdded, app: all[0].app, folderIDs: folderIDs)
        return matches.flatMap(row.copy) ?? row
    }

    public var everyCopy: [LibraryFace] {
        let all = [FaceCopy(self)] + copies
        return [self] + copies.map { $0.libraryFace(among: all) }
    }

    fileprivate func withActiveCopies(untilQuit: Bool) -> [LibraryFace] {
        guard state.isActive, copies.contains(where: \.state.isActive) else { return [self] }
        // Not a copy in an app's folder: turning it off would move the file out of there.
        return [self] + everyCopy.dropFirst().filter { $0.state.isActive && $0.app == nil && $0.canDeactivate && (!untilQuit || $0.isOnUntilQuit) }
    }

    public func copy(where matches: (FaceCopy) -> Bool) -> LibraryFace? {
        let own = FaceCopy(self)
        if copies.isEmpty { return matches(own) ? self : nil }
        let all = [own] + copies
        guard let winner = all.filter(matches).min(by: Self.precedes) else { return nil }
        if winner.face.path == face.path, !isPreferred { return self }
        let others = all.filter { $0.face.path != winner.face.path }
        return LibraryFace(face: winner.face, state: winner.state, copies: others, dateAdded: dateAdded, app: winner.app, folderIDs: folderIDs)
    }

    public func copies(where matches: (FaceCopy) -> Bool) -> [LibraryFace] {
        let own = FaceCopy(self)
        if copies.isEmpty { return matches(own) ? [self] : [] }
        let all = [own] + copies
        return all.filter(matches).sorted(by: Self.precedes).map { $0.face.path == face.path ? self : $0.libraryFace(among: all) }
    }

    public func copies(inside folder: String, records: ActivationRecords, locations: Locations) -> [LibraryFace] {
        let prefix = folder + "/"
        func isInside(_ path: String) -> Bool { path.hasPrefix(prefix) && !locations.isInInactiveFolder(path) }
        let all = [FaceCopy(self)] + copies
        let own = all.filter { copy in
            isInside(copy.face.path) || copy.state.isActive && records.installedCopies[copy.face.path].map(isInside) == true
        }
        return own.sorted { a, b in
            if (a.face.path == face.path) != (b.face.path == face.path) { return a.face.path == face.path }
            if a.state.isActive != b.state.isActive { return a.state.isActive }
            return a.face.id < b.face.id
        }.map { $0.face.path == face.path ? self : $0.libraryFace(among: all) }
    }

    static func precedes(_ a: FaceCopy, _ b: FaceCopy) -> Bool {
        let rankA = LibraryScanner.copyRank(a.state, path: a.face.path)
        let rankB = LibraryScanner.copyRank(b.state, path: b.face.path)
        return rankA != rankB ? rankA < rankB : a.face.id < b.face.id
    }
}

extension Sequence<LibraryFace> {
    public func withActiveCopies(untilQuit: Bool = false) -> [LibraryFace] {
        var seen = Set<FaceID>()
        return flatMap { $0.withActiveCopies(untilQuit: untilQuit) }.filter { seen.insert($0.id).inserted }
    }
}
