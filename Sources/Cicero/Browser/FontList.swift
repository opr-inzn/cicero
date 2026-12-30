import CiceroCore
import SwiftUI

nonisolated struct FontRow: Identifiable, Equatable, Sendable {
    static let addedDateFormat: Date.FormatStyle = .dateTime.day(.twoDigits).month(.twoDigits).year()
    private let details: Details
    let coverage: [FontListColumn: CoverageCell]
    let rating: Int
    let tags: [TagDot]
    var position = 0
    let libraryPosition: Int
    var isEarlier = false

    var family: Family { details.family }
    var itemID: String { isEarlier ? AppModel.earlierID(id) : id }
    func nameNote(namesStyle: Bool) -> String { namesStyle && family.faces.count == 1 ? family.faces[0].face.styleName : "(\(styles.plain))" }
    var id: String { details.family.id }
    var name: String { details.family.name }
    var foundry: String { details.foundry }
    var foundries: [String] { details.foundries }
    var location: String { details.location }
    var designer: String { details.designer }
    var designers: [String] { details.designers }
    var version: String { details.version }
    var versionSort: String { details.versionSort }
    var styles: Int { family.faces.count }
    var classification: String { details.classification }
    var format: String { details.family.fileKinds }
    var activation: Int { details.activation }
    var added: Date { details.added }
    var hasMultipleAddedDates: Bool { details.hasMultipleAddedDates }
    var year: Int { details.year }
    var yearText: String { details.yearText }

    subscript(rank column: FontListColumn) -> Int {
        switch coverage[column] {
        case .largest(_, let level): level
        case .missing(let missing, let total): total - missing
        case nil: -1
        }
    }

    struct Location: Equatable, Sendable {
        let id: UUID
        let name: String
    }

    struct DetailsKey: Equatable, Sendable {
        let groupRevision: Int
        let guessRevision: Int
        let guesses: Bool
        let locations: [Location]
        let calendar: Calendar
    }

    struct DetailsBuilder: Sendable {
        let data: UserData
        let classificationGuess: @Sendable (Family) -> (classification: Classification, source: ClassificationGuessSource)?
        let key: DetailsKey
    }

    struct Inputs {
        let library: Library
        let ratings: [String: Int]
        let tagDots: [String: [TagDot]]
        let builder: DetailsBuilder
        var key: DetailsKey { builder.key }

        @MainActor init(_ model: AppModel) {
            library = model.shownLibrary
            ratings = model.data.familyRatings
            tagDots = model.tagDots
            builder = model.fontRowDetailsBuilder()
        }

        @MainActor static func locations(of model: AppModel) -> [Location] {
            let items = model.topLevelLocations.map { folder in
                (key: "folder.\(folder.id)", location: Location(id: folder.id, name: model.data.named(folder).localizedDisplayName))
            }
            return model.data.sidebar.ordered(items, in: SidebarSection.folders.rawValue, key: \.key).map(\.location)
        }
    }

    @MainActor init(_ details: Details, coverage sources: [(FontListColumn, CoverageSource)], inputs: Inputs,
                    needsLibraryPosition: Bool, model: AppModel) {
        self.details = details
        let family = details.family
        libraryPosition = needsLibraryPosition ? (inputs.library.position(of: family.id) ?? .max) : 0
        if sources.isEmpty {
            coverage = [:]
        } else {
            var coverage: [FontListColumn: CoverageCell] = [:]
            coverage.reserveCapacity(sources.count)
            for (column, source) in sources {
                coverage[column] = Self.cell(source, for: family, model: model)
            }
            self.coverage = coverage
        }
        rating = inputs.ratings.isEmpty ? 0 : (inputs.ratings[family.id] ?? 0)
        tags = inputs.tagDots.isEmpty ? [] : (inputs.tagDots[family.id] ?? [])
    }

    final class Details: Equatable, Sendable {
        let family: Family
        let foundry: String
        let foundries: [String]
        let location: String
        let designer: String
        let designers: [String]
        let version: String
        let versionSort: String
        let classification: String
        let activation: Int
        let added: Date
        let hasMultipleAddedDates: Bool
        let year: Int
        let yearText: String

        static func == (a: Details, b: Details) -> Bool {
            a === b
        }

        static func prepare(for families: [Family], builder: DetailsBuilder, known: [String: Details]) -> [String: Details] {
            var updated = known
            let missing = families.filter { family in updated[family.id].map { !$0.family.isIdentical(to: family) } ?? true }
            guard !missing.isEmpty else { return updated }
            let built = buildAll(missing, builder: builder)
            updated.reserveCapacity(updated.count + missing.count)
            for (family, details) in zip(missing, built) { updated[family.id] = details }
            return updated
        }

        static func all(of families: [Family], builder: DetailsBuilder, known: inout [String: Details]) -> [Details] {
            var result = [Details?](repeating: nil, count: families.count)
            var missingIndices: [Int] = []
            var missingFamilies: [Family] = []
            for (index, family) in families.enumerated() {
                if let existing = known[family.id], existing.family.isIdentical(to: family) {
                    result[index] = existing
                } else {
                    missingIndices.append(index)
                    missingFamilies.append(family)
                }
            }
            if !missingFamilies.isEmpty {
                let built = buildAll(missingFamilies, builder: builder)
                known.reserveCapacity(known.count + missingFamilies.count)
                for (offset, index) in missingIndices.enumerated() {
                    let details = built[offset]
                    known[missingFamilies[offset].id] = details
                    result[index] = details
                }
            }
            return result.map { $0! }
        }

        private static func buildAll(_ families: [Family], builder: DetailsBuilder) -> [Details] {
            let chunkSize = 256
            if families.count < chunkSize { return buildChunk(families[...], builder: builder) }
            let ranges = stride(from: 0, to: families.count, by: chunkSize).map { $0..<min($0 + chunkSize, families.count) }
            let chunks = ranges.concurrentMap { buildChunk(families[$0], builder: builder) }
            var result: [Details] = []
            result.reserveCapacity(families.count)
            for chunk in chunks { result.append(contentsOf: chunk) }
            return result
        }

        private static func buildChunk(_ families: ArraySlice<Family>, builder: DetailsBuilder) -> [Details] {
            let foundryName = builder.data.foundryNamer()
            let faceFoundry = builder.data.faceFoundryNamer()
            let guess = builder.classificationGuess
            let classificationName = builder.data.classificationNamer(guess: { guess($0)?.classification })
            let locations = builder.key.locations
            let locationByID = Dictionary(locations.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
            let calendar = builder.key.calendar
            var result: [Details] = []
            result.reserveCapacity(families.count)
            for family in families {
                let facts = Facts(family, calendar: calendar)
                result.append(Details(
                    family, facts: facts, foundryName: foundryName, faceFoundry: faceFoundry,
                    classificationName: classificationName, locations: locations, locationByID: locationByID
                ))
            }
            return result
        }

        private init(_ family: Family, facts: Facts, foundryName: (Family) -> String?,
                     faceFoundry: (FontFace, Family) -> (name: String, key: String)?,
                     classificationName: (Family) -> String, locations: [Location], locationByID: [UUID: String]) {
            self.family = family
            var foundryValues: [String] = []
            if family.faces.count > 1 {
                var keys: Set<String> = []
                for face in family.faces {
                    if let foundry = faceFoundry(face.face, family), keys.insert(foundry.key).inserted { foundryValues.append(foundry.name) }
                }
            }
            if foundryValues.count > 1 {
                foundries = foundryValues
            } else {
                let single = foundryName(family) ?? foundryValues.first ?? ""
                foundries = single.isEmpty ? [] : [single]
            }
            foundry = foundries.joined(separator: ", ")
            if locations.isEmpty || family.folderIDs.isEmpty {
                location = ""
            } else if family.folderIDs.count == 1, let only = family.folderIDs.first {
                location = locationByID[only] ?? ""
            } else {
                location = locations.filter { family.folderIDs.contains($0.id) }.map(\.name).joined(separator: ", ")
            }
            classification = Classification.localizedName(classificationName(family))
            activation = switch family.state {
            case .active, .system: 0
            case .partial: 1
            case .appOnly: 2
            case .inactive: 3
            }
            designers = facts.designers
            designer = facts.designers.joined(separator: ", ")
            version = facts.versions.joined(separator: ", ")
            versionSort = facts.versions.last ?? ""
            added = facts.added
            hasMultipleAddedDates = facts.hasMultipleAddedDates
            year = facts.years.first ?? 0
            yearText = facts.years.map(String.init).joined(separator: ", ")
        }
    }

    private struct Facts: Sendable {
        let designers: [String]
        let versions: [String]
        let added: Date
        let hasMultipleAddedDates: Bool
        let years: [Int]

        init(_ family: Family, calendar: Calendar) {
            var designers: [String] = [], seenDesigners: Set<String> = []
            var rawVersions: [String] = [], versions: [String] = []
            var minDate: Date?, maxDate: Date?
            var years: [Int] = []
            for face in family.faces {
                if let raw = face.face.designer {
                    for name in FontRow.names(raw) where seenDesigners.insert(name).inserted { designers.append(name) }
                }
                if let raw = face.face.version, !rawVersions.contains(raw) {
                    rawVersions.append(raw)
                    let version = FontFace.displayVersion(raw)
                    if !version.isEmpty, !versions.contains(version) { versions.append(version) }
                }
                if let date = face.dateAdded {
                    if minDate == nil || date < minDate! { minDate = date }
                    if maxDate == nil || date > maxDate! { maxDate = date }
                }
                if let year = face.face.year, !years.contains(year) { years.append(year) }
            }
            self.designers = designers
            self.versions = versions.count > 1 ? versions.sorted { $0.localizedStandardCompare($1) == .orderedAscending } : versions
            added = maxDate ?? family.dateAdded ?? .distantPast
            hasMultipleAddedDates = if let minDate, let maxDate, minDate != maxDate { !calendar.isDate(minDate, inSameDayAs: maxDate) } else { false }
            self.years = years.sorted()
        }
    }

    static func names(_ raw: String) -> [String] {
        raw.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    @MainActor var addedDatesTooltip: String? {
        guard hasMultipleAddedDates else { return nil }
        let calendar = Calendar.current
        var days: [(day: Date, styles: [String])] = []
        var indices: [Date: Int] = [:]
        for face in family.faces {
            guard let date = face.dateAdded else { continue }
            let day = calendar.startOfDay(for: date)
            if let index = indices[day] {
                days[index].styles.append(face.face.styleName)
            } else {
                indices[day] = days.count
                days.append((day, [face.face.styleName]))
            }
        }
        guard days.count > 1 else { return nil }
        return days.sorted { $0.day < $1.day }.map { entry in
            let label = entry.day.formatted(FontRow.addedDateFormat)
            return "\(label): \(entry.styles.joined(separator: ", "))"
        }.joined(separator: "\n")
    }

    @MainActor static func cell(_ source: CoverageSource, for family: Family, model: AppModel) -> CoverageCell? {
        switch source {
        case .series(let series):
            model.largestSet(in: series, for: family).map { .largest(label($0, in: series), level: $0.level) }
        case .set(let set):
            model.missingCount(set, family).flatMap { $0 < set.scalars.count ? .missing($0, of: set.scalars.count) : nil }
        }
    }

    @MainActor static func cell(_ source: CoverageSource, for face: FaceID, model: AppModel) -> CoverageCell? {
        switch source {
        case .series(let series):
            model.largestSet(in: series, for: face).map { .largest(label($0, in: series), level: $0.level) }
        case .set(let set):
            model.missingCount(set, face: face).flatMap { $0 < set.scalars.count ? .missing($0, of: set.scalars.count) : nil }
        }
    }

    private static func label(_ set: CharacterSetDefinition, in series: CharacterSetSeries) -> String {
        if series.id == CharacterSetCatalog.adobeSeriesID { return set.name.replacingOccurrences(of: "Adobe Latin", with: "AL") }
        return set.name.hasPrefix(series.name + " ") ? String(set.name.dropFirst(series.name.count + 1)) : set.name
    }
}

enum CoverageSource {
    case series(CharacterSetSeries)
    case set(CharacterSetDefinition)
}

nonisolated enum CoverageCell: Equatable, Sendable {
    case largest(String, level: Int)
    case missing(Int, of: Int)
}

nonisolated enum FontListColumn: Hashable, Identifiable, Sendable {
    case status, name, preview, lastActive, styles, classification, foundry, location, designer, version, year, rating, added, format
    case series(String)
    case characterSet(String)

    static let latin = FontListColumn.series(CharacterSetCatalog.latinSeriesID)
    static let adobe = FontListColumn.series(CharacterSetCatalog.adobeSeriesID)

    var id: String {
        switch self {
        case .status: "status"
        case .name: "name"
        case .preview: "preview"
        case .lastActive: "lastActive"
        case .styles: "styles"
        case .classification: "classification"
        case .foundry: "foundry"
        case .location: "location"
        case .designer: "designer"
        case .version: "version"
        case .year: "year"
        case .rating: "rating"
        case .added: "added"
        case .format: "format"
        case .series(CharacterSetCatalog.latinSeriesID): "latin"
        case .series(CharacterSetCatalog.adobeSeriesID): "adobe"
        case .series(let id): "series.\(id)"
        case .characterSet(let id): "set.\(id)"
        }
    }

    init?(id: String) {
        if let column = [Self.status, .name, .preview, .lastActive, .styles, .classification, .foundry, .location, .designer, .version, .year, .rating, .latin, .adobe, .added, .format].first(where: { $0.id == id }) {
            self = column
        } else if id.hasPrefix("series.") {
            self = .series(String(id.dropFirst(7)))
        } else if id.hasPrefix("set.") {
            self = .characterSet(String(id.dropFirst(4)))
        } else {
            return nil
        }
    }

    @MainActor func title(_ model: AppModel) -> String {
        switch self {
        case .status: String(localized: "Status")
        case .name: String(localized: "Name")
        case .preview: String(localized: "Preview")
        case .lastActive: String(localized: "Last Active")
        case .styles: String(localized: "Styles")
        case .classification: String(localized: "Classification")
        case .foundry: String(localized: "Foundry")
        case .location: String(localized: "Location")
        case .designer: String(localized: "Designer")
        case .version: String(localized: "Version")
        case .year: String(localized: "Year")
        case .rating: String(localized: "Rating")
        case .added: String(localized: "Date Added")
        case .format: String(localized: "Format")
        case .series(let id): model.characterSetSeries(id)?.name ?? ""
        case .characterSet(let id): model.characterSetName(id) ?? ""
        }
    }

    private static func titleWidth(_ title: String) -> CGFloat {
        (title as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: NSFont.preferredFont(forTextStyle: .subheadline).pointSize, weight: .semibold)]).width
    }

    private static let sortChevronWidth: CGFloat = NSImage(systemSymbolName: "chevron.down", accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: NSFont.preferredFont(forTextStyle: .caption2).pointSize, weight: .semibold))?.size.width ?? 10

    static let statusWidth: CGFloat = max(52, (titleWidth(String(localized: "Status")) + 8 + sortChevronWidth + 2).rounded(.up))

    static let formatWidth: CGFloat = (titleWidth(String(localized: "Format")) + 8 + sortChevronWidth + 2).rounded(.up)

    var defaultWidth: CGFloat {
        switch self {
        case .status: Self.statusWidth
        case .name: 220
        case .preview: 260
        case .lastActive: 110
        case .styles: 54
        case .classification: 110
        case .foundry: 150
        case .location: 120
        case .designer: 150
        case .version: 70
        case .year: 56
        case .rating: 76
        case .series: 96
        case .characterSet: 110
        case .added: 100
        case .format: max(70, Self.formatWidth)
        }
    }

    var minimumWidth: CGFloat {
        switch self {
        case .status: Self.statusWidth
        case .name: 140
        case .preview: 160
        case .styles, .year: 44
        case .version: 50
        case .rating: 60
        case .classification, .foundry, .location, .designer, .added, .lastActive: 80
        case .format: Self.formatWidth
        case .series, .characterSet: 60
        }
    }

    var canHide: Bool { ![.status, .name].contains(self) }

    var isSeries: Bool {
        if case .series = self { true } else { false }
    }

    var isCoverage: Bool {
        if case .characterSet = self { true } else { isSeries }
    }

    var isStandard: Bool {
        switch self {
        case .series(let id): id == CharacterSetCatalog.latinSeriesID || id == CharacterSetCatalog.adobeSeriesID
        case .year, .rating, .location, .characterSet: false
        default: true
        }
    }

    var comparator: KeyPathComparator<FontRow>? {
        switch self {
        case .status: KeyPathComparator(\.activation)
        case .name: KeyPathComparator(\.libraryPosition)
        case .preview, .classification, .lastActive: nil
        case .format: KeyPathComparator(\.format, comparator: .localizedStandard)
        case .styles: KeyPathComparator(\.styles)
        case .foundry: KeyPathComparator(\.foundry, comparator: .localizedStandard)
        case .location: KeyPathComparator(\.location, comparator: .localizedStandard)
        case .designer: KeyPathComparator(\.designer, comparator: .localizedStandard)
        case .version: KeyPathComparator(\.versionSort, comparator: .localizedStandard)
        case .year: KeyPathComparator(\.year)
        case .rating: KeyPathComparator(\.rating)
        case .series, .characterSet: KeyPathComparator(\FontRow.[rank: self])
        case .added: KeyPathComparator(\.added)
        }
    }
}

struct FontList: View {
    @Environment(AppModel.self) private var model
    @Environment(PreviewSettings.self) private var preview
    static let hiddenColumnsKey = "fontList.hiddenColumns"
    static let defaultHiddenColumns = "added,format"

    @AppStorage(hiddenColumnsKey) private var hiddenColumns = defaultHiddenColumns
    @AppStorage("fontList.characterSetColumns") private var addedColumns = ""
    @AppStorage("fontList.columnWidths") private var columnWidths = ""
    @AppStorage("fontList.columnOrder") private var columnOrder = ""
    @State private var anchor = SelectionAnchor()
    @State private var readAhead = ReadAhead()
    @State private var expandedIDs: Set<String> = []
    @State private var resizing: (column: FontListColumn, start: CGFloat)?
    @State private var dragWidths: [FontListColumn: CGFloat]?
    @State private var fitting: [FontListColumn] = []
    @State private var measuredWidths: [FontListColumn: CGFloat] = [:]
    @State private var moving: (column: FontListColumn, start: CGFloat, offset: CGFloat)?
    @State private var horizontalScroll = HorizontalScroll()
    @State private var pointer = RestingPointer()
    @State private var fitRequest = FitRequest()
    @State private var containerWidth: CGFloat = 0
    @State private var heldWidths: [FontListColumn: CGFloat]?
    @State private var scrollsVertically = false
    @State private var totalHeight: CGFloat = 0
    @State private var styleAnchor: SelectedStyle?
    @State private var styleBase: [SelectedStyle] = []
    @AppStorage(PreviewPaneSettings.isShownKey) private var showsPreviewPane = false
    @AppStorage(PreviewPaneSettings.heightKey) private var previewPaneHeight = PreviewPaneSettings.defaultHeight
    @FocusState private var focused: Bool
    @Binding var visibleWidth: CGFloat
    @Binding var visibleHeight: CGFloat

    var body: some View {
        let columns = shownColumns
        let showsCoverage = columns.contains { $0.isCoverage }
        let sort = model.shownSort.map { columns.contains($0) ? $0 : .name }
        let sortsByCoverage = sort.map { $0.isCoverage } ?? false
        let (rows, families) = model.fontRows(sortedBy: sort.map(model.sortOrder) ?? [], coverageColumns: sortsByCoverage ? sort.map { [$0] } ?? [] : [])
        let isEmpty = rows.isEmpty && model.hasScanned
        let headers = model.showsTemporary ? model.temporaryHeaders(rows)
            : model.showsRecentDates ? Dictionary(uniqueKeysWithValues: model.recentGroups.map { ($0.families.startIndex, $0) }) : [:]
        let availableWidth = self.availableWidth
        let widths = shownWidths(columns, visibleWidth: availableWidth)
        let columnsWidth = Self.totalWidth(of: columns, widths: widths)
        let contentWidth = max(availableWidth, columnsWidth)
        let moved = moving.map { MovingColumn(column: $0.column, offset: $0.offset) }
        let hasPreview = columns.contains(.preview)
        let visualStarts: [Int] = {
            guard !expandedIDs.isEmpty || !headers.isEmpty else { return [] }
            var starts = [Int](repeating: 0, count: rows.count)
            var current = 0
            for index in rows.indices {
                if headers[index] != nil { current += 1 }
                starts[index] = current
                current += 1
                if rows[index].family.faces.count > 1, expandedIDs.contains(rows[index].id) {
                    current += rows[index].family.faces.count
                }
            }
            return starts
        }()
        let stripeStarts: [Int] = {
            guard !headers.isEmpty else { return [] }
            var start = 0
            return rows.indices.map { index in
                if headers[index] != nil { start = visualStarts[index] }
                return start
            }
        }()
        let rowHeight = FontListRow.height(preview.listSize, columns: columns)
        ScrollViewReader { proxy in
            ScrollView([.horizontal, .vertical]) {
                // A lazy stack, not a Table: a Table makes every row's cells whenever an accessibility client, like a password manager's autofill, walks the window.
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(rows, id: \.itemID) { row in
                        let place = visualStarts.isEmpty ? row.position : visualStarts[row.position]
                        let visualRow = stripeStarts.isEmpty ? place : place - stripeStarts[row.position]
                        let isExpanded = row.family.faces.count > 1 && expandedIDs.contains(row.id)
                        let previousExpanded = headers[row.position] != nil
                            || row.position > 0 && rows[row.position - 1].family.faces.count > 1 && expandedIDs.contains(rows[row.position - 1].id)
                        if let group = headers[row.position] {
                            FamilyGroupTitle(group: group)
                                .padding(.horizontal, FontListRow.inset)
                                .frame(width: availableWidth, height: rowHeight, alignment: .leading)
                                .overlay(alignment: .top) {
                                    if row.position > 0 { Divider().padding(.horizontal, FontListRow.inset) }
                                }
                                .modifier(StaysInView(scroll: horizontalScroll))
                        }
                        FontListRow(row: row, columns: columns, widths: widths, fillsWidth: true, isStriped: !visualRow.isMultiple(of: 2),
                                    model: model, pointer: pointer, moving: moved,
                                    previous: previousExpanded ? nil : (row.position > 0 ? rows[row.position - 1].id : nil),
                                    next: isExpanded || headers[row.position + 1] != nil ? nil : (row.position + 1 < rows.count ? rows[row.position + 1].id : nil),
                                    isExpanded: isExpanded,
                                    toggleExpand: { toggleExpand(row.family) })
                            .modifier(FamilyItem(family: row.family, order: FamilyOrder(families), model: model, anchor: $anchor, itemID: row.itemID, focus: { focused = true }) { place in
                                switch RowPart.at(place.x, place.y, columns: columns, widths: widths, height: rowHeight, hasArrow: row.family.faces.count > 1) {
                                case .toggle: if model.canSwitch(row.family) { model.toggle(row.family) }
                                case .arrow: toggleExpand(row.family)
                                case nil: return false
                                }
                                return true
                            })
                            .onAppear { if hasPreview { readAhead.around(row.family, in: families) } }
                        if isExpanded {
                            ForEach(row.family.faces.enumerated().map { (id: StyleRowID(itemID: row.itemID, faceID: $1.id), index: $0, style: $1) }, id: \.id) { id, styleIndex, style in
                                FontStyleRow(id: id, family: row.family, style: style, columns: columns, widths: widths,
                                             isStriped: !(visualRow + 1 + styleIndex).isMultiple(of: 2),
                                             model: model, pointer: pointer, moving: moved,
                                             isSelected: model.selectedStyles.contains(SelectedStyle(familyID: row.id, faceID: style.id)))
                                    .id(id)
                                    .contentShape(.rect)
                                    .onAppear { if showsCoverage { model.loadCoverage(for: row.family) } }
                                    .onChange(of: showsCoverage ? model.coverageClears : nil) { if showsCoverage { model.loadCoverage(for: row.family) } }
                                    .onTapGesture { place in
                                        if RowPart.at(place.x, place.y, columns: columns, widths: widths, height: rowHeight, hasArrow: false) == .toggle {
                                            if style.canActivate || style.canDeactivate { model.toggle(style, in: row.family) }
                                            return
                                        }
                                        focused = true
                                        clickStyle(SelectedStyle(familyID: row.id, faceID: style.id), in: rows.map(\.family))
                                        if let event = NSApp.currentEvent, event.clickCount == 2,
                                           event.modifierFlags.isDisjoint(with: [.command, .shift, .control, .option]) {
                                            model.openFamilyID = row.id
                                            model.pageStyleID = style.id
                                        }
                                    }
                                    .contextMenu {
                                        let targets = selectedStyleTargets(including: SelectedStyle(familyID: row.id, faceID: style.id), in: families)
                                        if targets.count > 1 {
                                            StyleMenu(styles: targets, model: model)
                                        } else {
                                            StyleMenu(family: row.family, faces: [style], model: model)
                                        }
                                    }
                                    .styleDrag(grabbing: style) {
                                        selectedStyleTargets(including: SelectedStyle(familyID: row.id, faceID: style.id), in: rows.map(\.family), or: (row.family, style))
                                    }
                            }
                        }
                    }
                }
                .scrollTargetLayout()
                .onContinuousHover { phase in
                    guard case .active(let place) = phase else { return pointer.moved { nil } }
                    pointer.moved { Self.rowID(at: place.y, in: rows, starts: visualStarts, height: rowHeight) }
                }
                // A new stack for each row height: a lazy stack keeps the old height of every row it hasn't drawn again, so rows above the top would no longer be one height and the scroll place couldn't be kept.
                .id(rowHeight)
                .padding(.bottom, 8)
                .scrollTopAnchor()
                // Explicit width, not .containerRelativeFrame: in a two-axis ScrollView that scrolls vertically, containerRelativeFrame ignores safeAreaPadding changes until a scroll.
                .frame(width: contentWidth, alignment: .leading)
                .modifier(DeselectsOnEmptyClick(model: model, height: visibleHeight) { focused = true })
            }
            .defaultScrollAnchor(.topLeading, for: .alignment)
            .defaultScrollAnchor(.topLeading, for: .sizeChanges)
            // GeometryProxy, not onScrollGeometryChange: in a two-axis ScrollView that scrolls vertically, ScrollGeometry.contentInsets.trailing lags behind safeAreaPadding changes until a scroll.
            .onGeometryChange(for: CGFloat.self) { $0.size.width > 0 ? $0.size.width + $0.safeAreaInsets.trailing : 0 } action: { width in
                guard width > 0, abs(width - containerWidth) > 0.5 else { return }
                containerWidth = width
                updateVisibleWidth()
            }
            .onScrollGeometryChange(for: ScrollMetrics.self) {
                ScrollMetrics(offset: $0.contentOffset.x + $0.contentInsets.leading,
                              scrollsVertically: $0.contentSize.height > $0.containerSize.height + 0.5)
            } action: { _, metrics in
                if metrics.scrollsVertically != scrollsVertically {
                    scrollsVertically = metrics.scrollsVertically
                    updateVisibleWidth()
                }
                if horizontalScroll.offset != metrics.offset { horizontalScroll.offset = metrics.offset }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSScroller.preferredScrollerStyleDidChangeNotification)) { _ in updateVisibleWidth() }
            .onChange(of: fitRequest.count) { fitToWindow(columns) }
            .topBar {
                if !isEmpty { header(columns: columns, widths: widths, columnsWidth: columnsWidth, availableWidth: availableWidth, sort: sort).topBarTint() }
            }
            .modifier(HardTopEdgeUncovered(isOn: !isEmpty))
            .visibleHeight($visibleHeight)
            .modifier(KeepsTopOnResize(proxy: proxy, order: FamilyOrder(families), reflowsOnResize: false, rowHeight: rowHeight))
            .background(Color.canvas)
            .focusable(!isEmpty || focused)
            .focused($focused)
            .focusEffectDisabled()
            .modifier(TakesStartFocus(focused: $focused))
            .modifier(FamilyKeys(order: FamilyOrder(families), anchor: $anchor, proxy: proxy,
                                 onHorizontalArrow: { handleHorizontalArrow($0, in: families) },
                                 onVerticalArrow: { handleVerticalArrow($0, extending: $1, in: rows, proxy: proxy) }))
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if showsPreviewPane {
                PreviewPane(families: families, totalHeight: totalHeight)
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { totalHeight = $0 }
        .overlay(alignment: .bottom) {
            if !isEmpty {
                PaneDropArea(height: showsPreviewPane ? PreviewPaneSettings.shownHeight(previewPaneHeight, total: totalHeight) + PreviewPaneSettings.dividerHeight
                                                      : PreviewPaneSettings.closedDropHeight,
                             isPaneShown: showsPreviewPane)
            }
        }
        .onDisappear {
            model.selectedStyle = nil
            pointer.reset()
        }
        .onChange(of: expandedIDs) { pointer.reset() }
        .onChange(of: rowHeight) { pointer.reset() }
        .onChange(of: FamilyOrder(families)) {
            pointer.reset()
            guard !model.selectedStyles.isEmpty else { return }
            let shown = Set(families.map(\.id))
            var isHidden = { (style: SelectedStyle) in !shown.contains(style.familyID) }
            if model.showsTemporary {
                let styles = Set(model.temporaryRows.filter { $0.family.faces.count > 1 }.flatMap { row in row.family.faces.map { SelectedStyle(familyID: row.id, faceID: $0.id) } })
                isHidden = { !styles.contains($0) }
            }
            if model.selectedStyles.contains(where: isHidden) { model.selectedStyles.removeAll(where: isHidden) }
        }
        .onChange(of: showsCoverage ? FamilyOrder(families) : nil, initial: true) { if showsCoverage { model.loadCoverageInPlaces(families) } }
        .onChange(of: model.isInfoShown) { _, _ in heldWidths = nil }
        .onChange(of: visibleWidth) { heldWidths = nil }
        .onChange(of: columns) { heldWidths = nil }
        .onChange(of: model.shownSort, initial: true) {
            if let column = model.shownSort, column.canHide, allColumns.contains(column), !shownColumns.contains(column) { setShown(true, column) }
        }
        .modifier(SceneActionsUncovered(actions: sceneActions(columns, rows: rows, isEmpty: isEmpty)))
        .background {
            if !fitting.isEmpty {
                ZStack {
                    ForEach(fitting) { column in
                        VStack(alignment: .leading, spacing: 0) {
                            HeaderCell(column: column, title: column.title(model), sortColumn: sort, ascending: model.sortsAscending, isMovable: false,
                                       sort: {}, move: { _ in }, endMove: {})
                                .font(.subheadline)
                                .padding(.horizontal, FontListRow.inset)
                            ForEach(widest(column, in: rows), id: \.itemID) { row in
                                FontListRow(row: row, columns: [column], widths: [:], isStriped: false, isSelected: false, model: model, pointer: pointer, moving: nil)
                            }
                        }
                        .fixedSize()
                        .hidden()
                        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
                            recordFit(column, width: width - 2 * FontListRow.inset, widths: widths)
                        }
                    }
                }
            }
        }
    }

    private static func rowID(at y: CGFloat, in rows: [FontRow], starts: [Int], height: CGFloat) -> AnyHashable? {
        guard y >= 0 else { return nil }
        let place = Int(y / height)
        guard !starts.isEmpty else { return rows.indices.contains(place) ? AnyHashable(rows[place].itemID) : nil }
        var low = 0, high = starts.count
        while low < high {
            let middle = (low + high) / 2
            if starts[middle] <= place { low = middle + 1 } else { high = middle }
        }
        guard low > 0 else { return nil }
        let row = rows[low - 1], style = place - starts[low - 1] - 1
        if style < 0 { return AnyHashable(row.itemID) }
        return row.family.faces.indices.contains(style) ? AnyHashable(StyleRowID(itemID: row.itemID, faceID: row.family.faces[style].id)) : nil
    }

    private func sceneActions(_ columns: [FontListColumn], rows: [FontRow], isEmpty: Bool) -> SceneActions {
        let id = ObjectIdentifier(horizontalScroll)
        let pane = PreviewPaneAction(id: id, isShown: showsPreviewPane) { showsPreviewPane.toggle() }
        guard !isEmpty else { return SceneActions(previewPane: showsPreviewPane ? pane : nil) }
        let canExpand = rows.contains { $0.family.faces.count > 1 && !expandedIDs.contains($0.id) }
        let canCollapse = !expandedIDs.isEmpty && rows.contains { $0.family.faces.count > 1 && expandedIDs.contains($0.id) }
        let expand = ExpandFamiliesAction(id: id, canExpand: canExpand, canCollapse: canCollapse, expand: expandAll, collapse: collapseAll)
        return SceneActions(previewPane: pane, fitColumns: fitColumnsAction(columns), expandFamilies: expand)
    }

    private func toggleExpand(_ family: Family) {
        let expand = !expandedIDs.contains(family.id)
        if NSEvent.modifierFlags.contains(.option) {
            if expand { expandAll() } else { collapseAll() }
            return
        }
        if expand {
            self.expand(family)
        } else {
            expandedIDs.remove(family.id)
            if model.selectedStyles.contains(where: { $0.familyID == family.id }) {
                let others = model.selectedStyles.filter { $0.familyID != family.id }
                if others.isEmpty {
                    model.selectedIDs = [family.id]
                    anchor = SelectionAnchor(id: family.id)
                } else {
                    model.selectedStyles = others
                }
            }
        }
    }

    private func expand(_ family: Family) {
        expandedIDs.insert(family.id)
        FontLoader.shared.prefetch(family.faces.map(\.face))
        if shownColumns.contains(where: { $0.isCoverage }) {
            model.loadCoverage(for: family)
        }
    }

    private func expandAll() {
        expandedIDs = Set(model.visibleFamilies.lazy.filter { $0.faces.count > 1 }.map(\.id))
    }

    private func collapseAll() {
        expandedIDs = []
        if !model.selectedStyles.isEmpty {
            let ids = model.selectedStyles.map(\.familyID)
            model.selectedIDs = Set(ids)
            anchor = SelectionAnchor(id: ids.last)
        }
    }

    private func handleHorizontalArrow(_ isRight: Bool, in families: [Family]) -> Bool {
        if isRight {
            let shown = model.shownSelection
            guard shown.count == 1, let id = shown.first,
                  let family = families.first(where: { $0.id == id }),
                  family.faces.count > 1, !expandedIDs.contains(id) else { return false }
            expand(family)
            return true
        }
        if let selected = model.selectedStyle {
            expandedIDs.remove(selected.familyID)
            model.selectedIDs = [selected.familyID]
            anchor = SelectionAnchor(id: selected.familyID)
            return true
        }
        let shown = model.shownSelection
        guard shown.count == 1, let id = shown.first, expandedIDs.contains(id) else { return false }
        expandedIDs.remove(id)
        return true
    }

    private func handleVerticalArrow(_ step: Int, extending: Bool, in rows: [FontRow], proxy: ScrollViewProxy) -> Bool {
        let families = rows.map(\.family)
        guard !families.isEmpty, model.selectedStyle != nil || !expandedIDs.isEmpty else { return false }
        if extending {
            guard let cursor = model.selectedStyle else { return false }
            let order = visibleStyles(in: families)
            guard let index = order.firstIndex(of: cursor) else { return true }
            let next = index + step
            guard order.indices.contains(next) else { return true }
            selectStyles(from: styleStart, to: order[next], in: order)
            if let row = rows.first(where: { $0.id == order[next].familyID && $0.family.faces.contains { $0.id == order[next].faceID } }) {
                proxy.scrollTo(StyleRowID(itemID: row.itemID, faceID: order[next].faceID))
            }
            return true
        }
        if let selected = model.selectedStyle,
           let familyIndex = families.firstIndex(where: { $0.id == selected.familyID && $0.faces.contains { $0.id == selected.faceID } }) {
            let family = families[familyIndex]
            if let faceIndex = family.faces.firstIndex(where: { $0.id == selected.faceID }) {
                if step > 0 {
                    if faceIndex + 1 < family.faces.count {
                        let next = family.faces[faceIndex + 1]
                        model.selectedStyle = SelectedStyle(familyID: family.id, faceID: next.id)
                        proxy.scrollTo(StyleRowID(itemID: rows[familyIndex].itemID, faceID: next.id))
                    } else {
                        select(familyIndex + 1, in: families, proxy: proxy)
                    }
                    return true
                }
                if faceIndex > 0 {
                    let previous = family.faces[faceIndex - 1]
                    model.selectedStyle = SelectedStyle(familyID: family.id, faceID: previous.id)
                    proxy.scrollTo(StyleRowID(itemID: rows[familyIndex].itemID, faceID: previous.id))
                } else {
                    select(familyIndex, in: families, proxy: proxy)
                }
                return true
            }
        }
        let ids = families.map(\.id)
        let first = ids.firstIndex { model.selectedIDs.contains($0) }
        let item = model.showsTemporary && anchor.id.map(model.selectedIDs.contains) == true ? anchor.item : nil
        guard first != nil, let current = item.flatMap({ item in model.temporaryRows.firstIndex { $0.itemID == item } })
            ?? ids.lastIndex(where: { model.selectedIDs.contains($0) && $0 != anchor.id }) ?? first else { return false }
        if step > 0 {
            let family = families[current]
            if family.faces.count > 1, expandedIDs.contains(family.id), let firstStyle = family.faces.first {
                model.selectedStyle = SelectedStyle(familyID: family.id, faceID: firstStyle.id)
                proxy.scrollTo(StyleRowID(itemID: rows[current].itemID, faceID: firstStyle.id))
                return true
            }
            return false
        }
        if current > 0 {
            let previous = families[current - 1]
            if previous.faces.count > 1, expandedIDs.contains(previous.id), let lastStyle = previous.faces.last {
                model.selectedStyle = SelectedStyle(familyID: previous.id, faceID: lastStyle.id)
                proxy.scrollTo(StyleRowID(itemID: rows[current - 1].itemID, faceID: lastStyle.id))
                return true
            }
        }
        return false
    }

    private func select(_ index: Int, in families: [Family], proxy: ScrollViewProxy) {
        guard families.indices.contains(index) else { return }
        let id = families[index].id, item = model.showsTemporary ? model.temporaryRows[index].itemID : id
        model.selectedIDs = [id]
        anchor = SelectionAnchor(id: id, item: item)
        proxy.scrollTo(item)
    }

    private var styleStart: SelectedStyle? {
        styleAnchor.flatMap { model.selectedStyles.contains($0) ? $0 : nil } ?? model.selectedStyles.first
    }

    private func visibleStyles(in families: [Family]) -> [SelectedStyle] {
        families.flatMap { family in
            family.faces.count > 1 && expandedIDs.contains(family.id) ? family.faces.map { SelectedStyle(familyID: family.id, faceID: $0.id) } : []
        }
    }

    private func clickStyle(_ clicked: SelectedStyle, in families: [Family]) {
        let flags = NSEvent.modifierFlags
        if flags.contains(.shift), !model.selectedStyles.isEmpty {
            selectStyles(from: styleStart, to: clicked, in: visibleStyles(in: families))
        } else if flags.contains(.command) {
            if model.selectedStyles.contains(clicked) {
                model.selectedStyles.removeAll { $0 == clicked }
            } else {
                model.selectedStyles.append(clicked)
            }
            styleBase = model.selectedStyles.filter { $0 != clicked }
            styleAnchor = clicked
        } else if FamilySelection.isPlainSingleClick, model.selectedStyles == [clicked] {
            model.deselectAll()
            styleBase = []
            styleAnchor = nil
        } else {
            model.selectedStyle = clicked
            styleBase = []
            styleAnchor = clicked
        }
    }

    private func selectStyles(from start: SelectedStyle?, to end: SelectedStyle, in order: [SelectedStyle]) {
        guard let start, let from = order.firstIndex(of: start), let to = order.firstIndex(of: end) else {
            model.selectedStyle = end
            styleBase = []
            styleAnchor = end
            return
        }
        let range = from <= to ? Array(order[from...to]) : Array(order[to...from].reversed())
        let keepsBase = styleBase.allSatisfy(model.selectedStyles.contains)
        let base = keepsBase ? styleBase.filter { !range.contains($0) && order.contains($0) } : []
        if !keepsBase { styleBase = [] }
        model.selectedStyles = base + range
        styleAnchor = start
    }

    private func selectedStyleTargets(including style: SelectedStyle, in families: [Family], or single: (family: Family, face: LibraryFace)? = nil) -> [(family: Family, face: LibraryFace)] {
        guard model.selectedStyles.count > 1, model.selectedStyles.contains(style) else { return single.map { [$0] } ?? [] }
        return model.selectedStyles(in: families)
    }

    private var allColumns: [FontListColumn] {
        let series = model.characterSetCatalog.series.map { FontListColumn.series($0.id) }
        let sets = singleSetGroups.flatMap(\.sets).map(\.id) + model.data.customCharacterSets.map(\.setID)
        return [.status, .name, .preview] + (model.showsTemporary ? [.lastActive] : []) + [.styles, .classification, .foundry, .location, .designer, .version, .year, .rating] + series + sets.map(FontListColumn.characterSet) + [.added, .format]
    }

    private var singleSetGroups: [(name: String, sets: [CharacterSetDefinition])] {
        let inSeries = Set(model.characterSetCatalog.series.flatMap(\.sets).map(\.id))
        return model.characterSetCatalog.groups
            .map { group in (group.name, group.sets.filter { !inSeries.contains($0.id) }) }
            .filter { !$0.sets.isEmpty }
    }

    private var shownColumns: [FontListColumn] {
        let hidden = Set(hiddenColumns.split(separator: ",").map(String.init))
        let added = Set(addedColumns.split(separator: ",").map(String.init))
        let columns = allColumns.filter { column in
            if !column.canHide { return true }
            return column.isStandard ? !hidden.contains(column.id) : added.contains(column.id)
        }
        return ordered(columns)
    }

    private static let fixedColumns = 2

    private var scrollerRoom: CGFloat {
        scrollsVertically && NSScroller.preferredScrollerStyle == .legacy ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) : 0
    }

    private var infoRoom: CGFloat {
        model.isInfoShown ? InfoPanelOverlay.room(shown: 1, scale: 1) : 0
    }

    private var availableWidth: CGFloat {
        max(0, visibleWidth - infoRoom)
    }

    private func updateVisibleWidth() {
        let width = containerWidth - scrollerRoom
        if width > 0, width != visibleWidth { visibleWidth = width }
    }

    private func ordered(_ columns: [FontListColumn]) -> [FontListColumn] {
        var result = Array(columns.prefix(Self.fixedColumns))
        let saved = columnOrder.split(separator: ",").compactMap { FontListColumn(id: String($0)) }
        result += saved.filter { columns.contains($0) && !result.contains($0) }
        for (index, column) in columns.enumerated() where !result.contains(column) {
            let before = columns[..<index].last(where: result.contains).flatMap { result.firstIndex(of: $0) }
            result.insert(column, at: (before ?? Self.fixedColumns - 1) + 1)
        }
        return result
    }

    private func move(_ column: FontListColumn, by translation: CGFloat, in columns: [FontListColumn], widths: [FontListColumn: CGFloat]) {
        func left(_ column: FontListColumn, in order: [FontListColumn]) -> CGFloat {
            order.prefix { $0 != column }.reduce(0) { $0 + (widths[$1] ?? 0) + FontListRow.spacing }
        }
        let start = moving?.column == column ? moving?.start ?? 0 : left(column, in: columns)
        let position = start + translation
        let width = widths[column] ?? 0
        var order = columns
        while let index = order.firstIndex(of: column) {
            if index + 1 < order.count, position + width > left(order[index + 1], in: order) + (widths[order[index + 1]] ?? 0) / 2 {
                order.swapAt(index, index + 1)
            } else if index - 1 >= Self.fixedColumns, position < left(order[index - 1], in: order) + (widths[order[index - 1]] ?? 0) / 2 {
                order.swapAt(index, index - 1)
            } else {
                break
            }
        }
        if order != columns { columnOrder = order.map(\.id).joined(separator: ",") }
        moving = (column, start, position - left(column, in: order))
    }

    private static func totalWidth(of columns: [FontListColumn], widths: [FontListColumn: CGFloat]) -> CGFloat {
        FontListRow.inset
            + columns.reduce(0) { $0 + (widths[$1] ?? $1.defaultWidth) }
            + FontListRow.spacing * CGFloat(columns.count)
    }

    private static func narrowed(_ columns: [FontListColumn], widths: [FontListColumn: CGFloat], visibleWidth: CGFloat) -> [FontListColumn: CGFloat] {
        guard visibleWidth > 0 else { return widths }
        var remaining = totalWidth(of: columns, widths: widths) - visibleWidth
        guard remaining > 0 else { return widths }
        var result = widths
        if columns.contains(.preview) {
            let width = result[.preview] ?? FontListColumn.preview.defaultWidth
            let take = min(remaining, max(0, width - FontListColumn.preview.minimumWidth))
            let next = max(FontListColumn.preview.minimumWidth, (width - take).rounded(.down))
            result[.preview] = next
            remaining -= width - next
        }
        guard remaining > 0 else { return result }
        let others = columns.filter { $0 != .status && $0 != .preview }
        let slack = others.reduce(0) { $0 + max(0, (result[$1] ?? $1.defaultWidth) - $1.minimumWidth) }
        guard slack > 0 else { return result }
        let ratio = min(1, remaining / slack)
        for column in others {
            let width = result[column] ?? column.defaultWidth
            let colSlack = max(0, width - column.minimumWidth)
            result[column] = max(column.minimumWidth, (width - colSlack * ratio).rounded(.down))
        }
        return result
    }

    private func shownWidths(_ columns: [FontListColumn], visibleWidth: CGFloat) -> [FontListColumn: CGFloat] {
        if dragWidths != nil { return widths }
        return heldWidths ?? Self.narrowed(columns, widths: widths, visibleWidth: visibleWidth)
    }

    private var widths: [FontListColumn: CGFloat] {
        var widths: [FontListColumn: CGFloat] = [:]
        for column in allColumns { widths[column] = column.defaultWidth }
        for (column, width) in savedWidths where column != .status {
            widths[column] = max(column.minimumWidth, width)
        }
        if let dragWidths {
            for (column, width) in dragWidths where column != .status {
                widths[column] = max(column.minimumWidth, width)
            }
        }
        return widths
    }

    private var savedWidths: [FontListColumn: CGFloat] {
        var widths: [FontListColumn: CGFloat] = [:]
        for entry in columnWidths.split(separator: ",") {
            let parts = entry.split(separator: ":")
            if parts.count == 2, let column = FontListColumn(id: String(parts[0])), let width = Double(parts[1]) {
                widths[column] = width
            }
        }
        return widths
    }

    private func header(columns: [FontListColumn], widths: [FontListColumn: CGFloat], columnsWidth: CGFloat, availableWidth: CGFloat, sort: FontListColumn?) -> some View {
        HStack(spacing: 0) {
            ForEach(Array(columns.enumerated()), id: \.element) { index, column in
                let isMoving = moving?.column == column
                HeaderCell(column: column, title: column.title(model), sortColumn: sort, ascending: model.sortsAscending,
                           isMovable: index >= Self.fixedColumns) {
                    if sort == column {
                        model.sortsAscending.toggle()
                    } else {
                        model.sort(by: column)
                    }
                } move: { translation in
                    move(column, by: translation, in: columns, widths: widths)
                } endMove: {
                    moving = nil
                }
                .frame(width: widths[column] ?? column.defaultWidth, height: 28, alignment: .leading)
                .clipped()
                .geometryGroup()
                .opacity(isMoving ? 0.5 : 1)
                .offset(x: isMoving ? moving?.offset ?? 0 : 0)
                .zIndex(isMoving ? 1 : 0)
                if column == .status {
                    Rectangle().fill(.separator).frame(width: 1, height: 16)
                        .frame(width: FontListRow.spacing)
                        .frame(maxHeight: .infinity)
                } else {
                    divider(for: column, in: columns, widths: widths)
                }
            }
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
        .padding(.leading, FontListRow.inset)
        .frame(width: columnsWidth, height: 28, alignment: .leading)
        .animation(InfoPanelOverlay.slide, value: model.isInfoShown)
        .modifier(HorizontalScrollOffset(scroll: horizontalScroll, limit: resizing == nil ? nil : max(0, columnsWidth - availableWidth)))
        // As wide as the bar, whatever the columns add up to: while a font page covers the list, its width isn't measured again, and columns wider than the bar would widen the whole stack, page included.
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .clipped()
        .contentShape(.rect)
        .overlay(alignment: .bottom) { Divider() }
        .contextMenu {
            ForEach(allColumns.filter { $0.canHide && ![.added, .format].contains($0) && !$0.isCoverage }) { column in
                toggle(column)
            }
            toggle(.added)
            toggle(.format)
            Divider()
            Menu("Coverage") {
                ForEach(allColumns.filter(\.isSeries)) { column in
                    toggle(column)
                }
                ForEach(singleSetGroups, id: \.name) { group in
                    if group.sets.count == 1 {
                        toggle(.characterSet(group.sets[0].id))
                    } else {
                        Menu(group.name) {
                            ForEach(group.sets) { set in
                                toggle(.characterSet(set.id))
                            }
                        }
                    }
                }
                if !model.data.customCharacterSets.isEmpty { Divider() }
                ForEach(model.data.customCharacterSets) { set in
                    toggle(.characterSet(set.setID))
                }
            }
            Divider()
            Toggle("Preview Pane", isOn: $showsPreviewPane)
            Button("Fit Columns to Window") { fitToWindow(columns) }
        }
    }

    private func toggle(_ column: FontListColumn) -> some View {
        Toggle(column.title(model), isOn: Binding(
            get: { shownColumns.contains(column) },
            set: { setShown($0, column) }
        ))
    }

    private func setShown(_ shown: Bool, _ column: FontListColumn) {
        if !shown, model.sortColumn == column {
            let keepsOwnOrder = model.shownSort == nil
            model.sort(by: .name)
            model.keepsOwnOrder = keepsOwnOrder
        }
        if column.isStandard {
            hiddenColumns = Self.updating(hiddenColumns, column, adding: !shown)
        } else {
            addedColumns = Self.updating(addedColumns, column, adding: shown)
        }
    }

    private static func updating(_ list: String, _ column: FontListColumn, adding: Bool) -> String {
        var ids = Set(list.split(separator: ",").map(String.init))
        if adding { ids.insert(column.id) } else { ids.remove(column.id) }
        return ids.sorted().joined(separator: ",")
    }

    private func divider(for column: FontListColumn, in columns: [FontListColumn], widths: [FontListColumn: CGFloat]) -> some View {
        let endResize = {
            if let dragWidths {
                setWidths(dragWidths, changed: resizing.map { [$0.column] })
                self.dragWidths = nil
            }
            resizing = nil
        }
        return ColumnDivider(resize: { resize(column, by: $0, widths: widths) }, endResize: endResize) {
            fitDivider(column, in: columns)
        }
    }

    private func resize(_ column: FontListColumn, by change: CGFloat, widths: [FontListColumn: CGFloat]) {
        if resizing?.column != column {
            dragWidths = widths
            resizing = (column, widths[column] ?? column.defaultWidth)
        }
        guard let start = resizing?.start else { return }
        var next = dragWidths ?? widths
        next[column] = max(column.minimumWidth, (start + change).rounded())
        dragWidths = next
    }

    private func widest(_ column: FontListColumn, in rows: [FontRow]) -> [FontRow] {
        let font = NSFont.systemFont(ofSize: NSFont.systemFontSize)
        var groups: [String: [(width: CGFloat, row: FontRow)]] = [:]
        for row in rows {
            guard let (text, group) = fitSample(column, row) else { continue }
            groups[group, default: []].append(((text as NSString).size(withAttributes: [.font: font]).width, row))
        }
        return groups.values.flatMap { $0.sorted { $0.width > $1.width }.prefix(5).map(\.row) }
    }

    private func fitSample(_ column: FontListColumn, _ row: FontRow) -> (text: String, group: String)? {
        let family = row.family
        switch column {
        case .status, .preview:
            return nil
        case .lastActive:
            return model.lastActive(of: family.faces).map { ($0.text, "") }
        case .name:
            return (row.name, "\(row.tags.count) \(family.isVariable) \(family.isAdobeFonts) \(String(describing: family.anyTemporaryScope)) \(String(describing: family.state))")
        case .styles:
            return (row.styles.plain, "")
        case .classification:
            return (row.classification, "")
        case .foundry:
            return (row.foundry, "")
        case .location:
            return (row.location, "")
        case .designer:
            return (row.designer, "")
        case .version:
            return (row.version, "")
        case .year:
            return !row.yearText.isEmpty ? (row.yearText, "") : nil
        case .rating:
            return row.rating > 0 ? (Rating.stars(row.rating), "") : nil
        case .series:
            guard case .largest(let name, _) = model.coverageCell(column, of: row) else { return nil }
            return (name, "")
        case .characterSet:
            switch model.coverageCell(column, of: row) {
            case .missing(0, _): return ("", "all")
            case .missing(let missing, _): return (String(localized: "\(missing.plain) missing"), "")
            default: return nil
            }
        case .added:
            guard row.added != .distantPast else { return nil }
            let text = row.added.formatted(FontRow.addedDateFormat)
            return (row.hasMultipleAddedDates ? text + "+" : text, "")
        case .format:
            return (row.format, "\(family.isVariable)")
        }
    }

    private func fitDivider(_ column: FontListColumn, in columns: [FontListColumn]) {
        if NSEvent.modifierFlags.contains(.option) {
            startFitAll(columns)
        } else if column != .preview {
            measuredWidths = [:]
            fitting = [column]
        }
    }

    private func startFitAll(_ columns: [FontListColumn]) {
        let targets = columns.filter { $0 != .status && $0 != .preview }
        measuredWidths = [:]
        fitting = targets
    }

    private func recordFit(_ column: FontListColumn, width: CGFloat, widths: [FontListColumn: CGFloat]) {
        guard fitting.contains(column) else { return }
        let cap = max(360, (visibleWidth * 0.45).rounded())
        let measured = min(cap, max(column.minimumWidth, width.rounded(.up)))
        if fitting.count == 1 {
            fitting = []
            measuredWidths = [:]
            var fitted = widths
            fitted[column] = measured
            setWidths(fitted, changed: [column])
            return
        }
        measuredWidths[column] = measured
        guard fitting.allSatisfy({ measuredWidths[$0] != nil }) else { return }
        var fitted = widths
        for (col, colWidth) in measuredWidths {
            fitted[col] = colWidth
        }
        let changed = Set(measuredWidths.keys)
        fitting = []
        measuredWidths = [:]
        setWidths(fitted, changed: changed)
    }

    private func fitColumnsAction(_ columns: [FontListColumn]) -> FitColumnsAction {
        let request = fitRequest
        // The menu can keep an earlier copy of this action, made before the widths changed, so it only asks and this view fits with its current state.
        return FitColumnsAction(id: ObjectIdentifier(horizontalScroll), columns: columns) { request.count += 1 }
    }

    private func fitToWindow(_ columns: [FontListColumn]) {
        guard visibleWidth > 0 else { return }
        let infoRoom = self.infoRoom
        setWidths(fitted(columns, in: visibleWidth))
        if infoRoom > 0 { heldWidths = widths.merging(fitted(columns, in: availableWidth)) { $1 } }
    }

    private func fitted(_ columns: [FontListColumn], in visibleWidth: CGFloat) -> [FontListColumn: CGFloat] {
        let room = visibleWidth - FontListRow.inset - FontListRow.spacing * CGFloat(columns.count)
        let pinned = columns.filter { $0 == .status || $0 == .format }
        let fixed = pinned.reduce(0) { $0 + $1.minimumWidth }
        let resizable = columns.filter { !pinned.contains($0) }
        let available = max(0, room - fixed)
        let minSum = resizable.reduce(0) { $0 + $1.minimumWidth }
        var fitted: [FontListColumn: CGFloat] = [:]
        if columns.contains(.format) { fitted[.format] = FontListColumn.format.minimumWidth }
        if available <= minSum {
            for column in resizable { fitted[column] = column.minimumWidth }
        } else {
            let defaults = resizable.reduce(0) { $0 + $1.defaultWidth }
            if available <= defaults {
                let slack = defaults - minSum
                let ratio = slack > 0 ? (defaults - available) / slack : 0
                for column in resizable {
                    fitted[column] = (column.defaultWidth - (column.defaultWidth - column.minimumWidth) * ratio).rounded(.down)
                }
            } else {
                let scale = available / defaults
                for column in resizable {
                    fitted[column] = (column.defaultWidth * scale).rounded(.down)
                }
            }
            let used = resizable.reduce(0) { $0 + (fitted[$1] ?? 0) }
            let extra = (available - used).rounded(.down)
            if extra > 0 {
                let primary: FontListColumn = resizable.contains(.preview) ? .preview : .name
                fitted[primary, default: primary.minimumWidth] += extra
            }
        }
        return fitted
    }

    private func setWidths(_ widths: [FontListColumn: CGFloat], changed: Set<FontListColumn>? = nil) {
        var saved = savedWidths
        for (column, width) in widths where column != .status && changed?.contains(column) ?? true {
            saved[column] = max(column.minimumWidth, width.rounded())
        }
        let text = saved.compactMap { column, width in
            width == column.defaultWidth ? nil : "\(column.id):\(Int(width))"
        }.sorted().joined(separator: ",")
        heldWidths = changed != nil ? widths : nil
        if text != columnWidths { columnWidths = text }
    }
}

private struct HeaderCell: View {
    let column: FontListColumn
    let title: String
    let sortColumn: FontListColumn?
    let ascending: Bool
    let isMovable: Bool
    let sort: () -> Void
    let move: (CGFloat) -> Void
    let endMove: () -> Void
    @GestureState private var isMoving = false

    var body: some View {
        HStack(spacing: 4) {
            Text(title).fontWeight(column == sortColumn ? .semibold : .regular).lineLimit(1)
            if column == sortColumn {
                Spacer(minLength: 0)
                Image(systemName: ascending ? "chevron.up" : "chevron.down").font(.caption2.weight(.semibold)).foregroundStyle(.tertiary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
        .onTapGesture { if column.comparator != nil { sort() } }
        .gesture(DragGesture(minimumDistance: 4, coordinateSpace: .global)
            .updating($isMoving) { _, state, _ in state = true }
            .onChanged { drag in move(drag.translation.width) }
            .onEnded { _ in endMove() }, isEnabled: isMovable)
        .onChange(of: isMoving) { _, now in if !now { endMove() } }
    }
}

struct ColumnDivider: View {
    let resize: (CGFloat) -> Void
    let endResize: () -> Void
    let fit: () -> Void
    @GestureState private var isResizing = false
    @State private var isOver = false

    init(resize: @escaping (CGFloat) -> Void, endResize: @escaping () -> Void, fit: @escaping () -> Void) {
        self.resize = resize
        self.endResize = endResize
        self.fit = fit
    }

    var body: some View {
        Rectangle().fill(.separator).frame(width: 1, height: 16)
            .frame(width: FontListRow.spacing)
            .frame(maxHeight: .infinity)
            .contentShape(.rect)
            // Set by hand, as .pointerStyle(.columnResize) never showed here.
            .onContinuousHover { phase in
                if case .active = phase {
                    isOver = true
                    NSCursor.columnResize.set()
                } else {
                    isOver = false
                    if !isResizing { NSCursor.arrow.set() }
                }
            }
            .onTapGesture(count: 2, perform: fit)
            // The drag is measured in the window, where it doesn't move with the divider.
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .updating($isResizing) { _, state, _ in state = true }
                .onChanged { drag in
                    NSCursor.columnResize.set()
                    resize(drag.translation.width)
                }
                .onEnded { _ in endResize() })
            // A cancelled drag never ends, and the next one on this column would start from where it stopped.
            .onChange(of: isResizing) { _, now in
                if !now {
                    endResize()
                    if !isOver { NSCursor.arrow.set() }
                }
            }
            .onDisappear {
                if isOver || isResizing { NSCursor.arrow.set() }
            }
    }
}

private struct StyleRowID: Hashable {
    let itemID: String
    let faceID: FaceID
}

private struct MovingColumn {
    let column: FontListColumn
    let offset: CGFloat
}

@Observable
private final class HorizontalScroll {
    var offset: CGFloat = 0
}

@Observable
private final class FitRequest {
    var count = 0
}

private struct HorizontalScrollOffset: ViewModifier {
    let scroll: HorizontalScroll
    let limit: CGFloat?

    func body(content: Content) -> some View {
        // During a resize, the rows' scroll view pulls its offset in as the columns narrow before the new offset is reported, so the header takes the same limit in this pass.
        content.offset(x: -min(scroll.offset, limit ?? .infinity))
    }
}

private struct StaysInView: ViewModifier {
    let scroll: HorizontalScroll

    func body(content: Content) -> some View { content.offset(x: max(0, scroll.offset)) }
}

private struct HardTopEdgeUncovered: ViewModifier {
    let isOn: Bool
    @Environment(\.isCovered) private var isCovered

    func body(content: Content) -> some View { content.hardTopScrollEdge(isOn && !isCovered) }
}

private struct SceneActions {
    var previewPane: PreviewPaneAction?
    var fitColumns: FitColumnsAction?
    var expandFamilies: ExpandFamiliesAction?
}

private struct SceneActionsUncovered: ViewModifier {
    let actions: SceneActions
    @Environment(\.isCovered) private var isCovered

    func body(content: Content) -> some View {
        content
            .focusedSceneValue(\.previewPane, isCovered ? nil : actions.previewPane)
            .focusedSceneValue(\.fitColumnsToWindow, isCovered ? nil : actions.fitColumns)
            .focusedSceneValue(\.expandFamilies, isCovered ? nil : actions.expandFamilies)
    }
}

private struct ScrollMetrics: Equatable {
    let offset: CGFloat
    let scrollsVertically: Bool
}

struct FitColumnsAction: Equatable {
    let id: ObjectIdentifier
    let columns: [FontListColumn]
    let action: () -> Void

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id && lhs.columns == rhs.columns }
    func callAsFunction() { action() }
}

struct ExpandFamiliesAction: Equatable {
    let id: ObjectIdentifier
    let canExpand: Bool
    let canCollapse: Bool
    let expand: () -> Void
    let collapse: () -> Void

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id && lhs.canExpand == rhs.canExpand && lhs.canCollapse == rhs.canCollapse }
}

extension FocusedValues {
    @Entry var fitColumnsToWindow: FitColumnsAction?
    @Entry var expandFamilies: ExpandFamiliesAction?
}

struct FontListRow: View {
    let row: FontRow
    let columns: [FontListColumn]
    let widths: [FontListColumn: CGFloat]
    var fillsWidth = false
    let isStriped: Bool
    var isSelected: Bool? = nil
    let model: AppModel
    let pointer: RestingPointer
    fileprivate let moving: MovingColumn?
    var previous: FontRow.ID? = nil
    var next: FontRow.ID? = nil
    var isExpanded = false
    var toggleExpand: () -> Void = {}

    @Environment(PreviewSettings.self) private var preview

    static let spacing: CGFloat = 12
    static let inset = ListRowBackground.contentInset

    static func lineHeight(_ size: Double) -> CGFloat { (size * 1.3).rounded() }
    static func height(_ size: Double, columns: [FontListColumn]) -> CGFloat { columns.contains(.preview) ? max(30, lineHeight(size) + 8) : 30 }

    var body: some View {
        let height = Self.height(preview.listSize, columns: columns)
        Group {
            if fillsWidth, moving == nil {
                drawn(height)
            } else {
                parts(height).padding(.leading, Self.inset).padding(.trailing, fillsWidth ? Self.spacing : Self.inset)
            }
        }
        .frame(maxWidth: fillsWidth ? .infinity : nil, alignment: .leading)
        .frame(height: height)
        .background {
            RowSelectionBackground(rowID: row.id, isSelected: isSelected, isStriped: isStriped, previous: previous, next: next, model: model)
        }
        .animation(InfoPanelOverlay.slide, value: model.isInfoShown)
    }

    private func parts(_ height: CGFloat) -> some View {
        listParts(columns, widths: widths, height: height, moving: moving, fillsWidth: fillsWidth, cell: cell)
    }

    private func drawn(_ height: CGFloat) -> some View {
        let family = row.family
        let (style, weight) = model.previewStyle(of: row.family)
        let waits = columns.contains(.preview) && model.library.onlineOnlyFamilies[family.id]?.contains(style.face.path) != true && FontLoader.shared.wouldWait(for: style.face.path)
        let tag = StatusTag(family: row.family)
        return DrawnRow(id: row.itemID, pointer: pointer, columns: columns, widths: widths, height: height,
                        toggle: RowSwitch(position: model.position(of: family, anyCopy: model.shownPlaces.isEmpty), isEnabled: model.canSwitch(family)),
                        isExpanded: row.family.faces.count > 1 ? isExpanded : nil, dots: row.tags, tag: tag.isShown && !model.showsTemporary ? tag : nil, waits: waits) { column in
            drawnCell(column, style: style, weight: weight, waits: waits)
        } waiting: {
            cell(.preview)
        } parts: {
            parts(height)
        }
    }

    private var arrow: some View {
        Button(action: toggleExpand) {
            Image(systemName: "chevron.right")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
                .rotationEffect(.degrees(isExpanded ? 90 : 0))
                .frame(width: RowCanvas.arrowWidth, height: Self.height(preview.listSize, columns: columns))
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    private func drawnCell(_ column: FontListColumn, style: LibraryFace, weight: Double, waits: Bool) -> RowCell {
        switch column {
        case .status: return .toggle
        case .name: return .name(Text(row.name).foregroundStyle(.primary), count: Text(row.nameNote(namesStyle: model.showsTemporary)).foregroundStyle(.secondary))
        case .preview:
            if model.library.onlineOnlyFamilies[row.family.id]?.contains(style.face.path) == true { return middle(String(localized: "Online only")) }
            guard !waits else { return .empty }
            return .preview(RowPreview(family: row.family, style: style, weight: weight, model: model, preview: preview))
        case .lastActive: return lastActiveCell(model.lastActive(of: row.family.faces))
        case .styles: return .digits(row.styles.plain)
        case .classification: return middle(row.classification)
        case .foundry: return .names(row.foundries)
        case .location: return middle(row.location)
        case .designer: return .names(row.designers)
        case .version: return .digits(row.version)
        case .year: return .digits(row.yearText)
        case .rating: return row.rating > 0 ? .grey(Rating.stars(row.rating)) : .empty
        case .series, .characterSet: return .coverage(model.coverageCell(column, of: row))
        case .added:
            guard row.added != .distantPast else { return .empty }
            let day = row.added.formatted(FontRow.addedDateFormat)
            return .ending(day, isMonospaced: true, plus: row.hasMultipleAddedDates)
        case .format: return .format(row.format, isVariable: row.family.isVariable)
        }
    }

    @ViewBuilder
    private func cell(_ column: FontListColumn) -> some View {
        let family = row.family
        switch column {
        case .status:
            ActivationSwitch(family: family, model: model)
        case .name:
            HStack(spacing: 6) {
                if row.family.faces.count > 1 {
                    arrow
                } else {
                    Color.clear.frame(width: RowCanvas.arrowWidth, height: 1)
                }
                HStack(spacing: 4) {
                    Text(row.name).lineLimit(1).truncationMode(.middle)
                    Text(row.nameNote(namesStyle: model.showsTemporary)).foregroundStyle(.secondary).fixedSize()
                }
                if !row.tags.isEmpty { TagDots(dots: row.tags) }
                if !model.showsTemporary { StatusTag(family: family) }
            }
        case .preview:
            let (style, weight) = model.previewStyle(of: family)
            PreviewCell(family: family, style: style, weight: weight, model: model)
        case .lastActive:
            LastActiveView(lastActive: model.lastActive(of: family.faces))
        case .styles:
            Text(row.styles.plain).monospacedDigit().foregroundStyle(.secondary)
        case .classification:
            Text(row.classification).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
        case .foundry:
            NameList(names: row.foundries)
        case .location:
            Text(row.location).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
        case .designer:
            NameList(names: row.designers)
        case .version:
            Text(row.version).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
        case .year:
            if !row.yearText.isEmpty {
                Text(row.yearText).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
            }
        case .rating:
            if row.rating > 0 {
                Text(Rating.stars(row.rating)).foregroundStyle(.secondary).lineLimit(1)
            }
        case .series, .characterSet:
            coverageCell(model.coverageCell(column, of: row))
        case .added:
            if row.added != .distantPast {
                let date = HStack(spacing: 0) {
                    Text(row.added, format: FontRow.addedDateFormat)
                    if row.hasMultipleAddedDates {
                        Text("+").foregroundStyle(Color.accentColor)
                    }
                }
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .lineLimit(1)
                if let text = row.addedDatesTooltip { date.help(text) } else { date }
            }
        case .format:
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(row.format)
                VariableTag(family: family)
            }
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
    }
}

private struct RowSelectionBackground: View {
    let rowID: FontRow.ID
    let isSelected: Bool?
    let isStriped: Bool
    let previous: FontRow.ID?
    let next: FontRow.ID?
    let model: AppModel

    var body: some View {
        let selected = isSelected ?? model.selectedIDs.contains(rowID)
        ListRowBackground(isSelected: selected, isStriped: isStriped,
                          joinsAbove: selected && (previous.map(model.selectedIDs.contains) ?? false),
                          joinsBelow: selected && (next.map(model.selectedIDs.contains) ?? false))
    }
}

private func lastActiveCell(_ lastActive: LastActive?) -> RowCell {
    switch lastActive {
    case .lastSession?: .tag(LastActive.lastSession.text)
    case let other?: .grey(other.text)
    case nil: .empty
    }
}

private struct LastActiveView: View {
    let lastActive: LastActive?

    var body: some View {
        switch lastActive {
        case .lastSession?: Tag(text: LastActive.lastSession.text, tint: .secondary)
        case let other?: Text(other.text).foregroundStyle(.secondary).lineLimit(1)
        case nil: EmptyView()
        }
    }
}

private func middle(_ text: String) -> RowCell { .text(Text(text).foregroundStyle(.secondary)) }

@ViewBuilder
private func coverageCell(_ cell: CoverageCell?) -> some View {
    switch cell {
    case .largest(let name, _):
        Text(name).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
    case .missing(0, _):
        Image(systemName: "checkmark").foregroundStyle(.secondary)
    case .missing(let missing, _):
        Text("\(missing.plain) missing").foregroundStyle(.secondary).lineLimit(1)
    default:
        EmptyView()
    }
}

private func listParts<Cell: View>(_ columns: [FontListColumn], widths: [FontListColumn: CGFloat], height: CGFloat,
                       moving: MovingColumn?, fillsWidth: Bool, cell: @escaping (FontListColumn) -> Cell) -> some View {
    HStack(spacing: FontListRow.spacing) {
        ForEach(columns) { column in
            let isMoving = moving?.column == column
            ZStack(alignment: .leading) { cell(column) }.frame(width: widths[column] ?? (fillsWidth ? column.defaultWidth : nil), height: height, alignment: .leading).clipped().geometryGroup()
                .opacity(isMoving ? 0.5 : 1)
                .offset(x: isMoving ? moving?.offset ?? 0 : 0)
                .zIndex(isMoving ? 1 : 0)
        }
    }
}

private struct PreviewCell: View {
    @Environment(PreviewSettings.self) private var preview
    let family: Family
    let style: LibraryFace
    let weight: Double
    let model: AppModel

    var body: some View {
        if model.library.onlineOnlyFamilies[family.id]?.contains(style.face.path) == true {
            Label("Online only", systemImage: "icloud").foregroundStyle(.secondary)
        } else {
            FontLine(
                text: model.scriptSamples.text(preview.text(for: family, face: style.face), for: style.face), face: style.face,
                size: preview.listSize, weight: weight, variations: model.variations(for: family, face: style.id), features: model.searchFeatures,
                resolvesFigures: true, height: FontListRow.lineHeight(preview.listSize)
            )
            .frame(height: FontListRow.height(preview.listSize, columns: [.preview]))
            .clipped()
        }
    }
}

private struct FontStyleRow: View {
    let id: StyleRowID
    let family: Family
    let style: LibraryFace
    let columns: [FontListColumn]
    let widths: [FontListColumn: CGFloat]
    let isStriped: Bool
    let model: AppModel
    let pointer: RestingPointer
    let moving: MovingColumn?
    let isSelected: Bool
    @Environment(PreviewSettings.self) private var preview

    var body: some View {
        let height = FontListRow.height(preview.listSize, columns: columns)
        Group {
            if moving == nil {
                drawn(height)
            } else {
                parts(height).padding(.leading, FontListRow.inset).padding(.trailing, FontListRow.spacing)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: height)
        .background {
            ListRowBackground(isSelected: isSelected, isStriped: isStriped, joinsAbove: false, joinsBelow: false)
        }
        .animation(InfoPanelOverlay.slide, value: model.isInfoShown)
    }

    private func parts(_ height: CGFloat) -> some View {
        listParts(columns, widths: widths, height: height, moving: moving, fillsWidth: true, cell: cell)
    }

    private func drawn(_ height: CGFloat) -> some View {
        let waits = columns.contains(.preview) && model.library.onlineOnlyFamilies[family.id]?.contains(style.face.path) != true && FontLoader.shared.wouldWait(for: style.face.path)
        let tag = StatusTag(family: family, style: style)
        return DrawnRow(id: id, pointer: pointer, columns: columns, widths: widths, height: height,
                        toggle: RowSwitch(position: model.position(of: style, anyCopy: model.shownPlaces.isEmpty), isEnabled: style.canActivate || style.canDeactivate),
                        tag: tag.isShown && !model.showsTemporary ? tag : nil, waits: waits) {
            drawnCell($0, waits: waits)
        } waiting: {
            cell(.preview)
        } parts: {
            parts(height)
        }
    }

    private func drawnCell(_ column: FontListColumn, waits: Bool) -> RowCell {
        switch column {
        case .status: return .toggle
        case .styles, .classification, .location, .rating: return .empty
        case .name: return .styleName(Text("\(family.name) \(style.face.styleName)").foregroundStyle(.primary))
        case .preview:
            if model.library.onlineOnlyFamilies[family.id]?.contains(style.face.path) == true { return middle(String(localized: "Online only")) }
            return waits ? .empty : .preview(RowPreview(family: family, style: style, weight: style.face.styleWeight, model: model, preview: preview))
        case .lastActive: return lastActiveCell(model.lastActive(of: [style]))
        case .foundry: return middle(model.foundryName(of: style.face, in: family) ?? "")
        case .designer: return .names(style.face.designer.map(FontRow.names) ?? [])
        case .version: return .digits(style.face.version.map(FontFace.displayVersion) ?? "")
        case .year: return .digits(style.face.year.map(String.init) ?? "")
        case .series, .characterSet: return .coverage(model.coverageCell(column, for: style.id))
        case .added:
            return style.dateAdded.map { .digits($0.formatted(FontRow.addedDateFormat)) } ?? .empty
        case .format: return .grey(style.face.kind)
        }
    }

    @ViewBuilder
    private func cell(_ column: FontListColumn) -> some View {
        switch column {
        case .status:
            styleSwitch(style, in: family, model: model)
            .help(style.state.label)
        case .name:
            HStack(spacing: RowCanvas.nameSpacing) {
                Text("\(family.name) \(style.face.styleName)").lineLimit(1).truncationMode(.middle)
                if !model.showsTemporary { StatusTag(family: family, style: style) }
            }
            .padding(.leading, RowCanvas.styleIndent)
        case .preview:
            PreviewCell(family: family, style: style, weight: style.face.styleWeight, model: model)
        case .lastActive:
            LastActiveView(lastActive: model.lastActive(of: [style]))
        case .styles, .classification, .location, .rating:
            EmptyView()
        case .foundry:
            Text(model.foundryName(of: style.face, in: family) ?? "").foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
        case .designer:
            NameList(names: style.face.designer.map(FontRow.names) ?? [])
        case .version:
            Text(style.face.version.map(FontFace.displayVersion) ?? "").monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
        case .year:
            if let year = style.face.year {
                Text(String(year)).monospacedDigit().foregroundStyle(.secondary)
            }
        case .series, .characterSet:
            coverageCell(model.coverageCell(column, for: style.id))
        case .added:
            if let added = style.dateAdded {
                Text(added, format: FontRow.addedDateFormat).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
            }
        case .format:
            Text(style.face.kind).foregroundStyle(.secondary).lineLimit(1)
        }
    }
}

struct NameList: View {
    let names: [String]

    var body: some View {
        Group {
            if names.count < 2 {
                Text(names.first ?? "").lineLimit(1).truncationMode(.tail)
            } else {
                ViewThatFits(in: .horizontal) {
                    ForEach((1...names.count).reversed(), id: \.self) { shown in
                        Text(Self.text(names, shown)).lineLimit(1)
                            .help(shown < names.count ? names.joined(separator: "\n") : "")
                    }
                    HStack(spacing: 0) {
                        Text(names[0]).lineLimit(1).truncationMode(.tail)
                        Text(", +\((names.count - 1).plain)").fixedSize()
                    }
                    .help(names.joined(separator: "\n"))
                }
            }
        }
        .foregroundStyle(.secondary)
    }

    static func text(_ names: [String], _ shown: Int) -> String {
        let list = names.prefix(shown).joined(separator: ", ")
        return shown < names.count ? "\(list), +\((names.count - shown).plain)" : list
    }
}
