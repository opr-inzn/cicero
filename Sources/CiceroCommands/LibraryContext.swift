import CiceroCore
import Foundation

public struct ShownFonts: Codable, Sendable, Equatable {
    public var systemFonts: Bool?
    public var adobeFonts: Bool?
    public var proofingFonts: Bool?

    public init(systemFonts: Bool? = nil, adobeFonts: Bool? = nil, proofingFonts: Bool? = nil) {
        self.systemFonts = systemFonts
        self.adobeFonts = adobeFonts
        self.proofingFonts = proofingFonts
    }

    func applied(to data: UserData) -> UserData {
        var data = data
        if let systemFonts { data.showSystemFonts = systemFonts }
        if let adobeFonts { data.showCreativeCloudFonts = adobeFonts }
        if let proofingFonts { data.showAdobeAppFolders = proofingFonts }
        return data
    }
}

public final class LibraryContext: @unchecked Sendable {
    public let environment: ToolEnvironment
    public let data: UserData
    public let savedData: UserData
    public let library: Library
    let unfilteredLibrary: Library
    public let lastScan: Date?
    public let characterSets: CharacterSetCatalog?
    public let coverage: CoverageIndex?
    public let languages: LanguageCatalog?
    public let measurements: MeasurementIndex?
    public let classificationGuess: @Sendable (Family) -> Classification?

    public static func load(_ environment: ToolEnvironment, rescan: Bool = false, shown: ShownFonts = ShownFonts(),
                            savesScan: Bool = true) async throws -> LibraryContext {
        let saved = try loadUserData(environment)
        let data = shown.applied(to: saved)
        let proofingDiffers = proofingDiffers(data, from: saved, environment: environment)
        let scans = rescan || proofingDiffers
        // Never while Cicero is open: it writes its caches itself, and would write over the tool's or keep showing its own.
        let syncing = SyncStore.isShared(support: environment.locations.support, data: saved)
        let saves = savesScan && scans && !proofingDiffers && WriteDispatcher.runningApp(environment) == nil && !syncing
        let scanner = LibraryScanner(locations: environment.locations, registrar: environment.registrar, saves: saves, versionDefaults: environment.defaults)
        let languages = environment.resources.map { LanguageCatalog(contentsOf: $0.appendingPathComponent("Languages.json")) }
        let coverage = languages.map { CoverageIndex(caches: environment.locations.caches, languages: $0) }
        let unfiltered: Library
        let lastScan: Date?
        if scans {
            if saves { _ = scanner.savedLibrary(records: data.records, marking: data.folders) }
            var input = ScanInput(folders: data.scannedFolders(appFolders: environment.appFontFolders), files: data.fontFiles, records: data.records)
            input.syncing = syncing
            unfiltered = try await scanner.scan(input) { _ in }
            if saves {
                scanner.flush()
                await coverage?.update(unfiltered.families.filter(saved.lists), keepingPaths: Set(unfiltered.onlineOnlyFamilies.values.joined())) { _, _ in }
                coverage?.waitForSave()
            }
            lastScan = environment.now
        } else {
            guard let saved = scanner.savedLibraryAsNow(records: data.records, folders: data.folders) else {
                throw CommandError(.failed, "Cicero hasn't scanned the fonts yet. Open Cicero once, or run cicero status --rescan.")
            }
            unfiltered = saved.library
            lastScan = saved.lastSaved
        }
        let library = withoutUnusedVersions(unfiltered, scanner: scanner, data: data, saved: saved, environment: environment,
                                            folders: scans ? data.scannedFolders(appFolders: environment.appFontFolders) : data.folders)
        coverage?.loadSaved()
        let showsMore = (data.showSystemFonts && !saved.showSystemFonts) || (data.showCreativeCloudFonts && !saved.showCreativeCloudFonts)
        if (scans && !saves) || showsMore {
            await coverage?.update(library.families.filter(data.lists), saves: false) { _, _ in }
        }
        let characterSets = environment.resources.map { CharacterSetCatalog(contentsOf: $0.appendingPathComponent("CharacterSets.json")) }
        let measurements = MeasurementIndex(caches: environment.locations.caches)
        measurements.loadSaved()
        let rule = ClassificationGuesses.rule(
            names: ClassificationGuesses.savedNames(caches: environment.locations.caches),
            letters: ClassificationGuesses.letters(of: library.families, measurements: measurements),
            guessing: ClassificationGuesses.isGuessing(environment.defaults)
        )
        return LibraryContext(environment: environment, data: data, savedData: saved, library: library, unfilteredLibrary: unfiltered, lastScan: lastScan,
                              characterSets: characterSets, coverage: coverage, languages: languages, measurements: measurements,
                              classificationGuess: { rule($0)?.classification })
    }

    static func withoutUnusedVersions(_ library: Library, scanner: LibraryScanner, data: UserData, saved: UserData, environment: ToolEnvironment,
                                      folders: [WatchedFolder], decisions known: FontDecisions? = nil) -> Library {
        let support = environment.locations.support
        guard known != nil || SyncStore.hasRecord(support: support), let root = data.fontLibrary?.path, holdsVersions(library, in: root + "/"),
              let decisions = known ?? SyncStore.decisions(for: saved, support: support), !decisions.choices.isEmpty else { return library }
        let versions = scanner.versions(in: library, decisions: decisions, records: data.records, root: root)
        return library.excludingVersions(versions.hidden, folders: folders)
    }

    private static func holdsVersions(_ library: Library, in root: String) -> Bool {
        library.families.contains { family in
            var paths: [String: String] = [:]
            return family.faces.contains { item in
                ([item.face] + item.copies.map(\.face)).contains { face in
                    guard face.path.hasPrefix(root) else { return false }
                    return paths.updateValue(face.path, forKey: face.postScriptName).map { $0 != face.path } ?? false
                }
            }
        }
    }

    static func proofingDiffers(_ data: UserData, from saved: UserData, environment: ToolEnvironment) -> Bool {
        data.showAdobeAppFolders != saved.showAdobeAppFolders && !environment.appFontFolders.isEmpty
    }

    @concurrent
    public static func scanForProofing(_ saved: UserData, shown: ShownFonts, environment: ToolEnvironment, syncing: Bool,
                                       decisions: @MainActor () -> FontDecisions) async throws -> Library? {
        let data = shown.applied(to: saved)
        guard proofingDiffers(data, from: saved, environment: environment) else { return nil }
        let scanner = LibraryScanner(locations: environment.locations, registrar: environment.registrar, saves: false, versionDefaults: environment.defaults)
        var input = ScanInput(folders: data.scannedFolders(appFolders: environment.appFontFolders), files: data.fontFiles, records: data.records)
        input.syncing = syncing
        let unfiltered = try await scanner.scan(input) { _ in }
        return withoutUnusedVersions(unfiltered, scanner: scanner, data: data, saved: saved, environment: environment, folders: input.folders, decisions: await decisions())
    }

    public convenience init(library: Library, data: UserData, shown: ShownFonts, environment: ToolEnvironment) {
        self.init(environment: environment, data: shown.applied(to: data), savedData: data, library: library, lastScan: nil,
                  characterSets: nil, coverage: nil, classificationGuess: { _ in nil })
    }

    init(environment: ToolEnvironment, data: UserData, savedData: UserData, library: Library, unfilteredLibrary: Library? = nil, lastScan: Date?,
         characterSets: CharacterSetCatalog?, coverage: CoverageIndex?, languages: LanguageCatalog? = nil, measurements: MeasurementIndex? = nil,
         classificationGuess: @escaping @Sendable (Family) -> Classification?) {
        self.environment = environment
        self.data = data
        self.savedData = savedData
        self.library = library
        self.unfilteredLibrary = unfilteredLibrary ?? library
        self.lastScan = lastScan
        self.characterSets = characterSets
        self.coverage = coverage
        self.languages = languages
        self.measurements = measurements
        self.classificationGuess = classificationGuess
    }

    static func loadUserData(_ environment: ToolEnvironment) throws -> UserData {
        let url = environment.userDataURL
        var data: UserData
        // A file that can't be read stops the command rather than start a new library over it.
        if let contents = try? Data(contentsOf: url) {
            do {
                data = try JSONDecoder().decode(UserData.self, from: contents)
            } catch {
                if UserData.isFromNewerVersion(contents) { throw CommandError(.failed, UserData.newerVersionMessage) }
                throw CommandError(.unreadableUserData, "Cicero’s data can’t be read (\(url.path)). Open Cicero: it keeps the file aside and starts again.")
            }
            data.updateLicenseTags()
        } else if ActivationEngine.exists(url.path) {
            throw CommandError(.unreadableUserData, "Cicero’s data can’t be read (\(url.path)).")
        } else {
            data = UserData()
        }
        if data.fontLibraryPath.isEmpty { data.fontLibraryPath = environment.locations.defaultFontLibrary.path }
        return data
    }

    // MARK: What the app shows

    public var hidden: [String] {
        [("systemFonts", data.showSystemFonts), ("adobeFonts", data.showCreativeCloudFonts), ("proofingFonts", data.showAdobeAppFolders)]
            .filter { !$0.1 }.map(\.0)
    }

    public lazy var listedFamilies: [Family] = library.families.filter(data.lists)

    lazy var familiesByFoldedName: [String: [Family]] = {
        var families: [String: [Family]] = [:]
        families.reserveCapacity(library.families.count)
        for family in library.families {
            // By bytes: “↚” as one character or as “←” and a stroke is equal to Swift, but the two fold differently.
            let id = Names.fold(family.id), name = family.name.utf8.elementsEqual(family.id.utf8) ? id : Names.fold(family.name)
            families[id, default: []].append(family)
            if name != id { families[name, default: []].append(family) }
        }
        return families
    }()

    lazy var onlineOnlyByFoldedName: [String: [String]] = Dictionary(grouping: library.onlineOnlyFamilies.keys, by: Names.fold)

    public lazy var filters = FamilyFilters(
        library: library, data: data, classificationGuess: classificationGuess,
        coverage: CoverageAnswers(
            characterSet: { [unowned self] in self.characterSet($0) },
            missingCount: { [unowned self] set, family in self.missingCount(set, family.regular.face) },
            supports: { [unowned self] family, language in self.faceCoverage(family.regular.face)?.support(for: language).map { _ in true } ?? false }
        ),
        now: environment.now
    )

    public lazy var foundryName: (Family) -> String? = data.foundryNamer()
    public lazy var classificationName: (Family) -> String = data.classificationNamer(guess: classificationGuess)

    // MARK: Coverage

    public lazy var customSets: [CharacterSetDefinition] = data.customCharacterSets.enumerated().map {
        CharacterSetCatalog.definition(for: $1, level: $0)
    }

    public var allSets: [CharacterSetDefinition] { (characterSets?.builtIn ?? []) + customSets }

    public func characterSet(_ id: String) -> CharacterSetDefinition? {
        id.hasPrefix("custom.") ? customSets.first { $0.id == id } : characterSets?.definition(id)
    }

    public func faceCoverage(_ face: FontFace) -> FaceCoverage? {
        coverage?.coverage(of: face.id)
    }

    public func faceCoverage(computing face: FontFace) async -> FaceCoverage? {
        guard let coverage else { return nil }
        return await coverage.coverage(computing: face)
    }

    private var missingCounts: [String: [FaceID: Int]] = [:]

    public func missingCount(_ set: CharacterSetDefinition, _ face: FontFace) -> Int? {
        if let known = missingCounts[set.id]?[face.id] { return known }
        guard let scalars = faceCoverage(face)?.scalars else { return nil }
        let missing = scalars.missingCount(sorted: set.scalars)
        missingCounts[set.id, default: [:]][face.id] = missing
        return missing
    }

    public func largest(in seriesID: String, for face: FontFace) -> CharacterSetDefinition? {
        guard let series = characterSets?.series.first(where: { $0.id == seriesID }) else { return nil }
        return series.sets.last { missingCount($0, face) == 0 }
    }
}
