import Foundation
import MachO
import Synchronization

public struct Locations: Sendable {
    public var support: URL
    public var caches: URL
    public var userFonts: URL
    public var allUsersFonts: URL
    public var systemFonts: [URL]
    public var adobeFontsInAdobeApps: URL?
    public var adobeFontsList: URL?
    public var defaultFontLibrary: URL
    // In the home folder, not in Application Support, which apps that remove an app delete with it, fonts and all.
    public var inactiveFolder: URL

    public var formerDefaultFontLibrary: URL {
        defaultFontLibrary.deletingLastPathComponent().appendingPathComponent("Font Library", isDirectory: true)
    }

    public init(support: URL, caches: URL, userFonts: URL, allUsersFonts: URL, systemFonts: [URL] = [],
                adobeFontsInAdobeApps: URL? = nil, adobeFontsList: URL? = nil, defaultFontLibrary: URL? = nil, inactiveFolder: URL? = nil) {
        self.support = support
        self.caches = caches
        self.userFonts = userFonts
        self.allUsersFonts = allUsersFonts
        self.systemFonts = systemFonts
        self.adobeFontsInAdobeApps = adobeFontsInAdobeApps
        self.adobeFontsList = adobeFontsList
        let defaultFontLibrary = defaultFontLibrary
            ?? userFonts.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Cicero/Library", isDirectory: true)
        self.defaultFontLibrary = defaultFontLibrary
        self.inactiveFolder = inactiveFolder
            ?? defaultFontLibrary.deletingLastPathComponent().appendingPathComponent("Inactive", isDirectory: true)
    }

    public static var standard: Locations {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        return Locations(
            support: fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Cicero", isDirectory: true),
            caches: fm.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Cicero", isDirectory: true),
            userFonts: home.appendingPathComponent("Library/Fonts", isDirectory: true),
            allUsersFonts: URL(fileURLWithPath: "/Library/Fonts", isDirectory: true),
            systemFonts: [URL(fileURLWithPath: "/System/Library/Fonts", isDirectory: true)],
            adobeFontsInAdobeApps: home.appendingPathComponent("Library/Application Support/Adobe/CoreSync/plugins/livetype/.w", isDirectory: true),
            adobeFontsList: home.appendingPathComponent("Library/Application Support/Adobe/CoreSync/plugins/livetype/.c/entitlements.xml")
        )
    }

    public var formerInactiveFolders: [URL] {
        Self.formerInactiveNames.map { support.appendingPathComponent($0, isDirectory: true) }
    }

    private static let formerInactiveNames = ["Inactive", "Deactivated"]

    public var allInactiveFolders: [URL] {
        [inactiveFolder] + formerInactiveFolders
    }

    public var inactiveFolders: [URL] {
        [inactiveFolder] + formerInactiveFolders.filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    public func isInInactiveFolder(_ path: String) -> Bool {
        if path.hasPrefix(inactiveFolder.path + "/") { return true }
        let support = self.support.path + "/"
        return path.hasPrefix(support) && Self.formerInactiveNames.contains { path.hasPrefix(support + $0 + "/") }
    }

    public func inactiveFolderForNewFiles() throws -> URL {
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: inactiveFolder, withIntermediateDirectories: true)
            return inactiveFolder
        } catch {
            let former = formerInactiveFolders[0]
            try fm.createDirectory(at: former, withIntermediateDirectories: true)
            return former
        }
    }
}

struct ScanDigest: Equatable, Sendable {
    var high: UInt64
    var low: UInt64
    var locale: String
}

public struct Library: Sendable {
    public let families: [Family]
    public let unreadableFiles: [String]
    public let namelessFiles: [String]
    public let activePaths: Set<String>
    public let fingerprint: Int
    fileprivate(set) var changedAtLaunch: Set<String> = []
    public internal(set) var unreadShared = Set<String>()
    var missingStyles = [String: Set<String>]()
    var unavailableStyles = [String: Set<String>]()
    var onlineShared = [String: SharedFontStamp]()
    public private(set) var sharedNames = [String: Set<String>]()
    public private(set) var sharedPaths = [String: Set<String>]()
    var sharedStamps: [String: SharedFontStamp] = [:] {
        didSet {
            if sharedStamps.isEmpty && missingOfficeSources.isEmpty && unavailableOfficeSources.isEmpty { sharedNames = [:]; sharedPaths = [:]; missingStyles = [:]; return }
            if !sharedNames.isEmpty, oldValue.keys == sharedStamps.keys { return }
            missingStyles = [:]
            sharedNames = [:]
            sharedPaths = [:]
            for family in families {
                for item in family.faces {
                    for face in [item.face] + item.copies.map(\.face) {
                        guard sharedStamps[face.path] != nil else {
                            if missingOfficeSources.contains(face.path) || unavailableOfficeSources.contains(face.path) {
                                missingStyles[face.path, default: []].insert(SharedActivation.key(face))
                            }
                            continue
                        }
                        let key = SharedActivation.key(face)
                        sharedNames[face.path, default: []].insert(key)
                        sharedPaths[key, default: []].insert(face.path)
                    }
                }
            }
        }
    }
    public func faces(inFiles paths: Set<String>) -> [LibraryFace] {
        families.flatMap(\.faces).flatMap { face in
            (paths.contains(face.face.path) ? [face] : []) + face.copies.filter { paths.contains($0.face.path) }.map(\.libraryFace)
        }
    }

    public func replaced(_ path: String, since previous: Library) -> Bool {
        guard let current = sharedStamps[path], !unreadableFiles.contains(path) else { return false }
        if let old = previous.sharedStamps[path] { return current != old }
        return changedAtLaunch.contains(path)
    }

    public func sharedDigest(_ path: String) -> String? { sharedStamps[path]?.digest.base64EncodedString() }
    public func missingNames(_ path: String) -> Set<String>? { missingStyles[path] }

    public func scannedSharedFile(_ path: String) -> Bool { sharedStamps[path] != nil }

    public var staleOfficeOrigins = Set<String>()
    public var invalidOfficeCopies: Set<String> = []
    public var missingOfficeSources: Set<String> = []
    public var changedOfficeSources: Set<String> = []
    public var movedFiles: [String: String] = [:]
    public var renamedFiles: Set<String> = []
    public var unavailableOfficeSources: Set<String> = []
    public var changedPaths: Set<String>
    public let unavailableFolders: [UUID: FolderAvailability]
    public let onlineOnlyFiles: [UUID: [String]]
    public let offlineFamilies: Set<String>
    public private(set) var offlinePaths: Set<String>
    public let onlineOnlyFamilies: [String: [String]]
    public let neverOnDisk: Set<String>
    public internal(set) var goneFiles: Set<String>
    public let hasFacesOnUntilQuit: Bool

    public func folderTree(for id: UUID) -> FolderTree? {
        cache.folderTree(for: id, families: families, onlineOnlyFiles: onlineOnlyFiles, onlineOnlyFamilies: onlineOnlyFamilies)
    }

    public func hasSubfolders(in folder: WatchedFolder) -> Bool {
        cache.hasSubfolders(in: folder, families: families, onlineOnlyFiles: onlineOnlyFiles)
    }

    var neverRead: Set<String> { offlinePaths.filter { $0.hasSuffix("/") } }

    func isBack(_ old: Library) -> (String) -> Bool {
        let unread = old.neverRead, read = Set(cache.watchedFolders.map { $0.path + "/" })
        return { LibraryScanner.OutOfReach.isUnread($0, unread: unread, read: read) }
    }

    public func hasRead(_ folder: UUID) -> Bool {
        cache.watchedFolders.contains { $0.id == folder }
    }

    public func prepareSearch() {
        _ = cache.search(for: families)
    }

    public func showing(newIn part: Library) -> Library {
        var hasher = Hasher()
        hasher.combine(fingerprint)
        hasher.combine(part.fingerprint)
        var gone: [String?: [Family]] = [:], previous: String?
        for family in families {
            if part.index[family.id] == nil { gone[previous, default: []].append(family) } else { previous = family.id }
        }
        var listed = gone[nil] ?? []
        for family in part.families {
            listed.append(self.family(family.id) ?? family)
            if let after = gone[family.id] { listed += after }
        }
        let shown = Library(families: listed, unreadableFiles: part.unreadableFiles, namelessFiles: part.namelessFiles, activePaths: part.activePaths,
                            fingerprint: hasher.finalize(), unavailableFolders: part.unavailableFolders, onlineOnlyFiles: part.onlineOnlyFiles,
                            offlineFamilies: part.offlineFamilies, offlinePaths: part.offlinePaths, onlineOnlyFamilies: part.onlineOnlyFamilies,
                            neverOnDisk: part.neverOnDisk, goneFiles: part.goneFiles, watchedFolders: part.cache.watchedFolders)
        shown.keepSearch(of: self)
        return shown
    }

    public func hasSameSnapshot(as other: Library) -> Bool {
        cache === other.cache
    }

    public init(families: [Family], unreadableFiles: [String], namelessFiles: [String] = [], activePaths: Set<String>, fingerprint: Int, changedPaths: Set<String> = [],
                unavailableFolders: [UUID: FolderAvailability] = [:], onlineOnlyFiles: [UUID: [String]] = [:], offlineFamilies: Set<String> = [],
                offlinePaths: Set<String> = [], onlineOnlyFamilies: [String: [String]] = [:], neverOnDisk: Set<String> = [], goneFiles: Set<String> = [],
                watchedFolders: [WatchedFolder] = []) {
        self.families = families
        self.unreadableFiles = unreadableFiles
        self.namelessFiles = namelessFiles
        self.activePaths = activePaths
        self.fingerprint = fingerprint
        self.changedPaths = changedPaths
        self.unavailableFolders = unavailableFolders
        self.onlineOnlyFiles = onlineOnlyFiles
        self.offlineFamilies = offlineFamilies
        self.offlinePaths = offlinePaths
        self.onlineOnlyFamilies = onlineOnlyFamilies
        self.neverOnDisk = neverOnDisk
        self.goneFiles = goneFiles
        self.cache = LazyCache(watchedFolders: watchedFolders.filter(FolderTree.isTreeFolder))
        var index: [String: Int] = [:]
        index.reserveCapacity(families.count)
        var onUntilQuit = false
        for (position, family) in families.enumerated() {
            index[family.id] = position
            if !onUntilQuit { onUntilQuit = family.faces.contains { $0.state == .active(.temporary(.untilQuit)) } }
        }
        self.index = index
        hasFacesOnUntilQuit = onUntilQuit
    }

    public static let empty = Library(families: [], unreadableFiles: [], activePaths: [], fingerprint: 0)

    private let index: [String: Int]
    private var cache: LazyCache

    struct SearchFields: Sendable {
        var names: String
        var others: String
        var terms: [String]
    }

    private final class LazyCache: Sendable {
        struct State: Sendable {
            var trees: [UUID: FolderTree?] = [:]
            var hasSubfolders: [UUID: Bool] = [:]
            var search: [SearchFields]?
        }

        let watchedFolders: [WatchedFolder]
        let state: Mutex<State>
        private let searchBuildLock = Mutex(())
        private let treeBuildLock = Mutex(())

        init(watchedFolders: [WatchedFolder], search: [SearchFields]? = nil) {
            self.watchedFolders = watchedFolders
            state = Mutex(State(search: search))
        }

        func folderTree(for id: UUID, families: [Family], onlineOnlyFiles: [UUID: [String]], onlineOnlyFamilies: [String: [String]]) -> FolderTree? {
            if let cached = state.withLock({ $0.trees[id] }) { return cached }
            guard let folder = watchedFolders.first(where: { $0.id == id }) else { return nil }
            return treeBuildLock.withLock { _ in
                if let cached = state.withLock({ $0.trees[id] }) { return cached }
                let tree = FolderTree.build(in: folder, families: families, onlineOnlyFiles: onlineOnlyFiles[id] ?? [], onlineOnlyFamilies: onlineOnlyFamilies)
                state.withLock {
                    $0.trees[id] = .some(tree)
                    $0.hasSubfolders[id] = tree != nil
                }
                return tree
            }
        }

        func hasSubfolders(in folder: WatchedFolder, families: [Family], onlineOnlyFiles: [UUID: [String]]) -> Bool {
            if let cached = state.withLock({ $0.hasSubfolders[folder.id] }) { return cached }
            let has = FolderTree.hasSubfolders(in: folder, families: families, onlineOnlyFiles: onlineOnlyFiles)
            state.withLock { $0.hasSubfolders[folder.id] = has }
            return has
        }

        func search(for families: [Family]) -> [SearchFields] {
            if let existing = state.withLock({ $0.search }) { return existing }
            return searchBuildLock.withLock { _ in
                if let existing = state.withLock({ $0.search }) { return existing }
                let built = families.concurrentMap(Library.searchFields)
                state.withLock { $0.search = built }
                return built
            }
        }
    }

    func keepFolderTrees(of old: Library) {
        func files(_ face: LibraryFace) -> Set<String> { Set([face.face.path] + face.copies.map(\.face.path)) }
        guard cache.watchedFolders.elementsEqual(old.cache.watchedFolders, by: { $0.id == $1.id && $0.path == $1.path }),
              onlineOnlyFiles == old.onlineOnlyFiles, onlineOnlyFamilies == old.onlineOnlyFamilies,
              families.elementsEqual(old.families, by: { a, b in
                  a.isIdentical(to: b) || a.id == b.id && a.folderIDs == b.folderIDs
                      && a.faces.elementsEqual(b.faces) { $0.folderIDs == $1.folderIDs && files($0) == files($1) }
              }) else { return }
        let (trees, hasSubfolders) = old.cache.state.withLock { ($0.trees, $0.hasSubfolders) }
        cache.state.withLock {
            $0.trees = trees
            $0.hasSubfolders = hasSubfolders
        }
    }

    func keepSearch(of old: Library) {
        guard let known = old.cache.state.withLock({ $0.search }) else { return }
        let kept = families.concurrentMap { family in
            guard let position = old.index[family.id], old.families[position].isIdentical(to: family) else { return Self.searchFields(of: family) }
            return known[position]
        }
        cache.state.withLock { $0.search = kept }
    }

    private static func searchFields(of family: Family) -> SearchFields {
        var names = [family.id], others = [family.manufacturer ?? ""]
        if family.name != family.id { names.append(family.name) }
        var styles = Set<String>(), credits = Set<String>()
        for face in family.faces.map(\.face) {
            if styles.insert(face.styleName).inserted { names.append(face.styleName) }
            others.append(face.postScriptName)
            for word in [face.designer, face.vendorID].compactMap({ $0 }) where credits.insert(word).inserted { others.append(word) }
        }
        return SearchFields(names: names.joined(separator: "\n").lowercased(), others: others.joined(separator: "\n").lowercased(),
                            terms: family.searchTerms)
    }

    public func family(_ id: String) -> Family? {
        index[id].map { families[$0] }
    }

    public func position(of id: String) -> Int? { index[id] }

    public func onlineOnlyPaths(ofMembers families: Set<String>, styles: [String: Set<String>] = [:]) -> [String: [String]] {
        onlineOnlyFamilies.filter { key, _ in
            guard families.contains(key) else { return false }
            guard let wanted = styles[key], let family = family(key) else { return true }
            return !wanted.isSubset(of: family.faces.map(\.face.postScriptName))
        }
    }

    public func withWatchedFolders(_ folders: [WatchedFolder]) -> Library {
        let watched = folders.filter(FolderTree.isTreeFolder)
        if cache.watchedFolders.elementsEqual(watched, by: { $0.id == $1.id && $0.path == $1.path }) { return self }
        var copy = self
        copy.cache = LazyCache(watchedFolders: watched, search: cache.state.withLock { $0.search })
        return copy
    }

    func markingUnread(_ folders: [WatchedFolder]) -> Library? {
        // Merged by an older version, without saving that: its fonts aren't new, so “Activate Fonts” must not turn them on.
        let unread = FolderPath.apartInAnother(folders).filter { folder in
            unavailableFolders[folder.id] == nil && onlineOnlyFiles[folder.id] == nil && !families.contains { $0.folderIDs.contains(folder.id) }
        }
        guard !unread.isEmpty else { return nil }
        var copy = self
        copy.offlinePaths.formUnion(unread.map { $0.path + "/" })
        return copy
    }

    func resolvedSearchFields() -> [SearchFields] {
        cache.search(for: families)
    }

    func matches(_ family: Family, search query: SearchQuery, fields allFields: [SearchFields], note: String? = nil, texts: [String] = [], terms: [String] = []) -> Bool {
        guard !query.isEmpty, let position = index[family.id] else { return true }
        let fields = allFields[position]
        return query.matches(fields: fields, note: note, texts: texts, terms: terms)
    }
}

public enum ScanProgress: Sendable, Equatable {
    case finding
    case identifying(done: Int, total: Int)
    case updating(done: Int, total: Int)
}

public struct ScanInput: Equatable, Sendable {
    public var folders: [WatchedFolder]
    public var files: [String]
    public var records: ActivationRecords
    public var syncing = false

    public init(folders: [WatchedFolder], files: [String] = [], records: ActivationRecords) {
        self.folders = folders
        self.files = files
        self.records = records
    }
}

public final class LibraryScanner: Sendable {
    private let locations: Locations
    private let registrar: any FontRegistrar
    private let cacheURL: URL
    private let libraryURL: URL
    private var activeURL: URL { locations.support.appendingPathComponent("shared-active.json", isDirectory: false) }
    private var sharedURL: URL { locations.caches.appendingPathComponent("shared.cache", isDirectory: false) }
    private let state = Mutex(State())
    private let saving: DispatchQueue
    private let saves: Bool
    private let lastActive: LastActiveVersions?

    private struct ActiveFiles: Codable {
        var version = 1
        let paths: [String: Int64]
    }

    private struct State {
        var clearedShared = false
        var files: [String: CachedFile] = [:]
        var loaded = false
        var dirty = false
        var ranks: [String: Int] = [:]
        var last: (inputs: Int, library: Library)?
        var lastStamps: [String: FaceStamp] = [:]
        var onInPlace: [String: (stamp: FaceStamp, version: [Int64]?)] = [:]
        var movedInPlace: [String: (path: String, version: [Int64])] = [:]
        var renamedFiles = Set<String>()
        var off: [String: FileID] = [:]
        var gone: [String: (file: FileID?, since: SuspendingClock.Instant)] = [:]
        var shared: [String: SharedFontStamp] = [:]
        var loadedShared = false
        var sharedDirty = false
        var baselineDirty = false
        var sharedBaseline: [String: Int64] = [:]
        var exactStamps: [String: CoverageStamp] = [:]
        var built = false
        var restored: Library?
        var restoredDigest: ScanDigest?
        var onDiskDigest: ScanDigest?
        var onlineBeforeRebuild: (seen: Set<String>, neverOnDisk: Set<String>)?
        var offlineKnown: [String: Set<String>] = [:]
        var changedSinceTaken = Set<String>()
        var readBeforeBuilt = Set<String>()
        var savedFingerprint: Int?
        var onDisk: Library?
        var rereadsAsked = 0
        var rereadsDone = 0
        var lastBuiltScan = 0
        var lastFind: Find?
        var lastFindScan = 0
        var scans = 0
    }

    private struct Find {
        var input: ScanInput
        var found: [String: FoundFile]
        var reach: OutOfReach
        var listed: Bool
        var walks: [WalkKey: Walk] = [:]
    }

    private struct FileID: Hashable {
        let mark: FileMark, size: Int64
    }

    struct WalkKey: Hashable, Sendable {
        var path: String
        var includingHidden: Bool
        var skipping: [String]
    }

    struct Walk: Sendable {
        var files: [(path: String, stamp: FaceStamp, mark: FileMark)] = []
        var onlineOnly: [String] = []
    }

    #if CICERO_MEASURE
    public static let lastScanDetail = Mutex("")
    #endif

    public convenience init(locations: Locations, versionDefaults: UserDefaults? = nil) {
        self.init(locations: locations, registrar: CoreTextRegistrar(), versionDefaults: versionDefaults)
    }

    public init(locations: Locations, registrar: any FontRegistrar, saves: Bool = true, versionDefaults: UserDefaults? = nil) {
        self.locations = locations
        lastActive = versionDefaults.map { LastActiveVersions(defaults: $0) }
        self.saves = saves
        saving = DispatchQueue(label: "com.maximilianinzinger.Cicero.library-save", qos: .utility)
        self.registrar = registrar
        cacheURL = locations.caches.appendingPathComponent("faces.cache", isDirectory: false)
        libraryURL = locations.caches.appendingPathComponent("library.cache", isDirectory: false)
    }

    public var hasSavedLibrary: Bool {
        FileManager.default.fileExists(atPath: libraryURL.path)
    }

    public func knownStamps() -> [String: CoverageStamp] {
        state.withLock { $0.exactStamps }
    }

    public func savedLibrary(records: ActivationRecords, folders: [WatchedFolder] = [], marking: [WatchedFolder]? = nil) -> Library? {
        Signposts.library.withIntervalSignpost("Restore library") {
            guard let data = try? Data(contentsOf: libraryURL, options: .mappedIfSafe) else { return nil }
            let session = ActivationEngine.currentSession()
            let asSaved = Mutex(true)
            let decoded = LibraryCache.decodeFull(data) { state, path, app in
                guard case .active(.temporary) = state else { return state }
                if let record = records.temporary[path], record.scope == .whileAppsRun, record.session == session { return state }
                asSaved.withLock { $0 = false }
                if let app, records.appFolderOrigins[path] == nil { return .appOnly(app) }
                return .inactive
            }
            let saved = decoded?.library.withWatchedFolders(folders), marked = saved?.markingUnread(marking ?? folders), library = marked ?? saved
            let unchanged = asSaved.withLock { $0 } && marked == nil
            let digest = unchanged && decoded?.facesVersion == FaceCache.version ? decoded?.digest : nil
            state.withLock { state in
                state.restored = library
                state.onDisk = unchanged && digest != nil ? library : nil
                state.restoredDigest = digest
                state.onDiskDigest = digest
            }
            return library
        }
    }

    public func savedLibraryAsNow(records: ActivationRecords, folders: [WatchedFolder] = []) -> (library: Library, lastSaved: Date?)? {
        guard let data = try? Data(contentsOf: libraryURL, options: .mappedIfSafe) else { return nil }
        let saved = (try? FileManager.default.attributesOfItem(atPath: libraryURL.path))?[.modificationDate] as? Date
        let linked = linkedFolders(ScanInput(folders: folders, records: records))
        var listed = Set<String>()
        for url in registrar.activeFontURLs() {
            let path = url.path(percentEncoded: false)
            listed.insert(path)
            if let folder = linked.first(where: { path.hasPrefix($0.real) }) {
                listed.insert(folder.chosen + path.dropFirst(folder.real.count))
            }
        }
        let pending = ActivationEngine(locations: locations, registrar: registrar).officeEntries(excluding: records)
        let copies = records.office.merging(pending) { saved, next in next.owns(next.path) ? next : saved }
        for (source, copy) in copies where copy.matchesForScan() {
            if listed.contains(copy.path) || registrar.isActive(URL(fileURLWithPath: copy.path, isDirectory: false)) { listed.insert(source) }
        }
        let activeListed = listed
        let off = Mutex<Set<String>?>(nil)
        let locations = locations
        let registrar = registrar
        let fontsFolders = [locations.userFonts.path + "/", locations.allUsersFonts.path + "/"]
        let systemFolders = locations.systemFonts.map { $0.path + "/" }
        let remembered = lastActive?.remembered
        let library = LibraryCache.decode(data) { _, path, app in
            var active = activeListed.contains(path) || systemFolders.contains { path.hasPrefix($0) }
            if !active, fontsFolders.contains(where: { path.hasPrefix($0) }) {
                let offPaths = off.withLock { current -> Set<String> in
                    if let current { return current }
                    let fetched = registrar.offFontPaths()
                    current = fetched
                    return fetched
                }
                active = !offPaths.contains(path) && registrar.isActive(URL(fileURLWithPath: path, isDirectory: false))
            } else if !active, records.inPlace.contains(path) || records.temporary[path] != nil {
                active = registrar.isActive(URL(fileURLWithPath: path, isDirectory: false))
            }
            let file = FoundFile(stamp: FaceStamp(modified: .distantPast, size: 0), isActive: active, appName: app)
            return Self.faceState(of: path, file: file, locations: locations, records: records)
        } first: { face in
            remembered?.path(for: face) { SharedFontStamp.Attributes($0) }
        }?.withWatchedFolders(folders)
        return library.map { ($0, saved) }
    }

    public func versions(in library: Library, decisions: FontDecisions, records: ActivationRecords, root: String) -> SharedVersions {
        var library = library
        if library.sharedNames.isEmpty, let data = try? Data(contentsOf: sharedURL), let saved = SharedFontStamp.decode(data) {
            let away = library.offlinePaths.union(library.onlineOnlyFiles.values.joined())
            let stamps = saved.filter { !away.contains($0.key) }
            library.unavailableOfficeSources = Set(records.office.keys.filter { stamps[$0] == nil })
            library.sharedStamps = stamps
            for (path, file) in loadCache() where path.hasPrefix(root + "/") && stamps[path] == nil && (away.contains(path) || records.office[path] == nil) {
                for face in file.faces { library.unavailableStyles[SharedActivation.key(face), default: []].insert(path) }
            }
        }
        return SharedVersions(library, decisions: decisions, records: records, previous: .empty, root: root)
    }

    public func flush() {
        saving.sync { saveCacheIfNeeded() }
    }

    @concurrent
    public func scan(_ input: ScanInput, changes: Set<String>? = nil, keepingWalksExcept kept: Set<String>? = nil,
                     progress: @escaping @Sendable (ScanProgress) -> Void,
                     showingParts show: (@Sendable (Library) async -> Void)? = nil) async throws -> Library {
        let signposter = Signposts.library
        let scan = signposter.beginInterval("Scan")
        defer { signposter.endInterval("Scan", scan) }
        #if CICERO_MEASURE
        let measuring = Measurements.begin("scan")
        var detail = changes.map { "\($0.count) changed" } ?? "full"
        defer {
            measuring.end(detail: detail)
            Self.lastScanDetail.withLock { [detail] in $0 = detail }
        }
        #endif
        progress(.finding)
        let (number, last, rereads, rereadAll) = state.withLock { state in
            state.scans += 1
            return (state.scans, state.lastFind, state.rereadsAsked, state.rereadsAsked > state.rereadsDone)
        }
        let finding = signposter.beginInterval("Find")
        let find: Find
        var incremental: Set<String>?
        if let changes, !rereadAll, let last, last.input == input, let refound = refind(last, changes: changes) {
            incremental = changes
            find = refound
        } else {
            let registrar = registrar
            async let active = Self.activeFontURLs(registrar)
            let replaying = changes == nil && kept != nil && !rereadAll && last?.input.folders == input.folders && last?.input.files == input.files ? last?.walks : nil
            var (found, reach, walks, replayed) = try enumerateFolders(input, replaying: replaying, except: kept ?? [])
            // Here, before anything keeps what was found: a canceled walk of a server ends early, without most of its files.
            try Task.checkCancellation()
            #if CICERO_MEASURE
            if kept != nil { detail = "fontd, \(replayed) of \(walks.count) folders replayed" }
            #endif
            let activeURLs = await active
            addActive(activeURLs, to: &found, linked: linkedFolders(input, everything: changes == nil && kept == nil), reach: reach)
            for path in found.keys where ActiveSource.isAdobeFonts(path) { found[path]!.folderIDs.append(WatchedFolder.adobeFontsID) }
            try confirmFontsFolders(&found, listed: !activeURLs.isEmpty)
            confirmRegistered(&found, records: input.records)
            leaveOutWhatWent(input, changes: nil, found: &found, reach: &reach)
            reach.leaveOut(found)
            find = Find(input: input, found: found, reach: reach, listed: !activeURLs.isEmpty, walks: walks)
        }
        state.withLock { state in
            guard number > state.lastFindScan else { return }
            state.lastFind = find
            state.lastFindScan = number
        }
        var (found, reach) = (find.found, find.reach)
        var staleOfficeOrigins = Set<String>()
        var invalidOfficeCopies = Set<String>()
        var missingOfficeSources = Set<String>()
        var changedOfficeSources = Set<String>()
        var unavailableOfficeSources = Set<String>()
        var movedFiles = [String: String](), inodes: [UInt64: [String]]?
        let disks = Set(reach.unread.map { ActivationEngine.disk(of: $0) })
        let chosen = input.folders.filter { $0.inOffice != nil && reach.folders[$0.id] == nil }.map { $0.path + "/" }
        for (source, copy) in input.records.office {
            guard copy.matchesForScan(onRelocated: { staleOfficeOrigins.insert(source) }) else {
                invalidOfficeCopies.insert(source)
                continue
            }
            var info = stat()
            let active = (find.listed ? found[copy.path]?.isActive : nil) ?? registrar.isActive(URL(fileURLWithPath: copy.path, isDirectory: false))
            let failure = lstat(source, &info) == 0 ? 0 : errno
            if failure != 0 {
                if failure == ENOENT, let volume = copy.sourceVolumeUUID, chosen.contains(where: source.hasPrefix) {
                    let files = inodes ?? Dictionary(found.keys.filter { path in input.records.office[path] == nil && chosen.contains(where: path.hasPrefix) }
                        .compactMap { path in SharedFontStamp.Attributes(path).map { ($0.inode, [path]) } }, uniquingKeysWith: +)
                    inodes = files
                    if let new = copy.sourceInode.flatMap({ files[$0] })?.first(where: { OfficeCopy.volumeUUID(for: $0) == volume }), lstat(new, &info) == 0, !copy.isOlder(than: info) {
                        movedFiles[source] = new
                        unavailableOfficeSources.insert(source)
                        if active { found[new]?.isActive = true }
                        found[copy.path] = nil
                        continue
                    }
                }
                if failure == ENOENT {
                    if OutOfReach.mayHold(source, on: disks) { unavailableOfficeSources.insert(source) } else { missingOfficeSources.insert(source) }
                }
            } else if copy.isOlder(than: info) { changedOfficeSources.insert(source) }
            if (found[source] == nil || !FileManager.default.isReadableFile(atPath: source) || Reachability.isOnlineOnly(source)),
               var local = found[copy.path] {
                unavailableOfficeSources.insert(source)
                local.officePath = copy.path
                local.isActive = active
                let folders = input.folders.filter { source.hasPrefix($0.path + "/") }.map(\.id)
                local.folderIDs = folders.isEmpty ? [WatchedFolder.fontLibraryID] : folders
                local.inFontsFolder = false
                found[source] = local
            }
            if active { found[source]?.isActive = true }
            if found[source] != nil { found[copy.path] = nil }
        }
        for (old, new) in movedInPlace(input, found: found, reach: reach, disks: disks) {
            movedFiles[old] = new
            found[new]?.isActive = true
        }
        var unreadShared = Set<String>()
        var onlineShared = [String: SharedFontStamp]()
        var shared: [String: SharedFontStamp] = [:]
        if input.syncing, let root = input.folders.first(where: { $0.id == WatchedFolder.fontLibraryID })?.path {
            let previous = state.withLock { state in
                if !state.loadedShared {
                    state.loadedShared = true
                    if !state.clearedShared, let data = try? Data(contentsOf: sharedURL),
                       let cached = SharedFontStamp.decode(data) {
                        state.shared = cached
                    }
                    if !state.clearedShared, let data = try? Data(contentsOf: activeURL), let baseline = try? JSONDecoder().decode(ActiveFiles.self, from: data), baseline.version == 1 {
                        state.sharedBaseline = baseline.paths
                    }
                    state.clearedShared = false
                }
                return state.shared
            }
            let online = reach.onlineOnlyPaths
            let cached = online.isEmpty ? [:] : loadCache()
            for path in online where path.hasPrefix(root + "/") {
                guard let current = SharedFontStamp.Attributes(path, online: true) else { unreadShared.insert(path); continue }
                if let old = previous[path] {
                    if old.attributes.sameVersion(as: current) { onlineShared[path] = old }
                    if onlineShared[path] == nil || cached[path] == nil { unreadShared.insert(path) }
                } else if cached[path].map({ current.sameVersion(as: $0.stamp) }) != true {
                    unreadShared.insert(path)
                }
            }
            for path in previous.keys where path.hasPrefix(root + "/") && found[path] == nil && reach.isUnread(path) { unreadShared.insert(path) }
            var dirty = false
            let paths = found.keys.filter { $0.hasPrefix(root + "/") && found[$0]?.officePath == nil }
            let changed = incremental
            shared.reserveCapacity(paths.count)
            for start in stride(from: 0, to: paths.count, by: 32) {
                try Task.checkCancellation()
                let batch = Array(paths[start..<min(start + 32, paths.count)])
                let stamp: @Sendable (String) -> SharedFontStamp? = { path in
                    if let changed, !changed.contains(path), let old = previous[path] { return old }
                    return SharedFontStamp(path, previous: previous[path])
                }
                let stamps = batch.contains { previous[$0] == nil } ? batch.concurrentMap(stamp) : batch.map(stamp)
                for (path, stamp) in zip(batch, stamps) {
                    guard let stamp else {
                        unreadShared.insert(path)
                        state.withLock { state in if state.lastFindScan == number { state.lastFind = nil } }
                        continue
                    }
                    if previous[path]?.attributes != stamp.attributes { dirty = true }
                    shared[path] = stamp
                    found[path]?.stamp = FaceStamp(modified: stamp.cacheKey, size: stamp.size)
                    found[path]?.shared = true
                }
            }
            state.withLock { state in
                guard state.lastFindScan == number else { return }
                var retained = shared
                for (path, stamp) in previous where shared[path] == nil && reach.keeps(path) { retained[path] = stamp }
                state.sharedDirty = state.sharedDirty || dirty || previous.count != retained.count
                state.shared = retained
                let active = input.records.inPlace.union(input.records.temporary.keys)
                for path in active where state.sharedBaseline[path] == nil {
                    if let stamp = previous[path] ?? shared[path] {
                        state.sharedBaseline[path] = stamp.cacheKey
                        state.baselineDirty = true
                    }
                }
            }
        } else if state.withLock({ !$0.clearedShared && $0.lastFindScan == number }) {
            clearSharedCache(keepVersions: reach.onlineOnly[WatchedFolder.fontLibraryID]?.isEmpty == false)
        }
        let replacements = state.withLock { state in
            Set(state.sharedBaseline.compactMap { path, previous in
                guard let stamp = shared[path], stamp.cacheKey != previous else { return nil as String? }
                return path
            })
        }
        if input.syncing { saving.async { [self] in saveSharedCache() } }
        signposter.endInterval("Find", finding)
        try Task.checkCancellation()

        func markUnavailable(_ library: inout Library, files: [String: CachedFile]) {
            library.onlineShared = onlineShared
            library.unreadShared = unreadShared
            guard input.syncing, let root = input.folders.first(where: { $0.id == WatchedFolder.fontLibraryID })?.path else { return }
            library.unreadShared.formUnion(library.unreadableFiles.filter { $0.hasPrefix(root + "/") })
            for (path, file) in files where (reach.onlineOnlyPaths.contains(path) || library.unreadShared.contains(path)) && path.hasPrefix(root + "/") {
                for face in file.faces { library.unavailableStyles[SharedActivation.key(face), default: []].insert(path) }
            }
        }

        let remembered = lastActive?.remembered ?? RememberedVersions()
        let digest = Self.scanDigest(found: found, input: input, reach: reach, versions: remembered)
        if !rereadAll, FaceCache.hasCurrentHeader(at: cacheURL, requireNonEmpty: !found.isEmpty) {
            let cached = input.syncing && state.withLock({ $0.last == nil && $0.restoredDigest == digest }) ? loadCache() : [:]
            let reused: Library? = state.withLock { state in
                guard state.last == nil, let restored = state.restored, state.restoredDigest == digest, number > state.lastBuiltScan else { return nil }
                let inputs = Self.inputHash(found: found, records: input.records, reach: reach, syncing: input.syncing, versions: remembered)
                var library = restored.withWatchedFolders(input.folders)
                // library.cache doesn't hold the gone added files, so without this a warm launch restarts their grace each time.
                library.goneFiles = reach.goneFiles
                library.changedAtLaunch = replacements
                library.staleOfficeOrigins = staleOfficeOrigins
                library.invalidOfficeCopies = invalidOfficeCopies
                library.missingOfficeSources = missingOfficeSources
                library.changedOfficeSources = changedOfficeSources
                library.movedFiles = movedFiles
                library.unavailableOfficeSources = unavailableOfficeSources
                library.sharedStamps = shared
                markUnavailable(&library, files: cached)
                state.built = true
                state.lastStamps = found.mapValues(\.stamp)
                state.off = Self.off(found)
                state.exactStamps = Self.coverageStamps(from: found)
                state.lastBuiltScan = number
                state.savedFingerprint = library.fingerprint
                state.last = (inputs, library)
                return library
            }
            if let reused { return reused }
        }

        let known = loadCache()
        let stale = rereadAll ? found : found.filter { known[$0.key]?.stamp != $0.value.stamp }
        var parsed: [String: CachedFile] = [:]
        if !stale.isEmpty {
            let total = stale.count
            let updating = listsAlready(stale)
            let report: @Sendable (Int) -> Void = { done in
                progress(updating ? .updating(done: done, total: total) : .identifying(done: done, total: total))
            }
            report(0)
            let unread = Set(stale.keys.filter { known[$0] == nil })
            let delay: Duration = unread.count == stale.count ? .milliseconds(150) : .milliseconds(500)
            let partial = Find(input: input, found: found, reach: reach, listed: find.listed)
            let showing = rereadAll || unread.isEmpty ? nil : show.map { show in Task { await showParts(of: partial, unread: unread, delay: delay, show: show) } }
            defer { showing?.cancel() }
            let parsing = signposter.beginInterval("Parse", "\(stale.count) files")
            parsed = await parse(stale, progress: report)
            signposter.endInterval("Parse", parsing)
        }
        try Task.checkCancellation()
        var went = false
        if leaveOutWhatWent(input, changes: incremental, found: &found, reach: &reach) {
            went = true
            reach.leaveOut(found)
            parsed = parsed.filter { found[$0.key] != nil }
            state.withLock { state in if state.lastFindScan == number { state.lastFind = nil } }
        }

        let files = updateCache(found: found, parsed: parsed, keeping: reach, scan: number)
        if rereadAll { state.withLock { $0.rereadsDone = max($0.rereadsDone, rereads) } }
        let inputs = Self.inputHash(found: found, records: input.records, reach: reach, syncing: input.syncing, versions: remembered)
        if parsed.isEmpty, let last = state.withLock({ $0.last }), last.inputs == inputs {
            state.withLock { $0.exactStamps = Self.coverageStamps(from: found) }
            var library = last.library
            library.changedAtLaunch = replacements
            library.staleOfficeOrigins = staleOfficeOrigins
            library.invalidOfficeCopies = invalidOfficeCopies
            library.missingOfficeSources = missingOfficeSources
            library.changedOfficeSources = changedOfficeSources
            library.movedFiles = movedFiles
            library.unavailableOfficeSources = unavailableOfficeSources
            library.sharedStamps = shared
            library.unreadShared = unreadShared.union(last.library.unreadableFiles.filter { path in input.syncing && input.folders.contains { $0.id == WatchedFolder.fontLibraryID && path.hasPrefix($0.path + "/") } })
            return library
        }
        let renamedFiles = renamed(input, found: found, reach: reach)
        let allRead = found.allSatisfy { files[$0.key]?.stamp == $0.value.stamp }
        let finalDigest = !allRead ? nil : went ? Self.scanDigest(found: found, input: input, reach: reach, versions: remembered) : digest
        let (built, offlineKnown) = signposter.withIntervalSignpost("Build") {
            build(found: found, files: files, parsed: Set(parsed.keys), input: input, reach: reach, remembered: remembered)
        }
        let newest = state.withLock { state -> Library? in
            guard number > state.lastBuiltScan else { return nil }
            var changed = Set(state.lastStamps.filter { found[$0.key]?.stamp != $0.value }.keys)
            if let previous = state.last?.library, previous.onlineOnlyFiles != reach.onlineOnly {
                let prior = Set(previous.onlineOnlyFiles.values.joined())
                changed.formUnion(prior.symmetricDifference(reach.onlineOnlyPaths))
            }
            let launch = replacements
            changed.formUnion(launch)
            if state.built {
                for path in found.keys where state.lastStamps[path] == nil && !parsed.keys.contains(path) { changed.insert(path) }
            }
            state.built = true
            state.changedSinceTaken.formUnion(changed)
            changed = state.changedSinceTaken
            state.lastStamps = found.mapValues(\.stamp)
            state.exactStamps = Self.coverageStamps(from: found)
            state.restored = nil
            state.restoredDigest = nil
            state.readBeforeBuilt = []
            state.onlineBeforeRebuild = nil
            state.offlineKnown = offlineKnown
            var library = built
            library.renamedFiles = renamedFiles
            library.changedAtLaunch = launch
            library.changedPaths = changed
            library.staleOfficeOrigins = staleOfficeOrigins
            library.invalidOfficeCopies = invalidOfficeCopies
            library.missingOfficeSources = missingOfficeSources
            library.changedOfficeSources = changedOfficeSources
            library.movedFiles = movedFiles
            library.unavailableOfficeSources = unavailableOfficeSources
            library.sharedStamps = shared
            markUnavailable(&library, files: files)
            state.lastBuiltScan = number
            state.last = (inputs, library)
            return library
        }
        guard let library = newest else { return built }
        saving.async { [self] in
            signposter.withIntervalSignpost("Save cache") {
                saveCacheIfNeeded()
                saveLibraryIfNeeded(library, digest: finalDigest, scan: number, rereads: rereads)
            }
        }
        return library
    }

    private func showParts(of find: Find, unread: Set<String>, delay: Duration, show: @Sendable (Library) async -> Void) async {
        let start = ContinuousClock.now
        try? await Task.sleep(for: delay)
        guard !Task.isCancelled, unread.isDisjoint(with: listedPaths()) else { return }
        while !Task.isCancelled {
            let files = state.withLock { $0.files }
            guard unread.contains(where: { files[$0] != nil }) else {
                try? await Task.sleep(for: delay)
                continue
            }
            let building = ContinuousClock.now
            let (library, _) = build(found: find.found, files: files, parsed: [], input: find.input, reach: find.reach, remembered: lastActive?.remembered ?? RememberedVersions())
            guard !Task.isCancelled else { return }
            await show(library)
            let now = ContinuousClock.now
            try? await Task.sleep(for: min(max(.milliseconds(500), now - start), max(.seconds(10), (now - building) * 10)))
        }
    }

    private func refind(_ last: Find, changes: Set<String>) -> Find? {
        guard changes.count <= 200, last.reach.unread.isEmpty else { return nil }
        let input = last.input
        var found = last.found
        for path in changes where FontFormat.isFontFile(path) {
            if last.reach.onlineOnlyPaths.contains(path) {
                guard input.syncing, last.reach.onlineOnly[WatchedFolder.fontLibraryID]?.contains(path) == true,
                      Self.fileStamp(ofPath: path) != nil else { return nil }
            }
            if input.records.appFolderOrigins[path] != nil || last.reach.disconnectedFiles.contains(path) {
                return nil
            }
            func isIn(_ folder: URL) -> Bool { path.hasPrefix(folder.path + "/") }
            if locations.systemFonts.contains(where: isIn) || locations.isInInactiveFolder(path) { return nil }
            let fontsFolder = [locations.userFonts, locations.allUsersFonts].first(where: isIn)
            let fontLibraryPath = input.folders.first(where: { $0.id == WatchedFolder.fontLibraryID })?.path
            let inFontLibrary = fontLibraryPath.map { path.hasPrefix($0 + "/") } ?? false
            let folders = input.folders.filter { path.hasPrefix($0.path + "/") && (!inFontLibrary || $0.id == WatchedFolder.fontLibraryID) }
            // Reached through a link inside another location, whose own scan doesn't follow it.
            if folders.count > 1, folders.contains(where: { !FolderPath.leadsInside(path, $0.path) }) { return nil }
            let adobe = locations.adobeFontsInAdobeApps.flatMap { isIn($0) ? $0 : nil }
            let added = input.files.contains(path)
            guard fontsFolder != nil || !folders.isEmpty || adobe != nil || added else { return nil }
            if folders.contains(where: { last.reach.folders[$0.id] != nil }) { return nil }

            var info = stat()
            guard lstat(path, &info) == 0 else {
                guard Reachability.isGone(path) else { return nil }
                found[path] = nil
                continue
            }
            guard info.st_mode & S_IFMT != S_IFLNK else { return nil }
            guard let stamp = Self.fileStamp(ofPath: path) else {
                guard info.st_mode & S_IFMT != S_IFREG else { return nil }
                found[path] = nil
                continue
            }
            let previous = found[path]
            var file = FoundFile(stamp: stamp.face, mark: stamp.mark, isActive: false)
            var listed = added
            if let fontsFolder, Self.isListed(path, in: fontsFolder, includingHidden: false) {
                file.inFontsFolder = true
                listed = true
            }
            for folder in folders where Self.isListed(path, in: folder.url, includingHidden: false) {
                if Reachability.isOnlineOnly(path) { return nil }
                file.folderIDs.append(folder.id)
                if file.appName == nil { file.appName = folder.appName }
                listed = true
            }
            if let adobe, Self.isListed(path, in: adobe, includingHidden: true) {
                file.appName = "Adobe"
                listed = true
            }
            if added {
                if Reachability.isOnlineOnly(path) { return nil }
                file.folderIDs.append(WatchedFolder.addedFilesID)
            }
            guard listed else {
                if previous?.isActive == true { return nil }
                found[path] = nil
                continue
            }
            file.isActive = previous?.isActive ?? file.inFontsFolder
            if !file.isActive, file.inFontsFolder || input.records.inPlace.contains(path) || input.records.temporary[path] != nil {
                file.isActive = (file.inFontsFolder && !last.listed) || registrar.isActive(URL(fileURLWithPath: path, isDirectory: false))
            }
            if ActiveSource.isAdobeFonts(path) { file.folderIDs.append(WatchedFolder.adobeFontsID) }
            found[path] = file
        }
        var reach = last.reach
        reach.leaveOut(found)
        reach.goneFiles = reach.goneFiles.filter { found[$0] == nil }
        let walks = last.walks.filter { key, _ in !Self.holds(key.path, any: changes) }
        return Find(input: input, found: found, reach: reach, listed: last.listed, walks: walks)
    }

    static func isListed(_ path: String, in folder: URL, includingHidden: Bool) -> Bool {
        let components = path.dropFirst(folder.path.count + 1).split(separator: "/")
        if !includingHidden, components.contains(where: { $0.hasPrefix(".") }) { return false }
        var url = folder
        for component in components.dropLast() {
            url.appendPathComponent(String(component), isDirectory: true)
            if !includingHidden, isHiddenFlagged(url.path) { return false }
            if (try? url.resourceValues(forKeys: [.isPackageKey]))?.isPackage == true { return false }
        }
        if !includingHidden, isHiddenFlagged(path) { return false }
        return true
    }

    private static func isHiddenFlagged(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0 && info.st_flags & UInt32(UF_HIDDEN) != 0
    }

    public func acceptedSharedFiles(_ library: Library, active: Set<String>, pending: Set<String> = []) {
        state.withLock { state in
            var baseline = state.sharedBaseline.filter { active.contains($0.key) }
            for path in active where !pending.contains(path) {
                if let stamp = library.sharedStamps[path] { baseline[path] = stamp.cacheKey }
            }
            if baseline != state.sharedBaseline {
                state.sharedBaseline = baseline
                state.baselineDirty = true
            }
        }
        saving.async { [self] in saveSharedCache() }
    }

    public func tookChanges(_ paths: Set<String>) {
        guard !paths.isEmpty else { return }
        state.withLock { $0.changedSinceTaken.subtract(paths) }
    }

    @concurrent public func forgetGone(_ paths: [String]) async {
        let gone = paths.filter(ActivationEngine.isAbsent)
        state.withLock { state in for path in gone { state.off[path] = nil } }
    }

    @concurrent public func takeMoved(_ paths: [String]) async -> [String: String] {
        let moved = state.withLock { state in
            paths.compactMap { path in
                guard let new = state.movedInPlace.removeValue(forKey: path) else { return nil as (String, (path: String, version: [Int64]))? }
                state.onInPlace[new.path] = state.onInPlace[path]
                return (path, new)
            }
        }
        return Dictionary(uniqueKeysWithValues: moved.filter { old, new in
            ActivationEngine.isAbsent(old) && SharedFontStamp.Attributes(new.path)?.version == new.version
        }.map { ($0, $1.path) })
    }

    private func clearSharedCache(keepVersions: Bool = false) {
        state.withLock {
            $0.loadedShared = false
            $0.clearedShared = !keepVersions
            $0.sharedBaseline = [:]
            $0.baselineDirty = false
            $0.shared = [:]
            $0.sharedDirty = false
        }
        if saves {
            saving.async { [self] in
                if !keepVersions { try? FileManager.default.removeItem(at: sharedURL) }
                try? FileManager.default.removeItem(at: activeURL)
            }
        }
    }

    public func clearCache() {
        clearSharedCache()
        state.withLock {
            $0.rereadsAsked += 1
            $0.dirty = true
            if let library = $0.restored ?? $0.last?.library {
                $0.onlineBeforeRebuild = (Set(library.onlineOnlyFiles.values.joined()), library.neverOnDisk)
            }
            $0.last = nil
            $0.savedFingerprint = nil
            $0.onDisk = nil
            $0.restoredDigest = nil
            $0.onDiskDigest = nil
        }
    }

    private static func inputHash(found: [String: FoundFile], records: ActivationRecords, reach: OutOfReach, syncing: Bool, versions: RememberedVersions) -> Int {
        var sum: UInt64 = 0
        func add(_ hash: (inout Hasher) -> Void) {
            var hasher = Hasher()
            hash(&hasher)
            sum &+= UInt64(bitPattern: Int64(hasher.finalize()))
        }
        for (path, file) in found {
            add { hasher in
                hasher.combine(path)
                hasher.combine(file.stamp)
                hasher.combine(file.isActive)
                hasher.combine(file.folderIDs)
                hasher.combine(file.appName)
            }
        }
        for entry in versions.entries.values where entry.matches(found[entry.path].flatMap(attributes)) { add { $0.combine(["last on", entry.path]) } }
        for path in records.inPlace { add { $0.combine(path) } }
        for path in reach.unread { add { $0.combine(path) } }
        for (path, origin) in records.appFolderOrigins {
            add { hasher in
                hasher.combine(path)
                hasher.combine(origin)
            }
        }
        for (path, record) in records.temporary {
            add { hasher in
                hasher.combine(path)
                hasher.combine(record.scope)
            }
        }
        add { hasher in
            hasher.combine(syncing)
            hasher.combine(versions.signature)
            hasher.combine(reach.folders)
            hasher.combine(reach.onlineOnly)
            hasher.combine(reach.disconnectedFiles)
            hasher.combine(reach.goneFiles)
        }
        return Int(bitPattern: UInt(sum))
    }

    private struct StableHasher {
        var h1: UInt64 = 0xcbf2_9ce4_8422_2325
        var h2: UInt64 = 0x8422_2325_cbf2_9ce4

        mutating func mix(_ byte: UInt8) {
            h1 = (h1 ^ UInt64(byte)) &* 0x100_0000_01b3
            h2 = (h2 ^ UInt64(byte)) &* 0x9e37_79b9_7f4a_7c15
        }

        mutating func combine(_ value: UInt64) {
            var v = value
            for _ in 0..<8 {
                mix(UInt8(truncatingIfNeeded: v))
                v >>= 8
            }
        }

        mutating func combine(_ value: Int64) { combine(UInt64(bitPattern: value)) }
        mutating func combine(_ value: Bool) { mix(value ? 1 : 0) }

        mutating func combine(_ string: String) {
            combine(UInt64(string.utf8.count))
            for byte in string.utf8 { mix(byte) }
        }

        mutating func combine(_ string: String?) {
            if let string { mix(1); combine(string) } else { mix(0) }
        }

        mutating func combine(_ id: UUID) {
            withUnsafeBytes(of: id.uuid) { bytes in
                for byte in bytes { mix(byte) }
            }
        }

        func finish() -> (UInt64, UInt64) {
            var a = h1 ^ (h1 >> 30)
            a = a &* 0xbf58_476d_1ce4_e5b9
            a = a ^ (a >> 27)
            a = a &* 0x94d0_49bb_1331_11eb
            a = a ^ (a >> 31)
            var b = h2 ^ (h2 >> 30)
            b = b &* 0x94d0_49bb_1331_11eb
            b = b ^ (b >> 27)
            b = b &* 0xbf58_476d_1ce4_e5b9
            b = b ^ (b >> 31)
            return (a, b)
        }
    }

    private static let executableID: String = {
        let header = #dsohandle.loadUnaligned(as: mach_header_64.self)
        guard header.magic == MH_MAGIC_64 else { return "" }
        let start = #dsohandle.advanced(by: MemoryLayout<mach_header_64>.size)
        let end = start.advanced(by: Int(header.sizeofcmds))
        var command = start
        for _ in 0..<header.ncmds {
            guard command.advanced(by: MemoryLayout<load_command>.size) <= end else { return "" }
            let load = command.loadUnaligned(as: load_command.self)
            guard load.cmdsize >= UInt32(MemoryLayout<load_command>.size), command.advanced(by: Int(load.cmdsize)) <= end else { return "" }
            if load.cmd == LC_UUID {
                guard load.cmdsize >= UInt32(MemoryLayout<uuid_command>.size) else { return "" }
                return UUID(uuid: command.loadUnaligned(as: uuid_command.self).uuid).uuidString
            }
            command = command.advanced(by: Int(load.cmdsize))
        }
        return ""
    }()

    private static func scanDigest(found: [String: FoundFile], input: ScanInput, reach: OutOfReach, versions: RememberedVersions) -> ScanDigest {
        var sumHigh: UInt64 = 0
        var sumLow: UInt64 = 0
        func add(_ body: (inout StableHasher) -> Void) {
            var hasher = StableHasher()
            body(&hasher)
            let (h, l) = hasher.finish()
            sumHigh &+= h
            sumLow &+= l
        }
        for (path, file) in found {
            add { h in
                h.mix(1)
                h.combine(path)
                h.combine(file.stamp.modified)
                h.combine(file.stamp.size)
                h.combine(file.isActive)
                h.combine(UInt64(file.folderIDs.count))
                for id in file.folderIDs { h.combine(id) }
                h.combine(file.appName)
            }
        }
        for folder in input.folders {
            add { h in
                h.mix(2)
                h.combine(folder.id)
                h.combine(folder.path)
                h.combine(folder.appName)
            }
        }
        for entry in versions.entries.values where entry.matches(found[entry.path].flatMap(attributes)) {
            add { h in h.mix(12); h.combine(entry.path) }
        }
        for path in input.records.inPlace {
            add { h in h.mix(3); h.combine(path) }
        }
        for (path, origin) in input.records.appFolderOrigins {
            add { h in h.mix(4); h.combine(path); h.combine(origin) }
        }
        for (path, record) in input.records.temporary {
            add { h in h.mix(5); h.combine(path); h.combine(record.scope.rawValue) }
        }
        for (id, availability) in reach.folders {
            add { h in
                h.mix(6)
                h.combine(id)
                switch availability {
                case .notFound: h.mix(0)
                case .noAccess: h.mix(1)
                case .disconnected(let volume): h.mix(2); h.combine(volume)
                }
            }
        }
        for (id, paths) in reach.onlineOnly {
            add { h in
                h.mix(7)
                h.combine(id)
                h.combine(UInt64(paths.count))
                for path in paths { h.combine(path) }
            }
        }
        for path in reach.disconnectedFiles {
            add { h in h.mix(8); h.combine(path) }
        }
        for path in reach.goneFiles {
            add { h in h.mix(9); h.combine(path) }
        }
        for path in reach.unread {
            add { h in h.mix(11); h.combine(path) }
        }
        let buildVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        add { h in
            h.mix(10)
            h.combine(input.syncing)
            h.combine(versions.signature)
            h.combine(buildVersion)
            h.combine(executableID)
            h.combine(UInt64(LocalizedNames.preferredLanguages.count))
            for language in LocalizedNames.preferredLanguages { h.combine(language) }
        }
        return ScanDigest(high: sumHigh, low: sumLow, locale: Locale.current.identifier)
    }

    private static func coverageStamps(from found: [String: FoundFile]) -> [String: CoverageStamp] {
        var stamps: [String: CoverageStamp] = [:]
        stamps.reserveCapacity(found.count)
        for (path, file) in found where file.mark.modified != 0 {
            stamps[path] = CoverageStamp(modified: file.mark.modified, size: file.stamp.size)
        }
        return stamps
    }

    // MARK: Finding

    struct FileMark: Hashable, Sendable {
        var modified = 0.0
        var volume: dev_t = 0
        var inode: UInt64 = 0
        var nanoseconds: Int64 = 0
    }

    struct FoundFile: Sendable {
        var shared = false
        var officePath: String?
        var stamp: FaceStamp
        var mark = FileMark()
        var isActive: Bool
        var folderIDs: [UUID] = []
        var appName: String?
        var inFontsFolder = false
    }

    @concurrent
    private static func activeFontURLs(_ registrar: any FontRegistrar) async -> [URL] {
        registrar.activeFontURLs()
    }

    struct OutOfReach: Sendable {
        var folders: [UUID: FolderAvailability] = [:]
        var folderPaths: [String] = []
        var onlineOnly: [UUID: [String]] = [:]
        var onlineOnlyPaths: Set<String> = []
        var disconnectedFiles: Set<String> = []
        var goneFiles: Set<String> = []

        var unread: Set<String> = [], read: Set<String> = []

        func isUnread(_ path: String) -> Bool {
            Self.isUnread(path, unread: unread, read: read)
        }

        static func isUnread(_ path: String, unread: Set<String>, read: Set<String>) -> Bool {
            guard !unread.isEmpty else { return false }
            var place = path[...]
            while !unread.contains(String(place)) {
                guard !read.contains(String(place)), let slash = place.dropLast().lastIndex(of: "/") else { return false }
                place = place[...slash]
            }
            return true
        }

        static func mayHold(_ path: String, on disks: Set<dev_t?>) -> Bool {
            !disks.isEmpty && (disks.contains(nil) || disks.contains(ActivationEngine.disk(of: ActivationEngine.folderLeft(of: path))))
        }

        func keeps(_ path: String) -> Bool {
            isUnread(path) || onlineOnlyPaths.contains(path) || disconnectedFiles.contains(path) || folderPaths.contains { path.hasPrefix($0) }
        }

        mutating func leaveOut(_ found: [String: FoundFile]) {
            onlineOnly = onlineOnly.compactMapValues { paths in
                let left = paths.filter { found[$0] == nil }
                return left.isEmpty ? nil : left.sorted()
            }
            onlineOnlyPaths = Set(onlineOnly.values.joined())
        }
    }

    @discardableResult
    private func leaveOutWhatWent(_ input: ScanInput, changes: Set<String>?, found: inout [String: FoundFile], reach: inout OutOfReach) -> Bool {
        let unasked = changes.map { changes in
            FolderPath.onServers(input.folders.map(\.path) + input.files).filter { place in !changes.contains { $0 == place || $0.hasPrefix(place + "/") } }
        } ?? []
        var went: [String] = [], unread = Set<String>()
        for folder in input.folders where folder.id != WatchedFolder.adobeAppsID && reach.folders[folder.id] == nil && !unasked.contains(folder.path) {
            guard let availability = FolderAvailability.of(folder.path),
                  folder.id != WatchedFolder.fontLibraryID || availability != .notFound
            else { continue }
            reach.folders[folder.id] = availability
            if availability == .notFound, !Reachability.isGone(folder.path + "/") { unread.insert(folder.path + "/") } else { went.append(folder.path + "/") }
        }
        reach.unread.formUnion(unread)
        reach.folderPaths += went
        if !went.isEmpty || !unread.isEmpty {
            found = found.filter { path, _ in !went.contains(where: path.hasPrefix) && !OutOfReach.isUnread(path, unread: unread, read: reach.read) }
        }
        var disconnected = false
        for path in input.files where found[path] != nil && !unasked.contains(path) && Reachability.disconnectedVolume(of: path) != nil {
            found[path] = nil
            reach.disconnectedFiles.insert(path)
            disconnected = true
        }
        return !went.isEmpty || !unread.isEmpty || disconnected
    }

    private static func holds(_ path: String, any paths: Set<String>) -> Bool {
        guard !paths.isEmpty else { return false }
        let resolved = FolderPath.realPath(path)
        let given = path + "/", resolvedPrefix = resolved + "/"
        return paths.contains { $0 == path || $0 == resolved || $0.hasPrefix(given) || $0.hasPrefix(resolvedPrefix) }
    }

    private func enumerateFolders(_ input: ScanInput, replaying: [WalkKey: Walk]? = nil, except: Set<String> = [])
        throws -> ([String: FoundFile], OutOfReach, [WalkKey: Walk], Int) {
        let excluded = except.isEmpty ? except : Set(except.flatMap { [$0, Self.realPath($0)] })
        var found: [String: FoundFile] = [:]
        let expected = state.withLock { max(4096, $0.lastStamps.count) }
        found.reserveCapacity(expected)
        var reach = OutOfReach()
        var walks: [WalkKey: Walk] = [:]
        var replayed = 0
        func walk(_ folder: URL, includingHidden: Bool = false, skipping: [String] = [], replays: Bool = true, onlineOnly: ((String) -> Void)? = nil,
                  _ body: (String, FaceStamp, FileMark) -> Void) {
            let key = WalkKey(path: folder.path, includingHidden: includingHidden, skipping: skipping)
            // Never replayed on a server: FSEvents doesn't hear of other Macs' changes there.
            if replays, let kept = replaying?[key], Reachability.isOnLocalDisk(folder.path), !Self.holds(folder.path, any: excluded) {
                for file in kept.files { body(file.path, file.stamp, file.mark) }
                if let onlineOnly { kept.onlineOnly.forEach(onlineOnly) }
                walks[key] = kept
                reach.read.insert(folder.path + "/")
                replayed += 1
                return
            }
            var walked = Walk()
            let failed = Self.enumerate(folder, includingHidden: includingHidden, skipping: skipping,
                                        onlineOnly: onlineOnly == nil ? nil : { walked.onlineOnly.append($0) }) { walked.files.append(($0, $1, $2)) }
            reach.read.insert(folder.path + "/")
            if failed.isEmpty { walks[key] = walked } else {
                reach.unread.formUnion(failed)
                walked.files.removeAll { reach.isUnread($0.path) }
                walked.onlineOnly.removeAll(where: reach.isUnread)
            }
            for file in walked.files { body(file.path, file.stamp, file.mark) }
            if let onlineOnly { walked.onlineOnly.forEach(onlineOnly) }
        }
        for folder in [locations.userFonts, locations.allUsersFonts] {
            walk(folder) { path, stamp, mark in
                found[path] = FoundFile(stamp: stamp, mark: mark, isActive: false, inFontsFolder: true)
            }
        }
        // macOS's own fonts are on, whether or not CoreText's list has them. Its hidden ones (".SFNS") have names starting with a dot, which the library leaves out.
        for folder in locations.systemFonts {
            walk(folder) { path, stamp, mark in
                found[path] = FoundFile(stamp: stamp, mark: mark, isActive: true)
            }
        }
        let inactive = locations.inactiveFolders.map { WatchedFolder(id: WatchedFolder.inactiveFolderID, path: $0.path) }
        let inactivePaths = inactive.flatMap { [$0.path + "/", Self.realPath($0.path) + "/"] }
        let fontLibraryPaths = input.folders.filter { $0.id == WatchedFolder.fontLibraryID }.flatMap { [$0.path + "/", Self.realPath($0.path) + "/"] }
        for folder in input.folders + inactive {
            try Task.checkCancellation()
            if folder.id != WatchedFolder.adobeAppsID && folder.id != WatchedFolder.inactiveFolderID,
               let availability = FolderAvailability.of(folder.path) {
                let failed = availability == .notFound && !Reachability.isGone(folder.path + "/")
                if folder.id == WatchedFolder.fontLibraryID && availability == .notFound && !failed { continue }
                reach.folders[folder.id] = availability
                if failed { reach.unread.insert(folder.path + "/") } else { reach.folderPaths.append(folder.path + "/") }
                continue
            }
            let skipped = folder.id == WatchedFolder.inactiveFolderID ? []
                : folder.id == WatchedFolder.fontLibraryID ? inactivePaths : inactivePaths + fontLibraryPaths
            let add = { (path: String, stamp: FaceStamp, mark: FileMark) in
                if found[path] == nil {
                    found[path] = FoundFile(stamp: stamp, mark: mark, isActive: false)
                }
                found[path]!.folderIDs.append(folder.id)
                if found[path]!.appName == nil { found[path]!.appName = folder.appName }
            }
            let onlineOnly = { (path: String) in reach.onlineOnly[folder.id, default: []].append(path) }
            walk(folder.url, skipping: skipped, replays: folder.id != WatchedFolder.inactiveFolderID, onlineOnly: onlineOnly, add)
            if folder.id != WatchedFolder.adobeAppsID, folder.id != WatchedFolder.inactiveFolderID, reach.unread.contains(folder.path + "/") {
                reach.folders[folder.id] = FolderAvailability.of(folder.path) ?? .notFound
            }
        }
        if let folder = locations.adobeFontsInAdobeApps {
            walk(folder, includingHidden: true) { path, stamp, mark in
                if found[path] == nil { found[path] = FoundFile(stamp: stamp, mark: mark, isActive: false) }
                found[path]!.appName = "Adobe"
            }
        }
        for path in input.files where FontFormat.isFontFile(path) {
            try Task.checkCancellation()
            guard let stamp = Self.fileStamp(ofPath: path) else {
                if Reachability.disconnectedVolume(of: path) != nil {
                    reach.disconnectedFiles.insert(path)
                } else if Reachability.isGone(path) {
                    reach.goneFiles.insert(path)
                }
                continue
            }
            if Reachability.isOnlineOnly(path) {
                reach.onlineOnly[WatchedFolder.addedFilesID, default: []].append(path)
                continue
            }
            if found[path] == nil { found[path] = FoundFile(stamp: stamp.face, mark: stamp.mark, isActive: false) }
            found[path]!.folderIDs.append(WatchedFolder.addedFilesID)
        }
        for (path, origin) in input.records.appFolderOrigins where found[path] != nil {
            guard let folder = input.folders.first(where: { $0.appName != nil && origin.hasPrefix($0.path + "/") }) else { continue }
            found[path]!.folderIDs.append(folder.id)
            found[path]!.appName = folder.appName
        }
        reach.onlineOnlyPaths = Set(reach.onlineOnly.values.joined())
        return (found, reach, walks, replayed)
    }

    private func addActive(_ urls: [URL], to found: inout [String: FoundFile], linked: [(real: String, chosen: String)], reach: OutOfReach) {
        for url in urls {
            var path = url.path(percentEncoded: false)
            if reach.onlineOnlyPaths.contains(path) { continue }
            if found[path] == nil, let folder = linked.first(where: { path.hasPrefix($0.real) }) {
                let chosen = folder.chosen + path.dropFirst(folder.real.count)
                if reach.onlineOnlyPaths.contains(chosen) || found[chosen] == nil && reach.isUnread(chosen) { continue }
                if found[chosen] != nil { path = chosen }
            }
            if found[path] != nil {
                found[path]!.isActive = true
            } else if FontFormat.isFontFile(path), !reach.isUnread(path), let stamp = Self.fileStamp(ofPath: path) {
                found[path] = FoundFile(stamp: stamp.face, mark: stamp.mark, isActive: true)
            }
        }
    }

    private func linkedFolders(_ input: ScanInput, everything: Bool = false) -> [(real: String, chosen: String)] {
        // fontd names the files it has active by their paths with every symlink resolved.
        let folders = Set([locations.userFonts.path, locations.allUsersFonts.path] + input.folders.map(\.path)
            + input.files.map { ($0 as NSString).deletingLastPathComponent })
        FolderPath.learn(folders.union(FolderPath.onServers(input.files, unknown: !everything)))
        return folders.flatMap { folder in
            Self.linkedPaths(folder).map { ($0 + "/", folder + "/") }
        }.sorted { $0.real.count > $1.real.count }
    }

    private func confirmFontsFolders(_ found: inout [String: FoundFile], listed: Bool) throws {
        // CoreText's list of active files leaves out files whose fonts have hidden names, so those missing from it are asked about.
        let unconfirmed = found.filter { $0.value.inFontsFolder && !$0.value.isActive }.keys
        guard listed else {
            for path in unconfirmed { found[path]!.isActive = true }
            return
        }
        let off = unconfirmed.isEmpty ? [] : registrar.offFontPaths()
        for path in unconfirmed where !off.contains(path) {
            try Task.checkCancellation()
            found[path]!.isActive = registrar.isActive(URL(fileURLWithPath: path, isDirectory: false))
        }
    }

    private func movedInPlace(_ input: ScanInput, found: [String: FoundFile], reach: OutOfReach, disks: Set<dev_t?>) -> [String: String] {
        let records = input.records, (before, stamps, earlier) = state.withLock { ($0.onInPlace, $0.lastStamps, $0.movedInPlace) }
        lazy var places = Set(input.folders.filter {
            !WatchedFolder.builtInIDs.contains($0.id) && $0.appName == nil && $0.apps.isEmpty && reach.folders[$0.id] == nil && Reachability.isOnLocalDisk($0.path)
        }.map(\.id))
        func isPlain(_ file: FoundFile) -> Bool {
            !file.inFontsFolder && file.appName == nil && !file.folderIDs.isEmpty && places.isSuperset(of: file.folderIDs)
        }
        var on: [String: (stamp: FaceStamp, version: [Int64]?)] = [:]
        for path in records.inPlace where records.office[path] == nil {
            guard let file = found[path], file.isActive else { continue }
            if let known = before[path], known.stamp == file.stamp { on[path] = known }
            else { on[path] = (file.stamp, isPlain(file) ? SharedFontStamp.Attributes(path)?.version : nil) }
        }
        var moved = earlier.filter { found[$0.key] == nil && found[$0.value.path] != nil && records.inPlace.contains($0.key) && !records.inPlace.contains($0.value.path) }
        let gone = Dictionary(before.filter { path, known in
            found[path] == nil && records.inPlace.contains(path) && records.office[path] == nil && ActivationEngine.isAbsent(path)
                && ActivationEngine.disk(of: ActivationEngine.folderLeft(of: path)).map { Int64($0) } == known.version?.first
        }.map { ($0.value.version, $0.key) }, uniquingKeysWith: { first, _ in first })
        for (path, file) in gone.isEmpty ? [:] : found where stamps[path] == nil && isPlain(file) && !records.inPlace.contains(path)
            && records.temporary[path] == nil && records.unsettled[path] == nil {
            if let version = SharedFontStamp.Attributes(path)?.version, let old = gone[version] { moved[old] = (path, version) }
        }
        for path in moved.keys { on[path] = before[path] }
        for (path, known) in before where on[path] == nil && records.inPlace.contains(path) && OutOfReach.mayHold(path, on: disks) { on[path] = known }
        state.withLock { [on, moved] in ($0.onInPlace, $0.movedInPlace) = (on, moved) }
        return moved.mapValues(\.path)
    }

    private static func off(_ found: [String: FoundFile]) -> [String: FileID] {
        found.filter { !$0.value.isActive && $0.value.mark.inode != 0 }.mapValues { FileID(mark: $0.mark, size: $0.stamp.size) }
    }

    private func renamed(_ input: ScanInput, found: [String: FoundFile], reach: OutOfReach) -> Set<String> {
        let (stamps, before, earlier, went) = state.withLock { ($0.lastStamps, $0.off, $0.renamedFiles, $0.gone) }
        let off = Self.off(found), new = stamps.isEmpty ? [:] : off.filter { stamps[$0.key] == nil }, files = Set(new.values)
        let folders = input.folders.map { $0.path + "/" }, now = SuspendingClock.now
        var gone = went.filter { now - $0.value.since < .seconds(3) }
        for (path, file) in before where off[path] != file || files.contains(file) && ActivationEngine.isAbsent(path) {
            if found[path]?.isActive != true, !reach.keeps(path) || files.contains(file) && reach.isUnread(path) && !ActivationEngine.exists(path),
               folders.contains(where: path.hasPrefix) { gone[path] = (file, now) }
        }
        let names = Dictionary(gone.compactMap { path, went in went.file.map { ($0, path) } }, uniquingKeysWith: { first, _ in first })
        var renamed = earlier.filter { found[$0] != nil }
        for (path, file) in new {
            if gone[path] != nil { renamed.insert(path) }
            else if let old = names[file], gone[old]?.file != nil { renamed.insert(path); gone[old]?.file = nil }
        }
        let kept = off.merging(before.filter { found[$0.key] == nil && reach.isUnread($0.key) }) { now, _ in now }
        state.withLock { [renamed, gone] in ($0.off, $0.renamedFiles, $0.gone) = (kept, renamed, gone) }
        return renamed
    }

    private func confirmRegistered(_ found: inout [String: FoundFile], records: ActivationRecords) {
        // CoreText's list hides some fonts though they're on, as copies of the macOS fonts it hides (Iowan Old Style, Times).
        for path in records.inPlace.union(records.temporary.keys) where found[path]?.isActive == false {
            found[path]!.isActive = registrar.isActive(URL(fileURLWithPath: path, isDirectory: false))
        }
    }

    private static func isFailure(_ code: Int32, at path: String) -> Bool {
        code != EACCES && code != EPERM && code != ENOTDIR && !Reachability.isGone(path)
    }

    private static func enumerate(_ folder: URL, includingHidden: Bool = false, skipping: [String] = [], onlineOnly: ((String) -> Void)? = nil,
                                  _ body: (String, FaceStamp, FileMark) -> Void) -> Set<String> {
        let chosen = folder.path + "/"
        let resolved = realPath(folder.path) + "/"
        let checkOnline = onlineOnly != nil, sameRoot = resolved == chosen
        var rootSubdirs: [(resolved: String, chosen: String)] = []
        var rootFiles: [(String, FaceStamp, FileMark)] = []
        var rootOnline: [String] = []
        var failed = Set<String>()
        let slots = Reachability.isOnLocalDisk(folder.path) ? nil : serverSlots(of: resolved)
        let supported: Bool? = withSlot(slots) {
            Reachability.listing {
                var buffer = [UInt8](repeating: 0, count: 65_536)
                return scanDirectoryBulk(
                    dirPath: resolved, chosenDirPath: chosen, sameRoot: sameRoot,
                    includingHidden: includingHidden, skipping: skipping, checkOnlineOnly: checkOnline,
                    buffer: &buffer, subdirs: &rootSubdirs, files: &rootFiles, onlineOnly: &rootOnline, failed: &failed
                )
            }
        }
        guard let supported else { return failed }
        guard supported else {
            withSlot(slots) {
                enumerateWithFileManager(chosen: chosen, resolved: resolved, includingHidden: includingHidden,
                                         skipping: skipping, onlineOnly: onlineOnly, failed: &failed, body)
            }
            return failed
        }
        for file in rootFiles { body(file.0, file.1, file.2) }
        if let onlineOnly { for path in rootOnline { onlineOnly(path) } }
        guard !rootSubdirs.isEmpty else { return failed }
        if let slots {
            var walked = walkServer(rootSubdirs, slots) { next, buffer in
                var folder = ServerFolder()
                folder.isSupported = scanDirectoryBulk(
                    dirPath: next.resolved, chosenDirPath: next.chosen, sameRoot: sameRoot,
                    includingHidden: includingHidden, skipping: skipping, checkOnlineOnly: checkOnline,
                    buffer: &buffer, subdirs: &folder.subdirs, files: &folder.files, onlineOnly: &folder.onlineOnly, failed: &folder.failed
                )
                return folder
            }
            // In the same order each time: two libraries whose online-only files come in another order count as different.
            var stack = rootSubdirs, fallback: [(resolved: String, chosen: String)] = [], online: [String] = []
            while let next = stack.popLast() {
                guard let folder = walked.removeValue(forKey: Array(next.resolved.utf8)) else { continue }
                if !folder.isSupported { fallback.append(next) }
                for file in folder.files { body(file.0, file.1, file.2) }
                online += folder.onlineOnly
                failed.formUnion(folder.failed)
                stack += folder.subdirs
            }
            if let onlineOnly { online.forEach(onlineOnly) }
            for sub in fallback {
                withSlot(slots) {
                    enumerateWithFileManager(chosen: sub.chosen, resolved: sub.resolved, includingHidden: includingHidden,
                                             skipping: skipping, onlineOnly: onlineOnly, failed: &failed, body)
                }
            }
            return failed
        }
        struct LaneResult: Sendable {
            var files: [(String, FaceStamp, FileMark)] = []
            var onlineOnly: [String] = []
            var fallback: [(resolved: String, chosen: String)] = []
            var failed = Set<String>()
        }
        @Sendable func walk(_ nextRoot: () -> (resolved: String, chosen: String)?) -> LaneResult {
            var lane = LaneResult()
            // Downloads are on in here for listing, so nothing in it may read a file, only names and stamps.
            Reachability.listing {
                var buffer = [UInt8](repeating: 0, count: 65_536)
                var stack: [(resolved: String, chosen: String)] = []
                while let next = stack.popLast() ?? nextRoot() {
                    let ok = scanDirectoryBulk(
                        dirPath: next.resolved, chosenDirPath: next.chosen, sameRoot: sameRoot,
                        includingHidden: includingHidden, skipping: skipping, checkOnlineOnly: checkOnline,
                        buffer: &buffer, subdirs: &stack, files: &lane.files, onlineOnly: &lane.onlineOnly, failed: &lane.failed
                    )
                    if !ok { lane.fallback.append(next) }
                }
            }
            return lane
        }
        let results: [LaneResult]
        if rootSubdirs.count < 4 {
            results = [walk { rootSubdirs.popLast() }]
        } else {
            let workers = min(max(2, ProcessInfo.processInfo.activeProcessorCount), rootSubdirs.count)
            let pending = Mutex(rootSubdirs[...])
            results = Array(0..<workers).concurrentMap { _ in
                walk { pending.withLock { $0.popFirst() } }
            }
        }
        for lane in results {
            for file in lane.files { body(file.0, file.1, file.2) }
            if let onlineOnly { for path in lane.onlineOnly { onlineOnly(path) } }
            failed.formUnion(lane.failed)
            for sub in lane.fallback {
                enumerateWithFileManager(chosen: sub.chosen, resolved: sub.resolved, includingHidden: includingHidden,
                                         skipping: skipping, onlineOnly: onlineOnly, failed: &failed, body)
            }
        }
        return failed
    }

    private struct ServerFolder: Sendable {
        var files: [(String, FaceStamp, FileMark)] = []
        var onlineOnly: [String] = []
        var subdirs: [(resolved: String, chosen: String)] = []
        var failed = Set<String>()
        var isSupported = true
    }

    private static let serverSlots = Mutex<[String: DispatchSemaphore]>([:])

    // For each volume, not for all: one that stopped answering would keep the slots from the others.
    private static func serverSlots(of root: String) -> DispatchSemaphore {
        let volume = Reachability.mountPoint(of: root)
        return serverSlots.withLock { slots in
            let own = slots[volume] ?? DispatchSemaphore(value: 16)
            slots[volume] = own
            return own
        }
    }

    @discardableResult
    private static func withSlot<T>(_ slots: DispatchSemaphore?, unless isCanceled: () -> Bool = { Task.isCancelled }, _ body: () -> T) -> T? {
        guard let slots else { return body() }
        while !isCanceled() {
            guard slots.wait(timeout: .now() + .milliseconds(200)) == .success else { continue }
            defer { slots.signal() }
            return isCanceled() ? nil : body()
        }
        return nil
    }

    private static func walkServer(_ roots: [(resolved: String, chosen: String)], _ slots: DispatchSemaphore,
                                   _ read: @escaping @Sendable ((resolved: String, chosen: String), inout [UInt8]) -> ServerFolder) -> [[UInt8]: ServerFolder] {
        final class Shared: @unchecked Sendable {
            let condition = NSCondition()
            var waiting: [(resolved: String, chosen: String)] = []
            var reading = 0
            // By its bytes: a server may have two folders named é, written in two ways, that are one String.
            var walked: [[UInt8]: ServerFolder] = [:]
            var isCanceled = false
        }
        guard !Task.isCancelled else { return [:] }
        let shared = Shared(), lanes = DispatchGroup()
        shared.waiting = roots
        for _ in 0..<16 {
            lanes.enter()
            // Threads of their own: they only wait for the server, and Swift and Dispatch have few to give away.
            let lane = Thread {
                defer { lanes.leave() }
                // Downloads are on in here for listing, so nothing in it may read a file, only names and stamps.
                Reachability.listing {
                    var buffer = [UInt8](repeating: 0, count: 65_536)
                    shared.condition.lock()
                    defer { shared.condition.unlock() }
                    while !shared.isCanceled {
                        guard let next = shared.waiting.popLast() else {
                            if shared.reading == 0 { return }
                            shared.condition.wait()
                            continue
                        }
                        shared.reading += 1
                        shared.condition.unlock()
                        let folder = withSlot(slots, unless: { shared.condition.withLock { shared.isCanceled } }) {
                            autoreleasepool { read(next, &buffer) }
                        } ?? ServerFolder()
                        shared.condition.lock()
                        shared.reading -= 1
                        shared.walked[Array(next.resolved.utf8)] = folder
                        shared.waiting += folder.subdirs
                        if !folder.subdirs.isEmpty || shared.reading == 0 { shared.condition.broadcast() }
                    }
                }
            }
            lane.qualityOfService = .userInitiated
            lane.start()
        }
        while lanes.wait(timeout: .now() + .milliseconds(200)) == .timedOut {
            guard Task.isCancelled else { continue }
            shared.condition.withLock {
                shared.isCanceled = true
                shared.condition.broadcast()
            }
            return [:]
        }
        return shared.walked
    }

    private static func hasFontExtension(_ bytes: UnsafeBufferPointer<UInt8>) -> Bool {
        let n = bytes.count
        guard n > 4, bytes[n - 4] == UInt8(ascii: ".") else { return false }
        let a = bytes[n - 3] | 0x20
        let b = bytes[n - 2] | 0x20
        let c = bytes[n - 1] | 0x20
        if a == UInt8(ascii: "o") && b == UInt8(ascii: "t") && (c == UInt8(ascii: "f") || c == UInt8(ascii: "c")) { return true }
        if a == UInt8(ascii: "t") && b == UInt8(ascii: "t") && (c == UInt8(ascii: "f") || c == UInt8(ascii: "c")) { return true }
        return false
    }

    private static func scanDirectoryBulk(
        dirPath: String, chosenDirPath: String, sameRoot: Bool,
        includingHidden: Bool, skipping: [String], checkOnlineOnly: Bool,
        buffer: inout [UInt8], subdirs: inout [(resolved: String, chosen: String)],
        files: inout [(String, FaceStamp, FileMark)], onlineOnly: inout [String], failed: inout Set<String>
    ) -> Bool {
        var fd = open(dirPath, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        while fd < 0, errno == EINTR { fd = open(dirPath, O_RDONLY | O_DIRECTORY | O_CLOEXEC) }
        guard fd >= 0 else {
            if isFailure(errno, at: dirPath) { failed.insert(chosenDirPath) }
            return true
        }
        defer { close(fd) }
        var attrList = attrlist()
        attrList.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        attrList.commonattr = attrgroup_t(ATTR_CMN_RETURNED_ATTRS) | attrgroup_t(ATTR_CMN_NAME)
            | attrgroup_t(ATTR_CMN_OBJTYPE) | attrgroup_t(ATTR_CMN_MODTIME)
            | attrgroup_t(ATTR_CMN_FNDRINFO) | attrgroup_t(ATTR_CMN_FLAGS)
            | attrgroup_t(ATTR_CMN_DEVID) | attrgroup_t(ATTR_CMN_FILEID)
        attrList.fileattr = attrgroup_t(ATTR_FILE_DATALENGTH)
        let hasSkipping = !skipping.isEmpty
        let subdirsStart = subdirs.count
        let filesStart = files.count
        let onlineStart = onlineOnly.count
        return buffer.withUnsafeMutableBytes { rawBuffer -> Bool in
            guard let baseAddress = rawBuffer.baseAddress else { return false }
            while true {
                let count = getattrlistbulk(fd, &attrList, baseAddress, rawBuffer.count, 0)
                if count == 0 { return true }
                if count < 0 {
                    if errno == EINTR { continue }
                    if errno == ENOTSUP || errno == EINVAL || errno == ENOSYS {
                        subdirs.removeSubrange(subdirsStart...)
                        files.removeSubrange(filesStart...)
                        onlineOnly.removeSubrange(onlineStart...)
                        return false
                    }
                    if isFailure(errno, at: dirPath) { failed.insert(chosenDirPath) }
                    return true
                }
                var cursor = 0
                for _ in 0..<count {
                    guard cursor + 4 <= rawBuffer.count else { failed.insert(chosenDirPath); break }
                    let entryLength = Int(rawBuffer.loadUnaligned(fromByteOffset: cursor, as: UInt32.self))
                    let entryEnd = cursor + entryLength
                    guard entryLength >= 4 + MemoryLayout<attribute_set_t>.size, entryEnd <= rawBuffer.count else { failed.insert(chosenDirPath); break }
                    defer { cursor = entryEnd }
                    var pos = cursor + 4
                    let returned = rawBuffer.loadUnaligned(fromByteOffset: pos, as: attribute_set_t.self)
                    pos += MemoryLayout<attribute_set_t>.size
                    var nameStart = 0
                    var nameMaxLen = 0
                    if returned.commonattr & attrgroup_t(ATTR_CMN_NAME) != 0 {
                        let refPos = pos
                        let ref = rawBuffer.loadUnaligned(fromByteOffset: pos, as: attrreference_t.self)
                        nameStart = refPos + Int(ref.attr_dataoffset)
                        nameMaxLen = Int(ref.attr_length)
                        pos += MemoryLayout<attrreference_t>.size
                    }
                    var volume: dev_t = 0
                    if returned.commonattr & attrgroup_t(ATTR_CMN_DEVID) != 0 {
                        volume = rawBuffer.loadUnaligned(fromByteOffset: pos, as: dev_t.self)
                        pos += MemoryLayout<dev_t>.size
                    }
                    var objType: UInt32 = 0
                    if returned.commonattr & attrgroup_t(ATTR_CMN_OBJTYPE) != 0 {
                        objType = rawBuffer.loadUnaligned(fromByteOffset: pos, as: UInt32.self)
                        pos += MemoryLayout<UInt32>.size
                    }
                    var modTime = timespec()
                    if returned.commonattr & attrgroup_t(ATTR_CMN_MODTIME) != 0 {
                        modTime = rawBuffer.loadUnaligned(fromByteOffset: pos, as: timespec.self)
                        pos += MemoryLayout<timespec>.size
                    }
                    var hasBundleBit = false
                    if returned.commonattr & attrgroup_t(ATTR_CMN_FNDRINFO) != 0 {
                        hasBundleBit = (rawBuffer[pos + 8] & 0x20) != 0
                        pos += 32
                    }
                    var flags: UInt32 = 0
                    if returned.commonattr & attrgroup_t(ATTR_CMN_FLAGS) != 0 {
                        flags = rawBuffer.loadUnaligned(fromByteOffset: pos, as: UInt32.self)
                        pos += MemoryLayout<UInt32>.size
                    }
                    var inode: UInt64 = 0
                    if returned.commonattr & attrgroup_t(ATTR_CMN_FILEID) != 0 {
                        inode = rawBuffer.loadUnaligned(fromByteOffset: pos, as: UInt64.self)
                        pos += MemoryLayout<UInt64>.size
                    }
                    var fileSize: Int64 = 0
                    if returned.fileattr & attrgroup_t(ATTR_FILE_DATALENGTH) != 0 {
                        fileSize = rawBuffer.loadUnaligned(fromByteOffset: pos, as: Int64.self)
                    }
                    guard nameStart >= cursor, nameMaxLen > 0, nameStart < entryEnd else { continue }
                    let limit = min(nameStart + nameMaxLen, entryEnd)
                    let rawPtr = baseAddress.assumingMemoryBound(to: UInt8.self) + nameStart
                    var byteLen = 0
                    let maxBytes = limit - nameStart
                    while byteLen < maxBytes && rawPtr[byteLen] != 0 { byteLen += 1 }
                    guard byteLen > 0 else { continue }
                    let nameBytes = UnsafeBufferPointer(start: rawPtr, count: byteLen)
                    if byteLen == 1 && nameBytes[0] == UInt8(ascii: ".") { continue }
                    if byteLen == 2 && nameBytes[0] == UInt8(ascii: ".") && nameBytes[1] == UInt8(ascii: ".") { continue }
                    if !includingHidden, nameBytes[0] == UInt8(ascii: ".") || (flags & UInt32(UF_HIDDEN)) != 0 { continue }
                    if objType == VREG.rawValue {
                        guard hasFontExtension(nameBytes) else { continue }
                        let name = String(decoding: nameBytes, as: UTF8.self)
                        let resolvedPath = dirPath + name
                        if hasSkipping, skipping.contains(where: resolvedPath.hasPrefix) { continue }
                        let path = sameRoot ? resolvedPath : chosenDirPath + name
                        if hasSkipping, !sameRoot, skipping.contains(where: path.hasPrefix) { continue }
                        // Reading a file a cloud service has taken off the Mac would download it.
                        if checkOnlineOnly, Reachability.dataless(path, flags: flags) {
                            onlineOnly.append(path)
                            continue
                        }
                        let seconds = Double(modTime.tv_sec) + Double(modTime.tv_nsec) / 1e9
                        let stamp = FaceStamp(modified: Int64((seconds * 1000).rounded(.down)), size: fileSize)
                        files.append((path, stamp, FileMark(modified: seconds, volume: volume, inode: inode, nanoseconds: Int64(modTime.tv_sec) &* 1_000_000_000 &+ Int64(modTime.tv_nsec))))
                    } else if objType == VDIR.rawValue {
                        let name = String(decoding: nameBytes, as: UTF8.self)
                        let childResolved = dirPath + name + "/"
                        let childChosen = sameRoot ? childResolved : chosenDirPath + name + "/"
                        if hasSkipping, skipping.contains(where: childResolved.hasPrefix) || (!sameRoot && skipping.contains(where: childChosen.hasPrefix)) {
                            continue
                        }
                        if hasBundleBit || nameBytes.contains(UInt8(ascii: ".")) {
                            let url = URL(fileURLWithPath: dirPath + name, isDirectory: true)
                            if (try? url.resourceValues(forKeys: [.isPackageKey]))?.isPackage == true { continue }
                        }
                        subdirs.append((childResolved, childChosen))
                    }
                }
            }
        }
    }

    private static func enumerateWithFileManager(chosen: String, resolved: String, includingHidden: Bool,
                                                 skipping: [String], onlineOnly: ((String) -> Void)?, failed: inout Set<String>,
                                                 _ body: (String, FaceStamp, FileMark) -> Void) {
        // Downloads are on in here for listing, so nothing in it may read a file, only names and stamps.
        Reachability.listing {
            let keys: Set<URLResourceKey> = [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey]
            // Walked where it really is: the enumerator doesn't follow a folder that's a symlink itself.
            var unread: [String] = []
            defer { for path in unread { failed.insert(chosen + path.dropFirst(resolved.count)) } }
            guard let enumerator = FileManager.default.enumerator(
                at: URL(fileURLWithPath: resolved, isDirectory: true), includingPropertiesForKeys: Array(keys),
                // Hidden files skipped, as AppleDouble "._" files look like fonts.
                options: includingHidden ? [.skipsPackageDescendants] : [.skipsHiddenFiles, .skipsPackageDescendants],
                errorHandler: { url, error in
                    let code = ((error as NSError).userInfo[NSUnderlyingErrorKey] as? NSError)?.code ?? Int(EIO)
                    let path = url.path(percentEncoded: false), folder = path.hasSuffix("/") || FontFormat.isFontFile(path) ? path : path + "/"
                    if isFailure(Int32(code), at: folder) { unread.append(folder) }
                    return true
                }
            ) else { unread.append(resolved); return }
            while !Task.isCancelled, let next = enumerator.nextObject() {
                guard let url = next as? URL, FontFormat.fileExtensions.contains(url.pathExtension.lowercased()) else { continue }
                guard let values = try? url.resourceValues(forKeys: keys) else {
                    if isFailure(EIO, at: url.path) { unread.append(url.path) }
                    continue
                }
                guard values.isRegularFile == true,
                      let modified = values.contentModificationDate, let size = values.fileSize
                else { continue }
                var path = url.path(percentEncoded: false)
                if !skipping.isEmpty, skipping.contains(where: path.hasPrefix) { continue }
                if resolved != chosen, path.hasPrefix(resolved) { path = chosen + path.dropFirst(resolved.count) }
                if !skipping.isEmpty, skipping.contains(where: path.hasPrefix) { continue }
                // Reading a file a cloud service has taken off the Mac would download it.
                if let onlineOnly, Reachability.isOnlineOnly(path) {
                    onlineOnly(path)
                    continue
                }
                body(path, FaceStamp(modified: modified, size: Int64(size)), FileMark())
            }
        }
    }

    public static func fontFiles(in folder: URL) -> [String] { list(folder).paths }

    static func list(_ folder: URL) -> (paths: [String], isWhole: Bool) {
        var paths: [String] = []
        let failed = enumerate(folder) { path, _, _ in paths.append(path) }
        return (paths, failed.isEmpty)
    }

    static func realPath(_ path: String) -> String {
        resolved(path) ?? path
    }

    static func resolved(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    static func linkedPaths(_ path: String) -> Set<String> {
        // fontd resolves symlinks as Foundation does, which leaves /private off /private/var and /private/tmp, unlike realpath.
        Set([realPath(path), (path as NSString).resolvingSymlinksInPath]).subtracting([path])
    }

    private static func fileStamp(ofPath path: String) -> (face: FaceStamp, mark: FileMark)? {
        var info = stat()
        guard stat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        let seconds = Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1e9
        let nanoseconds = Int64(info.st_mtimespec.tv_sec) &* 1_000_000_000 &+ Int64(info.st_mtimespec.tv_nsec)
        return (FaceStamp(modified: Date(timeIntervalSince1970: seconds), size: Int64(info.st_size)), FileMark(modified: seconds, volume: info.st_dev, inode: info.st_ino, nanoseconds: nanoseconds))
    }

    // MARK: Reading

    private func parse(_ files: [String: FoundFile], progress: @escaping @Sendable (Int) -> Void) async -> [String: CachedFile] {
        let total = files.count
        var results: [String: CachedFile] = [:]
        results.reserveCapacity(total)
        var done = 0
        var saved = ContinuousClock.now
        await withTaskGroup(of: (String, CachedFile?).self) { group in
            var pending = files.map { ($0.key, $0.value.stamp, $0.value.shared, $0.value.officePath) }.sorted { $0.0 < $1.0 }[...]
            func addNext() {
                guard let (path, stamp, shared, officePath) = pending.popFirst() else { return }
                group.addTask {
                    let faces = officePath.map { local in FontFileReader.faces(atPath: local).map { $0.at(path) } } ?? FontFileReader.faces(atPath: path)
                    // Nothing read from a file whose disk went away meanwhile, that changed while read or that is online only: kept as unreadable, it would never be read again.
                    if faces.isEmpty, !Self.isStill(path, stamp: stamp, shared: shared) || Reachability.isOnlineOnly(path) { return (path, nil) }
                    return (path, CachedFile(stamp: stamp, dateAdded: FontFileReader.dateAdded(atPath: officePath ?? path), faces: faces))
                }
            }
            for _ in 0..<max(2, ProcessInfo.processInfo.activeProcessorCount) { addNext() }
            while let (path, file) = await group.next() {
                done += 1
                if let file {
                    results[path] = file
                    keep(path, file)
                }
                if done % 200 == 0 || done == total {
                    progress(done)
                    if done < total, ContinuousClock.now - saved > .seconds(2) {
                        saved = .now
                        saving.async { [self] in saveCacheIfNeeded() }
                    }
                }
                if !Task.isCancelled { addNext() }
            }
        }
        // Fonts FontLoader made from this path before are out of date: a file moved away and back would still draw from no file, which macOS answers with its "?" font.
        FontLoader.shared.invalidate(paths: Set(results.keys.filter { files[$0]?.officePath == nil }))
        return results
    }

    private static func isStill(_ path: String, stamp: FaceStamp, shared: Bool) -> Bool {
        let file = open(path, O_RDONLY | O_CLOEXEC)
        guard file >= 0 else { return false }
        close(file)
        return shared ? SharedFontStamp(path)?.cacheKey == stamp.modified : Self.fileStamp(ofPath: path)?.face == stamp
    }

    private func listsAlready(_ files: [String: FoundFile]) -> Bool {
        let (stamps, restored) = state.withLock { ($0.lastStamps, $0.restored) }
        if !stamps.isEmpty { return files.keys.count { stamps[$0] != nil } * 2 >= files.count }
        guard let restored else { return false }
        let paths = Self.paths(in: restored).union(restored.unreadableFiles)
        return files.keys.count(where: paths.contains) * 2 >= files.count
    }

    private func listedPaths() -> Set<String> {
        state.withLock { $0.last?.library ?? $0.restored }.map(Self.paths) ?? []
    }

    private static func paths(in library: Library) -> Set<String> {
        var paths = Set<String>()
        for face in library.families.lazy.flatMap(\.faces) {
            paths.insert(face.face.path)
            for copy in face.copies { paths.insert(copy.face.path) }
        }
        return paths
    }

    // MARK: Cache

    private func loadCache() -> [String: CachedFile] {
        state.withLock { state in
            if !state.loaded {
                state.loaded = true
                if let data = try? Data(contentsOf: cacheURL, options: .mappedIfSafe), let files = FaceCache.decode(data) {
                    state.files = files
                }
            }
            return state.files
        }
    }

    private func keep(_ path: String, _ file: CachedFile) {
        state.withLock { state in
            state.files[path] = file
            state.dirty = true
            if state.last == nil { state.readBeforeBuilt.insert(path) }
        }
    }

    private func updateCache(found: [String: FoundFile], parsed: [String: CachedFile], keeping reach: OutOfReach, scan number: Int) -> [String: CachedFile] {
        state.withLock { state in
            let before = state.files.count
            if number >= state.lastBuiltScan {
                state.files = state.files.filter { found[$0.key] != nil || reach.keeps($0.key) }
            }
            for (path, file) in parsed where number >= state.lastBuiltScan || state.files[path] == nil {
                state.files[path] = file
            }
            if !parsed.isEmpty || state.files.count != before { state.dirty = true }
            return state.files
        }
    }

    private func saveSharedCache() {
        guard saves else { return }
        let baseline = state.withLock { state -> [String: Int64]? in
            guard state.baselineDirty else { return nil }
            state.baselineDirty = false
            return state.sharedBaseline
        }
        if let baseline {
            do {
                try FileManager.default.createDirectory(at: locations.support, withIntermediateDirectories: true)
                try JSONEncoder().encode(ActiveFiles(paths: baseline)).write(to: activeURL, options: .atomic)
            } catch {
                state.withLock { $0.baselineDirty = true }
                return
            }
        }
        let shared: [String: SharedFontStamp]? = state.withLock { state in
            guard state.sharedDirty else { return nil }
            state.sharedDirty = false
            return state.shared
        }
        if let shared {
            try? FileManager.default.createDirectory(at: locations.caches, withIntermediateDirectories: true)
            do { try SharedFontStamp.encode(shared).write(to: sharedURL, options: .atomic) }
            catch { state.withLock { $0.sharedDirty = true } }
        }
    }

    private func saveCacheIfNeeded() {
        guard saves else { return }
        saveSharedCache()
        let snapshot: [String: CachedFile]? = state.withLock { state in
            guard state.dirty else { return nil }
            state.dirty = false
            return state.files
        }
        guard let snapshot else { return }
        #if CICERO_MEASURE
        let measuring = Measurements.begin("cacheSave")
        defer { measuring.end(detail: "\(snapshot.count) files") }
        #endif
        let fm = FileManager.default
        try? fm.createDirectory(at: locations.caches, withIntermediateDirectories: true)
        if (try? FaceCache.encode(snapshot).write(to: cacheURL, options: .atomic)) == nil { state.withLock { $0.dirty = true } }
    }

    private func saveLibraryIfNeeded(_ library: Library, digest: ScanDigest?, scan: Int, rereads: Int) {
        guard saves else { return }
        let changed = state.withLock { state in
            guard scan >= state.lastBuiltScan, rereads == state.rereadsAsked else { return false }
            guard state.savedFingerprint != library.fingerprint || state.onDiskDigest != digest else { return false }
            state.savedFingerprint = library.fingerprint
            defer { state.onDisk = nil }
            let changed = state.onDisk.map { !Self.savesAlike($0, library) || state.onDiskDigest != digest } ?? true
            if changed { state.onDiskDigest = digest }
            return changed
        }
        guard changed else { return }
        try? FileManager.default.createDirectory(at: locations.caches, withIntermediateDirectories: true)
        if (try? LibraryCache.encode(library, digest: digest).write(to: libraryURL, options: .atomic)) == nil {
            state.withLock {
                $0.savedFingerprint = nil
                $0.onDiskDigest = nil
            }
        }
    }

    private static func savesAlike(_ a: Library, _ b: Library) -> Bool {
        a.families == b.families && a.unreadableFiles == b.unreadableFiles && a.namelessFiles == b.namelessFiles && a.activePaths == b.activePaths
            && a.unavailableFolders == b.unavailableFolders && a.onlineOnlyFiles == b.onlineOnlyFiles
            && a.offlineFamilies == b.offlineFamilies && a.offlinePaths == b.offlinePaths
            && a.onlineOnlyFamilies == b.onlineOnlyFamilies && a.neverOnDisk == b.neverOnDisk
    }

    // MARK: Building

    private struct Candidate {
        var face: FontFace
        var state: FaceState
        var dateAdded: Date?
        var folderIDs: [UUID]
        var stamp: FaceStamp
        var app: String?
    }

    private func build(found: [String: FoundFile], files: [String: CachedFile], parsed: Set<String>, input: ScanInput, reach: OutOfReach, remembered: RememberedVersions) -> (Library, [String: Set<String>]) {
        var candidates: [FaceKey: [Candidate]] = [:]
        candidates.reserveCapacity(files.values.reduce(0) { $0 + $1.faces.count })
        var unreadable: [String] = []
        var nameless: [String] = []
        var activePaths = Set<String>()
        activePaths.reserveCapacity(found.count)
        for (path, file) in found {
            if file.isActive { activePaths.insert(path) }
            guard let cached = files[path] else { continue }
            guard !cached.faces.isEmpty else {
                unreadable.append(path)
                continue
            }
            guard !cached.faces.allSatisfy(\.isNameless) else {
                nameless.append(path)
                continue
            }
            let state = Self.faceState(of: path, file: file, locations: locations, records: input.records)
            for face in cached.faces where !face.familyName.hasPrefix(".") && !face.familyName.isEmpty {
                candidates[FaceKey(face), default: []].append(
                    Candidate(face: face, state: state, dateAdded: cached.dateAdded, folderIDs: file.folderIDs, stamp: cached.stamp, app: file.appName)
                )
            }
        }

        if input.syncing {
            for path in reach.onlineOnly[WatchedFolder.fontLibraryID] ?? [] where found[path] == nil {
                guard let cached = files[path] else { continue }
                for face in cached.faces where !face.familyName.hasPrefix(".") && !face.familyName.isEmpty {
                    candidates[FaceKey(face), default: []].append(
                        Candidate(face: face, state: .inactive, dateAdded: cached.dateAdded, folderIDs: [WatchedFolder.fontLibraryID], stamp: cached.stamp, app: nil)
                    )
                }
            }
        }
        var byFamily: [String: [(LibraryFace, Set<UUID>, FaceStamp, first: FontFace)]] = [:]
        for (_, copies) in candidates {
            var sorted = copies.sorted { Self.precedes($0, $1) }
            let first = sorted[0].face
            if sorted.count > 1, sorted[0].state == .inactive, sorted.allSatisfy({ $0.app == nil }), let path = remembered.path(for: sorted[0].face, attributes: { found[$0].flatMap(Self.attributes) }),
               let index = sorted.firstIndex(where: { $0.face.path == path }) {
                sorted.insert(sorted.remove(at: index), at: 0)
            }
            let winner = sorted[0]
            var others: [FaceCopy] = []
            for copy in sorted.dropFirst() where copy.face.path != winner.face.path && !others.contains(where: { $0.face.path == copy.face.path }) {
                others.append(FaceCopy(face: copy.face, state: copy.state, app: copy.app))
            }
            let folderIDs = Set(sorted.flatMap(\.folderIDs))
            let face = LibraryFace(face: winner.face, state: winner.state, copies: others, dateAdded: sorted.compactMap(\.dateAdded).min(), app: winner.app,
                                   folderIDs: folderIDs, isRow: true)
            byFamily[winner.face.familyName, default: []].append((face, folderIDs, winner.stamp, first))
        }

        var stamps: [FaceID: FaceStamp] = [:]
        for members in byFamily.values {
            for (face, _, stamp, _) in members { stamps[face.id] = stamp }
        }
        let grouped = byFamily, read = stamps
        let (last, restored, before, reread) = state.withLock { ($0.last?.library, $0.restored, $0.lastStamps, $0.readBeforeBuilt) }
        @Sendable func isUntouched(_ faces: [LibraryFace]) -> Bool {
            faces.allSatisfy { face in
                let path = face.face.path
                guard !parsed.contains(path) else { return false }
                if last == nil { return !reread.contains(path) }
                if let stamp = before[path] { return read[face.id] == stamp }
                return reach.onlineOnlyPaths.contains(path)
            }
        }
        var families = Array(byFamily.keys).concurrentMap { name in
            let members = grouped[name]!
            let order = Self.axisOrder(of: members.map(\.first))
            let faces = members.sorted { Self.stylePrecedes($0.first, $1.first, axisOrder: order) }.map(\.0)
            let state = Self.familyState(of: faces)
            let folderIDs = members.reduce(into: Set<UUID>()) { $0.formUnion($1.1) }
            let manufacturer = faces.lazy.compactMap { Foundry.normalized($0.face.manufacturer) }.first
            if let former = last?.family(name), former.state == state, former.folderIDs == folderIDs, former.faces == faces, isUntouched(faces) {
                return former.with(manufacturer: manufacturer)
            }
            return Family(name: name, faces: faces, state: state, folderIDs: folderIDs, manufacturer: manufacturer)
        }
        families = Self.unifyingManufacturerCase(sorted(families))
        if let known = last ?? restored {
            families = families.map { family in
                guard let former = known.family(family.id), !former.isIdentical(to: family), former == family, isUntouched(family.faces) else { return family }
                return former
            }
        }
        unreadable.sort()
        nameless.sort()

        var offline = Set<String>()
        var offlinePaths = Set<String>()
        var offlineKnown: [String: Set<String>] = [:]
        var onlineOnlyFamilies: [String: [String]] = [:]
        func keepOffline(_ path: String, families: Set<String>) {
            if !reach.onlineOnlyPaths.contains(path) { offlinePaths.insert(path) }
            if reach.onlineOnlyPaths.contains(path) { for name in families { onlineOnlyFamilies[name, default: []].append(path) } }
            offlineKnown[path] = families
            for name in families where byFamily[name] == nil { offline.insert(name) }
        }
        for (path, file) in files where reach.keeps(path) {
            if let local = found[path], local.officePath == nil || local.isActive || !reach.onlineOnlyPaths.contains(path) { continue }
            keepOffline(path, families: Set(file.faces.map(\.familyName).filter { !$0.hasPrefix(".") && !$0.isEmpty }))
        }
        let (carried, previous) = state.withLock { state in
            (state.restored.map(Self.offlineKnown) ?? state.offlineKnown,
             (state.restored ?? state.last?.library).map { (Set($0.onlineOnlyFiles.values.joined()), $0.neverOnDisk) } ?? state.onlineBeforeRebuild)
        }
        for (path, families) in carried where found[path] == nil && files[path] == nil && reach.keeps(path) {
            keepOffline(path, families: families)
        }
        // A file back on disk but not read yet, as while a cloud service still writes it, stays known, or the next scan would take it for a new font and turn it on.
        for (path, families) in carried where found[path] != nil && files[path] == nil {
            offlinePaths.insert(path)
            offlineKnown[path] = families
        }
        let listed = last ?? restored, neverRead = listed?.neverRead ?? []
        offlinePaths.formUnion(neverRead.union(reach.unread).filter { place in reach.isUnread(place) || reach.folderPaths.contains(where: place.hasPrefix) }.filter { place in
            listed == nil || OutOfReach.isUnread(place, unread: neverRead, read: []) || input.folders.contains { place.hasPrefix($0.path + "/") && listed?.hasRead($0.id) == false }
        })
        var neverOnDisk = Set<String>()
        for path in reach.onlineOnlyPaths where files[path] == nil && offlineKnown[path] == nil {
            guard let previous, previous.neverOnDisk.contains(path) || !previous.seen.contains(path) else { continue }
            neverOnDisk.insert(path)
        }
        for path in previous?.neverOnDisk ?? [] where found[path] != nil && files[path] == nil { neverOnDisk.insert(path) }

        var hasher = Hasher()
        for family in families {
            hasher.combine(family.id)
            hasher.combine(family.state)
            hasher.combine(family.manufacturer)
            hasher.combine(family.folderIDs)
            for face in family.faces {
                hasher.combine(face.id)
                hasher.combine(face.state)
                hasher.combine(face.copies)
                if input.syncing { for copy in face.copies { hasher.combine(found[copy.face.path]?.stamp) } }
                hasher.combine(face.app)
                hasher.combine(face.folderIDs)
                hasher.combine(face.dateAdded)
                hasher.combine(stamps[face.id])
                for copy in face.copies { hasher.combine(files[copy.face.path]?.stamp) }
            }
        }

        hasher.combine(unreadable)
        if !nameless.isEmpty { hasher.combine(nameless) }
        hasher.combine(reach.folders)
        hasher.combine(reach.onlineOnly)
        hasher.combine(offline)
        hasher.combine(neverOnDisk)
        hasher.combine(reach.goneFiles)
        for path in reach.unread.sorted() { hasher.combine(path) }
        let library = Library(families: families, unreadableFiles: unreadable, namelessFiles: nameless, activePaths: activePaths, fingerprint: hasher.finalize(), changedPaths: [],
                              unavailableFolders: reach.folders, onlineOnlyFiles: reach.onlineOnly, offlineFamilies: offline, offlinePaths: offlinePaths,
                              onlineOnlyFamilies: onlineOnlyFamilies.mapValues { $0.sorted() }, neverOnDisk: neverOnDisk, goneFiles: reach.goneFiles,
                              watchedFolders: input.folders)
        if let last {
            library.keepSearch(of: last)
            library.keepFolderTrees(of: last)
        }
        return (library, offlineKnown)
    }

    private static func attributes(_ file: FoundFile) -> SharedFontStamp.Attributes? {
        guard file.mark.inode != 0, file.officePath == nil else { return nil }
        return .init(volume: Int64(file.mark.volume), modified: file.mark.nanoseconds, inode: file.mark.inode, changed: 0, size: file.stamp.size)
    }

    private static func offlineKnown(in library: Library) -> [String: Set<String>] {
        var known: [String: Set<String>] = [:]
        for face in library.families.lazy.flatMap(\.faces) {
            for copy in [FaceCopy(face)] + face.copies { known[copy.face.path, default: []].insert(copy.face.familyName) }
        }
        for (name, paths) in library.onlineOnlyFamilies {
            for path in paths { known[path, default: []].insert(name) }
        }
        for path in library.offlinePaths where known[path] == nil && !path.hasSuffix("/") { known[path] = library.offlineFamilies }
        return known
    }

    static func axisOrder(of faces: [FontFace]) -> [String: Int] {
        var order: [String: Int] = [:]
        for face in faces.sorted(by: { $0.id < $1.id }) {
            for axis in face.axes where order[axis.tag] == nil { order[axis.tag] = order.count }
        }
        return order
    }

    static func stylePrecedes(_ a: FontFace, _ b: FontFace, axisOrder: [String: Int] = [:]) -> Bool {
        if a.styleWeight != b.styleWeight { return a.styleWeight < b.styleWeight }
        if let order = precedes(a, b, axisOrder: axisOrder, along: { $0.first?.isUppercase == true }) { return order }
        if a.styleWidth != b.styleWidth { return a.styleWidth < b.styleWidth }
        if let order = precedes(a, b, axisOrder: axisOrder, along: { $0.first?.isUppercase != true && !["wght", "wdth", "ital", "slnt"].contains($0) }) {
            return order
        }
        if a.isItalic != b.isItalic { return !a.isItalic }
        let names = a.styleName.caseInsensitiveCompare(b.styleName)
        if names != .orderedSame { return names == .orderedAscending }
        return a.id < b.id
    }

    private static func precedes(_ a: FontFace, _ b: FontFace, axisOrder: [String: Int], along tags: (String) -> Bool) -> Bool? {
        // One order of axes for the whole family, one without the axis first: its faces can list different axes, in different orders.
        let all = Set((a.axes + b.axes).map(\.tag)).filter(tags).sorted { (axisOrder[$0] ?? .max, $0) < (axisOrder[$1] ?? .max, $1) }
        for tag in all {
            let x = a.axes.first(where: { $0.tag == tag })?.value, y = b.axes.first(where: { $0.tag == tag })?.value
            guard let x else { if y == nil { continue } else { return true } }
            guard let y else { return false }
            if x.isNaN || y.isNaN {
                if x.isNaN && y.isNaN { continue }
                return x.isNaN
            }
            if x != y { return x < y }
        }
        return nil
    }

    private static func precedes(_ a: Candidate, _ b: Candidate) -> Bool {
        let rankA = rank(a), rankB = rank(b)
        if rankA != rankB { return rankA < rankB }
        return a.face.id < b.face.id
    }

    static func copyRank(_ state: FaceState, path: String) -> Int {
        if case .appOnly = state, ActiveSource.isAdobeFonts(path) { return 10 }
        return rank(state)
    }

    private static func rank(_ candidate: Candidate) -> Int {
        copyRank(candidate.state, path: candidate.face.path)
    }

    private static func rank(_ state: FaceState) -> Int {
        switch state {
        case .active(.fontsFolder): 0
        case .active(.inPlace): 1
        case .active(.temporary): 2
        case .active(.otherApp): 3
        case .active(.allUsers): 4
        case .active(.adobeFonts): 5
        case .active(.app): 6
        case .active(.macOS): 7
        case .appOnly: 8
        case .inactive: 9
        }
    }

    static func faceState(of path: String, file: FoundFile, locations: Locations, records: ActivationRecords) -> FaceState {
        if file.isActive { return .active(activeSource(of: path, locations: locations, records: records)) }
        if let app = file.appName, records.appFolderOrigins[path] == nil { return .appOnly(app) }
        return .inactive
    }

    static func activeSource(of path: String, locations: Locations, records: ActivationRecords) -> ActiveSource {
        if path.hasPrefix("/System/") || path.hasPrefix("/Library/Application Support/Apple/") { return .macOS }
        if locations.systemFonts.contains(where: { path.hasPrefix($0.path + "/") }) { return .macOS }
        if let temporary = records.temporary[path], !ActiveSource.isAdobeFonts(path) { return .temporary(temporary.scope) }
        if path.hasPrefix(locations.allUsersFonts.path + "/") { return .allUsers }
        if path.hasPrefix(locations.userFonts.path + "/") { return .fontsFolder }
        if ActiveSource.isAdobeFonts(path) { return .adobeFonts }
        if records.inPlace.contains(path) { return .inPlace }
        if path.contains(".app/") { return .app }
        return .otherApp
    }

    static func familyState(of faces: [LibraryFace]) -> FamilyState {
        let active = faces.count { $0.state.isActive }
        if active == faces.count {
            return faces.allSatisfy { $0.state.source == .macOS } ? .system : .active
        }
        if active > 0 { return .partial }
        var apps = Set<String>()
        for face in faces {
            guard case .appOnly(let app) = face.state else { return .inactive }
            apps.insert(app)
        }
        return apps.count == 1 ? .appOnly(apps.first!) : .inactive
    }

    static func unifyingManufacturerCase(_ families: [Family], like listed: [Family] = []) -> [Family] {
        var spellings: [String: String] = [:]
        for family in listed {
            guard let manufacturer = family.manufacturer else { continue }
            let key = UserData.foundryKey(manufacturer)
            if spellings[key] == nil { spellings[key] = manufacturer }
        }
        return families.map { family in
            guard let manufacturer = family.manufacturer else { return family }
            let key = UserData.foundryKey(manufacturer)
            if let spelling = spellings[key] {
                return family.with(manufacturer: spelling)
            }
            spellings[key] = manufacturer
            return family
        }
    }

    private func sorted(_ families: [Family]) -> [Family] {
        let keys = families.map { $0.name == $0.id ? $0.id : $0.name + "\u{0}" + $0.id }
        let ranks = state.withLock { $0.ranks }
        let ranked = keys.indices.filter { ranks[keys[$0]] != nil }.sorted { ranks[keys[$0]]! < ranks[keys[$1]]! }
        guard ranked.count < keys.count else { return ranked.map { families[$0] } }
        func precedes(_ a: Int, _ b: Int) -> Bool {
            let names = keys[a].localizedStandardCompare(keys[b])
            return names == .orderedSame ? keys[a] < keys[b] : names == .orderedAscending
        }
        let new = keys.indices.filter { ranks[keys[$0]] == nil }.sorted(by: precedes)
        var order: [Int] = []
        order.reserveCapacity(keys.count)
        var next = new[...]
        for index in ranked {
            while let first = next.first, precedes(first, index) {
                order.append(first)
                next.removeFirst()
            }
            order.append(index)
        }
        order += next
        let merged = Dictionary(order.enumerated().map { (keys[$1], $0) }, uniquingKeysWith: { first, _ in first })
        state.withLock { $0.ranks = merged }
        return order.map { families[$0] }
    }
}

enum Foundry {
    private static let suffixes = [", Inc.", " Inc", " LLC", " Ltd.", " GmbH", " AG", " S.A.", " B.V.", " Corporation", " Corp."]

    static func normalized(_ raw: String?) -> String? {
        guard var name = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty, name.count <= 60 else { return nil }
        let lowercased = name.lowercased()
        guard !lowercased.contains("http"), !lowercased.contains("www."), !lowercased.hasPrefix("copyright"), !name.contains("©") else { return nil }
        var changed = true
        while changed {
            changed = false
            for suffix in suffixes where name.count > suffix.count && name.lowercased().hasSuffix(suffix.lowercased()) {
                name = String(name.dropLast(suffix.count))
                changed = true
            }
            let stray = name.trimmingCharacters(in: CharacterSet(charactersIn: " ,."))
            if stray != name {
                name = stray
                changed = true
            }
        }
        return name.isEmpty ? nil : name
    }
}

extension Array where Element: Sendable {
    public func concurrentMap<T: Sendable>(_ transform: @Sendable (Element) -> T) -> [T] {
        [T](unsafeUninitializedCapacity: count) { buffer, initialized in
            guard let base = buffer.baseAddress else { return }
            let slots = Slots(base: base)
            DispatchQueue.concurrentPerform(iterations: count) { index in
                (slots.base + index).initialize(to: transform(self[index]))
            }
            initialized = count
        }
    }

    public func concurrentFilter(_ isIncluded: @Sendable (Element) -> Bool) -> [Element] {
        let size = 256
        guard count > size else { return filter(isIncluded) }
        let parts = stride(from: 0, to: count, by: size).map { $0..<Swift.min($0 + size, count) }.concurrentMap { range in
            range.filter { isIncluded(self[$0]) }
        }
        let kept = parts.reduce(0) { $0 + $1.count }
        if kept == count { return self }
        var result: [Element] = []
        result.reserveCapacity(kept)
        for part in parts { for index in part { result.append(self[index]) } }
        return result
    }
}

private struct Slots<T>: @unchecked Sendable {
    let base: UnsafeMutablePointer<T>
}

extension Library {
    public func excludingVersions(_ hidden: Set<String>, folders: [WatchedFolder]) -> Library {
        guard !hidden.isEmpty else { return self }
        let visible = families.compactMap { family -> Family? in
            guard family.faces.contains(where: { hidden.contains($0.face.path) || !hidden.isDisjoint(with: $0.otherCopies) }) else { return family }
            let faces = family.faces.compactMap { face -> LibraryFace? in
                let kept = ([FaceCopy(face)] + face.copies).filter { !hidden.contains($0.face.path) }
                guard let first = kept.first else { return nil }
                return LibraryFace(face: first.face, state: first.state, copies: Array(kept.dropFirst()),
                                   dateAdded: face.dateAdded, app: first.app, folderIDs: face.folderIDs, isMissingFile: face.isMissingFile, isRow: true)
            }
            guard !faces.isEmpty else { return nil }
            return Family(name: family.id, faces: faces, state: LibraryScanner.familyState(of: faces),
                          folderIDs: family.folderIDs, manufacturer: family.manufacturer)
        }
        var result = Library(families: visible, unreadableFiles: unreadableFiles, namelessFiles: namelessFiles, activePaths: activePaths,
                             fingerprint: fingerprint ^ hidden.hashValue, changedPaths: changedPaths, unavailableFolders: unavailableFolders,
                             onlineOnlyFiles: onlineOnlyFiles, offlineFamilies: offlineFamilies, offlinePaths: offlinePaths,
                             onlineOnlyFamilies: onlineOnlyFamilies, neverOnDisk: neverOnDisk, goneFiles: goneFiles, watchedFolders: folders)
        result.missingOfficeSources = missingOfficeSources
        result.changedOfficeSources = changedOfficeSources
        result.movedFiles = movedFiles
        result.renamedFiles = renamedFiles
        result.unavailableOfficeSources = unavailableOfficeSources
        result.onlineShared = onlineShared
        result.unavailableStyles = unavailableStyles
        result.sharedStamps = sharedStamps
        result.unreadShared = unreadShared
        result.changedAtLaunch = changedAtLaunch
        result.staleOfficeOrigins = staleOfficeOrigins
        result.invalidOfficeCopies = invalidOfficeCopies
        return result
    }
}
