import Foundation
import CiceroCore

enum SidebarSection: String, CaseIterable, Identifiable {
    case folders, sets, tags, foundries, classifications, characterSets

    var id: String { rawValue }
    var key: String { "section.\(rawValue)" }

    var title: String {
        switch self {
        // `folders` and `sets` are keys in the user's sidebar data (`SidebarPreferences.order`), so the cases can't follow the titles.
        case .folders: String(localized: "Locations")
        case .sets: String(localized: "Folders")
        case .tags: String(localized: "Tags")
        case .foundries: String(localized: "Foundries")
        case .classifications: String(localized: "Classifications")
        case .characterSets: String(localized: "Coverage")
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
    var setID: UUID? { if case .set(let id) = item { id } else { nil } }
    var smartSetID: UUID? { if case .smartSet(let id) = item { id } else { nil } }
    var folderID: UUID? { if case .folder(let id) = item { id } else { nil } }
    var tagName: String? { if case .tag(let name) = item { name } else { nil } }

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
    var rules: [SmartRule]
    var matchAll: Bool
    var dataRevision: Int
    var groupRevision: Int
    var locationRevision: Int
    var coverageRevision: Int
    var guessRevision: Int
    var similar: String?
    var similarStyle: FaceID?
    var document: DocumentList?
    var externalSimilar: DocumentList?
    var measurementRevision: Int
    var temporary: [Int]?
}

struct RecentArrivals {
    struct Key: Equatable {
        var fingerprint: Int
        var system: Bool
        var creativeCloud: Bool
        var today: Date
    }

    let key: Key
    let families: [Family]
    let titles: [String: String]
    let moves: Int
}

struct SuggestedPlacesKey: Equatable {
    var fingerprint: Int
    var dataRevision: Int
    var guessRevision: Int
    var sidebar: SidebarPreferences
    var ownFolders: Set<UUID>
    var foundries: [String]
    var classifications: [String]
}

struct FontRowsKey: Equatable {
    var visible: VisibleKey
    var dataRevision: Int
    var rowsRevision: Int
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

extension SidebarItem {
    var location: (id: UUID, relativePath: String?)? {
        switch self {
        case .folder(let id): (id, nil)
        case .subfolder(let id, let path): (id, path)
        default: nil
        }
    }
}

extension AppModel {
    // MARK: Families

    func family(_ id: String) -> Family? { shownLibrary.family(id).map(shown) }

    var shownPlaces: Set<SidebarItem> {
        guard documentList == nil, similarFamilyID == nil, externalSimilar == nil, !selectedItems.isEmpty else { return [] }
        return selectedItems.allSatisfy { $0.location != nil } ? selectedItems : []
    }

    var shownPlace: SidebarItem? {
        shownPlaces.count == 1 ? shownPlaces.first : nil
    }

    var shownLocation: UUID? { shownPlace?.location?.id }

    func shown(_ family: Family) -> Family {
        if showsTemporary, openFamilyID == nil { return temporaryLists.allByID[family.id] ?? family }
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
        default:
            guard let location = place.location, let folder = folder(location.id) else { return nil }
            let prefixes = FolderPath.prefixes(of: folder, relativePath: location.relativePath)
            let isInside = { (path: String) in prefixes.contains(where: path.hasPrefix) && !locations.isInInactiveFolder(path) }
            let hasApp = folder.appName != nil
            return { copy in
                isInside(copy.face.path)
                    || copy.state.isActive && records.installedCopies[copy.face.path].map(isInside) == true
                    || hasApp && records.appFolderOrigins[copy.face.path].map(isInside) == true
            }
        }
    }

    func copyMatcher(for places: Set<SidebarItem>) -> ((FaceCopy) -> Bool)? {
        let matchers = places.compactMap(copyMatcher(for:))
        guard !matchers.isEmpty else { return nil }
        if matchers.count == 1 { return matchers[0] }
        return { copy in matchers.contains { $0(copy) } }
    }

    func onlyIn(_ places: Set<SidebarItem>) -> [String: Family] {
        guard !places.isEmpty else { return [:] }
        let fingerprint = shownLibrary.fingerprint, revision = locationRevision
        let isCurrent = locationOnlyCache.map { $0.fingerprint == fingerprint && $0.locationRevision == revision } ?? false
        if isCurrent, let cached = locationOnlyCache?.families[places] { return cached }
        var families: [String: Family] = [:]
        if let matches = copyMatcher(for: places) {
            let tests = places.map(filter(for:))
            for family in shownLibrary.families where tests.contains(where: { $0(family) }) {
                if let only = family.only(where: matches) {
                    if only != family { families[family.id] = only }
                } else {
                    families[family.id] = family.inactiveWithoutFile()
                }
            }
        }
        if !isCurrent || (locationOnlyCache?.families.count ?? 0) >= 8 { locationOnlyCache = (fingerprint, revision, [:]) }
        locationOnlyCache?.families[places] = families
        return families
    }

    var openFamily: Family? { openFamilyID.flatMap(family) }

    var shownSelection: Set<String> {
        guard !selectedIDs.isEmpty else { return [] }
        _ = visibleFamilies
        guard let cached = visibleCache else { return [] }
        let shown = cached.ids ?? Set(cached.families.map(\.id))
        visibleCache?.ids = shown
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
        let library = shownLibrary, places = shownPlaces
        let only = showsTemporary ? temporaryLists.allByID : places.isEmpty ? nil : onlyIn(places)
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
        data.foundryNamer()(family)
    }

    func foundryName(of face: FontFace, in family: Family) -> String? {
        data.foundryName(of: face, in: family)
    }

    func features(for family: Family, face: FontFace, former: Bool = false) -> [FeatureSetting] {
        let flashed = former ? featureFlash.flatMap { $0.family == family.id ? $0.former : nil } : nil
        let chosen = flashed ?? familyFeatures[family.id] ?? []
        return chosen + searchFeatures(for: face).filter { feature in !chosen.contains { $0.feature == feature.feature } }
    }

    func flashFeatures(of family: String, from former: [FeatureSetting]) {
        let flash = FeatureFlash(family: family, former: former)
        featureFlash = flash
        Task {
            try? await Task.sleep(for: .seconds(1.2))
            if featureFlash?.id == flash.id { featureFlash = nil }
        }
    }

    var searchFeatures: [FeatureSetting] { SearchToken.features(of: searchTokens) }

    func searchFeatures(for face: FontFace) -> [FeatureSetting] { SearchToken.features(of: searchTokens, for: face) }

    func variations(for family: Family, face: FaceID? = nil) -> [String: Double] {
        guard let adjusted = familyAxes[family.id] else { return [:] }
        let target = face.flatMap { family.face(matching: $0) } ?? family.regular
        return target.hasID(adjusted.face) ? adjusted.values : [:]
    }

    func previewStyle(of family: Family) -> (face: LibraryFace, weight: Double) {
        if let id = pageStyleID, openFamilyID == family.id, let chosen = family.face(matching: id) {
            return (chosen, chosen.face.styleWeight)
        }
        return unchosenStyle(of: family)
    }

    func unchosenStyle(of family: Family) -> (face: LibraryFace, weight: Double) {
        if let style = similarStyle, let source = similarFamilyID.flatMap(library.family), appliedSearch.isEmpty, searchTokens.isEmpty {
            if family.id == source.id { return (style, style.face.styleWeight) }
            let weight = style.face.commonWeight
            let face = family.face(for: source.kind(of: style), weight: weight)
            return (face, face.face.drawnWeight(weight))
        }
        return automaticStyle(of: family)
    }

    func automaticStyle(of family: Family) -> (face: LibraryFace, weight: Double) {
        family.previewStyle(for: appliedQuery, tokens: searchTokens, meeting: searchStyleRules)
    }

    private struct SearchPlace: Hashable {
        var field: SmartRule.Field
        var comparison: SmartRule.Comparison
        var value: String
    }

    struct PlaceSuggestion {
        var row: SidebarRow
        var isExcluded: Bool

        var id: String { (isExcluded ? "not." : "") + row.key }
    }

    func placeSuggestions(for query: SearchQuery) -> [(section: String, rows: [PlaceSuggestion])] {
        guard query.input.split(whereSeparator: \.isWhitespace).contains(where: { $0.drop { $0 == "!" }.count >= 2 }) else { return [] }
        let chosen = Set(searchRules.map { SearchPlace(field: $0.field, comparison: $0.comparison, value: $0.value) })
        let selected = selectedItems
        var sections: [(section: String, rows: [PlaceSuggestion])] = []
        var count = 0
        for list in [(title: String(localized: "Library"), rows: libraryRows)] + suggestedPlaces {
            var matches: [PlaceSuggestion] = []
            for row in list.rows where !selected.contains(row.item) {
                guard let match = query.placeSuggestion(for: row.title),
                      let rule = data.smartRule(for: row.item, isExcluded: match.isExcluded),
                      !chosen.contains(SearchPlace(field: rule.field, comparison: rule.comparison, value: rule.value)) else { continue }
                matches.append(PlaceSuggestion(row: row, isExcluded: match.isExcluded))
                count += 1
                if count == Self.placeSuggestionLimit { break }
            }
            if !matches.isEmpty { sections.append((list.title, matches)) }
            if count == Self.placeSuggestionLimit { break }
        }
        return sections
    }

    private var suggestedPlaces: [(title: String, rows: [SidebarRow])] {
        let key = SuggestedPlacesKey(fingerprint: shownLibrary.fingerprint, dataRevision: dataRevision, guessRevision: guessRevision, sidebar: data.sidebar,
                                     ownFolders: ownFoldersWithFonts, foundries: foundryNames, classifications: presentClassifications)
        if let cached = suggestedPlacesCache, cached.key == key { return cached.lists }
        let lists = SidebarSection.allCases.map { (title: $0.title, rows: allRows(for: $0)) }
        suggestedPlacesCache = (key, lists)
        return lists
    }

    static let placeSuggestionLimit = 8
    static let familySuggestionLimit = 8

    var orderedSelectionRows: [SidebarRow] {
        let selected = selectedItems
        let lists = Set(selected.map(sidebarList(of:)))
        return SidebarSection.allCases.filter { lists.contains($0.rawValue) }.flatMap { section in
            allRows(for: section).filter { selected.contains($0.item) }
        }
    }

    private var orderedSelection: [SidebarItem] {
        selectedItems.count > 1 ? orderedSelectionRows.map(\.item) : Array(selectedItems)
    }

    var rulesToSave: (matchAll: Bool, rules: [SmartRule])? {
        guard !searchRules.isEmpty,
              appliedSearch.trimmingCharacters(in: .whitespaces).isEmpty, searchText.trimmingCharacters(in: .whitespaces).isEmpty,
              documentList == nil, similarFamilyID == nil, externalSimilar == nil,
              let found = data.smartRules(showing: orderedSelection, rules: searchRules, matchAll: searchMatchAll),
              !found.rules.isEmpty else { return nil }
        return found
    }

    func folderRuleOptions(including current: String = "") -> [(id: String, title: String)] {
        let own = (data.showAdobeAppFolders ? [WatchedFolder.adobeAppsID] : [])
            + (ownFoldersWithFonts.contains(WatchedFolder.adobeFontsID) ? [WatchedFolder.adobeFontsID] : [])
            + (data.fontFiles.isEmpty ? [] : [WatchedFolder.addedFilesID])
            + (current == WatchedFolder.fontLibraryID.uuidString ? [WatchedFolder.fontLibraryID] : [])
        var result: [(id: String, title: String)] = []
        for folder in data.namedFolders {
            result.append((folder.id.uuidString, folder.localizedDisplayName))
            if data.showsSubfolders(for: folder), let tree = shownLibrary.folderTree(for: folder.id) {
                func appendNodes(_ paths: [String], depth: Int) {
                    for rel in paths {
                        guard let node = tree.nodes[rel] else { continue }
                        let indent = String(repeating: "    ", count: depth)
                        result.append(("\(folder.id.uuidString)/\(rel)", indent + node.name))
                        if depth < UserData.folderLevels - 1 { appendNodes(node.children, depth: depth + 1) }
                    }
                }
                appendNodes(tree.rootChildren, depth: 1)
            }
        }
        result += own.map { ($0.uuidString, folderName($0)) }
        if current.contains("/"), !result.contains(where: { $0.id == current }),
           let slash = current.firstIndex(of: "/"), let id = UUID(uuidString: String(current[..<slash])) {
            result.append((current, "\(folderName(id)) / \(current[current.index(after: slash)...].replacingOccurrences(of: "/", with: " / "))"))
        }
        return result
    }

    private var cachedStyleOptions: (weights: [SearchToken.StyleOption], widths: [SearchToken.StyleOption]) {
        if let cached = styleOptionsCache, cached.fingerprint == shownLibrary.fingerprint, cached.dataRevision == dataRevision {
            return (cached.weights, cached.widths)
        }
        let families = shownLibrary.families.filter(data.lists)
        let weights = SearchToken.libraryWeights(in: families)
        let widths = SearchToken.libraryWidths(in: families)
        styleOptionsCache = (shownLibrary.fingerprint, dataRevision, weights, widths)
        return (weights, widths)
    }

    var libraryWeightOptions: [SearchToken.StyleOption] { cachedStyleOptions.weights }
    var libraryWidthOptions: [SearchToken.StyleOption] { cachedStyleOptions.widths }

    func defaultRuleValue(for field: SmartRule.Field) -> String {
        switch field {
        case .name: ""
        case .foundry: foundryNames.first ?? ""
        case .designer: ""
        case .classification: classificationNames[0]
        case .tag: data.tags.first ?? ""
        case .rating: "5"
        case .note, .hasNote: ""
        case .set: data.sets.first?.id.uuidString ?? ""
        case .folder: folderRuleOptions().first?.id ?? ""
        case .status: SmartRuleValue.statuses[0]
        case .kind: ""
        case .weight:
            libraryWeightOptions.first { $0.value == "700" }?.value ?? libraryWeightOptions.first?.value ?? "700"
        case .width:
            libraryWidthOptions.first { $0.value == "3" }?.value
                ?? libraryWidthOptions.first { $0.rank < 5 }?.value
                ?? libraryWidthOptions.first?.value ?? "3"
        case .figures: SmartRuleValue.figures[0]
        case .format: FontFormat.openTypePostScript.rawValue
        case .styles: "2"
        case .feature: OpenTypeFeature.smallCaps.rawValue
        case .embedding: Embedding.installable.rawValue
        case .added, .lastActivated: "30"
        case .timesActivated: "0"
        case .language: languages.preferredLanguageID
        case .characterSet: characterSetCatalog.builtIn.first?.id ?? ""
        case .group: ""
        }
    }

    var searchSmartSetName: String {
        var lists: [String: [SidebarRow]] = [:]
        func title(_ item: SidebarItem) -> String? {
            guard item != .all, item != .problems else { return nil }
            let list = sidebarList(of: item)
            if lists[list] == nil { lists[list] = rows(inList: list) }
            return lists[list]?.first { $0.item == item }?.title
        }
        let statuses: [String: SidebarItem] = ["hasActive": .active, "hasInactive": .inactive, "system": .system]
        let ruleNames = searchRules.flatMap(\.leaves).compactMap { rule -> String? in
            if let style = SearchToken.ruleName(for: rule) { return style }
            return (rule.field == .status ? statuses[rule.value] : rule.sidebarItem).flatMap(title)
                .map { rule.comparison == .isNot ? String(localized: "Not \($0)") : $0 }
        }
        let selected = selectedItems.count > 1 ? orderedSelectionRows.map(\.title) : selectedItems.compactMap(title)
        let names = selected + ruleNames
        return names.joined(separator: ", ")
    }

    // MARK: The list

    var visibleFamilies: [Family] {
        let key = visibleKey
        if let cached = visibleCache, cached.key == key { return cached.families }
        if let cached = unfilteredVisibleCache, cached.key == key {
            visibleCache = cached
            return cached.families
        }
        #if CICERO_MEASURE
        var families = Measurements.time("visibleFamilies") { computeVisibleFamilies() }
        #else
        var families = computeVisibleFamilies()
        #endif
        var ids: Set<String>?
        if let former = visibleCache, Family.areIdentical(former.families, families) {
            families = former.families
            ids = former.ids
        }
        let entry = (key, families, ids)
        visibleCache = entry
        if key.search.isEmpty, key.rules.isEmpty, !selectionDependsOnTime { unfilteredVisibleCache = entry }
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

    private var visibleKey: VisibleKey { listKey(searching: true) }

    private func listKey(searching: Bool) -> VisibleKey {
        VisibleKey(
            fingerprint: shownLibrary.fingerprint, selection: selectedItems, search: searching ? appliedSearch : "",
            rules: searching ? searchRules : [], matchAll: searching ? searchMatchAll : true,
            dataRevision: (searching ? listDependsOnData : selectionDependsOnData) ? dataRevision : 0, groupRevision: groupRevision,
            locationRevision: selectedItems.contains { $0.location != nil } ? locationRevision : 0,
            coverageRevision: (searching ? listDependsOnCoverage : selectionDependsOnCoverage) ? coverageRevision : 0, guessRevision: guessRevision,
            similar: similarFamilyID, similarStyle: similarStyleID, document: documentList, externalSimilar: externalSimilar,
            measurementRevision: similarFamilyID == nil ? 0 : measurementRevision,
            temporary: showsTemporary ? temporaryStamp : nil
        )
    }

    private var listDependsOnData: Bool { !appliedSearch.isEmpty || !searchRules.isEmpty || selectionDependsOnData }

    var listDependsOnCoverage: Bool {
        searchRules.flatMap(\.leaves).contains { $0.field == .language || $0.field == .characterSet } || selectionDependsOnCoverage
    }

    private var selectionDependsOnCoverage: Bool {
        selectedItems.contains { item in
            switch item {
            case .characterSet: true
            case .smartSet(let id):
                data.smartSets.first { $0.id == id }?.leafRules.contains { $0.field == .language || $0.field == .characterSet } ?? false
            default: false
            }
        }
    }

    func fontRows(sortedBy order: [KeyPathComparator<FontRow>], coverageColumns: [FontListColumn]) -> (rows: [FontRow], families: [Family]) {
        let key = FontRowsKey(visible: visibleKey, dataRevision: dataRevision, rowsRevision: fontRowsRevision, order: order, columns: coverageColumns,
                              coverageRevision: coverageColumns.isEmpty ? 0 : coverageRevision)
        if let cached = fontRowsCache, cached.key == key { return (cached.rows, cached.families) }
        if let cached = unfilteredFontRowsCache, cached.key == key {
            fontRowsCache = cached
            return (cached.rows, cached.families)
        }
        let sources = coverageColumns.compactMap { column in coverageSource(of: column).map { (column, $0) } }
        #if CICERO_MEASURE
        let measuring = Measurements.begin("fontRows")
        defer { measuring.end(detail: "\(visibleFamilies.count) rows") }
        #endif
        let inputs = FontRow.Inputs(self)
        let slices = showsTemporary ? temporarySlices(visibleFamilies) : nil
        let listed = slices.map { $0.on + $0.earlier } ?? visibleFamilies
        var known = fontRowDetails.flatMap { $0.key == inputs.key && $0.details.count <= max(500, shownLibrary.families.count * 2) ? $0.details : nil } ?? [:]
        fontRowDetails = nil
        let details = FontRow.Details.all(of: listed, builder: inputs.builder, known: &known)
        fontRowDetails = (inputs.key, known)
        let needsLibraryPosition = !order.isEmpty
        var rows: [FontRow] = []
        rows.reserveCapacity(details.count)
        for (index, item) in details.enumerated() {
            var row = FontRow(item, coverage: sources, inputs: inputs, needsLibraryPosition: needsLibraryPosition, model: self)
            row.position = index
            if let slices, index >= slices.on.count { row.isEarlier = true }
            rows.append(row)
        }
        if !order.isEmpty {
            rows.sort(using: order)
            if slices != nil { rows = rows.filter { !$0.isEarlier } + rows.filter(\.isEarlier) }
            for index in rows.indices { rows[index].position = index }
        }
        var families = order.isEmpty ? listed : rows.map(\.family)
        if slices != nil {
            let whole = temporaryLists.allByID
            var seen = Set<String>()
            families = families.filter { seen.insert($0.id).inserted }.map { whole[$0.id] ?? $0 }
        }
        if !order.isEmpty || slices != nil, let former = fontRowsCache?.families, Family.areIdentical(former, families) { families = former }
        if let former = fontRowsCache?.rows, former == rows { rows = former }
        fontRowsCache = (key, rows, families)
        if key.visible.search.isEmpty, key.visible.rules.isEmpty, !selectionDependsOnTime { unfilteredFontRowsCache = (key, rows, families) }
        return (rows, families)
    }

    private func computeVisibleFamilies() -> [Family] {
        let query = appliedQuery
        let rules = searchRules.isEmpty ? nil : matcher(for: SmartSet(name: "", matchAll: searchMatchAll, rules: searchRules))
        let base = baseListedFamilies()
        var found = finishListed(base, matching: query, rules: rules)
        if found.isEmpty, !query.isEmpty { found = finishListed(base, matching: query.anywhereInNames, rules: rules) }
        FontLoader.shared.prefetch(found.prefix(Self.readAheadNewList).map(\.regular.face))
        return found
    }

    static let readAheadFirst = 200
    static let readAheadNewList = 60

    private var selectionDependsOnData: Bool {
        selectedItems.contains { item in
            switch item {
            case .all, .active, .inactive, .system, .recent, .folder, .subfolder: false
            default: true
            }
        }
    }

    private var selectionDependsOnTime: Bool {
        selectedItems.contains { item in
            switch item {
            case .smartSet: true
            default: false
            }
        }
    }

    private func baseListedFamilies() -> [Family] {
        let key = listKey(searching: false)
        if !selectionDependsOnTime, let cached = baseListedCache, cached.key == key { return cached.families }
        let base: [Family]
        if let list = documentList ?? externalSimilar {
            base = list.families.compactMap { shownLibrary.family($0) }.filter(data.lists)
        } else if let id = similarFamilyID {
            if let family = shownLibrary.family(id), data.lists(family) {
                let kind = similarStyle.map(family.kind(of:))
                base = [family] + similarFamilies(to: family, kind: kind)
            } else {
                base = []
            }
        } else if showsTemporary {
            base = temporaryLists.all
        } else if selectedItems == [.recent] {
            base = recentArrivals.families
        } else if (selectedItems.isEmpty || selectedItems == [.all]), data.showSystemFonts, data.showCreativeCloudFonts {
            base = shownLibrary.families
        } else {
            let tests = (selectedItems.isEmpty ? [.all] : selectedItems).map(filter(for:))
            let data = data, families = shownLibrary.families
            func keeps(_ family: Family) -> Bool { data.lists(family) && tests.contains { $0(family) } }
            var kept: [Int] = []
            for index in families.indices where keeps(families[index]) { kept.append(index) }
            base = kept.count == families.count ? families : kept.map { families[$0] }
        }
        baseListedCache = selectionDependsOnTime ? nil : (key, base)
        return base
    }

    private func finishListed(_ base: [Family], matching query: SearchQuery = SearchQuery(""), rules: ((Family) -> Bool)? = nil) -> [Family] {
        let search = query.isEmpty ? nil : familyFilters.searchMatcher(query)
        let afterSearch = search.map { base.concurrentFilter($0) } ?? base
        let listed = rules.map { afterSearch.filter($0) } ?? afterSearch
        guard documentList == nil, externalSimilar == nil, similarFamilyID == nil else { return listed }
        let places = shownPlaces
        if !places.isEmpty {
            let only = onlyIn(places)
            return listed.map { only[$0.id] ?? $0 }
        }
        return listed
    }

    var showsRecentDates: Bool {
        selectedItems == [.recent] && documentList == nil && similarFamilyID == nil && externalSimilar == nil && shownSort == nil
    }

    var recentArrivals: RecentArrivals {
        let library = shownLibrary, former = recentArrivalsCache
        let key = RecentArrivals.Key(fingerprint: library.fingerprint, system: listsSystemFonts, creativeCloud: listsCreativeCloudFonts, today: today)
        if let former, former.key == key { return former }
        let found = Family.arrivals(library.families.filter {
            $0.lastAdded != nil && (key.system || $0.state != .system) && (key.creativeCloud || !$0.isAdobeFonts)
        })
        let title = FamilyGroup.recentTitle(today: today)
        let titles = Dictionary(found.map { ($0.family.id, title($0.date)) }, uniquingKeysWith: { first, _ in first })
        let moved = former?.titles.contains { id, old in titles[id].map { $0 != old } ?? false } ?? false
        let arrivals = RecentArrivals(key: key, families: found.map(\.family), titles: titles, moves: (former?.moves ?? 0) + (moved ? 1 : 0))
        recentArrivalsCache = arrivals
        return arrivals
    }

    var recentGroups: [FamilyGroup] { FamilyGroup.recent(visibleFamilies, titles: recentArrivals.titles) }

    var hasOwnOrder: Bool { similarFamilyID != nil || externalSimilar != nil || selectedItems == [.recent] || showsTemporary }
    var listsInLibraryOrder: Bool { !hasOwnOrder && documentList == nil }

    func searchSuggestions(for query: SearchQuery) -> [Family] {
        guard !query.isEmpty else { return [] }
        var key = visibleKey
        key.search = ""
        key.rules = []
        key.matchAll = true
        if suggestedFamiliesCache?.key != key {
            let listed = finishListed(baseListedFamilies())
            suggestedFamiliesCache = (key, listed, listed.map { $0.name.lowercased() })
        }
        guard let (_, candidates, names) = suggestedFamiliesCache else { return [] }
        if listsInLibraryOrder {
            var prefix: [Family] = []
            var word: [Family] = []
            var gapless: [Family] = []
            for (family, name) in zip(candidates, names) {
                guard let rank = query.suggestionRank(of: name) else { continue }
                if rank == 0 {
                    prefix.append(family)
                    if prefix.count >= Self.familySuggestionLimit { return prefix }
                } else if rank == 1, word.count < Self.familySuggestionLimit {
                    word.append(family)
                } else if rank == 2, gapless.count < Self.familySuggestionLimit {
                    gapless.append(family)
                }
            }
            return Array((prefix + word + gapless).prefix(Self.familySuggestionLimit))
        }
        var found: [(family: Family, rank: Int)] = []
        for (family, name) in zip(candidates, names) {
            guard let rank = query.suggestionRank(of: name) else { continue }
            found.append((family, rank))
        }
        found.sort { a, b in
            a.rank != b.rank ? a.rank < b.rank : a.family.name.localizedStandardCompare(b.family.name) == .orderedAscending
        }
        return found.prefix(Self.familySuggestionLimit).map(\.family)
    }

    func compareCandidates(for typed: String) -> [Family] {
        let query = SearchQuery(typed)
        let listed = shownLibrary.families.filter(data.lists)
        guard !query.isEmpty else { return listed }
        var found = listed.concurrentFilter(familyFilters.searchMatcher(query))
        if found.isEmpty { found = listed.concurrentFilter(familyFilters.searchMatcher(query.anywhereInNames)) }
        let ranks = found.map { query.suggestionRank(of: $0.name.lowercased()) ?? 3 }
        return (0...3).flatMap { rank in zip(found, ranks).filter { $0.1 == rank }.map(\.0) }
    }

    var familyFilters: FamilyFilters { familyFilters(on: shownLibrary) }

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
        let regular = family.regular.id
        let face = coverage.coverage(of: regular) != nil ? regular : shownLibrary.family(family.id)?.face(matching: regular)?.id
        return missingCount(set, face: face ?? regular)
    }

    func missingCount(_ set: CharacterSetDefinition, face: FaceID) -> Int? {
        characterSetLookup.missingCount(set, face: face, revision: coverageRevision) { [coverage] in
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
        case .characterSet(let id): characterSet(id).map(CoverageSource.set)
        default: nil
        }
    }

    func coverageCell(_ column: FontListColumn, of row: FontRow) -> CoverageCell? {
        if let cell = row.coverage[column] { return cell }
        return coverageSource(of: column).flatMap { FontRow.cell($0, for: row.family, model: self) }
    }

    func coverageCell(_ column: FontListColumn, for face: FaceID) -> CoverageCell? {
        coverageSource(of: column).flatMap { FontRow.cell($0, for: face, model: self) }
    }

    func largestSet(in series: CharacterSetSeries, for family: Family) -> CharacterSetDefinition? {
        characterSetLookup.largest(series, regular: family.regular.id, revision: coverageRevision) { set in
            self.missingCount(set, family)
        }
    }

    func largestSet(in series: CharacterSetSeries, for face: FaceID) -> CharacterSetDefinition? {
        characterSetLookup.largest(series, face: face, revision: coverageRevision) { set in
            self.missingCount(set, face: face)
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
        var face: FaceID
    }

    private var revision = -1
    private var missing: [Key: Int] = [:]
    private var largest: [SeriesKey: Int] = [:]
    private var largestFace: [SeriesKey: Int] = [:]

    func reset() {
        missing.removeAll()
        largest.removeAll()
        largestFace.removeAll()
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

    func largest(_ series: CharacterSetSeries, regular: FaceID, revision: Int, missing: (CharacterSetDefinition) -> Int?) -> CharacterSetDefinition? {
        sync(revision)
        let key = SeriesKey(series: series.id, face: regular)
        if let level = largest[key] { return level >= 0 ? series.sets[level] : nil }
        guard let level = computeLargest(series, missing: missing) else { return nil }
        largest[key] = level
        return level >= 0 ? series.sets[level] : nil
    }

    func largest(_ series: CharacterSetSeries, face: FaceID, revision: Int, missing: (CharacterSetDefinition) -> Int?) -> CharacterSetDefinition? {
        sync(revision)
        let key = SeriesKey(series: series.id, face: face)
        if let level = largestFace[key] { return level >= 0 ? series.sets[level] : nil }
        guard let level = computeLargest(series, missing: missing) else { return nil }
        largestFace[key] = level
        return level >= 0 ? series.sets[level] : nil
    }

    private func computeLargest(_ series: CharacterSetSeries, missing: (CharacterSetDefinition) -> Int?) -> Int? {
        for (index, set) in series.sets.enumerated().reversed() {
            guard let count = missing(set) else { return nil }
            if count == 0 { return index }
        }
        return -1
    }
}
