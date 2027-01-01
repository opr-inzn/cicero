import Foundation

public struct BackupManifest: Codable, Equatable, Sendable {
    public static let currentFormat = 1

    public var format = Self.currentFormat
    public var created: Date
    public var appVersion: String
    public var home: String
    public var includesFonts: Bool
    public var fonts: [BackupFont]

    public init(created: Date, appVersion: String, home: String, includesFonts: Bool, fonts: [BackupFont]) {
        self.created = created
        self.appVersion = appVersion
        self.home = home
        self.includesFonts = includesFonts
        self.fonts = fonts
    }
}

public struct BackupFont: Codable, Equatable, Sendable {
    public var path: String
    public var archivePath: String?
    public var size: Int64
    public var activation: BackupActivation
    public var origin: String?
    public var isOff: Bool?

    public init(path: String, archivePath: String? = nil, size: Int64, activation: BackupActivation, origin: String? = nil, isOff: Bool? = nil) {
        self.path = path
        self.archivePath = archivePath
        self.size = size
        self.activation = activation
        self.origin = origin
        self.isOff = isOff
    }
}

public enum BackupActivation: String, Codable, Sendable {
    case fontsFolder
    case inPlace
    case installedCopy
    case inactive
}

public struct BackupContents: Identifiable, Sendable {
    public let id = UUID()
    public var manifest: BackupManifest
    public var userData: UserData
    public var folder: URL
    private let tempRoot: URL

    init(manifest: BackupManifest, userData: UserData, folder: URL, tempRoot: URL) {
        self.manifest = manifest
        self.userData = userData
        self.folder = folder
        self.tempRoot = tempRoot
    }

    public var fontCount: Int {
        manifest.includesFonts ? manifest.fonts.count { $0.archivePath != nil } : 0
    }

    public func discard() {
        try? FileManager.default.removeItem(at: tempRoot)
    }
}

public enum BackupProgress: Sendable, Equatable {
    case copying(done: Int, total: Int)
    case compressing
}

public struct FontRestoreResult: Sendable, Equatable {
    public var restored = 0
    public var skipped = 0
    public var fallback = 0
    public var failed = 0
    public var restoredPaths: Set<String> = []
    public var turningOff: [String: String] = [:]
    public var fallbackPaths: [String: String] = [:]
    public var newFallbackPaths: Set<String> = []
    public var cancelled = false

    public init() {}
}

public struct LibraryBackup: Sendable {
    public static let fileExtension = "cicerobackup"
    public static let fallbackFolderPath = "Cicero/Restored"

    public enum Failure: Error, Sendable {
        case notABackup
        case newerFormat
        case archive
        case noSpace(needed: Int64, disk: String?)

        public var message: String {
            switch self {
            case .notABackup: return String(localized: "This file isn’t a Cicero backup")
            case .newerFormat: return String(localized: "This backup was made by a newer version of Cicero")
            case .archive: return String(localized: "Couldn’t read or write the backup")
            case .noSpace(let needed, let disk):
                let size = ByteCountFormatter.string(fromByteCount: needed, countStyle: .file)
                if let disk {
                    return String(localized: "Not enough free space on “\(disk)”. At least \(size) is required.")
                }
                return String(localized: "Not enough free space on the disk. At least \(size) is required.")
            }
        }
    }

    public var trash: @Sendable (URL) throws -> URL?
    private let locations: Locations
    private let home: URL

    public init(locations: Locations, home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        trash = { try Trash.move($0, support: locations.support) }
        self.locations = locations
        self.home = home
    }

    public var fallbackFolder: URL { home.appendingPathComponent(Self.fallbackFolderPath, isDirectory: true) }
    public var snapshotsFolder: URL { locations.support.appendingPathComponent("Backups", isDirectory: true) }

    // MARK: Names

    public static func defaultName(for date: Date = Date()) -> String {
        "Cicero Backup \(stamp(date, "yyyy-MM-dd")).\(fileExtension)"
    }

    private static func stamp(_ date: Date, _ format: String) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = format
        return formatter.string(from: date)
    }

    // MARK: Paths

    public static func abbreviate(_ path: String, home: String) -> String {
        move(path, from: home, to: "~")
    }

    public static func expand(_ path: String, home: String) -> String {
        move(path, from: "~", to: home)
    }

    static func move(_ path: String, from old: String, to new: String) -> String {
        guard !old.isEmpty, !new.isEmpty else { return path }
        if path == old { return new }
        return path.hasPrefix(old + "/") ? new + path.dropFirst(old.count) : path
    }

    func expand(_ path: String) -> String { Self.expand(path, home: home.path) }

    // MARK: Making

    @concurrent
    public func inventory(of library: Library, records: ActivationRecords, unusedVersions: Set<String> = []) async -> [BackupFont] {
        var fonts: [BackupFont] = []
        var seen = Set<String>()
        func add(_ path: String, state: FaceState?) {
            guard seen.insert(path).inserted, !ActivationEngine.isProtected(path) else { return }
            let (activation, origin) = activation(of: path, state: state, records: records)
            let isOff = path.hasPrefix(locations.userFonts.path + "/")
                && (!(state?.isActive ?? library.activePaths.contains(path)) || records.temporary[path] != nil)
            fonts.append(BackupFont(
                path: Self.abbreviate(path, home: home.path), size: Self.size(of: path), activation: activation,
                origin: origin.map { Self.abbreviate($0, home: home.path) }, isOff: isOff ? true : nil
            ))
        }
        for family in library.families {
            for face in family.faces {
                add(face.face.path, state: face.state)
                for copy in face.otherCopies { add(copy, state: nil) }
            }
        }
        for path in library.onlineOnlyFiles.values.joined() { add(path, state: nil) }
        for path in unusedVersions where library.scannedSharedFile(path) { add(path, state: nil) }
        return fonts.sorted { $0.path < $1.path }
    }

    private func activation(of path: String, state: FaceState?, records: ActivationRecords) -> (BackupActivation, origin: String?) {
        if let origin = records.installedCopies[path] { return (.installedCopy, origin) }
        if path.hasPrefix(locations.userFonts.path + "/") { return (.fontsFolder, nil) }
        if records.inPlace.contains(path) || state?.source == .inPlace { return (.inPlace, nil) }
        return (.inactive, nil)
    }

    private static func size(of path: String) -> Int64 {
        var info = stat()
        return stat(path, &info) == 0 ? Int64(info.st_size) : 0
    }

    @discardableResult
    @concurrent
    public func write(
        to destination: URL, userData: UserData, fonts: [BackupFont], includeFonts: Bool, keeping kept: [String] = [],
        appVersion: String, progress: @escaping @Sendable (BackupProgress) -> Void
    ) async throws -> (count: Int, note: String?) {
        let fm = FileManager.default
        // Never replace an item that is or holds a font in the backup, a Fonts folder, Cicero's folder or a watched folder: it would go to the Trash.
        let kept = [locations.userFonts.path, locations.allUsersFonts.path, locations.support.path, locations.inactiveFolder.path]
            + userData.scannedFolders(appFolders: []).map(\.path) + fonts.map { expand($0.path) } + kept
        let replacement = try ItemReplacement(for: destination, keeping: kept, appFolders: WatchedFolder.appFontFolders(home: home))
        defer { replacement.discard() }
        let bytes = includeFonts ? fonts.reduce(Int64(0)) { $0 + max(0, $1.size) } : 0
        try Self.checkSpace([(fm.temporaryDirectory, bytes), (replacement.staged.deletingLastPathComponent(), bytes)])
        let staging = fm.temporaryDirectory.appendingPathComponent("Cicero Backup \(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: staging) }
        let folder = staging.appendingPathComponent(destination.deletingPathExtension().lastPathComponent, isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)

        var manifest = BackupManifest(created: Date(), appVersion: appVersion, home: home.path, includesFonts: includeFonts, fonts: fonts)
        if includeFonts {
            for (index, font) in fonts.enumerated() {
                try Task.checkCancellation()
                progress(.copying(done: index, total: fonts.count))
                let source = URL(fileURLWithPath: expand(font.path), isDirectory: false)
                guard fm.fileExists(atPath: source.path) else { continue }
                let archivePath = "Fonts/\(index)/\(source.lastPathComponent)"
                let target = folder.appendingPathComponent(archivePath, isDirectory: false)
                try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try fm.copyItem(at: ActivationEngine.realFile(source), to: target)
                ActivationEngine.unlock(target)
                manifest.fonts[index].archivePath = archivePath
            }
            progress(.copying(done: fonts.count, total: fonts.count))
        }
        try Self.manifestEncoder.encode(manifest).write(to: folder.appendingPathComponent("manifest.json", isDirectory: false))
        try UserDataStore.encoded(userData.forBackup).write(to: folder.appendingPathComponent("user-data.json", isDirectory: false))

        try Task.checkCancellation()
        progress(.compressing)
        try await Archive.zip(folder, to: replacement.staged)
        try Task.checkCancellation()
        let note = try replacement.commit(isBackup: true, trash: trash)
        return (manifest.fonts.count { $0.archivePath != nil }, note)
    }

    static func checkSpace(_ needs: [(folder: URL, bytes: Int64)]) throws {
        var byDisk: [dev_t: (folder: URL, bytes: Int64)] = [:]
        for need in needs {
            guard let disk = ActivationEngine.disk(of: need.folder.path) else { continue }
            let previous = byDisk[disk]?.bytes ?? 0
            byDisk[disk] = (need.folder, previous.addingReportingOverflow(need.bytes).overflow ? .max : previous + need.bytes)
        }
        let margin: Int64 = 50_000_000
        for need in byDisk.values {
            let needed = min(need.bytes, Int64.max - margin) + margin
            guard let free = SharedDownload.reportedFreeSpace(need.folder), free < needed else { continue }
            throw Failure.noSpace(needed: needed, disk: try? need.folder.resourceValues(forKeys: [.volumeLocalizedNameKey]).volumeLocalizedName)
        }
    }

    public func saveSnapshot(_ data: UserData, named name: String = "Before Restore", date: Date = Date()) throws -> URL {
        try Self.saveSnapshot(data, named: name, date: date, in: snapshotsFolder)
    }

    static func saveSnapshot(_ data: UserData, named name: String, date: Date, in folder: URL) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("\(name) \(Self.stamp(date, "yyyy-MM-dd HH.mm.ss")).json", isDirectory: false)
        try UserDataStore.encoded(data.forBackup).write(to: url, options: .atomic)
        return url
    }

    private static var manifestEncoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    private static var manifestDecoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    // MARK: Reading

    @concurrent
    public static func open(_ archive: URL) async throws -> BackupContents {
        let fm = FileManager.default
        if let bytes = Archive.unzippedSize(of: archive) { try checkSpace([(fm.temporaryDirectory, bytes)]) }
        let root = fm.temporaryDirectory.appendingPathComponent("Cicero Restore \(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        do {
            try await Archive.unzip(archive, to: root)
            guard let folder = manifestFolder(in: root) else { throw Failure.notABackup }
            let manifest: BackupManifest
            do {
                manifest = try manifestDecoder.decode(BackupManifest.self, from: Data(contentsOf: folder.appendingPathComponent("manifest.json")))
            } catch {
                throw Failure.notABackup
            }
            guard manifest.format <= BackupManifest.currentFormat else { throw Failure.newerFormat }
            guard let data = try? Data(contentsOf: folder.appendingPathComponent("user-data.json")) else { throw Failure.notABackup }
            guard let userData = try? JSONDecoder().decode(UserData.self, from: data) else {
                throw UserData.isFromNewerVersion(data) ? Failure.newerFormat : Failure.notABackup
            }
            guard !userData.isFromNewerVersion else { throw Failure.newerFormat }
            return BackupContents(manifest: manifest, userData: userData, folder: folder, tempRoot: root)
        } catch {
            try? fm.removeItem(at: root)
            throw error
        }
    }

    private static func manifestFolder(in root: URL) -> URL? {
        let fm = FileManager.default
        if fm.fileExists(atPath: root.appendingPathComponent("manifest.json").path) { return root }
        let children = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isSymbolicLinkKey], options: .skipsHiddenFiles)) ?? []
        return children.first { child in
            (try? child.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink != true
                && fm.fileExists(atPath: child.appendingPathComponent("manifest.json").path)
        }
    }

    // MARK: Restoring

    private static func realPath(_ path: String) -> String {
        // resolvingSymlinksInPath leaves a path whose last folders don't exist as it is, links and all.
        var url = URL(fileURLWithPath: path, isDirectory: true), missing: [String] = []
        while url.path != "/", !FileManager.default.fileExists(atPath: url.path) {
            let parent = url.deletingLastPathComponent()
            // Above “..” URL answers with the same path, and NSURL with a longer one.
            guard parent.path.utf8.count < url.path.utf8.count else { break }
            missing.insert(url.lastPathComponent, at: 0)
            url = parent
        }
        return ([url.resolvingSymlinksInPath().path] + missing).joined(separator: "/")
    }

    private static func isInside(_ path: String, _ folder: String) -> Bool {
        path.hasPrefix(folder + "/") || realPath(path).lowercased().hasPrefix(realPath(folder).lowercased() + "/")
    }

    public struct Places: Sendable {
        public var shared: [String] = []
        public var unclear: [String] = []
        public var sharedFonts = 0
        public var present: Set<String> = []
    }

    public func places(for contents: BackupContents, fontLibrary: String?, library: String?, isShared: Bool, ownFile: String? = nil, waiting: String?, fonts: Bool, merging: Bool) -> Places {
        let fm = FileManager.default
        var places = Places()
        if merging {
            let data = userData(from: contents, fontLibrary: fonts ? fontLibrary : nil)
            places.present = Set((data.folders.map(\.path) + data.fontFiles).filter { fm.fileExists(atPath: $0) })
        }
        guard fonts else { return places }
        let current = library.map { Self.realPath($0).lowercased() }
        if let library, isShared || SyncPlace.isShared(URL(fileURLWithPath: library, isDirectory: true), ownFile: ownFile) { places.shared.append(library) }
        if let waiting { places.unclear.append(waiting) }
        var checked = Set<String>()
        func check(_ path: String) {
            var folder = Self.realPath(path)
            while folder.count > 1, checked.insert(folder.lowercased()).inserted {
                var info = stat()
                if folder.lowercased() != current {
                    if lstat(folder + "/" + SyncFolder.name, &info) == 0 { places.shared.append(folder) }
                    else if errno != ENOENT, errno != ENOTDIR { places.unclear.append(folder) }
                }
                folder = (folder as NSString).deletingLastPathComponent
            }
        }
        // A library still arriving from a cloud service can lack the folder that shows it's shared.
        let saved = fontLibraries(of: contents, restoringInto: nil).restored
        if !saved.isEmpty {
            check(saved)
            let real = Self.realPath(saved)
            if real.lowercased() != current, !places.shared.contains(where: { Self.isInside(real + "/font", $0) }), SyncPlace.providerName(for: real + "/") != nil || ActivationEngine.cloudService(ofPath: real + "/") != nil {
                places.unclear.append(saved)
            }
        }
        let libraries = fontLibraries(of: contents, restoringInto: fontLibrary)
        let targets = contents.manifest.fonts.filter { $0.archivePath != nil }.map { restoredPath(expand($0.path), libraries: libraries) }
        let byFolder = Dictionary(grouping: targets) { ($0 as NSString).deletingLastPathComponent }
        for (folder, targets) in byFolder {
            check(folder)
            if let fallback = fallbackPath(for: targets[0]) { check((fallbackFolder.path + "/" + fallback as NSString).deletingLastPathComponent) }
        }
        for targets in byFolder.values {
            guard places.shared.contains(where: { Self.isInside(targets[0], $0) }), !places.unclear.contains(where: { Self.isInside(targets[0], $0) }) else { continue }
            places.sharedFonts += targets.count { !fm.fileExists(atPath: $0) }
        }
        return places
    }

    @concurrent
    public func restoreFonts(_ contents: BackupContents, fontLibrary: String? = nil, keepingOutOf shared: [String] = [], progress: @escaping @Sendable (Int, Int) -> Void) async -> FontRestoreResult {
        let fm = FileManager.default
        var result = FontRestoreResult()
        let data = userData(from: contents, fontLibrary: fontLibrary)
        let roots = fontLocations(watching: data.folders, fontLibrary: data.fontLibraryPath)
        let libraries = fontLibraries(of: contents, restoringInto: fontLibrary)
        let fonts = contents.manifest.fonts.filter { $0.archivePath != nil }
        for (index, font) in fonts.enumerated() {
            if Task.isCancelled {
                result.cancelled = true
                break
            }
            progress(index, fonts.count)
            let target = restoredPath(expand(font.path), libraries: libraries)
            // A backup is a file anyone could have made: only font files go back, only into font locations, and never from outside the unzipped folder.
            guard FontFormat.isFontFile(target), let source = Self.archivedFile(font.archivePath!, in: contents.folder) else {
                result.failed += 1
                continue
            }
            if Self.isPlainPath(target), fm.fileExists(atPath: target) {
                result.skipped += 1
                continue
            }
            if font.isOff == true, Self.isFontLocation(target, in: roots), target.hasPrefix(locations.userFonts.path + "/"),
               let folder = try? locations.inactiveFolderForNewFiles() {
                let parked = ActivationEngine.uniqueURL(for: (target as NSString).lastPathComponent, in: folder).path
                if (try? Self.place(source, at: parked)) != nil {
                    result.restored += 1
                    result.restoredPaths.insert(parked)
                    result.turningOff[parked] = target
                    continue
                }
            }
            // Security: a backup's own fonts never go to other Macs through a shared library without a yes.
            let staysOut = shared.contains { Self.isInside(target, $0) }
            if !staysOut, Self.isFontLocation(target, in: roots), canGoBack(target), (try? Self.place(source, at: target)) != nil {
                result.restored += 1
                result.restoredPaths.insert(target)
                continue
            }
            guard let relative = fallbackPath(for: target) else {
                result.failed += 1
                continue
            }
            let fallback = fallbackFolder.appendingPathComponent(relative, isDirectory: false).path
            guard !shared.contains(where: { Self.isInside(fallback, $0) }) else {
                result.failed += 1
                continue
            }
            if fm.fileExists(atPath: fallback) {
                result.skipped += 1
                result.fallbackPaths[target] = fallback
            } else if (try? Self.place(source, at: fallback)) != nil {
                result.fallback += 1
                result.newFallbackPaths.insert(fallback)
                result.fallbackPaths[target] = fallback
            } else {
                result.failed += 1
            }
        }
        progress(fonts.count, fonts.count)
        return result
    }

    private func canGoBack(_ path: String) -> Bool {
        guard !ActivationEngine.isProtected(path) else { return false }
        let parent = (path as NSString).deletingLastPathComponent
        return !path.hasPrefix("/Applications/") || FileManager.default.fileExists(atPath: parent)
    }

    func fallbackPath(for path: String) -> String? {
        let prefix = home.path + "/"
        let relative = path.hasPrefix(prefix) ? path.dropFirst(prefix.count) : Substring(path)
        let parts = relative.split(separator: "/").filter { $0 != "." && $0 != ".." }
        return parts.isEmpty ? nil : parts.joined(separator: "/")
    }

    private func fontLocations(watching folders: [WatchedFolder], fontLibrary: String) -> [String] {
        let paths = [
            locations.userFonts.path, locations.allUsersFonts.path, locations.inactiveFolder.path,
            "/Library/Application Support/Adobe/Fonts", home.appendingPathComponent("Library/Application Support/Adobe/Fonts").path,
        ] + folders.map(\.path) + (fontLibrary.isEmpty ? [] : [fontLibrary])
        return paths.filter { Self.isPlainPath($0) && !ActivationEngine.isProtected($0 + "/") }
    }

    func restoredPath(_ path: String) -> String {
        locations.formerInactiveFolders.reduce(path) { path, former in Self.move(path, from: former.path, to: locations.inactiveFolder.path) }
    }

    private func restoredPath(_ path: String, libraries: (backup: String, restored: String)) -> String {
        let path = restoredPath(path)
        return locations.isInInactiveFolder(path) ? path : Self.move(path, from: libraries.backup, to: libraries.restored)
    }

    func fontLibraries(of contents: BackupContents, restoringInto target: String?) -> (backup: String, restored: String) {
        let saved = contents.userData.fontLibraryPath
        let destination = target.flatMap { $0.isEmpty ? nil : $0 }
        guard !saved.isEmpty else { return ("", destination ?? "") }
        let backup = Self.move(saved, from: contents.manifest.home, to: home.path)
        if !contents.userData.installsIntoFontLibrary, contents.userData.fontLibraryLocation != nil {
            return ("", destination ?? backup)
        }
        let current = backup == locations.formerDefaultFontLibrary.path ? locations.defaultFontLibrary.path : backup
        return (backup, destination ?? current)
    }

    private static func isFontLocation(_ path: String, in roots: [String]) -> Bool {
        guard isPlainPath(path), FontFormat.isFontFile(path), !ActivationEngine.isProtected(path) else { return false }
        return roots.contains { path.hasPrefix($0 + "/") } || path.firstMatch(of: #/^/Applications/Adobe [^/]+/Fonts//#) != nil
    }

    static func isPlainPath(_ path: String) -> Bool {
        guard path.hasPrefix("/"), path.count > 1 else { return false }
        return path.dropFirst().split(separator: "/", omittingEmptySubsequences: false).allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
    }

    private static func archivedFile(_ archivePath: String, in folder: URL) -> URL? {
        guard isPlainPath("/" + archivePath) else { return nil }
        let parts = archivePath.split(separator: "/")
        var url = folder
        for (index, part) in parts.enumerated() {
            let isLast = index == parts.count - 1
            url = url.appendingPathComponent(String(part), isDirectory: !isLast)
            var info = stat()
            guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == (isLast ? S_IFREG : S_IFDIR) else { return nil }
        }
        return url
    }

    private static func place(_ source: URL, at path: String) throws {
        let fm = FileManager.default
        let target = URL(fileURLWithPath: path, isDirectory: false)
        try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.copyItem(at: source, to: target)
    }

    public func userData(from contents: BackupContents, fontLibrary: String? = nil, fallbackPaths: [String: String] = [:]) -> UserData {
        let oldHome = contents.manifest.home
        let libraries = fontLibraries(of: contents, restoringInto: fontLibrary)
        func map(_ path: String) -> String {
            restoredPath(Self.move(path, from: oldHome, to: home.path), libraries: libraries)
        }
        func map(_ dictionary: [String: String]) -> [String: String] {
            Dictionary(dictionary.map { (map($0.key), map($0.value)) }, uniquingKeysWith: { first, _ in first })
        }
        var data = contents.userData
        data.departure = nil
        data.folders = data.folders.map { folder in
            var folder = folder
            folder.path = map(folder.path)
            return folder
        }
        data.fontFiles = data.fontFiles.map(map)
        data.missingFontFiles = [:]
        data.fontLibraryPath = libraries.restored
        // Records only about fonts in font locations or among the files the user added: activating moves a file back to the folder its record names, so a backup's records must not lead anywhere else.
        let roots = fontLocations(watching: data.folders, fontLibrary: data.fontLibraryPath)
        func isFont(_ path: String) -> Bool { Self.isFontLocation(path, in: roots) }
        func isFont(_ path: String, in folder: URL) -> Bool { path.hasPrefix(folder.path + "/") && isFont(path) }
        let fontLibrary = data.fontLibraryPath.isEmpty ? nil : URL(fileURLWithPath: data.fontLibraryPath, isDirectory: true)
        data.records.installedCopies = map(data.records.installedCopies).filter { copy, origin in
            (isFont(copy, in: locations.userFonts) || fontLibrary.map { isFont(copy, in: $0) } == true) && isFont(origin)
        }
        let added = Set(data.fontFiles)
        let copied = data.records.office.isEmpty ? data.records.copiedSources : Set(data.records.office.keys)
        let sources = copied?.intersection(data.records.inPlace)
        data.records.office = [:]
        data.records.inPlace = Set(data.records.inPlace.map(map).filter { path in
            isFont(path) || added.contains(path) && Self.isPlainPath(path) && FontFormat.isFontFile(path) && !ActivationEngine.isProtected(path)
        })
        data.records.copiedSources = sources.map { Set($0.map(map)).intersection(data.records.inPlace) }
        if !fallbackPaths.isEmpty {
            data.fontFiles = data.fontFiles.map { fallbackPaths[$0] ?? $0 }
            data.records.inPlace = Set(data.records.inPlace.map { fallbackPaths[$0] ?? $0 })
            data.records.copiedSources?.subtract(fallbackPaths.keys)
        }
        data.records.temporary = [:]
        data.records.appFolderOrigins = map(data.records.appFolderOrigins).filter { isFont($0.key, in: locations.inactiveFolder) && isFont($0.value) }
        return data
    }

    public static func mergedRecords(
        current: ActivationRecords, backup: ActivationRecords, written: Set<String> = [], exists: (String) -> Bool,
        identical: (String, String) -> Bool = ActivationEngine.isIdenticalCopy(_:of:), isOnlineOnly: (String) -> Bool = { _ in false }
    ) -> (records: ActivationRecords, reactivate: [String]) {
        var records = current
        records.installedCopies = current.installedCopies.filter { exists($0.key) }
        for (copy, origin) in backup.installedCopies where records.installedCopies[copy] == nil && exists(copy) && exists(origin) {
            // A different file this Mac already had at that path is no copy, and Cicero mustn't treat it as one.
            guard written.contains(copy) || identical(copy, origin) else { continue }
            records.installedCopies[copy] = origin
        }
        records.appFolderOrigins = current.appFolderOrigins.filter { exists($0.key) }
        // Only the ones this restore put back: activating would move a file this Mac already had into that app's folder, where the app's uninstaller removes it.
        for (path, origin) in backup.appFolderOrigins where records.appFolderOrigins[path] == nil && written.contains(path) && exists(path) {
            records.appFolderOrigins[path] = origin
        }
        var reactivate: [String] = []
        for path in backup.inPlace.sorted() where !current.inPlace.contains(path) && exists(path) {
            // The scan skips a file the cloud service keeps off the Mac: kept on record, it goes back on once it's downloaded.
            if isOnlineOnly(path) { records.inPlace.insert(path) } else { reactivate.append(path) }
        }
        return (records, reactivate)
    }
}

enum Archive {
    static func zip(_ folder: URL, to destination: URL) async throws {
        try await ditto(["-c", "-k", "--keepParent", "--norsrc", folder.path, destination.path])
    }

    static func unzippedSize(of archive: URL) -> Int64? {
        guard let file = try? FileHandle(forReadingFrom: archive) else { return nil }
        defer { try? file.close() }
        guard let length = try? file.seekToEnd(), length >= 22 else { return nil }
        func read(_ offset: UInt64, _ count: Int) -> [UInt8]? {
            guard offset <= length, UInt64(count) <= length - offset, (try? file.seek(toOffset: offset)) != nil,
                  let data = try? file.read(upToCount: count), data.count == count else { return nil }
            return [UInt8](data)
        }
        func number(_ bytes: [UInt8], _ at: Int, _ size: Int) -> UInt64 {
            (0..<size).reduce(UInt64(0)) { $0 | UInt64(bytes[at + $1]) << (8 * UInt64($1)) }
        }
        let tailStart = length - min(length, 65_557)
        guard let tail = read(tailStart, Int(length - tailStart)),
              let end = stride(from: tail.count - 22, through: 0, by: -1).first(where: { number(tail, $0, 4) == 0x0605_4b50 })
        else { return nil }
        var entries = number(tail, end + 10, 2), directorySize = number(tail, end + 12, 4), directoryStart = number(tail, end + 16, 4)
        if entries == 0xFFFF || directorySize == 0xFFFF_FFFF || directoryStart == 0xFFFF_FFFF {
            guard end >= 20, number(tail, end - 20, 4) == 0x0706_4b50,
                  let record = read(number(tail, end - 12, 8), 56), number(record, 0, 4) == 0x0606_4b50 else { return nil }
            entries = number(record, 32, 8)
            directorySize = number(record, 40, 8)
            directoryStart = number(record, 48, 8)
        }
        guard directorySize <= 1 << 30, let directory = read(directoryStart, Int(directorySize)) else { return nil }
        var total: UInt64 = 0
        var at = 0
        for _ in 0..<entries {
            guard at + 46 <= directory.count, number(directory, at, 4) == 0x0201_4b50 else { return nil }
            var size = number(directory, at + 24, 4)
            let name = Int(number(directory, at + 28, 2)), extra = Int(number(directory, at + 30, 2)), comment = Int(number(directory, at + 32, 2))
            guard at + 46 + name + extra + comment <= directory.count else { return nil }
            if size == 0xFFFF_FFFF {
                var field = at + 46 + name
                let end = field + extra
                while field + 4 <= end {
                    let id = number(directory, field, 2), fieldSize = Int(number(directory, field + 2, 2))
                    guard field + 4 + fieldSize <= end else { return nil }
                    if id == 1 {
                        guard fieldSize >= 8 else { return nil }
                        size = number(directory, field + 4, 8)
                        break
                    }
                    field += 4 + fieldSize
                }
            }
            total = total.addingReportingOverflow(size).overflow ? .max : total + size
            at += 46 + name + extra + comment
        }
        return Int64(clamping: total)
    }

    static func unzip(_ archive: URL, to folder: URL) async throws {
        try await ditto(["-x", "-k", archive.path, folder.path])
    }

    private static func ditto(_ arguments: [String]) async throws {
        let result = try await Process.run("/usr/bin/ditto", arguments)
        try Task.checkCancellation()
        guard result.status == 0 else { throw LibraryBackup.Failure.archive }
    }
}

extension UserData {
    var forBackup: Self {
        var copy = self
        copy.pendingShare = nil
        copy.shareLocation = nil
        copy.syncCommit = nil
        copy.departure = nil
        copy.tagRenames = nil
        copy.records.sharedActivations = [:]
        copy.records.copiedSources = records.inPlace.intersection(records.office.keys)
        copy.records.office = [:]
        copy.records.transfer = nil
        copy.records.unsettled = [:]
        return copy
    }
}
