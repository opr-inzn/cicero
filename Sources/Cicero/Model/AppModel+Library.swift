import Foundation
import CiceroCore

enum SidebarSection: String, CaseIterable, Identifiable {
    case folders, sets, tags, foundries, classifications, characterSets

    var id: String { rawValue }
    var key: String { "section.\(rawValue)" }

    var title: String {
        switch self {
        // `folders` and `sets` are keys in the user's sidebar data (`SidebarPreferences.order`), so the cases can't follow the titles.
        case .folders: "Locations"
        case .sets: "Folders"
        case .tags: "Tags"
        case .foundries: "Foundries"
        case .classifications: "Classifications"
        case .characterSets: "Coverage"
        }
    }

    var icon: String {
        switch self {
        case .folders: "folder"
        case .sets: "folder"
        case .tags: "tag"
        case .foundries: "building.2"
        case .classifications: "textformat"
        case .characterSets: "character.textbox"
        }
    }
}

struct CompareEntry: Identifiable, Equatable {
    let id = UUID()
    let familyID: String
    var style: FaceID?
    var tint: Int
}

struct SidebarRow: Identifiable, Hashable {
    var key: String
    var title: String
    var icon: String
    var item: SidebarItem
    var color: TagColor?
    var depth = 0
    var hasChildren = false
    var isExpanded = false
    var canMove = true
    var parentKey: String?

    var id: String { key }

    static let alwaysShown: Set<String> = ["library.all", "library.active", "library.inactive"]

    var canHide: Bool {
        if case .subfolder = item { return false }
        return !Self.alwaysShown.contains(key)
    }
}

struct VisibleKey: Equatable {
    var fingerprint: Int
    var selection: Set<SidebarItem>
    var search: String
    var tokens: [SearchToken]
    var rules: [SmartRule]
    var matchAll: Bool
    var dataRevision: Int
    var coverageRevision: Int
    var guessRevision: Int
    var similar: String?
    var similarStyle: FaceID?
    var document: DocumentList?
    var externalSimilar: DocumentList?
    var measurementRevision: Int
}

struct FontRowsKey: Equatable {
    var visible: VisibleKey
    var order: [KeyPathComparator<FontRow>]
    var columns: [FontListColumn]
    var coverageRevision: Int
}

extension Classification {
    var icon: String {
        switch self {
        case .serif: "textformat"
        case .sansSerif: "textformat.alt"
        case .monospaced: "chevron.left.forwardslash.chevron.right"
        case .script: "scribble.variable"
        case .ornamental: "sparkles"
        case .symbol: "star.square.on.square"
        case .unclassified: "questionmark.square.dashed"
        }
    }
}

extension AppModel {
    // MARK: Families

    func family(_ id: String) -> Family? { library.family(id).map(shown) }

    var shownPlaces: Set<SidebarItem> {
        guard documentList == nil, similarFamilyID == nil, externalSimilar == nil, !selectedItems.isEmpty else { return [] }
        return selectedItems.allSatisfy {
            switch $0 {
            case .folder, .subfolder: true
            default: false
            }
        } ? selectedItems : []
    }

    var shownPlace: SidebarItem? {
        shownPlaces.count == 1 ? shownPlaces.first : nil
    }

    var shownLocation: UUID? {
        switch shownPlace {
        case .folder(let id), .subfolder(let id, _): id
        default: nil
        }
    }

    func shown(_ family: Family) -> Family {
        let places = shownPlaces
        guard !places.isEmpty else { return family }
        return onlyIn(places)[family.id] ?? family
    }

    func copyMatcher(for place: SidebarItem) -> ((FaceCopy) -> Bool)? {
        let records = data.records, locations = locations
        switch place {
        case .folder(WatchedFolder.adobeFontsID):
            return { ActiveSource.isAdobeFonts($0.face.path) }
        case .folder(WatchedFolder.adobeAppsID):
            let prefixes = WatchedFolder.appFontFolders().flatMap { FolderPath.prefixes(of: $0) }
            let isInside = { (path: String) in prefixes.contains(where: path.hasPrefix) || WatchedFolder.detectAppName(forPath: path) != nil }
            return { copy in
                isInside(copy.face.path) || records.appFolderOrigins[copy.face.path].map(isInside) == true
            }
        case .folder(WatchedFolder.addedFilesID):
            let added = Set(data.fontFiles.flatMap(FolderPath.spellings(of:)))
            return { copy in
                added.contains(copy.face.path) || copy.state.isActive && records.installedCopies[copy.face.path].map(added.contains) == true
            }
        case .folder(let id):
            guard let folder = folder(id) else { return nil }
            let prefixes = FolderPath.prefixes(of: folder)
            let isInside = { (path: String) in prefixes.contains(where: path.hasPrefix) && !locations.isInInactiveFolder(path) }
            let hasApp = folder.appName != nil
            return { copy in
                isInside(copy.face.path)
                    || copy.state.isActive && records.installedCopies[copy.face.path].map(isInside) == true
                    || hasApp && records.appFolderOrigins[copy.face.path].map(isInside) == true
            }
        case .subfolder(let id, let relativePath):
            guard let folder = folder(id) else { return nil }
            let prefixes = FolderPath.prefixes(of: folder, relativePath: relativePath)
            let isInside = { (path: String) in prefixes.contains(where: path.hasPrefix) && !locations.isInInactiveFolder(path) }
            let hasApp = folder.appName != nil
            return { copy in
                isInside(copy.face.path)
                    || copy.state.isActive && records.installedCopies[copy.face.path].map(isInside) == true
                    || hasApp && records.appFolderOrigins[copy.face.path].map(isInside) == true
            }
        default:
            return nil
        }
    }

    func copyMatcher(for places: Set<SidebarItem>) -> ((FaceCopy) -> Bool)? {
        let matchers = places.compactMap(copyMatcher(for:))
        guard !matchers.isEmpty else { return nil }
        if matchers.count == 1 { return matchers[0] }
        return { copy in matchers.contains { $0(copy) } }
    }

    func onlyIn(_ place: SidebarItem) -> [String: Family] {
        onlyIn([place])
    }

    func onlyIn(_ places: Set<SidebarItem>) -> [String: Family] {
        guard !places.isEmpty else { return [:] }
        if let cached = locationOnlyCache, cached.fingerprint == library.fingerprint, cached.dataRevision == dataRevision, cached.places == places {
            return cached.families
        }
        var families: [String: Family] = [:]
        if let matches = copyMatcher(for: places) {
            let tests = places.map(filter(for:))
            for family in library.families where tests.contains(where: { $0(family) }) {
                if let only = family.only(where: matches) {
                    if only != family { families[family.id] = only }
                } else {
                    families[family.id] = family.inactiveWithoutFile()
                }
            }
        }
        locationOnlyCache = (library.fingerprint, dataRevision, places, families)
        return families
    }

    var openFamily: Family? { openFamilyID.flatMap(family) }

    var shownSelection: Set<String> {
        guard !selectedIDs.isEmpty else { return [] }
        _ = visibleFamilies
        let shown = visibleCache?.ids ?? []
        return selectedIDs.filter(shown.contains)
    }

    var selectedFamilies: [Family] {
        if let open = openFamily { return [open] }
        return inLibraryOrder(shownSelection)
    }

    func targets(for family: Family) -> [Family] {
        let shown = shownSelection
        guard shown.contains(family.id), shown.count > 1 else { return [family] }
        return inLibraryOrder(shown)
    }

    private func inLibraryOrder(_ ids: Set<String>) -> [Family] {
        let library = library, places = shownPlaces
        let only = places.isEmpty ? nil : onlyIn(places)
        return ids.compactMap { library.position(of: $0) }.sorted().map { index in
            let family = library.families[index]
            return only?[family.id] ?? family
        }
    }

    var inspectedFamily: Family? {
        if let open = openFamily { return open }
        let shown = shownSelection
        guard shown.count == 1, let id = shown.first else { return nil }
        return family(id)
    }

    func foundryName(of family: Family) -> String? {
        foundryNamer()(family)
    }

    func foundryNamer() -> (Family) -> String? { data.foundryNamer() }

    func features(for family: Family) -> [FeatureSetting] {
        let chosen = familyFeatures[family.id] ?? []
        return chosen + searchFeatures.filter { feature in !chosen.contains { $0.feature == feature.feature } }
    }

    var searchFeatures: [FeatureSetting] { SearchToken.features(of: searchTokens) }

    func variations(for family: Family, face: FaceID? = nil) -> [String: Double] {
        guard let adjusted = familyAxes[family.id] else { return [:] }
        let target = face.flatMap { family.face(matching: $0) } ?? family.regular
        return target.hasID(adjusted.face) ? adjusted.values : [:]
    }

    func previewStyle(of family: Family) -> (face: LibraryFace, weight: Double) {
        if openFamilyID == family.id, let id = pageStyleID, let chosen = family.face(matching: id) {
            return (chosen, chosen.face.styleWeight)
        }
        return unchosenStyle(of: family)
    }

    func unchosenStyle(of family: Family) -> (face: LibraryFace, weight: Double) {
        if let style = similarStyle, let source = similarFamilyID.flatMap(library.family), appliedSearch.isEmpty, searchTokens.isEmpty {
            if family.id == source.id { return (style, style.face.styleWeight) }
            return (family.face(for: source.kind(of: style), weight: style.face.styleWeight), style.face.styleWeight)
        }
        return automaticStyle(of: family)
    }

    func automaticStyle(of family: Family) -> (face: LibraryFace, weight: Double) {
        family.previewStyle(for: SearchQuery(appliedSearch), tokens: searchTokens)
    }

    func tokenSuggestions(for typed: String) -> [SearchToken] {
        SearchToken.suggestions(for: typed, besides: searchTokens).map(\.token)
    }

    func placeMatches(for typed: String) -> [(item: SidebarItem, isExcluded: Bool, typed: String)] {
        let places = searchPlaces.filter { !selectedItems.contains($0.item) }
        let chosen = Set(searchRules.map { SearchPlace(field: $0.field, comparison: $0.comparison, value: $0.value) })
        return SearchToken.placeSuggestions(for: typed, among: places.map { ($0.item, $0.title) }).filter { match in
            guard let rule = data.smartRule(for: match.item, isExcluded: match.isExcluded) else { return false }
            return !chosen.contains(SearchPlace(field: rule.field, comparison: rule.comparison, value: rule.value))
        }
    }

    private struct SearchPlace: Hashable {
        var field: SmartRule.Field
        var comparison: SmartRule.Comparison
        var value: String
    }

    struct PlaceSuggestion {
        var item: SidebarItem
        var isExcluded: Bool
        var row: SidebarRow

        var id: String { (isExcluded ? "not." : "") + row.key }
    }

    func placeSuggestions(for typed: String) -> [(section: String, rows: [PlaceSuggestion])] {
        guard typed.split(whereSeparator: \.isWhitespace).contains(where: { $0.count >= 2 }) else { return [] }
        let rows = Dictionary(searchPlaces.map { ($0.item, $0) }) { first, _ in first }
        let found = placeMatches(for: typed).prefix(Self.placeSuggestionLimit)
            .compactMap { match in rows[match.item].map { PlaceSuggestion(item: match.item, isExcluded: match.isExcluded, row: $0) } }
        var sections: [(section: String, rows: [PlaceSuggestion])] = []
        for match in found {
            let section = placeSection(of: match.row.item)
            if let index = sections.firstIndex(where: { $0.section == section }) {
                sections[index].rows.append(match)
            } else {
                sections.append((section, [match]))
            }
        }
        return sections
    }

    static let placeSuggestionLimit = 8

    var orderedSelection: [SidebarItem] {
        guard selectedItems.count > 1 else { return Array(selectedItems) }
        return SidebarSection.allCases.flatMap(allRows(for:)).map(\.item).filter(selectedItems.contains)
    }

    var searchPlaces: [SidebarRow] {
        libraryRows.filter { $0.item != .all && $0.item != .problems } + SidebarSection.allCases.flatMap(allRows(for:))
    }

    func placeSection(of item: SidebarItem) -> String {
        SidebarSection(rawValue: sidebarList(of: item))?.title ?? "Library"
    }

    func placeRow(_ item: SidebarItem) -> SidebarRow? {
        searchPlaces.first { $0.item == item }
    }

    var searchSmartSet: SmartSet? {
        guard appliedSearch.trimmingCharacters(in: .whitespaces).isEmpty, searchText.trimmingCharacters(in: .whitespaces).isEmpty,
              documentList == nil, similarFamilyID == nil, externalSimilar == nil,
              let found = data.smartRules(showing: orderedSelection, tokens: searchTokens, rules: searchRules, matchAll: searchMatchAll),
              !found.rules.isEmpty else { return nil }
        let statuses: [String: SidebarItem] = ["hasActive": .active, "hasInactive": .inactive, "system": .system]
        let ruleNames = searchRules.flatMap(\.leaves).compactMap { rule in
            (rule.field == .status ? statuses[rule.value] : rule.sidebarItem).flatMap(placeRow)
                .map { rule.comparison == .isNot ? "Not \($0.title)" : $0.title }
        }
        let names = orderedSelection.filter { $0 != .all }.compactMap { placeRow($0)?.title } + searchTokens.map(\.title) + ruleNames
        return SmartSet(name: names.joined(separator: ", "), matchAll: found.matchAll, rules: found.rules)
    }

    // MARK: The list

    var visibleFamilies: [Family] {
        let key = visibleKey
        if let cached = visibleCache, cached.key == key { return cached.families }
        #if CICERO_MEASURE
        let families = Measurements.time("visibleFamilies") { computeVisibleFamilies() }
        #else
        let families = computeVisibleFamilies()
        #endif
        visibleCache = (key, families, Set(families.map(\.id)))
        return families
    }

    var visibleCounts: (active: Int, appOnly: [String]) {
        let key = visibleKey
        if let cached = visibleCountsCache, cached.key == key { return (cached.active, cached.appOnly) }
        let families = visibleFamilies
        let active = families.count(where: \.hasActive)
        let appOnly = families.compactMap { if case .appOnly(let app) = $0.state { app } else { nil } }
        visibleCountsCache = (key, active, appOnly)
        return (active, appOnly)
    }

    private var visibleKey: VisibleKey {
        VisibleKey(
            fingerprint: library.fingerprint, selection: selectedItems, search: appliedSearch, tokens: searchTokens,
            rules: searchRules, matchAll: searchMatchAll,
            dataRevision: dataRevision, coverageRevision: listDependsOnCoverage ? coverageRevision : 0, guessRevision: guessRevision,
            similar: similarFamilyID, similarStyle: similarStyleID, document: documentList, externalSimilar: externalSimilar,
            measurementRevision: similarFamilyID == nil ? 0 : measurementRevision
        )
    }

    var listDependsOnCoverage: Bool {
        searchRules.flatMap(\.leaves).contains { $0.field == .language || $0.field == .characterSet } || selectedItems.contains { item in
            switch item {
            case .characterSet: true
            case .smartSet(let id):
                data.smartSets.first { $0.id == id }?.leafRules.contains { $0.field == .language || $0.field == .characterSet } ?? false
            default: false
            }
        }
    }

    func fontRows(sortedBy order: [KeyPathComparator<FontRow>], coverageColumns: [FontListColumn]) -> (rows: [FontRow], families: [Family]) {
        let key = FontRowsKey(visible: visibleKey, order: order, columns: coverageColumns,
                              coverageRevision: coverageColumns.isEmpty ? 0 : coverageRevision)
        if let cached = fontRowsCache, cached.key == key { return (cached.rows, cached.families) }
        let sources = coverageColumns.compactMap { column in coverageSource(of: column).map { (column, $0) } }
        #if CICERO_MEASURE
        let measuring = Measurements.begin("fontRows")
        defer { measuring.end(detail: "\(visibleFamilies.count) rows") }
        #endif
        let inputs = FontRow.Inputs(self)
        let unsorted = visibleFamilies.map { FontRow($0, coverage: sources, inputs: inputs, model: self) }
        var rows = order.isEmpty ? unsorted : unsorted.sorted(using: order)
        for index in rows.indices { rows[index].position = index }
        let families = rows.map(\.family)
        fontRowsCache = (key, rows, families)
        return (rows, families)
    }

    private func computeVisibleFamilies() -> [Family] {
        let query = SearchQuery(appliedSearch)
        let rules = searchRules.isEmpty ? nil : matcher(for: SmartSet(name: "", matchAll: searchMatchAll, rules: searchRules))
        func matching(_ query: SearchQuery) -> (Family) -> Bool {
            let search = searchMatcher(query, tokens: searchTokens)
            guard let rules else { return search }
            return { search($0) && rules($0) }
        }
        var found = listedFamilies(where: matching(query))
        if found.isEmpty, !query.isEmpty { found = listedFamilies(where: matching(query.anywhereInNames)) }
        FontLoader.shared.prefetch(found.prefix(Self.readAheadNewList).map(\.regular.face))
        return found
    }

    static let readAheadFirst = 200
    static let readAheadNewList = 60

    private func listedFamilies(where matches: (Family) -> Bool) -> [Family] {
        if let list = documentList {
            return list.families.compactMap { library.family($0) }.filter { data.lists($0) && matches($0) }
        }
        if let list = externalSimilar {
            return list.families.compactMap { library.family($0) }.filter { data.lists($0) && matches($0) }
        }
        if let id = similarFamilyID {
            guard let family = library.family(id), data.lists(family) else { return [] }
            let kind = similarStyle.map(family.kind(of:))
            return ([family] + similarFamilies(to: family, kind: kind, limit: SimilarFonts.longestList)).filter(matches)
        }
        let tests = (selectedItems.isEmpty ? [.all] : selectedItems).map(filter(for:))
        let data = data, families = library.families
        func keeps(_ family: Family) -> Bool { data.lists(family) && tests.contains { $0(family) } && matches(family) }
        var kept: [Int] = []
        for index in families.indices where keeps(families[index]) { kept.append(index) }
        let listed = kept.count == families.count ? families : kept.map { families[$0] }
        let places = shownPlaces
        if !places.isEmpty {
            let only = onlyIn(places)
            return listed.map { only[$0.id] ?? $0 }
        }
        return selectedItems == [.recent] ? Family.latestFirst(listed) : listed
    }

    var hasOwnOrder: Bool { similarFamilyID != nil || externalSimilar != nil || selectedItems == [.recent] }

    func searchSuggestions(for typed: String) -> [Family] {
        let query = SearchQuery(typed)
        guard !query.isEmpty else { return [] }
        let candidates = listedFamilies(where: { _ in true })
        if !hasOwnOrder && documentList == nil {
            var prefix: [Family] = []
            var word: [Family] = []
            var gapless: [Family] = []
            for family in candidates {
                guard let rank = query.suggestionRank(of: family.name.lowercased()) else { continue }
                if rank == 0 {
                    prefix.append(family)
                    if prefix.count >= 8 { return prefix }
                } else if rank == 1, word.count < 8 {
                    word.append(family)
                } else if rank == 2, gapless.count < 8 {
                    gapless.append(family)
                }
            }
            return Array((prefix + word + gapless).prefix(8))
        }
        var found: [(family: Family, rank: Int)] = []
        for family in candidates {
            guard let rank = query.suggestionRank(of: family.name.lowercased()) else { continue }
            found.append((family, rank))
        }
        found.sort { a, b in
            a.rank != b.rank ? a.rank < b.rank : a.family.name.localizedStandardCompare(b.family.name) == .orderedAscending
        }
        return found.prefix(8).map(\.family)
    }

    func compareCandidates(for typed: String) -> [Family] {
        let query = SearchQuery(typed)
        let listed = library.families.filter(data.lists)
        guard !query.isEmpty else { return listed }
        var found = listed.filter(searchMatcher(query))
        if found.isEmpty { found = listed.filter(searchMatcher(query.anywhereInNames)) }
        let ranks = found.map { query.suggestionRank(of: $0.name.lowercased()) ?? 3 }
        return (0...3).flatMap { rank in zip(found, ranks).filter { $0.1 == rank }.map(\.0) }
    }

    var familyFilters: FamilyFilters { familyFilters(on: library) }

    func familyFilters(on library: Library) -> FamilyFilters {
        let guess = classificationGuess()
        let snapshot = coverage.snapshot()
        let revision = coverageRevision
        return FamilyFilters(
            library: library, data: data, classificationGuess: { guess($0)?.classification },
            coverage: CoverageAnswers(
                characterSet: { [unowned self] in self.characterSet($0) },
                missingCount: { [unowned self] set, family in
                    self.characterSetLookup.missingCount(set, face: family.regular.id, revision: revision) {
                        snapshot.coverage(of: family.regular.id)?.scalars
                    }
                },
                supports: { family, id in snapshot.coverage(of: family.regular.id).map { $0.support(for: id) != nil } }
            )
        )
    }

    private func searchMatcher(_ search: SearchQuery, tokens: [SearchToken] = []) -> (Family) -> Bool {
        familyFilters.searchMatcher(search, tokens: tokens)
    }

    func filter(for item: SidebarItem) -> (Family) -> Bool {
        familyFilters.filter(for: item)
    }

    func matcher(for smartSet: SmartSet) -> (Family) -> Bool {
        familyFilters.matcher(for: smartSet)
    }

    // MARK: Coverage

    var characterSets: [CharacterSetDefinition] {
        characterSetCatalog.builtIn + customCharacterSets
    }

    var customCharacterSets: [CharacterSetDefinition] {
        let sets = data.customCharacterSets
        if let cached = customSetsCache, cached.sets == sets { return cached.definitions }
        let definitions = sets.enumerated().map { CharacterSetCatalog.definition(for: $1, level: $0) }
        customSetsCache = (sets, definitions)
        return definitions
    }

    func characterSet(_ id: String) -> CharacterSetDefinition? {
        id.hasPrefix("custom.") ? customCharacterSets.first { $0.id == id } : characterSetCatalog.builtIn.first { $0.id == id }
    }

    func missingCount(_ set: CharacterSetDefinition, _ family: Family) -> Int? {
        let face = coverage.coverage(of: family.regular.id) != nil ? family.regular.id : (library.family(family.id)?.regular.id ?? family.regular.id)
        return characterSetLookup.missingCount(set, face: face, revision: coverageRevision) { [coverage] in
            coverage.coverage(of: face)?.scalars
        }
    }

    func characterSetName(_ id: String) -> String? {
        id.hasPrefix("custom.") ? data.customCharacterSets.first { $0.setID == id }?.name : characterSetCatalog.definition(id)?.name
    }

    func characterSetSeries(_ id: String) -> CharacterSetSeries? {
        characterSetCatalog.series.first { $0.id == id }
    }

    func coverageSource(of column: FontListColumn) -> CoverageSource? {
        switch column {
        case .series(let id): characterSetSeries(id).map(CoverageSource.series)
        case .characterSet(let id): (customCharacterSets.first { $0.id == id } ?? characterSetCatalog.definition(id)).map(CoverageSource.set)
        default: nil
        }
    }

    func coverageCell(_ column: FontListColumn, of row: FontRow) -> CoverageCell? {
        if let cell = row.coverage[column] { return cell }
        return coverageSource(of: column).flatMap { FontRow.cell($0, for: row.family, model: self) }
    }

    func largestSet(in series: CharacterSetSeries, for family: Family) -> CharacterSetDefinition? {
        characterSetLookup.largest(series, family: family.id, revision: coverageRevision) { set in
            self.missingCount(set, family)
        }
    }
}

final class CharacterSetLookup {
    private struct Key: Hashable {
        var set: String
        var size: Int
        var face: FaceID
    }

    private struct SeriesKey: Hashable {
        var series: String
        var family: String
    }

    private var revision = -1
    private var missing: [Key: Int] = [:]
    private var largest: [SeriesKey: Int] = [:]

    func reset() {
        missing.removeAll()
        largest.removeAll()
    }

    private func sync(_ revision: Int) {
        guard revision != self.revision else { return }
        self.revision = revision
        reset()
    }

    func missingCount(_ set: CharacterSetDefinition, face: FaceID, revision: Int, scalars: () -> ScalarRanges?) -> Int? {
        sync(revision)
        let key = Key(set: set.id, size: set.scalars.count, face: face)
        if let known = missing[key] { return known }
        guard let ranges = scalars() else { return nil }
        let count = ranges.missingCount(sorted: set.scalars)
        missing[key] = count
        return count
    }

    func largest(_ series: CharacterSetSeries, family: String, revision: Int, missing: (CharacterSetDefinition) -> Int?) -> CharacterSetDefinition? {
        sync(revision)
        let key = SeriesKey(series: series.id, family: family)
        if let level = largest[key] { return level >= 0 ? series.sets[level] : nil }
        var level = -1
        for (index, set) in series.sets.enumerated().reversed() {
            guard let count = missing(set) else { return nil }
            if count == 0 {
                level = index
                break
            }
        }
        largest[key] = level
        return level >= 0 ? series.sets[level] : nil
    }
}
