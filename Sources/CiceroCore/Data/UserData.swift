import Foundation

public struct UserData: Codable, Equatable, Sendable {
    // Raised with each key an older build would drop when it saves: an older build then leaves the file alone, rather than lose what only newer ones know.
    public static let currentVersion = 7
    public static var newerVersionMessage: String { String(localized: "This library was saved by a newer version of Cicero. Update Cicero to make changes.") }
    public static var unreadableMessage: String { String(localized: "Cicero can’t read its saved data, so changes won’t be saved. Check the disk, then reopen Cicero.") }
    public static var lockUnavailableMessage: String { String(localized: "Cicero couldn’t lock its data folder, so changes won’t be saved. Check permissions and disk space, then reopen Cicero.") }

    public var version = currentVersion
    public var isFromNewerVersion: Bool { version > Self.currentVersion }
    var needsLibraryBackup: Bool {
        syncCommit != nil || pendingShare != nil || shareLocation != nil || !records.sharedActivations.isEmpty ||
            departure != nil || records.officePreference != nil || records.pendingOffice != nil ||
            !records.office.isEmpty || records.transfer != nil || !records.unsettled.isEmpty ||
            folders.contains { $0.inOffice != nil }
    }

    // Only the Temporary default, a Smart Folder group, Weight, Width, Figures, newer Kind or Status value or the CFF2 Format needs 5: a version 4 build would drop or misread it when it saves.
    public var savedVersion: Int {
        if importsIntoLibrary != installsIntoFontLibrary || folders.contains(where: { $0.inOffice != nil }) { return 7 }
        if needsLibraryBackup { return 6 }
        if activatesTemporarily { return 5 }
        let newerFields: Set<SmartRule.Field> = [.group, .weight, .width, .figures]
        let newerKinds: Set<String> = ["color", "opticalSize"]
        return smartSets.contains {
            $0.rules.contains {
                newerFields.contains($0.field) || ($0.field == .kind && newerKinds.contains($0.value))
                    || ($0.field == .status && ["hasActive", "hasInactive"].contains($0.value))
                    || ($0.field == .format && $0.value == FontFormat.openTypePostScript2.rawValue)
            }
        } ? 5 : 4
    }

    static func version(of file: Data) -> Int {
        struct Saved: Decodable { var version: Int? }
        return (try? JSONDecoder().decode(Saved.self, from: file))?.version ?? 0
    }

    public static func isFromNewerVersion(_ file: Data) -> Bool {
        version(of: file) > currentVersion
    }
    public var folders: [WatchedFolder] = []
    public var folderNames: [String: String] = [:]
    public var fontFiles: [String] = []
    public var missingFontFiles: [String: Date] = [:]
    public var sets: [FontSet] = []
    public var smartSets: [SmartSet] = []
    public var tags: [String] = []
    public var familyTags: [String: [String]] = [:]
    public var tagColors: [String: TagColor] = [:]
    public var familyRatings: [String: Int] = [:]
    var tagRenames: [String: String]?
    public var pendingShare: JoinOffer?
    public var departure: LibraryDeparture?
    public var shareLocation: UUID?
    var syncCommit: UUID?
    public var familyNotes: [String: String] = [:]
    public var activations: [String: ActivationHistory] = [:]
    public var licenseStatusesAdded = true
    public var formerLicenseTagsRemoved = true
    public var fontLibraryLocationChecked = true
    public var foundryOverrides: [String: String] = [:]
    public var foundryRenames: [String: String] = [:]
    public var classifications: [String] = []
    public var classificationOverrides: [String: String] = [:]
    public var classificationRenames: [String: String] = [:]
    public var customCharacterSets: [CustomCharacterSet] = []
    public var sidebar = SidebarPreferences()
    public var installMethod: InstallMethod = .copy
    public var importsIntoLibrary = false
    public var installsIntoFontLibrary = false
    public var fontLibraryPath = ""
    public var duplicateHandling: DuplicateHandling = .ask
    public var asksBeforeActivatingMany = true
    public static let manyFamilies = 100
    public func asksBeforeActivating(_ families: Int) -> Bool { asksBeforeActivatingMany && families > Self.manyFamilies }
    public var showSystemFonts = true
    public var showAdobeAppFolders = true
    public var showCreativeCloudFonts = true
    public var activatesTemporarily = false
    public var activatesDocumentFonts = false
    public var activatesLocationFonts = false
    public var records = ActivationRecords()

    public init() {}

    public static let licenseTags: [(name: String, color: TagColor)] = [
        ("Licensed", .green), ("Unlicensed", .red), ("Open Source", .blue), ("Trial", .orange),
    ]

    public static let formerLicenseTags: [(name: String, color: TagColor)] = [
        ("Licensed + Non-Commercial", .sand), ("Partially Licensed", .yellow), ("Public Domain", .purple),
    ]

    public mutating func updateLicenseTags() {
        if !licenseStatusesAdded {
            licenseStatusesAdded = true
            formerLicenseTagsRemoved = true
            removeUnusedTags([TagColor.red, .yellow, .green].map { ($0.rawValue.capitalized, $0) })
            let missing = Self.licenseTags.filter { !tags.contains($0.name) }
            tags.insert(contentsOf: missing.map(\.name), at: 0)
            for tag in missing { tagColors[tag.name] = tag.color }
        }
        if !formerLicenseTagsRemoved {
            formerLicenseTagsRemoved = true
            removeUnusedTags(Self.formerLicenseTags)
        }
    }

    private mutating func removeUnusedTags(_ candidates: [(name: String, color: TagColor)]) {
        let used = Set(familyTags.values.joined())
            .union(smartSets.flatMap(\.leafRules).filter { $0.field == .tag }.map(\.value))
        for (name, color) in candidates {
            guard tags.contains(name), tagColors[name] == color, !used.contains(name) else { continue }
            tags.removeAll { $0 == name }
            tagColors[name] = nil
            sidebar.forget("tag.\(name)")
        }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = UserData()
        func value<T: Decodable>(_ key: CodingKeys, _ fallback: T) throws -> T {
            try c.decodeIfPresent(T.self, forKey: key) ?? fallback
        }
        version = try value(.version, d.version)
        folders = try value(.folders, d.folders)
        folderNames = try value(.folderNames, d.folderNames)
        fontFiles = try value(.fontFiles, d.fontFiles).filter(FontFormat.isFontFile)
        missingFontFiles = try value(.missingFontFiles, d.missingFontFiles)
        sets = try value(.sets, d.sets)
        smartSets = try value(.smartSets, d.smartSets)
        tags = try value(.tags, d.tags)
        familyTags = try value(.familyTags, d.familyTags)
        tagColors = try value(.tagColors, [String: String]()).compactMapValues(TagColor.init(rawValue:))
        familyRatings = try value(.familyRatings, d.familyRatings).filter { (1...5).contains($0.value) }
        tagRenames = try c.decodeIfPresent([String: String].self, forKey: .tagRenames)
        departure = try c.decodeIfPresent(LibraryDeparture.self, forKey: .departure)
        pendingShare = try c.decodeIfPresent(JoinOffer.self, forKey: .pendingShare)
        shareLocation = try c.decodeIfPresent(UUID.self, forKey: .shareLocation)
        syncCommit = try c.decodeIfPresent(UUID.self, forKey: .syncCommit)
        familyNotes = try value(.familyNotes, d.familyNotes).filter { !$0.value.isEmpty }
        activations = try value(.activations, d.activations)
        licenseStatusesAdded = try value(.licenseStatusesAdded, false)
        formerLicenseTagsRemoved = try value(.formerLicenseTagsRemoved, false)
        fontLibraryLocationChecked = try value(.fontLibraryLocationChecked, false)
        foundryOverrides = try value(.foundryOverrides, d.foundryOverrides)
        foundryRenames = try value(.foundryRenames, d.foundryRenames)
        classifications = try value(.classifications, d.classifications)
        classificationOverrides = try value(.classificationOverrides, d.classificationOverrides)
        classificationRenames = try value(.classificationRenames, d.classificationRenames)
        customCharacterSets = try value(.customCharacterSets, d.customCharacterSets)
        sidebar = try value(.sidebar, d.sidebar)
        installMethod = try value(.installMethod, String?.none).map { InstallMethod(rawValue: $0) ?? .ask } ?? d.installMethod
        installsIntoFontLibrary = try value(.installsIntoFontLibrary, d.installsIntoFontLibrary)
        importsIntoLibrary = try value(.importsIntoLibrary, installsIntoFontLibrary)
        fontLibraryPath = try value(.fontLibraryPath, d.fontLibraryPath)
        duplicateHandling = try value(.duplicateHandling, String?.none).flatMap(DuplicateHandling.init(rawValue:)) ?? d.duplicateHandling
        asksBeforeActivatingMany = try value(.asksBeforeActivatingMany, d.asksBeforeActivatingMany)
        showSystemFonts = try value(.showSystemFonts, d.showSystemFonts)
        showAdobeAppFolders = try value(.showAdobeAppFolders, d.showAdobeAppFolders)
        showCreativeCloudFonts = try value(.showCreativeCloudFonts, d.showCreativeCloudFonts)
        activatesTemporarily = try value(.activatesTemporarily, d.activatesTemporarily)
        activatesDocumentFonts = try value(.activatesDocumentFonts, d.activatesDocumentFonts)
        activatesLocationFonts = try c.decodeIfPresent(Bool.self, forKey: .activatesLocationFonts)
            ?? formerLocationsAllActive(c.decodeIfPresent([FormerFolder].self, forKey: .folders) ?? [])
        records = try value(.records, d.records)
        repairHierarchy()
        absorbNestedFolders()
    }

    private struct FormerFolder: Decodable {
        let id: UUID
        let appName: String?
        let isActive: Bool?
    }

    private func formerLocationsAllActive(_ former: [FormerFolder]) -> Bool {
        let own = former.filter { !WatchedFolder.builtInIDs.contains($0.id) && $0.id != fontLibraryLocation?.id && $0.appName == nil }
        return !own.isEmpty && own.allSatisfy { $0.isActive == true }
    }

    public static let missingFileGrace: TimeInterval = 30 * 24 * 60 * 60

    public mutating func noteGoneFiles(_ gone: Set<String>, at now: Date = Date()) {
        var missing = missingFontFiles.filter { gone.contains($0.key) }
        for path in gone where missing[path] == nil && fontFiles.contains(path) { missing[path] = now }
        let expired = Set(missing.filter { now.timeIntervalSince($0.value) > Self.missingFileGrace }.keys)
        if !expired.isEmpty {
            fontFiles.removeAll(where: expired.contains)
            missing = missing.filter { !expired.contains($0.key) }
        }
        if missing != missingFontFiles { missingFontFiles = missing }
    }

    public func differs(besidesSidebar other: UserData) -> Bool {
        var other = other
        other.sidebar = sidebar
        return self != other
    }

    public func lists(_ family: Family) -> Bool {
        (showSystemFonts || family.state != .system) && (showCreativeCloudFonts || !family.isAdobeFonts)
    }

    public func scannedFolders(appFolders: @autoclosure () -> [WatchedFolder] = WatchedFolder.appFontFolders()) -> [WatchedFolder] {
        folders + (showAdobeAppFolders ? appFolders() : []) + [fontLibrary].compactMap(\.self)
    }

    public var fontLibrary: WatchedFolder? {
        guard installsIntoFontLibrary, !fontLibraryPath.isEmpty else { return nil }
        return WatchedFolder(id: WatchedFolder.fontLibraryID, path: fontLibraryPath)
    }

    public var formerFontLibrary: URL? {
        guard !installsIntoFontLibrary, !fontLibraryPath.isEmpty else { return nil }
        return URL(fileURLWithPath: fontLibraryPath, isDirectory: true).standardizedFileURL
    }

    @concurrent
    public func canResumeFontLibrary(at url: URL, locations: Locations) async -> Bool {
        formerFontLibrary == url && refusalToResumeLibrary(at: url, locations: locations) == nil
    }

    private func refusalToResumeLibrary(at url: URL, locations: Locations) -> String? {
        guard FileManager.default.fileExists(atPath: url.path) else { return String(localized: "Choose a folder.") }
        let location = fontLibraryLocation?.id
        let watched = scannedFolders().filter { $0.id != location }
        return ActivationEngine.refusal(forFontLibraryAt: url, current: nil, folders: watched, locations: locations)
    }

    public mutating func resumeFontLibrary(at url: URL, locations: Locations) -> String? {
        if let reason = refusalToResumeLibrary(at: url, locations: locations) { return reason }
        takeBackFontLibrary()
        installsIntoFontLibrary = true
        return nil
    }

    public var fontLibraryLocation: WatchedFolder? {
        guard !fontLibraryPath.isEmpty else { return nil }
        // Without isDirectory, URL asks the disk, and a server that stopped answering holds up the launch.
        let path = URL(fileURLWithPath: fontLibraryPath, isDirectory: true).standardizedFileURL.path
        return folders.first { $0.url.standardizedFileURL.path == path }
    }

    @discardableResult
    public mutating func keepFontLibraryAsLocation(hasFonts: Bool) -> WatchedFolder? {
        guard hasFonts, !fontLibraryPath.isEmpty, fontLibraryLocation == nil else { return nil }
        let location = WatchedFolder(path: fontLibraryPath)
        folders.append(location)
        if let given = folderNames[WatchedFolder.fontLibraryID.uuidString] { folderNames[location.id.uuidString] = given }
        return location
    }

    @discardableResult
    public mutating func takeBackFontLibrary() -> WatchedFolder? {
        guard let location = fontLibraryLocation else { return nil }
        folders.removeAll { $0.id == location.id }
        folderNames[location.id.uuidString] = nil
        sidebar.forget("folder.\(location.id)")
        return location
    }

    public mutating func keepFormerFontLibraryAsLocation(hasFonts: (URL) -> Bool) {
        guard !fontLibraryLocationChecked else { return }
        fontLibraryLocationChecked = true
        guard !installsIntoFontLibrary, !fontLibraryPath.isEmpty else { return }
        keepFontLibraryAsLocation(hasFonts: hasFonts(URL(fileURLWithPath: fontLibraryPath, isDirectory: true)))
    }

    public func named(_ folder: WatchedFolder) -> WatchedFolder {
        var folder = folder
        folder.customName = folderNames[folder.id.uuidString]
        if folder.customName == nil, folder.id != WatchedFolder.fontLibraryID, folder.id == fontLibraryLocation?.id {
            folder.isFormerFontLibrary = true
        }
        return folder
    }

    public var namedFolders: [WatchedFolder] { folders.map(named) }

    public mutating func recordActivations(from old: Library, to new: Library, at date: Date = Date()) {
        recordActivations(new.newlyActive(since: old), at: date)
    }

    public mutating func recordActivations(_ names: [String], at date: Date = Date()) {
        for name in names {
            var history = activations[name] ?? ActivationHistory()
            history.count += 1
            history.last = date
            activations[name] = history
        }
    }

    public var orderedTags: [String] {
        sidebar.ordered(tags, in: "tags") { "tag.\($0)" }
    }

    public func tags(of family: String) -> [String] {
        tags(of: family, in: orderedTags)
    }

    public func tags(of family: String, in order: [String]) -> [String] {
        guard let names = familyTags[family], !names.isEmpty else { return [] }
        return order.filter(names.contains)
    }
}

extension Library {
    public struct ActivationChanges: Sendable {
        public let activated: [String]
        public let added: [LibraryFace]
        public let away: Set<String>
    }

    fileprivate func newlyActive(since old: Library) -> [String] {
        guard !old.families.isEmpty else { return [] }
        let isBack = isBack(old)
        return families.compactMap { family in
            guard family.hasActive, family.state != .system, !old.offlineFamilies.contains(family.id),
                  old.family(family.id)?.hasActive != true, !family.faces.contains(where: { isBack($0.first().face.path) }) else { return nil }
            return family.id
        }
    }

    public func activationChanges(since old: Library, locations: Locations) -> ActivationChanges {
        guard !hasSameSnapshot(as: old) else { return ActivationChanges(activated: [], added: [], away: []) }
        var away = Set(old.onlineOnlyFiles.values.joined()).union(old.neverOnDisk).union(old.offlinePaths)
        var added: [LibraryFace] = []
        for family in families {
            let previous = old.family(family.id)
            if let previous, previous.isIdentical(to: family) { continue }
            let former = Set(previous?.faces.map { $0.first().face.path } ?? [])
            added.append(contentsOf: family.faces.map { $0.first() }.filter { !former.contains($0.face.path) })
        }
        away.formUnion(added.map(\.face.path).filter(isBack(old)))
        if !added.isEmpty {
            let rows = old.families.flatMap(\.faces).map { $0.first() }, known = Set(rows.map(\.face.path))
            let shown = Dictionary(rows.flatMap { row in row.otherCopies.map { ($0, row.face.path) } }, uniquingKeysWith: { first, _ in first })
            added.removeAll { face in
                let path = face.face.path
                let isKnownCopy = !away.contains(path) && shown[path].map { offlinePaths.contains($0) || FileManager.default.fileExists(atPath: $0) } == true
                return known.contains(path) || isKnownCopy || locations.isInInactiveFolder(path) || WatchedFolder.detectAppName(forPath: path) != nil
            }
        }
        return ActivationChanges(activated: newlyActive(since: old), added: added, away: away)
    }
}

public struct ActivationHistory: Codable, Equatable, Sendable {
    public var count = 0
    public var last: Date?

    public init(count: Int = 0, last: Date? = nil) {
        self.count = count
        self.last = last
    }
}

public enum TagColor: String, Codable, CaseIterable, Sendable {
    case red, orange, yellow, green, blue, purple, gray, sand

    public static func next(after taken: some Sequence<TagColor>) -> TagColor {
        let used = Set(taken)
        return allCases.first { !used.contains($0) } ?? .red
    }
}

public struct WatchedFolder: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var path: String
    public var appName: String?
    public var apps: [LinkedApp]
    public var showsSubfolders: Bool?
    public var inOffice: Bool?
    public var customName: String?
    public var isFormerFontLibrary = false

    public static let inactiveFolderID = UUID(uuidString: "00000000-0000-0000-0000-0000000DEAD0")!
    public static let fontLibraryID = UUID(uuidString: "00000000-0000-0000-0000-000000F0711B")!
    public static let adobeAppsID = UUID(uuidString: "00000000-0000-0000-0000-00000000AD0B")!
    public static let adobeFontsID = UUID(uuidString: "00000000-0000-0000-0000-0000AD0BEF00")!
    public static let addedFilesID = UUID(uuidString: "00000000-0000-0000-0000-0000000ADDED")!
    public static let builtInIDs: Set = [inactiveFolderID, fontLibraryID, adobeAppsID, adobeFontsID, addedFilesID]

    public init(id: UUID = UUID(), path: String, appName: String? = nil, apps: [LinkedApp] = []) {
        self.id = id
        self.path = path
        self.appName = appName
        self.apps = apps
    }

    private enum CodingKeys: String, CodingKey { case id, path, appName, apps, showsSubfolders, inOffice }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        path = try container.decode(String.self, forKey: .path)
        appName = try container.decodeIfPresent(String.self, forKey: .appName)
        apps = try container.decodeIfPresent([LinkedApp].self, forKey: .apps) ?? []
        showsSubfolders = try container.decodeIfPresent(Bool.self, forKey: .showsSubfolders)
        inOffice = try container.decodeIfPresent(Bool.self, forKey: .inOffice)
    }

    public func isSwitched(like other: WatchedFolder) -> Bool {
        appName == other.appName && Set(apps.map(\.bundleID)) == Set(other.apps.map(\.bundleID))
    }

    public var url: URL { URL(fileURLWithPath: path, isDirectory: true) }

    public var displayName: String {
        if let customName { return customName }
        if id == Self.inactiveFolderID { return "Inactive" }
        if id == Self.fontLibraryID || isFormerFontLibrary { return "Cicero’s Library" }
        if id == Self.adobeAppsID { return "Proofing" }
        if id == Self.adobeFontsID { return "Adobe Fonts" }
        if id == Self.addedFilesID { return "Added Fonts" }
        let last = url.lastPathComponent
        guard isNamedAfterParent else { return last }
        return url.deletingLastPathComponent().lastPathComponent + " Fonts"
    }

    public var localizedDisplayName: String {
        if let customName { return customName }
        if id == Self.inactiveFolderID { return String(localized: "Inactive") }
        if id == Self.fontLibraryID || isFormerFontLibrary { return String(localized: "Cicero’s Library") }
        if id == Self.adobeAppsID { return String(localized: "Proofing") }
        if id == Self.adobeFontsID { return String(localized: "Adobe Fonts") }
        if id == Self.addedFilesID { return String(localized: "Added Fonts") }
        let last = url.lastPathComponent
        guard isNamedAfterParent else { return last }
        return String(localized: "\(url.deletingLastPathComponent().lastPathComponent) Fonts")
    }

    private var isNamedAfterParent: Bool {
        url.lastPathComponent.caseInsensitiveCompare("Fonts") == .orderedSame && url.deletingLastPathComponent().path != "/Volumes"
    }

    private static let adobeFolderSuffix = "/application support/adobe/fonts"

    public static func detectAppName(forPath path: String) -> String? {
        let lower = path.lowercased()
        if lower.hasSuffix(adobeFolderSuffix) || lower.contains(adobeFolderSuffix + "/") { return "Adobe" }
        guard lower.hasPrefix("/applications/") else { return nil }
        guard let match = path.firstMatch(of: #/^/Applications/Adobe ([^/]+?)(?: \d{4})?/Fonts(?:/|$)/#.ignoresCase()) else { return nil }
        return String(match.1)
    }

    public static func appFontFolders(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [WatchedFolder] {
        let fm = FileManager.default
        var paths = [
            "/Library/Application Support/Adobe/Fonts",
            home.appendingPathComponent("Library/Application Support/Adobe/Fonts").path,
        ]
        let apps = (try? fm.contentsOfDirectory(atPath: "/Applications")) ?? []
        for app in apps.sorted() where app.hasPrefix("Adobe ") {
            paths.append("/Applications/\(app)/Fonts")
        }
        return paths.compactMap { path in
            var isDirectory: ObjCBool = false
            guard fm.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue,
                  let app = detectAppName(forPath: path)
            else { return nil }
            return WatchedFolder(id: adobeAppsID, path: path, appName: app)
        }
    }
}

public struct FontSet: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var parentID: UUID?
    public var families: [String]
    public var styles: [String: [String]]
    public var apps: [LinkedApp]

    public init(id: UUID = UUID(), name: String, parentID: UUID? = nil, families: [String] = [], styles: [String: [String]] = [:], apps: [LinkedApp] = []) {
        self.id = id
        self.name = name
        self.parentID = parentID
        self.families = families
        self.styles = styles
        self.apps = apps
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        parentID = try c.decodeIfPresent(UUID.self, forKey: .parentID)
        families = try c.decode([String].self, forKey: .families)
        styles = try c.decodeIfPresent([String: [String]].self, forKey: .styles) ?? [:]
        apps = try c.decodeIfPresent([LinkedApp].self, forKey: .apps) ?? []
    }

    public struct Lookup: Sendable {
        public let families: Set<String>
        public let styles: [String: Set<String>]

        public func contains(style: String, of family: String) -> Bool {
            families.contains(family) || (styles[family]?.contains(style) ?? false)
        }
    }

    public func lookup() -> Lookup {
        Lookup(families: Set(families), styles: styles.mapValues(Set.init))
    }

    public var memberFamilies: [String] {
        let existing = Set(families)
        return families + styles.filter { !$0.value.isEmpty && !existing.contains($0.key) }.keys.sorted()
    }

    public func contains(style: String, of family: String) -> Bool {
        families.contains(family) || (styles[family] ?? []).contains(style)
    }

    public mutating func add(families names: [String]) {
        var existing = Set(families)
        for name in names where existing.insert(name).inserted { families.append(name) }
        for name in names { styles[name] = nil }
    }

    public mutating func remove(families names: Set<String>) {
        families.removeAll { names.contains($0) }
        for name in names { styles[name] = nil }
    }

    public mutating func add(style: String, of family: String) {
        guard !families.contains(family) else { return }
        var list = styles[family] ?? []
        if !list.contains(style) { list.append(style) }
        styles[family] = list
    }

    public mutating func add(styles newStyles: [String: [String]]) {
        guard !newStyles.isEmpty else { return }
        let whole = Set(families)
        for (family, names) in newStyles where !whole.contains(family) {
            var list = styles[family] ?? []
            var existing = Set(list)
            for name in names where existing.insert(name).inserted { list.append(name) }
            if !list.isEmpty { styles[family] = list }
        }
    }

    public mutating func remove(style: String, of family: String, all: [String]) {
        let left: [String]
        if let index = families.firstIndex(of: family) {
            families.remove(at: index)
            left = all.filter { $0 != style }
        } else {
            left = (styles[family] ?? []).filter { $0 != style }
        }
        styles[family] = left.isEmpty ? nil : left
    }
}

public struct LinkedApp: Codable, Hashable, Identifiable, Sendable {
    public var bundleID: String
    public var name: String
    public var path: String

    public init(bundleID: String, name: String, path: String) {
        self.bundleID = bundleID
        self.name = name
        self.path = path
    }

    public var id: String { bundleID }
}

public struct SmartSet: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var parentID: UUID?
    public var matchAll: Bool
    public var rules: [SmartRule]

    public init(id: UUID = UUID(), name: String, parentID: UUID? = nil, matchAll: Bool = true, rules: [SmartRule] = [SmartRule()]) {
        self.id = id
        self.name = name
        self.parentID = parentID
        self.matchAll = matchAll
        self.rules = rules
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        parentID = try c.decodeIfPresent(UUID.self, forKey: .parentID)
        matchAll = try c.decode(Bool.self, forKey: .matchAll)
        rules = try c.decode([Readable<SmartRule>].self, forKey: .rules).compactMap(\.value)
            .filter { $0.field != .group || !$0.rules.isEmpty }
    }

    public var leafRules: [SmartRule] { rules.flatMap(\.leaves) }

    public mutating func updateRules(_ change: (inout SmartRule) -> Void) {
        for index in rules.indices { rules[index].updateLeaves(change) }
    }

    public mutating func removeRules(where remove: (SmartRule) -> Bool) {
        rules = Self.removing(rules, where: remove)
    }

    public static func removing(_ rules: [SmartRule], where remove: (SmartRule) -> Bool) -> [SmartRule] {
        rules.compactMap { rule in
            guard rule.field == .group else { return remove(rule) ? nil : rule }
            var group = rule
            group.rules = removing(rule.rules, where: remove)
            return group.rules.isEmpty ? nil : group
        }
    }
}

private struct Readable<Value: Decodable>: Decodable {
    var value: Value?

    init(from decoder: Decoder) throws {
        value = try? Value(from: decoder)
    }
}

public struct SmartRule: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var field: Field
    public var comparison: Comparison
    public var value: String
    public var matchAll = true
    public var rules: [SmartRule] = []

    public init(id: UUID = UUID(), field: Field = .name, comparison: Comparison? = nil, value: String = "") {
        self.id = id
        self.field = field
        self.comparison = comparison ?? field.comparisons[0]
        self.value = value
    }

    public static func group(matchAll: Bool, rules: [SmartRule]) -> SmartRule {
        var group = SmartRule(field: .group)
        group.matchAll = matchAll
        group.rules = rules
        return group
    }

    private enum CodingKeys: String, CodingKey {
        case id, field, comparison, value, matchAll, rules
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        field = try c.decode(Field.self, forKey: .field)
        comparison = try c.decode(Comparison.self, forKey: .comparison)
        value = try c.decode(String.self, forKey: .value)
        guard field == .group else { return }
        matchAll = try c.decodeIfPresent(Bool.self, forKey: .matchAll) ?? true
        rules = try c.decodeIfPresent([Readable<SmartRule>].self, forKey: .rules)?.compactMap(\.value).filter { $0.field != .group } ?? []
    }

    public var withNewIDs: SmartRule {
        var copy = self
        copy.id = UUID()
        copy.rules = rules.map(\.withNewIDs)
        return copy
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(field, forKey: .field)
        try c.encode(comparison, forKey: .comparison)
        try c.encode(value, forKey: .value)
        guard field == .group else { return }
        try c.encode(matchAll, forKey: .matchAll)
        try c.encode(rules, forKey: .rules)
    }

    public var leaves: [SmartRule] { field == .group ? rules.flatMap(\.leaves) : [self] }

    public var sidebarItem: SidebarItem? {
        switch field {
        case .tag: return .tag(value)
        case .set: return UUID(uuidString: value).map(SidebarItem.set)
        case .folder:
            let parts = value.split(separator: "/", maxSplits: 1).map(String.init)
            guard let id = parts.first.flatMap(UUID.init(uuidString:)) else { return nil }
            return parts.count > 1 ? .subfolder(id, parts[1]) : .folder(id)
        case .classification: return .classification(value)
        case .foundry where comparison != .contains: return .foundry(value)
        case .characterSet: return .characterSet(value)
        default: return nil
        }
    }

    public mutating func updateLeaves(_ change: (inout SmartRule) -> Void) {
        guard field == .group else { return change(&self) }
        for index in rules.indices { rules[index].updateLeaves(change) }
    }

    public enum Field: String, Codable, CaseIterable, Sendable {
        case name, foundry, designer, classification, tag, rating, note, hasNote, set, folder, status, kind, weight, width, figures, format, styles
        case feature, embedding
        case language, characterSet, added, timesActivated, lastActivated, group

        public static let offered = allCases.filter { $0 != .timesActivated && $0 != .lastActivated && $0 != .group }

        public var comparisons: [Comparison] {
            switch self {
            case .name: [.contains, .doesNotContain, .beginsWith, .is]
            case .foundry: [.is, .isNot, .contains]
            case .designer: [.contains, .doesNotContain, .is]
            case .note: [.contains, .doesNotContain]
            case .rating: [.is, .isNot, .greaterThan, .lessThan]
            case .weight, .width: [.is, .isNot, .lessThan, .notLessThan, .greaterThan, .notGreaterThan]
            case .styles, .timesActivated: [.is, .greaterThan, .lessThan]
            case .added, .lastActivated: [.inLast, .notInLast]
            default: [.is, .isNot]
            }
        }
    }

    public enum Comparison: String, Codable, Sendable {
        case contains, doesNotContain, beginsWith, `is`, isNot, greaterThan, notGreaterThan, lessThan, notLessThan, inLast, notInLast

        public var opposite: Comparison? {
            switch self {
            case .is: .isNot
            case .isNot: .is
            case .contains: .doesNotContain
            case .doesNotContain: .contains
            case .inLast: .notInLast
            case .notInLast: .inLast
            case .lessThan: .notLessThan
            case .notLessThan: .lessThan
            case .greaterThan: .notGreaterThan
            case .notGreaterThan: .greaterThan
            case .beginsWith: nil
            }
        }
    }
}

public enum SmartRuleValue {
    public static let statuses = ["active", "hasActive", "partial", "inactive", "hasInactive", "appOnly", "system"]
    public static let kinds = ["color", "italics", "monospaced", "opticalSize", "variable"]
    public static let figures = ["tabular", "proportional", "lining", "oldStyle"]
}

public struct CustomCharacterSet: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var characters: String

    public init(id: UUID = UUID(), name: String, characters: String) {
        self.id = id
        self.name = name
        self.characters = characters
    }

    public var setID: String { "custom.\(id.uuidString)" }
}

public struct SidebarPreferences: Codable, Equatable, Sendable {
    public mutating func mergeImportChanges(from previous: Self, current: Self) {
        let revealed = previous.hidden.subtracting(hidden)
        self = current
        hidden.subtract(revealed)
    }

    public var hidden: Set<String> = []
    public var collapsed: Set<String> = ["foundries", "characterSets", "charsetgroup.unicode", "charsetgroup.google"]
    public var expanded: Set<String> = []
    public var order: [String: [String]] = [:]

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = SidebarPreferences()
        hidden = try c.decodeIfPresent(Set<String>.self, forKey: .hidden) ?? d.hidden
        collapsed = try c.decodeIfPresent(Set<String>.self, forKey: .collapsed) ?? d.collapsed
        expanded = try c.decodeIfPresent(Set<String>.self, forKey: .expanded) ?? d.expanded
        order = try c.decodeIfPresent([String: [String]].self, forKey: .order) ?? d.order
    }

    public func ordered<T>(_ items: [T], in list: String, key: (T) -> String) -> [T] {
        guard let saved = order[list], !saved.isEmpty else { return items }
        let rank = Dictionary(saved.enumerated().map { ($1, $0) }, uniquingKeysWith: min)
        let placed = items.compactMap { item in rank[key(item)].map { (item, $0) } }
        return placed.sorted { $0.1 < $1.1 }.map(\.0) + items.filter { rank[key($0)] == nil }
    }

    public mutating func move(_ source: IndexSet, to destination: Int, shown: [String], all: [String], in list: String) {
        let moving = source.map { shown[$0] }
        var reordered = shown.indices.filter { !source.contains($0) }.map { shown[$0] }
        reordered.insert(contentsOf: moving, at: destination - source.count { $0 < destination })
        let isShown = Set(shown)
        var next = reordered.makeIterator()
        setOrder(all.map { isShown.contains($0) ? next.next() ?? $0 : $0 }, of: list)
    }

    public mutating func setOrder(_ keys: [String], of list: String) {
        var result = keys
        let present = Set(keys)
        var previous: String?
        for key in order[list] ?? [] {
            if !present.contains(key) {
                let index = previous.flatMap { result.firstIndex(of: $0) }.map { $0 + 1 } ?? 0
                result.insert(key, at: index)
            }
            previous = key
        }
        order[list] = result
    }

    public mutating func forget(_ key: String) {
        hidden.remove(key)
        collapsed.remove(key)
        expanded.remove(key)
        if key.hasPrefix("folder.") {
            let prefix = key + "/"
            expanded = expanded.filter { !$0.hasPrefix(prefix) }
        } else if key.hasPrefix("set.") {
            order.removeValue(forKey: "sets.\(key.dropFirst(4))")
        }
        for list in order.keys { order[list]?.removeAll { $0 == key } }
    }

    public mutating func rename(_ old: String, to new: String) {
        if hidden.remove(old) != nil { hidden.insert(new) }
        for list in order.keys { order[list] = order[list]?.map { $0 == old ? new : $0 } }
    }
}

public enum InstallMethod: String, Codable, CaseIterable, Sendable {
    case ask
    case copy
    case move
    case inPlace
}

public struct UnsettledEntry: Codable, Equatable, Sendable {
    public var wantOn: Bool
    public var inode: UInt64?
    public var size: Int64?
    public var modified: Int64?
    public var volumeUUID: String?
    public var after: [String]
    var activeClick: ActiveClick?
    public var handoff = false
    public var useCopy: Bool?
    var latePromotion: Bool?
    var allowInPlace: Bool?
    var trashRollback: Bool?
    var refresh: Bool?
    public var retry = false

    public init(
        wantOn: Bool,
        inode: UInt64? = nil,
        size: Int64? = nil,
        modified: Int64? = nil,
        volumeUUID: String? = nil,
        after: [String] = []
    ) {
        self.wantOn = wantOn
        self.inode = inode
        self.size = size
        self.modified = modified
        self.volumeUUID = volumeUUID
        self.after = after
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        wantOn = try c.decode(Bool.self, forKey: .wantOn)
        inode = try c.decodeIfPresent(UInt64.self, forKey: .inode)
        size = try c.decodeIfPresent(Int64.self, forKey: .size)
        modified = try c.decodeIfPresent(Int64.self, forKey: .modified)
        volumeUUID = try c.decodeIfPresent(String.self, forKey: .volumeUUID)
        activeClick = try c.decodeIfPresent(ActiveClick.self, forKey: .activeClick)
        handoff = try c.decodeIfPresent(Bool.self, forKey: .handoff) ?? false
        useCopy = try c.decodeIfPresent(Bool.self, forKey: .useCopy)
        latePromotion = try c.decodeIfPresent(Bool.self, forKey: .latePromotion)
        allowInPlace = try c.decodeIfPresent(Bool.self, forKey: .allowInPlace)
        trashRollback = try c.decodeIfPresent(Bool.self, forKey: .trashRollback)
        refresh = try c.decodeIfPresent(Bool.self, forKey: .refresh)
        retry = try c.decodeIfPresent(Bool.self, forKey: .retry) ?? false
        after = try c.decodeIfPresent([String].self, forKey: .after) ?? []
    }

    public static func capture(_ path: String, wantOn: Bool, after: [String] = []) -> UnsettledEntry {
        var info = stat()
        guard lstat(path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
            return UnsettledEntry(wantOn: wantOn, after: after)
        }
        let modified = Int64(info.st_mtimespec.tv_sec) &* 1_000_000_000 &+ Int64(info.st_mtimespec.tv_nsec)
        let volumeUUID = try? URL(fileURLWithPath: path, isDirectory: false).resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString
        return UnsettledEntry(
            wantOn: wantOn,
            inode: UInt64(info.st_ino),
            size: Int64(info.st_size),
            modified: modified,
            volumeUUID: volumeUUID,
            after: after
        )
    }
}

public struct ActivationRecords: Codable, Equatable, Sendable {
    private enum CodingKeys: String, CodingKey {
        case installedCopies, office, transfer, sharedActivations, inPlace, copiedSources, temporary, appFolderOrigins, unsettled, officePreference, pendingOffice
    }

    public var installedCopies: [String: String] = [:]
    public var office: [String: OfficeCopy] = [:]
    var transfer: UUID?
    public var inPlace: Set<String> = []
    public var copiedSources: Set<String>?
    public var sharedActivations: [String: SharedActivation] = [:]
    public var temporary: [String: TemporaryRecord] = [:]
    public var appFolderOrigins: [String: String] = [:]
    public var officePreference: Bool?
    public var pendingOffice: Bool?
    public var unsettled: [String: UnsettledEntry] = [:]

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        installedCopies = try c.decodeIfPresent([String: String].self, forKey: .installedCopies) ?? [:]
        office = try c.decodeIfPresent([String: OfficeCopy].self, forKey: .office) ?? [:]
        transfer = try c.decodeIfPresent(UUID.self, forKey: .transfer)
        inPlace = try c.decodeIfPresent(Set<String>.self, forKey: .inPlace) ?? []
        copiedSources = try c.decodeIfPresent(Set<String>.self, forKey: .copiedSources)?.intersection(inPlace)
        sharedActivations = try c.decodeIfPresent([String: SharedActivation].self, forKey: .sharedActivations) ?? [:]
        temporary = try c.decodeIfPresent([String: TemporaryRecord].self, forKey: .temporary) ?? [:]
        appFolderOrigins = try c.decodeIfPresent([String: String].self, forKey: .appFolderOrigins) ?? [:]
        officePreference = try c.decodeIfPresent(Bool.self, forKey: .officePreference)
        pendingOffice = try c.decodeIfPresent(Bool.self, forKey: .pendingOffice)
        unsettled = try c.decodeIfPresent([String: UnsettledEntry].self, forKey: .unsettled) ?? [:]
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(installedCopies, forKey: .installedCopies)
        try c.encode(office, forKey: .office)
        try c.encodeIfPresent(transfer, forKey: .transfer)
        try c.encode(inPlace, forKey: .inPlace)
        try c.encodeIfPresent(copiedSources, forKey: .copiedSources)
        if !sharedActivations.isEmpty { try c.encode(sharedActivations, forKey: .sharedActivations) }
        try c.encode(temporary, forKey: .temporary)
        try c.encode(appFolderOrigins, forKey: .appFolderOrigins)
        try c.encodeIfPresent(officePreference, forKey: .officePreference)
        try c.encodeIfPresent(pendingOffice, forKey: .pendingOffice)
        if !unsettled.isEmpty { try c.encode(unsettled, forKey: .unsettled) }
    }
}

extension ActivationRecords {
    mutating func follow(_ copy: OfficeCopy, from old: String, to new: String) {
        office[old] = nil
        office[new] = copy
        if inPlace.remove(old) != nil { inPlace.insert(new) }
        installedCopies[new] = installedCopies.removeValue(forKey: old)
    }
}

public struct TemporaryRecord: Codable, Equatable, Sendable {
    public var disabledDuringSession: Bool?
    public var scope: TemporaryScope
    public var session: String
    public var apps: [String]?

    public init(scope: TemporaryScope, session: String, apps: [String]? = nil) {
        self.scope = scope
        self.session = session
        self.apps = apps
    }
}
