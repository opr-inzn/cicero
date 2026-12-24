import CoreText
import Foundation
import Synchronization

public enum ProblemKind: String, CaseIterable, Sendable {
    case installedTwice, missing, unreadable, external, duplicates, sharedNames, office

    public var isMinor: Bool { self == .sharedNames }

    public var title: String {
        switch self {
        case .office: String(localized: "Microsoft Office")
        case .installedTwice: String(localized: "Installed Twice")
        case .sharedNames: String(localized: "Shared Style Names")
        case .missing: String(localized: "Missing Files")
        case .unreadable: String(localized: "Damaged or Unreadable Files")
        case .external: String(localized: "Unavailable Fonts")
        case .duplicates: String(localized: "Duplicates")
        }
    }

    public var explanation: String {
        switch self {
        case .office:
            String(localized: "A different file with the same name is in your Fonts folder. Move it out of that folder or rename it, then turn the font off and on again.")
        case .installedTwice:
            String(localized: "The same font is active from more than one file. macOS uses only one of them, so apps may get an older version. Keep one and remove the other copies. Selected files go to the Trash.")
        case .sharedNames:
            String(localized: "Some fonts, often variable ones, give styles a short name like “Bold”. When two active fonts share a name, macOS assigns it to only one, so a document may open in the wrong font. Usually you don’t need to do anything. If a document uses the wrong font, deactivate the one you don’t need or get a newer version.")
        case .missing:
            String(localized: "Cicero remembers these files or families, but they can’t be found. They may have been moved or deleted.")
        case .unreadable:
            String(localized: "Cicero couldn’t read these files. They may be damaged or not valid font files. Select any you want to move to the Trash.")
        case .external:
            String(localized: "These fonts are installed from their own folder on a disk or location that isn’t available now, so they’re inactive. Connect the disk or make the location available again, or forget them if it’s gone for good.")
        case .duplicates:
            String(localized: "The same font appears in more than one file. You can move selected files to the Trash, and Cicero always keeps at least one copy of each font.")
        }
    }
}

public struct ProblemFile: Hashable, Sendable {
    public var path: String
    public var version: String?
    public var modified: Date?
    public var detail: String
    public var title: String?
    public var note: String?
    public var preferredFor: [String]
    public var preferredStyles: String?

    public init(path: String, version: String?, modified: Date?, detail: String, title: String? = nil, note: String? = nil,
                preferredFor: [String] = [], preferredStyles: String? = nil) {
        self.path = path
        self.version = version
        self.modified = modified
        self.detail = detail
        self.title = title
        self.note = note
        self.preferredFor = preferredFor
        self.preferredStyles = preferredStyles
    }
}

public enum ProblemFix: Hashable, Sendable {
    case reveal([String])
    case deactivate([FaceID])
    // Never protected paths, and only spare copies (every face in them, of every family, has a copy in another file), or files nothing can read.
    case trash([String])
    case forgetInPlace(String)
    case forgetInstalledCopy(String)
    case removeFromSet(UUID, family: String)
    case removeFromAdobeFonts([String])

    public var title: String {
        switch self {
        case .reveal: String(localized: "Reveal")
        case .deactivate: String(localized: "Deactivate")
        case .trash(let paths): paths.count == 1 ? String(localized: "Move to Trash") : String(localized: "Move Extra Copies to Trash")
        case .forgetInPlace, .forgetInstalledCopy: String(localized: "Forget")
        case .removeFromSet: String(localized: "Forget Family")
        case .removeFromAdobeFonts: String(localized: "Manage in Adobe Fonts")
        }
    }

    public var isForget: Bool {
        switch self {
        case .forgetInPlace, .forgetInstalledCopy, .removeFromSet: true
        default: false
        }
    }
}

public struct Problem: Identifiable, Hashable, Sendable {
    public var id: String
    public var kind: ProblemKind
    public var title: String
    public var family: String?
    public var summary: String
    public var files: [ProblemFile]
    public var fixes: [ProblemFix]
    public var fileFixes: [String: [ProblemFix]]
    public var extraCopies: [String]
    public var copyGroups: [[String]]
    public var trashable: Set<String>
    public var newest: Set<String>
    public var leavesAdobeFonts: Set<String>
    public var showsFileStates: Bool

    public init(id: String, kind: ProblemKind, title: String, family: String? = nil, summary: String, files: [ProblemFile], fixes: [ProblemFix],
                fileFixes: [String: [ProblemFix]],
                extraCopies: [String] = [], copyGroups: [[String]] = [], trashable: Set<String> = [], newest: Set<String> = [],
                leavesAdobeFonts: Set<String> = [], showsFileStates: Bool = false) {
        self.id = id
        self.kind = kind
        self.title = title
        self.family = family
        self.summary = summary
        self.files = files
        self.fixes = fixes
        self.fileFixes = fileFixes
        self.extraCopies = extraCopies
        self.copyGroups = copyGroups
        self.trashable = trashable
        self.newest = newest
        self.leavesAdobeFonts = leavesAdobeFonts
        self.showsFileStates = showsFileStates
    }
}

public enum ProblemDetector {
    public static func detect(in library: Library, data: UserData, locations: Locations, syncing: Bool = false,
                              officeConflicts: [String: String] = [:], fileForName: @escaping (String) -> String? = activeFile(named:)) -> [Problem] {
        var context = Context(library: library, data: data, locations: locations, fileForName: fileForName)
        if syncing {
            context.copies.shared = data.fontLibrary?.path
            context.copies.previewOnline = true
        }
        var problems = installedTwice(&context) + sharedNames(&context) + duplicates(&context, syncing: syncing) + missing(&context, syncing: syncing) + unreadable(&context) + external(&context)
        for (source, local) in officeConflicts where library.activePaths.contains(source) && FileManager.default.fileExists(atPath: local) {
            let files = [local, source].map { ProblemFile(path: $0, version: nil, modified: nil, detail: ($0 as NSString).abbreviatingWithTildeInPath) }
            problems.append(Problem(id: "office:" + source, kind: .office, title: (source as NSString).lastPathComponent,
                                    summary: String(localized: "Cicero couldn’t copy this font for Microsoft Office."), files: files,
                                    fixes: [], fileFixes: [source: [.reveal([source])], local: [.reveal([local])]]))
        }
        context.identical.prune()
        let order = Dictionary(uniqueKeysWithValues: ProblemKind.allCases.enumerated().map { ($1, $0) })
        problems.sort { a, b in
            if a.kind != b.kind { return order[a.kind]! < order[b.kind]! }
            switch a.title.localizedStandardCompare(b.title) {
            case .orderedAscending: return true
            case .orderedDescending: return false
            case .orderedSame: return a.id < b.id
            }
        }
        return problems
    }

    public static func activeFile(named postScriptName: String) -> String? {
        let font = CTFontCreateWithName(postScriptName as CFString, 12, nil)
        guard CTFontCopyPostScriptName(font) as String == postScriptName else { return nil }
        return (CTFontCopyAttribute(font, kCTFontURLAttribute) as? URL)?.path
    }

    private struct Context {
        let library: Library
        let data: UserData
        let locations: Locations
        let folders: [WatchedFolder]
        let fontFiles: Set<String>
        let fileForName: (String) -> String?
        let identical = IdenticalCopyCache()
        var copies: SpareCopies
        private var versions: [String: String?] = [:]

        init(library: Library, data: UserData, locations: Locations, fileForName: @escaping (String) -> String?) {
            self.library = library
            self.data = data
            self.locations = locations
            self.fileForName = fileForName
            folders = data.scannedFolders().map(data.named)
            fontFiles = Set(data.fontFiles)
            copies = SpareCopies(library)
            var knownVersions: [String: String?] = [:]
            for family in library.families {
                for face in family.faces {
                    if knownVersions.index(forKey: face.face.path) == nil {
                        knownVersions.updateValue(face.face.version, forKey: face.face.path)
                    }
                    for copy in face.copies where knownVersions.index(forKey: copy.face.path) == nil {
                        knownVersions.updateValue(copy.face.version, forKey: copy.face.path)
                    }
                }
            }
            versions = knownVersions
        }

        mutating func file(_ path: String) -> ProblemFile {
            ProblemFile(path: path, version: version(of: path), modified: Self.modified(path), detail: detail(of: path))
        }

        mutating func version(of path: String) -> String? {
            if let index = versions.index(forKey: path) { return versions.values[index] }
            let version = FontFileReader.faces(atPath: path).first?.version
            versions.updateValue(version, forKey: path)
            return version
        }

        static func modified(_ path: String) -> Date? {
            try? URL(fileURLWithPath: path).resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        }

        func detail(of path: String) -> String {
            if library.activePaths.contains(path) {
                switch LibraryScanner.activeSource(of: path, locations: locations, records: data.records) {
                case .macOS: return String(localized: "Installed with macOS")
                case .allUsers: return String(localized: "Installed for all users")
                case .app: return String(localized: "Comes with an app")
                case .adobeFonts: return String(localized: "Adobe Fonts")
                case .fontsFolder: return String(localized: "Active")
                case .inPlace:
                    return data.fontLibrary.map { path.hasPrefix($0.path + "/") } == true ? String(localized: "Active") : String(localized: "Active from its own folder")
                case .temporary(.untilQuit): return String(localized: "Active until Cicero quits")
                case .temporary(.whileAppsRun): return String(localized: "Active while its app is open")
                case .otherApp: return String(localized: "Activated by another app")
                }
            }
            if ActiveSource.isAdobeFonts(path) { return String(localized: "Active in Adobe apps") }
            if let app = folders.first(where: { path.hasPrefix($0.path + "/") })?.appName { return String(localized: "Active in \(FaceState.appDescription(app))") }
            return String(localized: "Inactive")
        }

        func state(of path: String) -> String {
            if library.activePaths.contains(path) {
                switch LibraryScanner.activeSource(of: path, locations: locations, records: data.records) {
                case .macOS: return String(localized: "Font installed with macOS")
                case .allUsers: return String(localized: "Font installed for all users")
                case .app: return String(localized: "Font comes with an app")
                case .adobeFonts: return String(localized: "Font from Adobe Fonts")
                case .fontsFolder, .inPlace:
                    let folder = ((path as NSString).deletingLastPathComponent as NSString).abbreviatingWithTildeInPath
                    return String(localized: "Font active from \(folder)")
                case .temporary(.untilQuit): return String(localized: "Font active until Cicero quits")
                case .temporary(.whileAppsRun): return String(localized: "Font active while its app is open")
                case .otherApp: return String(localized: "Font activated by another app")
                }
            }
            if ActiveSource.isAdobeFonts(path) { return String(localized: "Font active in Adobe apps") }
            if let app = folders.first(where: { path.hasPrefix($0.path + "/") })?.appName { return String(localized: "Font active in \(FaceState.appDescription(app))") }
            return String(localized: "Font is inactive")
        }

        func unreachable(_ path: String) -> String? {
            if let volume = Reachability.disconnectedVolume(of: path) { return String(localized: "Disk “\(volume)” isn’t connected") }
            guard let folder = folders.first(where: { library.unavailableFolders[$0.id] != nil && path.hasPrefix($0.path + "/") }) else { return nil }
            return library.unavailableFolders[folder.id] == .noAccess
                ? String(localized: "No access to “\(folder.localizedDisplayName)”")
                : String(localized: "“\(folder.localizedDisplayName)” can’t be found")
        }

        func isInWatchedFolder(_ path: String) -> Bool {
            locations.isInInactiveFolder(path) || folders.contains { path.hasPrefix($0.path + "/") }
        }

        func isInUserLocation(_ path: String) -> Bool {
            guard !locations.isInInactiveFolder(path), !ActiveSource.isAdobeFonts(path), !ActivationEngine.isProtected(path) else { return false }
            if let library = data.fontLibrary, path.hasPrefix(library.path + "/") { return false }
            if path.hasPrefix(locations.userFonts.path + "/") || path.hasPrefix(locations.allUsersFonts.path + "/") { return false }
            return fontFiles.contains(path) || folders.contains { $0.appName == nil && path.hasPrefix($0.path + "/") }
        }

        func isOutsideLocation(_ path: String) -> Bool {
            guard !ActiveSource.isAdobeFonts(path) else { return false }
            return path.hasPrefix(locations.userFonts.path + "/")
                || path.hasPrefix(locations.allUsersFonts.path + "/")
                || ActivationEngine.isProtected(path)
                || data.fontLibrary.map { path.hasPrefix($0.path + "/") } == true
        }

        func versionNumber(of path: String) -> [Double] {
            guard let version = versions[path] ?? nil else { return [] }
            return FontVersion.number(version)
        }

        func keeper(of paths: [String]) -> String {
            func rank(_ path: String) -> Int {
                let source = LibraryScanner.activeSource(of: path, locations: locations, records: data.records)
                if source != .adobeFonts, ActivationEngine.isProtected(path) { return 5 }
                switch source {
                // Creative Cloud may take a copy from Adobe Fonts away, so one of the user's own stays too.
                case .adobeFonts: return 0
                case .macOS, .app: return 5
                case .inPlace, .otherApp: return 4
                case .allUsers: return 3
                case .fontsFolder: return 2
                case .temporary: return 1
                }
            }
            return paths.max { a, b in
                let (va, vb) = (versionNumber(of: a), versionNumber(of: b))
                if va != vb { return va.lexicographicallyPrecedes(vb) }
                let (ra, rb) = (rank(a), rank(b))
                if ra != rb { return ra < rb }
                return a > b
            }!
        }

        func newest(of paths: [String]) -> Set<String> {
            let numbers = paths.map(versionNumber)
            guard let top = numbers.max(by: { $0.lexicographicallyPrecedes($1) }), numbers.contains(where: { $0.lexicographicallyPrecedes(top) }) else { return [] }
            return Set(zip(paths, numbers).filter { $0.1 == top }.map(\.0))
        }
    }

    // MARK: Installed twice

    private static func installedTwice(_ context: inout Context) -> [Problem] {
        var problems: [Problem] = []
        var styles: [[[String]]] = []
        // Only after the trash alert warns that Creative Cloud can take the Adobe Fonts copy left away at any time, losing the font.
        var withAdobeFonts: SpareCopies?
        for family in context.library.families {
            var paths: [String] = []
            var copies: [[String]] = []
            var deactivatable: [String: FaceID] = [:]
            for face in family.faces {
                let active = ([face.face.path] + face.otherCopies).filter { context.library.activePaths.contains($0) }
                guard active.count >= 2 else { continue }
                copies.append(active)
                for path in active where !paths.contains(path) { paths.append(path) }
                if face.canDeactivate, deactivatable[face.face.path] == nil { deactivatable[face.face.path] = face.id }
                for copy in face.copies where copy.libraryFace.canDeactivate && deactivatable[copy.face.path] == nil {
                    deactivatable[copy.face.path] = copy.face.id
                }
            }
            guard !paths.isEmpty, !paths.allSatisfy(ActivationEngine.isProtected) else { continue }
            paths.sort()
            var fileFixes: [String: [ProblemFix]] = [:]
            for path in paths {
                var fixes: [ProblemFix] = [.reveal([path])]
                if let id = deactivatable[path] {
                    fixes.append(.deactivate([id]))
                } else if ActiveSource.isAdobeFonts(path) {
                    // Creative Cloud's copy goes when the font is removed from Adobe Fonts, never by Cicero.
                    fixes.append(.removeFromAdobeFonts([path]))
                } else if !ActivationEngine.isProtected(path), context.copies.areSpare([path]) {
                    // Not when the file also holds styles, or other families, that are nowhere else.
                    fixes.append(.trash([path]))
                }
                fileFixes[path] = fixes
            }
            let files = paths.map { context.file($0) }
            let trashable = paths.filter { !ActivationEngine.isProtected($0) && context.copies.areSpare([$0]) }
            let remaining = paths.filter { !trashable.contains($0) && !ActivationEngine.isProtected($0) && !ActiveSource.isAdobeFonts($0) }
            let leavesAdobeFonts: [String]
            if remaining.isEmpty {
                leavesAdobeFonts = []
            } else {
                if withAdobeFonts == nil { withAdobeFonts = SpareCopies(context.library, countingAdobeFonts: true, shared: context.copies.shared) }
                leavesAdobeFonts = remaining.filter { withAdobeFonts!.areSpare([$0]) }
            }
            problems.append(Problem(
                id: "installedTwice.\(family.id)", kind: .installedTwice, title: family.name, family: family.id,
                summary: copies.count == 1 ? String(localized: "Active from \(paths.count) files.") : String(localized: "\(copies.count) styles active from \(paths.count) files."),
                files: files, fixes: [], fileFixes: fileFixes,
                copyGroups: copies.map { $0.sorted() }, trashable: Set(trashable + leavesAdobeFonts), newest: context.newest(of: paths),
                leavesAdobeFonts: Set(leavesAdobeFonts)
            ))
            styles.append(copies)
        }
        // The copy each style keeps, of every family: a collection one family keeps can be another's extra copy.
        let kept = Set(styles.joined().map { context.keeper(of: $0) })
        var removed = Set<String>()
        var removedIDs = Set<SpareCopies.FileID>()
        for index in problems.indices {
            for path in problems[index].files.map(\.path) where !kept.contains(path) && !ActivationEngine.isProtected(path) {
                guard context.copies.takeIfSpare(path, removed: &removed, removedIDs: &removedIDs) else { continue }
                problems[index].extraCopies.append(path)
            }
        }
        return problems
    }

    // MARK: Shared names

    private static func sharedNames(_ context: inout Context) -> [Problem] {
        struct Face {
            var path: String
            var copies: [String]
            var family: String
            var style: String
            var rank: Int
            var id: FaceID?
        }
        struct File {
            var families: [String] = []
            var styles: [(name: String, rank: Int)] = []
            var names: Set<String> = []
            var won: [String] = []
            var wonStyles: [(name: String, rank: Int)] = []
            var id: FaceID?
        }
        var clashes: [String: [Face]] = [:]
        for family in context.library.families {
            for face in family.faces where face.state.isActive {
                clashes[face.face.postScriptName, default: []].append(Face(
                    path: face.face.path, copies: face.otherCopies, family: family.id, style: face.face.styleName,
                    // From the style name: a variable font's named styles share one OS/2 weight.
                    rank: (face.face.isItalic ? 10_000 : 0) + (StyleName(face.face.styleName).weight ?? face.face.weight),
                    id: face.canDeactivate ? face.id : nil
                ))
            }
        }
        clashes = clashes.filter { _, faces in
            Set(faces.map(\.family)).count >= 2 && !faces.allSatisfy { ActivationEngine.isProtected($0.path) }
        }

        var components: [Set<String>] = []
        for faces in clashes.values {
            var linked = Set(faces.map(\.family))
            components.removeAll { component in
                guard !component.isDisjoint(with: linked) else { return false }
                linked.formUnion(component)
                return true
            }
            components.append(linked)
        }

        return components.map { component in
            let names = clashes.keys.filter { component.contains(clashes[$0]![0].family) }
                .map { (name: $0, rank: clashes[$0]!.map(\.rank).min()!) }
                .sorted { $0.rank != $1.rank ? $0.rank < $1.rank : $0.name < $1.name }
                .map(\.name)
            var files: [String: File] = [:]
            for name in names {
                let faces = clashes[name]!
                for face in faces {
                    var file = files[face.path] ?? File()
                    if !file.families.contains(face.family) { file.families.append(face.family) }
                    if !file.styles.contains(where: { $0.name == face.style }) { file.styles.append((face.style, face.rank)) }
                    file.names.insert(name)
                    file.id = Self.first(file.id, face.id)
                    files[face.path] = file
                }
                if let path = context.fileForName(name), let face = faces.first(where: { $0.path == path || $0.copies.contains(path) || context.data.records.office[$0.path]?.path == path }) {
                    files[face.path]?.won.append(name)
                    if !files[face.path]!.wonStyles.contains(where: { $0.name == face.style }) { files[face.path]?.wonStyles.append((face.style, face.rank)) }
                }
            }
            func ordered(_ styles: [(name: String, rank: Int)]) -> String {
                abridged(styles.sorted { $0.rank != $1.rank ? $0.rank < $1.rank : $0.name < $1.name }.map(\.name)).listed()
            }
            let problemFiles = files.map { path, file in
                let isPartly = !file.won.isEmpty && file.won.count < file.names.count
                return ProblemFile(path: path, version: nil, modified: nil, detail: context.detail(of: path),
                                   title: sorted(file.families).listed(), note: ordered(file.styles), preferredFor: file.won,
                                   preferredStyles: isPartly ? ordered(file.wonStyles) : nil)
            }.sorted { a, b in
                let order = a.title!.localizedStandardCompare(b.title!)
                return order == .orderedSame ? a.path < b.path : order == .orderedAscending
            }

            let families = sorted(Array(component))
            var summary = names.count == 1
                ? String(localized: "These fonts share the PostScript name “\(names[0])”.")
                : String(localized: "These fonts share these PostScript names: \(abridged(names).listed()).")
            let winners = problemFiles.filter { !$0.preferredFor.isEmpty }
            if winners.map(\.preferredFor.count).reduce(0, +) == names.count {
                let winnerList = winners.map { $0.title! }.listed()
                summary += " " + (names.count == 1
                    ? String(localized: "macOS assigns it to \(winnerList).")
                    : String(localized: "macOS assigns them to \(winnerList)."))
            }
            return Problem(
                id: "sharedNames.\(families.joined(separator: "|"))", kind: .sharedNames,
                title: (families.count > 4 ? Array(families.prefix(3)) + [String(localized: "\(families.count - 3) more")] : families).listed(),
                summary: summary, files: problemFiles, fixes: [],
                fileFixes: Dictionary(uniqueKeysWithValues: problemFiles.map { file in
                    (file.path, [ProblemFix.reveal([file.path])] + (files[file.path]!.id.map { [.deactivate([$0])] } ?? []))
                })
            )
        }
    }

    private static func abridged(_ items: [String]) -> [String] {
        items.count > 7 ? Array(items.prefix(6)) + [String(localized: "\(items.count - 6) more")] : items
    }

    private static func sorted(_ names: [String]) -> [String] {
        names.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    private static func first(_ a: FaceID?, _ b: FaceID?) -> FaceID? {
        guard let a, let b else { return a ?? b }
        return min(a, b)
    }


    // MARK: Duplicates

    private static func duplicates(_ context: inout Context, syncing: Bool) -> [Problem] {
        var problems: [Problem] = []
        var removed = Set<String>()
        var removedIDs = Set<SpareCopies.FileID>()
        let records = context.data.records
        let origins = Set(records.installedCopies.values)
        let fontLibrary = context.data.fontLibrary.map { $0.path + "/" }
        for family in context.library.families where family.faces.contains(where: { !$0.otherCopies.isEmpty }) {
            var copies: [(style: FaceID, folder: String)] = []
            var copyPaths: [(style: FaceID, path: String)] = []
            for face in family.faces {
                for path in [face.face.path] + face.otherCopies where !ActivationEngine.isProtected(path) {
                    let origin = records.installedCopies[path]
                    let isActive = context.library.activePaths.contains(path)
                    guard origin != nil || (isActive ? records.inPlace.contains(path) || records.temporary[path] != nil : context.isInWatchedFolder(path))
                    else { continue }
                    copies.append((face.id, ((origin ?? path) as NSString).deletingLastPathComponent))
                    copyPaths.append((face.id, path))
                }
            }
            let placed = CopyChooser.places(of: copies, folders: context.data.folders, locations: context.locations)
            var place: [String: String] = [:]
            for (copy, spot) in zip(copyPaths, placed) { place[copy.path] = spot.key }

            var paths: [String] = []
            var groups: [[String]] = []
            var sameFolderGroups: [[String]] = []
            var keep = Set<String>()
            var sameFolderKeep = Set<String>()
            var newest = Set<String>()
            var styles = 0
            var states = Set<String>()
            var hasCrossPlace = false
            var allIdentical = true
            for face in family.faces {
                let allPaths = [face.face.path] + face.otherCopies
                // Never the Font Library's files: the library keeps its fonts while they're off, copies of fonts in the user's folders among them.
                let inactive = allPaths.filter { path in
                    !context.library.activePaths.contains(path) && context.isInWatchedFolder(path) && !(fontLibrary.map(path.hasPrefix) ?? false)
                }
                // Copies in different places, like each client's folder, are for Use Copy From to choose between, not spares.
                let spares = Dictionary(grouping: inactive) { place[$0] ?? ($0 as NSString).deletingLastPathComponent }.values
                    .flatMap { identicalGroups($0, using: context.identical) }.filter { $0.count >= 2 }

                let activeCount = allPaths.count { context.library.activePaths.contains($0) }
                let locationPaths = activeCount < 2 ? allPaths.filter(context.isInUserLocation) : []
                let outsidePaths = locationPaths.isEmpty ? [] : allPaths.filter { out in
                    context.isOutsideLocation(out) && (records.installedCopies[out].map { !locationPaths.contains($0) } ?? true)
                }
                var crossGroup = outsidePaths.isEmpty ? [] : (locationPaths + outsidePaths)
                if syncing, activeCount < 2, let fontLibrary {
                    let shared = allPaths.filter { $0.hasPrefix(fontLibrary) }
                    if shared.count > 1 { crossGroup = Array(Set(crossGroup).union(shared)).sorted() }
                }

                guard !spares.isEmpty || !crossGroup.isEmpty else { continue }
                styles += 1
                if crossGroup.isEmpty {
                    states.insert(context.state(of: allPaths.first { context.detail(of: $0) != String(localized: "Inactive") } ?? face.face.path))
                } else {
                    hasCrossPlace = true
                    if allIdentical, !crossGroup.dropFirst().allSatisfy({ context.identical.isIdenticalCopy(crossGroup[0], of: $0) }) {
                        allIdentical = false
                    }
                    for path in crossGroup {
                        if !paths.contains(path) { paths.append(path) }
                        _ = context.version(of: path)
                    }
                    let sortedGroup = crossGroup.sorted()
                    if !groups.contains(sortedGroup) { groups.append(sortedGroup) }
                    newest.formUnion(context.newest(of: sortedGroup))
                    for path in crossGroup { keep.insert(path) }
                }
                for copies in spares {
                    let sortedCopies = copies.sorted()
                    for path in copies where !paths.contains(path) { paths.append(path) }
                    if !sameFolderGroups.contains(sortedCopies) { sameFolderGroups.append(sortedCopies) }
                    if crossGroup.isEmpty, !groups.contains(sortedCopies) { groups.append(sortedCopies) }
                    for path in copies { _ = context.version(of: path) }
                    let kept = copies.first { origins.contains($0) } ?? copies.max { a, b in
                        let (va, vb) = (context.versionNumber(of: a), context.versionNumber(of: b))
                        if va != vb { return va.lexicographicallyPrecedes(vb) }
                        let (ca, cb) = (looksLikeACopy(a), looksLikeACopy(b))
                        if ca != cb { return ca }
                        return (Context.modified(a) ?? .distantPast) < (Context.modified(b) ?? .distantPast)
                    }!
                    for path in copies where path != kept { keep.remove(path) }
                    keep.insert(kept)
                    sameFolderKeep.insert(kept)
                }
            }
            guard !paths.isEmpty else { continue }
            paths.sort()
            // A file goes only when every face in it keeps a copy without it and the extras before it: a collection can also hold styles, or other families, that have no duplicate.
            var extras: [String] = []
            for path in paths where !keep.contains(path) && !ActivationEngine.isProtected(path) {
                if context.copies.takeIfSpare(path, removed: &removed, removedIDs: &removedIDs) { extras.append(path) }
            }
            let trashable = paths.filter { path in
                var removed = Set<String>(), removedIDs = Set<SpareCopies.FileID>()
                return !ActivationEngine.isProtected(path) && context.copies.takeIfSpare(path, removed: &removed, removedIDs: &removedIDs)
            }
            var files = paths.map { context.file($0) }
            if groups.count >= 2, !sameFolderGroups.isEmpty {
                for index in files.indices {
                    let path = files[index].path
                    guard !sameFolderKeep.contains(path),
                          let kept = sameFolderGroups.first(where: { $0.contains(path) })?.first(where: sameFolderKeep.contains)
                    else { continue }
                    files[index].detail = String(localized: "Same as \((kept as NSString).lastPathComponent)")
                }
            }
            let summary: String
            if hasCrossPlace {
                summary = allIdentical
                    ? (styles == 1 ? String(localized: "Identical copies.") : String(localized: "Identical copies, \(styles) styles."))
                    : (styles == 1 ? String(localized: "In \(paths.count) files.") : String(localized: "\(styles) styles in \(paths.count) files."))
            } else {
                let base = styles == 1 ? String(localized: "Identical copies") : String(localized: "Identical copies, \(styles) styles")
                summary = (states.count == 1 ? "\(base) · \(states.first!)" : base) + "."
            }
            problems.append(Problem(
                id: "duplicate.\(family.id)", kind: .duplicates, title: family.name, family: family.id,
                summary: summary,
                files: files,
                fixes: extras.isEmpty ? [] : [.trash(extras)],
                fileFixes: Dictionary(uniqueKeysWithValues: paths.map { ($0, [ProblemFix.reveal([$0])]) }),
                extraCopies: extras,
                copyGroups: groups,
                trashable: Set(trashable),
                newest: newest,
                showsFileStates: hasCrossPlace
            ))
        }
        return problems
    }

    private static func looksLikeACopy(_ path: String) -> Bool {
        let name = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        return name.range(of: #"([ _]\d+|[ _-]copy( \d+)?| \(\d+\))$"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    private static func identicalGroups(_ paths: [String], using cache: IdenticalCopyCache) -> [[String]] {
        var groups: [[String]] = []
        for path in paths {
            if let index = groups.firstIndex(where: { cache.isIdenticalCopy($0[0], of: path) }) {
                groups[index].append(path)
            } else {
                groups.append([path])
            }
        }
        return groups
    }

    // MARK: Missing

    private static func missing(_ context: inout Context, syncing: Bool) -> [Problem] {
        let fm = FileManager.default
        var problems: [Problem] = []
        for path in context.data.records.inPlace.sorted() where !fm.fileExists(atPath: path) && context.unreachable(path) == nil {
            if syncing, let root = context.data.fontLibrary?.path, path.hasPrefix(root + "/") { continue }
            problems.append(Problem(
                id: "missing.inplace.\(path)", kind: .missing, title: (path as NSString).lastPathComponent,
                summary: String(localized: "Installed from its own folder, now missing."),
                files: [ProblemFile(path: path, version: nil, modified: nil, detail: String(localized: "Installed from its own folder, now missing"))],
                fixes: [.forgetInPlace(path)], fileFixes: [:]
            ))
        }
        for path in context.data.records.installedCopies.keys.sorted() where !fm.fileExists(atPath: path) && context.unreachable(path) == nil {
            let inLibrary = context.data.fontLibrary.map { path.hasPrefix($0.path + "/") } ?? false
            if syncing && inLibrary { continue }
            let place = inLibrary ? String(localized: "Cicero’s Library") : (context.locations.userFonts.path as NSString).abbreviatingWithTildeInPath
            problems.append(Problem(
                id: "missing.copy.\(path)", kind: .missing, title: (path as NSString).lastPathComponent,
                summary: String(localized: "Copy missing from \(place)."),
                files: [ProblemFile(path: path, version: nil, modified: nil, detail: String(localized: "Copy missing from \(place)"))],
                fixes: [.forgetInstalledCopy(path)], fileFixes: [:]
            ))
        }
        if syncing { return problems }
        for set in context.data.sets {
            for family in set.memberFamilies where context.library.family(family) == nil && !context.library.offlineFamilies.contains(family) {
                problems.append(Problem(
                    id: "missing.set.\(set.id.uuidString).\(family)", kind: .missing, title: family,
                    summary: String(localized: "Listed in “\(set.name)”, now missing."),
                    files: [], fixes: [.removeFromSet(set.id, family: family)], fileFixes: [:]
                ))
            }
        }
        return problems
    }

    // MARK: Unreadable

    private static func unreadable(_ context: inout Context) -> [Problem] {
        context.library.unreadableFiles.map { path in
            var fixes: [ProblemFix] = [.reveal([path])]
            if !ActivationEngine.isProtected(path) { fixes.append(.trash([path])) }
            return Problem(
                id: "unreadable.\(path)", kind: .unreadable, title: (path as NSString).lastPathComponent,
                summary: context.detail(of: path) + ".",
                files: [ProblemFile(path: path, version: nil, modified: Context.modified(path), detail: context.detail(of: path))],
                fixes: fixes, fileFixes: [:],
                trashable: ActivationEngine.isProtected(path) ? [] : [path]
            )
        }
    }

    // MARK: External

    private static func external(_ context: inout Context) -> [Problem] {
        let fontLibrary = context.data.fontLibrary.map { $0.path + "/" }
        return context.data.records.inPlace.sorted().compactMap { path in
            guard !(fontLibrary.map(path.hasPrefix) ?? false), !FileManager.default.fileExists(atPath: path), let place = context.unreachable(path) else { return nil }
            return Problem(
                id: "external.\(path)", kind: .external, title: (path as NSString).lastPathComponent,
                summary: "\(place).",
                files: [ProblemFile(path: path, version: nil, modified: nil, detail: String(localized: "Currently unavailable"))],
                fixes: [.forgetInPlace(path)], fileFixes: [:]
            )
        }
    }
}

private final class IdenticalCopyCache: @unchecked Sendable {
    private struct Stamp: Hashable {
        var path: String
        var device: Int32
        var inode: UInt64
        var size: Int64
        var flags: UInt32
        var mtimeSec: Int
        var mtimeNsec: Int
        var ctimeSec: Int
        var ctimeNsec: Int
    }

    private struct Key: Hashable {
        var a: Stamp
        var b: Stamp
    }

    private static let store = Mutex<[Key: Bool]>([:])
    private var used = Set<Key>()

    func isIdenticalCopy(_ path: String, of original: String) -> Bool {
        guard let key = Self.key(path, original) else {
            return ActivationEngine.isIdenticalCopy(path, of: original)
        }
        used.insert(key)
        if let hit = Self.store.withLock({ $0[key] }) { return hit }
        let equal = ActivationEngine.isIdenticalCopy(path, of: original)
        Self.store.withLock { $0[key] = equal }
        return equal
    }

    func prune() {
        let kept = used
        Self.store.withLock { store in
            store = store.filter { kept.contains($0.key) }
        }
    }

    private static func key(_ a: String, _ b: String) -> Key? {
        guard let sa = stamp(a), let sb = stamp(b) else { return nil }
        return a <= b ? Key(a: sa, b: sb) : Key(a: sb, b: sa)
    }

    private static func stamp(_ path: String) -> Stamp? {
        var info = stat()
        guard stat(path, &info) == 0 else { return nil }
        return Stamp(
            path: path, device: info.st_dev, inode: info.st_ino, size: info.st_size, flags: info.st_flags,
            mtimeSec: info.st_mtimespec.tv_sec, mtimeNsec: info.st_mtimespec.tv_nsec,
            ctimeSec: info.st_ctimespec.tv_sec, ctimeNsec: info.st_ctimespec.tv_nsec
        )
    }
}

struct SpareCopies: Sendable {
    struct FileID: Hashable {
        var device: Int32
        var inode: UInt64
    }

    private var faces: [String: Set<FaceKey>] = [:]
    private var files: [FaceKey: [String]] = [:]
    private let unreadable: Set<String>
    private var faceCounts: [String: Int] = [:]
    private var fileIDs: [String: FileID?] = [:]

    var shared: String?
    var previewOnline = false

    init(_ library: Library, countingAdobeFonts: Bool = false, shared: String? = nil) {
        self.shared = shared
        unreadable = Set(library.unreadableFiles)
        for family in library.families {
            for face in family.faces {
                let key = FaceKey(face.face)
                // A copy from Adobe Fonts is Creative Cloud's to take away whenever it likes, and one only Adobe apps load no other app has: it leaves no file of the user's spare.
                let paths = ([face.face.path] + face.otherCopies).filter { countingAdobeFonts || !ActiveSource.isAdobeFonts($0) }
                files[key] = paths
                for path in paths { faces[path, default: []].insert(key) }
            }
        }
    }

    mutating func areSpare(_ paths: Set<String>) -> Bool {
        var removed = Set<FileID>()
        for path in paths {
            if let id = fileID(of: path) { removed.insert(id) }
        }
        for path in paths {
            guard let known = faces[path], !known.isEmpty else {
                // A file nothing could read, and still can't, holds nothing to lose. One the library knows nothing else about holds something unknown.
                if unreadable.contains(path) && faceCount(of: path) == 0 { continue }
                return false
            }
            // More faces in the file than the library lists: one of them may be nowhere else.
            guard let count = faceCount(of: path), count > 0, count <= known.count else { return false }
            for key in known where !hasCopy(of: key, outside: paths, removed: removed) { return false }
        }
        return true
    }

    mutating func takeIfSpare(_ path: String, removed: inout Set<String>, removedIDs: inout Set<FileID>) -> Bool {
        guard !removed.contains(path) else { return false }
        let known = faces[path]
        if let known, !known.isEmpty {
            guard let count = faceCount(of: path), count > 0, count <= known.count else { return false }
        } else {
            guard unreadable.contains(path) && faceCount(of: path) == 0 else { return false }
            removed.insert(path)
            if let id = fileID(of: path) { removedIDs.insert(id) }
            return true
        }
        let id = fileID(of: path)
        var nextRemoved = removed
        nextRemoved.insert(path)
        var nextIDs = removedIDs
        let isNewID = id.map { nextIDs.insert($0).inserted } ?? false
        for key in known! where !hasCopy(of: key, outside: nextRemoved, removed: nextIDs) { return false }
        if isNewID, let id {
            for other in removed {
                guard let otherKeys = faces[other] else { continue }
                for key in otherKeys where (files[key] ?? []).contains(where: { fileID(of: $0) == id }) {
                    guard hasCopy(of: key, outside: nextRemoved, removed: nextIDs) else { return false }
                }
            }
        }
        removed = nextRemoved
        removedIDs = nextIDs
        return true
    }

    private mutating func hasCopy(of key: FaceKey, outside paths: Set<String>, removed: Set<FileID>) -> Bool {
        let prefix = shared.map { $0 + "/" }
        let needsShared = prefix.map { root in (files[key] ?? []).contains { paths.contains($0) && $0.hasPrefix(root) } } ?? false
        for other in files[key] ?? [] where !paths.contains(other) {
            if needsShared, let prefix, !other.hasPrefix(prefix) { continue }
            // The other copy must still be there, and be another file rather than the same one by another path.
            if previewOnline && needsShared || !Reachability.isOnlineOnly(other), let id = fileID(of: other), !removed.contains(id) { return true }
        }
        return false
    }

    private mutating func faceCount(of path: String) -> Int? {
        if let count = faceCounts[path] { return count }
        // Reading a file the cloud service took off the Mac finds no faces in it, which says nothing of what it holds.
        if Reachability.isOnlineOnly(path) {
            guard previewOnline, let shared, path.hasPrefix(shared + "/") else { return nil }
            return faces[path]?.count
        }
        let count = Set(FontFileReader.faces(atPath: path).map(FaceKey.init)).count
        faceCounts[path] = count
        return count
    }

    private mutating func fileID(of path: String) -> FileID? {
        if let index = fileIDs.index(forKey: path) { return fileIDs.values[index] }
        var info = stat()
        let id = stat(path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG ? FileID(device: info.st_dev, inode: info.st_ino) : nil
        fileIDs.updateValue(id, forKey: path)
        return id
    }
}
