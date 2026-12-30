import AppKit
import CiceroCore
import SwiftUI

struct GlyphsSection: View {
    @Environment(AppModel.self) private var model
    @Environment(\.glyphsTitle) private var title
    let family: Family
    let face: FontFace
    let columns: Int
    let sections: [GlyphSection]
    let glyphCount: Int
    let alternateCount: Int
    let ligatures: [LigatureGroup]
    let ligatureCharacters: [CGGlyph: UInt32]
    let alternates: [UInt32: [FeatureAlternate]]
    let generation: Int
    @Binding var query: String
    let open: OpenCell
    let selection: GlyphSelection
    let names: GlyphSection.Names
    @State private var layoutCache = LayoutCache()

    private typealias Cell = GlyphCell

    private struct PreparedSection {
        let section: GlyphSection
        let rows: [(label: String?, cells: [Cell])]
        let total: Int

        var startsWithLabel: Bool { rows.first?.label != nil }
    }

    private struct LayoutKey: Equatable {
        let faceID: FaceID
        let generation: Int
        let query: String
        let columns: Int
        let sectionCount: Int
        let ligatureCount: Int
    }

    private struct PreparedLayout {
        let items: [Item]
        let order: [GlyphItem]
        let lifted: Set<Int>
        let isShort: Bool
        let isEmpty: Bool
    }

    private final class LayoutCache {
        var key: LayoutKey?
        var layout: PreparedLayout?
    }

    private struct Style {
        let face: FontFace
        let weight: Double
        let variations: [String: Double]
    }

    nonisolated static let cell: CGFloat = 52
    nonisolated static let spacing: CGFloat = 4
    nonisolated static let inset: CGFloat = 24
    static let titleGap: CGFloat = 56
    static let labelLine = NSLayoutManager().defaultLineHeight(for: .preferredFont(forTextStyle: .callout)).rounded(.up)
    static let labelGap: CGFloat = 4
    static let runGap = labelLine - spacing - 2
    static let glyphSize: CGFloat = 26
    static let popoverWidth: CGFloat = 280
    static let widestPopover: CGFloat = 640
    static let popoverPadding: CGFloat = 16
    static let metricsHeight: CGFloat = 190

    struct RowID: Hashable {
        let group: GlyphGroup
        let row: Int
    }

    func row(of scalar: UInt32) -> RowID? {
        row { $0 == .character(scalar) }
    }

    struct LigatureRowID: Hashable {
        let group: String
        let row: Int
    }

    func row(ofCell cell: GridCell) -> AnyHashable? {
        if let row = row(where: { Self.cellID($0) == cell.id }) { return row }
        for group in filtered(ligatures) {
            if let index = group.ligatures.firstIndex(where: { LigaturesSection.cell(of: $0, in: group) == cell }) { return LigatureRowID(group: group.id, row: index / columns) }
        }
        return nil
    }

    private func row(where matches: (Cell) -> Bool) -> RowID? {
        let filter = Filter(query, names: names)
        for section in filtered(sections) {
            var row = 0
            for run in section.labeledRuns(alternates: { shownAlternates(of: $0, filter) }) {
                if let index = run.cells.firstIndex(where: matches) { return RowID(group: section.group, row: row + index / columns) }
                row += (run.cells.count + columns - 1) / columns
            }
        }
        return nil
    }

    nonisolated static func columns(fitting width: CGFloat, tile: CGFloat = cell) -> Int {
        max(1, Int((width - 2 * inset + spacing) / (tile + spacing)))
    }

    static let tileKey = "glyphs.tileSize"
    static let tileSizes: [Double] = [36, 44, 52, 64, 80]

    static func tile(_ saved: Double) -> Double {
        saved.isFinite ? min(max(saved, tileSizes[0]), tileSizes[tileSizes.count - 1]) : Double(cell)
    }

    static func bigger(than tile: Double) -> Double? {
        tileSizes.first { $0 > tile }
    }

    static func smaller(than tile: Double) -> Double? {
        tileSizes.last { $0 < tile }
    }

    var body: some View {
        let (chosen, weight) = model.previewStyle(of: family)
        let style = chosen.id == face.id ? Style(face: face, weight: weight, variations: model.variations(for: family, face: face.id))
            : Style(face: face, weight: face.styleWeight, variations: [:])
        let prepared = preparedLayout()
        HStack(spacing: 12) {
            Text("Glyphs").font(.title2.weight(.semibold))
            Text(count)
                .font(.callout)
                .foregroundStyle(.secondary)
            Spacer()
            TextField("Filter", text: $query, prompt: Text("Character, name or U+ code"))
                .noAutoFill()
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 280)
        }
        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named(TopRowKeeper.space)).minY } action: { [title] y in if title?.y != y { title?.y = y } }
        .padding(.horizontal, Self.inset)
        .padding(.top, Self.titleGap)
        .padding(.bottom, prepared.lifted.contains(0) ? 4 - GlyphHeader.labelLift : 4)
        if prepared.isEmpty {
            EmptyState(query.isEmpty ? "No Glyphs" : "No Matching Glyphs", systemImage: "character",
                       description: Text(query.isEmpty ? "Cicero couldn’t read the glyphs in this font." : "Try a character, part of its name or a code like U+00E9."))
                .padding(.vertical, 40)
        } else if prepared.isShort {
            VStack(alignment: .leading, spacing: 0) {
                groups(prepared.items, style: style, lifted: prepared.lifted)
            }
            .padding(.bottom, 6)
            .environment(\.pinsHeadings, false)
        } else {
            // Only the glyph sections in the lazy stack, not the styles, title or bottom gap, whose different heights skewed SwiftUI's height estimates and sent layout into an endless loop at full CPU.
            LazyVStack(alignment: .leading, spacing: 0, pinnedViews: .sectionHeaders) {
                groups(prepared.items, style: style, lifted: prepared.lifted)
            }
            .padding(.bottom, 6)
        }
    }

    private func preparedLayout() -> PreparedLayout {
        let key = LayoutKey(faceID: face.id, generation: generation, query: query, columns: columns,
                            sectionCount: sections.count, ligatureCount: ligatures.count)
        if layoutCache.key == key, let cached = layoutCache.layout { return cached }
        let layout = layout()
        layoutCache.key = key
        layoutCache.layout = layout
        selection.order = layout.order
        return layout
    }

    func shownItems() -> [GlyphItem] {
        layout().order
    }

    private func layout() -> PreparedLayout {
        let filter = Filter(query, names: names)
        let shown = filtered(sections)
        let shownLigatures = filtered(ligatures)
        var totalRows = shownLigatures.reduce(0) { $0 + ($1.ligatures.count + columns - 1) / columns }
        let preparedSections: [PreparedSection] = shown.map { section in
            let runs = section.labeledRuns { shownAlternates(of: $0, filter) }
            let rows = runs.flatMap { run in
                stride(from: 0, to: run.cells.count, by: columns).map { start in
                    (label: start == 0 ? run.label : nil, cells: Array(run.cells[start ..< min(start + columns, run.cells.count)]))
                }
            }
            totalRows += rows.count
            let total = runs.reduce(0) { $0 + $1.cells.count }
            return PreparedSection(section: section, rows: rows, total: total)
        }
        let items = items(preparedSections, shownLigatures)
        let lifted = Set(items.indices.filter { items[$0].startsWithLabel })
        let order: [GlyphItem] = items.flatMap { item -> [GlyphItem] in
            switch item {
            case .section(let prepared): prepared.rows.flatMap(\.cells).map(GlyphItem.cell)
            case .ligatures(let group, _): group.ligatures.map { .ligature(tag: group.tag, $0) }
            }
        }
        return PreparedLayout(items: items, order: order, lifted: lifted, isShort: !query.isEmpty && totalRows <= Self.shortRows,
                              isEmpty: shown.isEmpty && shownLigatures.isEmpty)
    }

    private static let shortRows = 60

    private enum Item: Identifiable {
        case section(PreparedSection)
        case ligatures(LigatureGroup, category: String)

        var id: String {
            switch self {
            case .section(let prepared): "section \(prepared.section.id)"
            case .ligatures(let group, _): "ligatures \(group.id)"
            }
        }

        var category: String {
            switch self {
            case .section(let prepared): prepared.section.category
            case .ligatures(_, let category): category
            }
        }

        var isBar: Bool {
            switch self {
            case .section(let prepared): prepared.section.name == prepared.section.category
            case .ligatures(let group, let category): group.name == category
            }
        }

        var startsWithLabel: Bool {
            if case .section(let prepared) = self { prepared.startsWithLabel } else { false }
        }
    }

    private func items(_ shown: [PreparedSection], _ shownLigatures: [LigatureGroup]) -> [Item] {
        let lead = GlyphSection.beforeLigatures(shown.map(\.section), of: sections)
        let common = lead > 0 ? shown[lead - 1].section.category : String(localized: "Latin")
        var items = shown.map(Item.section)
        let others = shownLigatures.filter { $0.script == nil }
        items.insert(contentsOf: others.map { .ligatures($0, category: common) }, at: lead)
        var scripts: [String] = []
        for script in shownLigatures.compactMap(\.script) where !scripts.contains(script) { scripts.append(script) }
        for script in scripts {
            let own = items.indices.filter { if case .section(let prepared) = items[$0] { prepared.section.group.scriptName == script } else { false } }
            let after = own.first { index in
                guard case .section(let prepared) = items[index], case .scriptPart(_, let part) = prepared.section.group else { return false }
                return part.rawValue >= GlyphGroup.ScriptPart.localizedForms.rawValue
            }
            let at = after ?? own.last.map { $0 + 1 } ?? lead + others.count
            let groups = shownLigatures.filter { $0.script == script }
            items.insert(contentsOf: groups.map { .ligatures($0, category: script) }, at: at)
        }
        return items
    }

    @ViewBuilder
    private func groups(_ items: [Item], style: Style, lifted: Set<Int>) -> some View {
        let categories = items.map(\.category)
        ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
            let previous = index > 0 ? categories[index - 1] : nil
            let previousIsBar = index > 0 ? items[index - 1].isBar : nil
            switch item {
            case .section(let prepared):
                self.section(prepared, style: style, index: index, after: previous, previousIsBar: previousIsBar, categories: categories, lifted: lifted)
            case .ligatures(let group, let category):
                LigaturesSection(family: family.id, face: style.face, weight: style.weight, variations: style.variations,
                                 columns: columns, group: group, characters: ligatureCharacters, generation: generation,
                                 selection: selection, vector: { vector($0, style: style) }, hasOutline: { hasOutline($0, style: style) }, copyVectors: { copyVectors($0, style: style) },
                                 copyCharacters: { copyCharacters($0, style: style) }, overlay: { overlay($0, solid: $1, style: style) },
                                 firstIndex: index, category: category, after: previous, previousIsBar: previousIsBar, categories: categories, lifted: lifted)
            }
        }
    }

    static func bottom(of index: Int, in categories: [String], lifted: Set<Int>) -> CGFloat {
        let bottom = index + 1 < categories.count && categories[index + 1] == categories[index] ? max(0, 22 - GlyphHeader.barHeight) : 18
        return lifted.contains(index + 1) ? bottom - GlyphHeader.labelLift : bottom
    }

    private func section(_ prepared: PreparedSection, style: Style, index: Int, after previous: String?, previousIsBar: Bool?, categories: [String], lifted: Set<Int>) -> some View {
        let section = prepared.section
        let rows = prepared.rows
        let total = prepared.total
        let heading = GlyphHeading(index: index, category: section.category, name: section.name,
                                   detail: (section.kind.map { "(\($0)) " } ?? "") + "– \(total.plain)", after: previous, previousIsBar: previousIsBar,
                                   labelFollows: prepared.startsWithLabel)
        return Section {
            // Not a LazyVGrid per group, which made the page's lazy stack lay it out again at full CPU, nor a stack per group, which drew other groups' rows after a long jump.
            ForEach(rows.indices, id: \.self) { row in
                let above = row == 0 ? 0 : Self.runGap
                GlyphRow(open: open, selection: selection, cells: rows[row].cells) { selected, marked in
                    glyphRow(rows[row].cells, style: style, selected: selected, marked: marked, dots: !section.group.isStylisticSet)
                }
                .padding(.top, rows[row].label == nil ? 0 : above + Self.labelLine + Self.labelGap)
                .overlay(alignment: .topLeading) {
                    if let label = rows[row].label {
                        Text(label)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .frame(height: Self.labelLine)
                            .padding(.top, above)
                    }
                }
                .padding(.horizontal, Self.inset)
                .padding(.bottom, row == rows.count - 1 ? Self.bottom(of: index, in: categories, lifted: lifted) : Self.spacing)
                .id(RowID(group: section.group, row: row))
            }
        } header: {
            GlyphHeader(heading: heading)
        }
    }

    private var count: String {
        let ligatureCount = ligatures.reduce(0) { $0 + $1.ligatures.count } + sections.reduce(0) { $0 + $1.ligatures.count }
        var parts = [glyphCount == 1 ? String(localized: "1 glyph") : String(localized: "\(glyphCount.plain) glyphs")]
        if ligatureCount > 0 { parts.append(ligatureCount == 1 ? String(localized: "1 ligature") : String(localized: "\(ligatureCount.plain) ligatures")) }
        if alternateCount > 0 { parts.append(alternateCount == 1 ? String(localized: "1 alternate") : String(localized: "\(alternateCount.plain) alternates")) }
        return parts.joined(separator: " · ")
    }

    static func waits(for face: FontFace) -> Bool {
        FontLoader.shared.wouldWait(for: face.path) && !FontLoader.shared.failedPaths.contains(face.path)
    }

    static func rowFont(_ face: FontFace, weight: Double, variations: [String: Double]) -> CTFont {
        if waits(for: face) { return NSFont.systemFont(ofSize: glyphSize) }
        return FontLoader.shared.font(face, size: glyphSize, weight: weight, variations: variations)
    }

    private func glyphRow(_ cells: [Cell], style: Style, selected: Int?, marked: Set<Int>, dots: Bool) -> GlyphGridRow {
        let font = Self.rowFont(style.face, weight: style.weight, variations: style.variations)
        let open = open
        let hasLigatures = cells.contains { if case .ligature = $0 { true } else { false } }
        let actions = GridRowActions(open: { open.cell = cells[$0] },
                                     details: { AnyView(detailsWhenRead(cells[$0], style: style).environment(model)) },
                                     closed: { open.cell = nil }, menu: { copyMenu(cells[$0], style: style) },
                                     item: { .cell(cells[$0]) }, vector: { vector($0, style: style) }, hasOutline: { hasOutline($0, style: style) },
                                     copyVectors: { copyVectors($0, style: style) }, copyCharacters: { copyCharacters($0, style: style) },
                                     overlay: { overlay($0, solid: $1, style: style) },
                                     selection: selection,
                                     help: hasLigatures ? { if case .ligature(let ligature) = cells[$0] { ligature.text } else { "" } } : nil,
                                     metricsHeight: { index in
                                         Self.waits(for: style.face) ? nil : glyph(of: cells[index], style: style).map {
                                             GlyphMetrics.height(face: style.face, glyph: $0, weight: style.weight, variations: style.variations)
                                         }
                                     })
        return GlyphGridRow(cells: cells.map { gridCell($0, in: font, dot: dots) }, columns: columns, face: style.face, generation: generation,
                            weight: style.weight, variations: style.variations, selected: selected, marked: marked, actions: actions)
    }

    private func metrics(_ glyph: CGGlyph, cell: Cell, style: Style) -> some View {
        GlyphMetrics(face: style.face, glyph: glyph, weight: style.weight, variations: style.variations)
            .frame(maxWidth: .infinity)
            .contentShape(.rect)
            .onDrag { dragItem(cell, style: style) }
    }

    private func caption(_ scalar: UInt32, names: [String], tags: [String]) -> some View {
        VStack(spacing: 0) {
            Text(GlyphSection.shownName(of: scalar) ?? String(localized: "Unnamed"))
            Text(zip(names, tags).map { "\($0) (\($1))" }.joined(separator: "\n"))
                .foregroundStyle(.secondary)
        }
        .font(.callout).multilineTextAlignment(.center)
    }

    private func detailsWhenRead(_ cell: Cell, style: Style) -> some View {
        ReadingFonts(paths: [style.face.path]) { details(cell, style: style) }
    }

    private func details(_ cell: Cell, style: Style) -> some View {
        VStack(spacing: 10) {
            switch cell {
            case .character(let scalar):
                Group {
                    if let glyph = GlyphVectors.glyph(of: scalar, in: GlyphVectors.font(style.face, weight: style.weight, variations: style.variations)) {
                        GlyphMetrics(face: style.face, glyph: glyph, weight: style.weight, variations: style.variations)
                    } else {
                        FontText(text: Self.text(scalar), face: style.face, size: 96, weight: style.weight, variations: style.variations)
                            .minimumScaleFactor(0.25)
                            .foregroundStyle(Color.ink)
                            .frame(minHeight: 130)
                    }
                }
                .frame(maxWidth: .infinity)
                .contentShape(.rect)
                .onDrag { dragItem(cell, style: style) }
                Text(GlyphSection.shownName(of: scalar) ?? String(localized: "Unnamed")).font(.callout).multilineTextAlignment(.center)
                CharacterCodesGrid(scalar: scalar)
                VStack {
                    Button("Copy Character", systemImage: "doc.on.doc") { Self.copy(Self.text(scalar), shown: Self.shown(scalar), model: model) }
                        .help("Copy \(Self.shown(scalar))")
                    copyVectorButton(cell, style: style)
                }
                .buttonStyle(StillPushButtonStyle())
            case .feature(let glyph):
                metrics(glyph.glyph, cell: cell, style: style)
                caption(glyph.character, names: glyph.featureNames + glyph.otherNames, tags: glyph.featureTags + glyph.otherTags)
                CharacterCodesGrid(scalar: glyph.character)
                VStack {
                    let shown = Self.shown(glyph.character)
                    Button("Copy Character", systemImage: "doc.on.doc") { copyCharacter(cell, style: style) }
                        .help(glyph.feature == "locl"
                            ? String(localized: "Copy \(shown) (keeps this form in the preview above, and in other apps in \(glyph.featureName) text)")
                            : String(localized: "Copy \(shown) (keeps this form in the preview above, and in other apps with \(glyph.featureNames.listed()) on)"))
                    copyVectorButton(cell, style: style)
                }
                .buttonStyle(StillPushButtonStyle())
            case .alternate(let alternate):
                let names = alternate.listedNames
                metrics(alternate.glyph, cell: cell, style: style)
                caption(alternate.character, names: alternate.allFeatureNames, tags: alternate.allFeatures)
                CharacterCodesGrid(scalar: alternate.character)
                VStack {
                    Button("Copy Character", systemImage: "doc.on.doc") { copyCharacter(cell, style: style) }
                        .help("Copy \(Self.shown(alternate.character)) (keeps this form in the preview above, and in other apps with \(names) on)")
                    copyVectorButton(cell, style: style)
                }
                .buttonStyle(StillPushButtonStyle())
            case .ligature(let ligature):
                metrics(ligature.glyph, cell: cell, style: style)
                VStack(spacing: 0) {
                    Text(LigaturesSection.parts(of: ligature))
                    Text(verbatim: "\(ligature.localizedFormName) (locl)").foregroundStyle(.secondary)
                }
                .font(.callout).multilineTextAlignment(.center)
                VStack {
                    Button("Copy Characters", systemImage: "doc.on.doc") { copyCharacter(cell, style: style) }
                        .help(ligature.languages.isEmpty
                            ? String(localized: "Copy “\(ligature.text)” (appears as this ligature in the preview above, and in other apps with \(ligature.localizedFormName) on)")
                            : String(localized: "Copy “\(ligature.text)” (appears as this ligature in the preview above, and in other apps in \(ligature.localizedFormName) text)"))
                    copyVectorButton(cell, style: style)
                }
                .buttonStyle(StillPushButtonStyle())
            }
        }
        .padding(Self.popoverPadding)
        .frame(width: GlyphMetrics.popoverWidth(face: style.face, glyph: glyph(of: cell, style: style), weight: style.weight, variations: style.variations))
    }

    private func overlay(_ items: [GlyphItem], solid: GlyphItem, style: Style) -> AnyView {
        AnyView(ReadingFonts(paths: [style.face.path]) { overlayWhenRead(items, solid: solid, style: style) })
    }

    private func overlayWhenRead(_ items: [GlyphItem], solid: GlyphItem, style: Style) -> AnyView {
        let glyphs = ([solid] + items.filter { $0 != solid }).compactMap { glyph(of: $0, style: style) }
        return AnyView(VStack(spacing: 10) {
            if let glyph = glyphs.first {
                GlyphMetrics(face: style.face, glyph: glyph, weight: style.weight, variations: style.variations, behind: Array(glyphs.dropFirst()),
                             showsSides: false)
                    .frame(maxWidth: .infinity)
            }
            VStack {
                Button("Copy Characters", systemImage: "doc.on.doc") { copyCharacters(items, style: style) }
                    .help("Copy the \(items.count.plain) glyphs’ characters, with a space between them")
                Button("Copy as Vectors", systemImage: "doc.on.doc") {
                    CellPopover.shared.close()
                    copyVectors(items, style: style)
                }
                .disabled(!Self.hasOutline(glyphs, style: style))
                .help("Copy the \(items.count.plain) glyphs’ outlines as SVG files")
            }
            .buttonStyle(StillPushButtonStyle())
        }
        .padding(Self.popoverPadding)
        .frame(width: GlyphMetrics.popoverWidth(face: style.face, glyph: glyphs.first, behind: Array(glyphs.dropFirst()), weight: style.weight,
                                                variations: style.variations)))
    }

    private func hasOutline(_ items: [GlyphItem], style: Style) -> Bool {
        !Self.waits(for: style.face) && Self.hasOutline(items.compactMap { glyph(of: $0, style: style) }, style: style)
    }

    private static func hasOutline(_ glyphs: [CGGlyph], style: Style) -> Bool {
        let font = GlyphVectors.font(style.face, weight: style.weight, variations: style.variations)
        return glyphs.contains { CTFontCreatePathForGlyph(font, $0, nil).map { !$0.isEmpty } ?? false }
    }

    private func copyCharacters(_ items: [GlyphItem], style: Style) {
        var text = ""
        var runs: [SampleGlyphRun] = []
        var isPlain = true
        for item in items {
            if !text.isEmpty { text += " " }
            let clip = switch item {
            case .cell(let cell): sampleClip(cell, style: style)
            case .ligature(let tag, let ligature): LigaturesSection.sampleClip(ligature, tag: tag, family: family.id, face: style.face)
            }
            let location = (text as NSString).length
            runs += clip.glyphs.map { SampleGlyphRun(location: location + $0.location, glyph: $0.glyph) }
            text += clip.text
            isPlain = isPlain && !clip.text.isEmpty && clip.text.unicodeScalars.allSatisfy { scalar in
                !scalar.properties.isDefaultIgnorableCodePoint && scalar != "\u{2800}"
                    && ![.spaceSeparator, .lineSeparator, .paragraphSeparator, .control, .format, .nonspacingMark, .enclosingMark, .spacingMark,
                         .privateUse, .unassigned]
                        .contains(scalar.properties.generalCategory)
            }
        }
        SampleClip(text: text, glyphs: runs).copy()
        CellPopover.shared.close()
        model.showToast(isPlain && text.count <= 24 ? String(localized: "“\(text)” copied to clipboard") : String(localized: "\(items.count.plain) glyphs copied to clipboard"))
    }

    private func copyMenu(_ cell: Cell, style: Style) -> [GridMenuItem] {
        if case .ligature = cell {
            return [
                GridMenuItem(title: String(localized: "Copy Characters")) { copyCharacter(cell, style: style) },
                GridMenuItem(title: String(localized: "Copy as Vector"), isEnabled: outline(cell, style: style) != nil) { copyVector(cell, style: style) },
            ]
        }
        let scalar = cell.character
        return [
            GridMenuItem(title: String(localized: "Copy Character")) { copyCharacter(cell, style: style) },
            GridMenuItem(title: String(localized: "Copy as Vector"), isEnabled: outline(cell, style: style) != nil) { copyVector(cell, style: style) },
            GridMenuItem(title: String(localized: "Copy Unicode")) { Self.copy(CharacterCodes.unicode(scalar), shown: CharacterCodes.unicode(scalar), model: model) },
            GridMenuItem(title: String(localized: "Copy HTML Entity")) { Self.copy(CharacterCodes.htmlEntity(scalar), shown: CharacterCodes.htmlEntity(scalar), model: model) },
        ]
    }

    private func copyVectorButton(_ cell: Cell, style: Style) -> some View {
        Button("Copy as Vector", systemImage: "doc.on.doc") { copyVector(cell, style: style) }
            .disabled(outline(cell, style: style) == nil)
            .help("Copy the glyph’s outline as an editable vector shape or SVG code")
    }

    static func copy(_ text: String, shown: String, model: AppModel) {
        Self.copy(text)
        CellPopover.shared.close()
        model.showToast(String(localized: "\(shown) copied to clipboard"))
    }

    private func copyCharacter(_ cell: Cell, style: Style) {
        sampleClip(cell, style: style).copy()
        CellPopover.shared.close()
        model.showToast(String(localized: "\(Self.shown(cell)) copied to clipboard"))
    }

    private func sampleClip(_ cell: Cell, style: Style) -> SampleClip {
        let text = if case .ligature(let ligature) = cell { ligature.text } else { Self.text(cell.character) }
        let glyph: SampleGlyph? = switch cell {
        case .character: nil
        case .ligature(let ligature):
            SampleGlyph(family: family.id, characters: text, face: style.face, glyph: ligature.glyph, features: ["locl"])
        case .feature(let glyph):
            SampleGlyph(family: family.id, characters: text, face: style.face, glyph: glyph.glyph, features: glyph.featureTags)
        case .alternate(let alternate):
            SampleGlyph(family: family.id, characters: text, face: style.face, glyph: alternate.glyph,
                        features: alternate.drawnWith)
        }
        return SampleClip(text: text, glyph: glyph)
    }

    private func copyVector(_ cell: Cell, style: Style) {
        guard let outline = outline(cell, style: style) else { return NSSound.beep() }
        guard GlyphVectors.copy(outline, style: style.face.fullName, fallback: Self.fileFallback(cell), clip: sampleClip(cell, style: style)) else { return NSSound.beep() }
        CellPopover.shared.close()
        model.showToast(String(localized: "\(Self.shown(cell)) copied to clipboard as a vector"))
    }

    private static func shown(_ cell: Cell) -> String {
        if case .ligature(let ligature) = cell { String(localized: "“\(ligature.text)”") } else { shown(cell.character) }
    }

    static func shown(_ scalar: UInt32) -> String {
        guard let character = Unicode.Scalar(scalar) else { return CharacterCodes.unicode(scalar) }
        switch character.properties.generalCategory {
        case .spaceSeparator, .lineSeparator, .paragraphSeparator, .control, .format:
            return GlyphSection.shownName(of: scalar) ?? CharacterCodes.unicode(scalar)
        case .nonspacingMark, .enclosingMark, .spacingMark:
            return String(localized: "“\("\u{25CC}" + String(character))”")
        default:
            return String(localized: "“\(String(character))”")
        }
    }

    private func glyph(of cell: Cell, style: Style) -> CGGlyph? {
        switch cell {
        case .character(let scalar):
            Self.waits(for: style.face) ? nil : GlyphVectors.glyph(of: scalar, in: GlyphVectors.font(style.face, weight: style.weight, variations: style.variations))
        case .feature(let glyph): glyph.glyph
        case .alternate(let alternate): alternate.glyph
        case .ligature(let ligature): ligature.glyph
        }
    }

    private func glyph(of item: GlyphItem, style: Style) -> CGGlyph? {
        switch item {
        case .cell(let cell): glyph(of: cell, style: style)
        case .ligature(_, let ligature): ligature.glyph
        }
    }

    private func outline(_ cell: Cell, style: Style) -> GlyphOutline? {
        GlyphVectors.outline(glyph(of: cell, style: style), face: style.face, weight: style.weight, variations: style.variations)
    }

    private func dragItem(_ cell: Cell, style: Style) -> NSItemProvider {
        GlyphVectors.dragItem(outline(cell, style: style), style: style.face.fullName, fallback: Self.fileFallback(cell))
    }

    private func vector(_ item: GlyphItem, style: Style) -> GlyphVector? {
        switch item {
        case .cell(let cell):
            GlyphVector(outline(cell, style: style), style: style.face.fullName, fallback: Self.fileFallback(cell))
        case .ligature(_, let ligature):
            GlyphVector(GlyphVectors.outline(ligature.glyph, face: style.face, weight: style.weight, variations: style.variations),
                        style: style.face.fullName, fallback: LigaturesSection.fileFallback(ligature))
        }
    }

    private func copyVectors(_ items: [GlyphItem], style: Style) {
        let copied = GlyphVectors.copyFiles(items.compactMap { vector($0, style: style) })
        guard copied > 0 else { return NSSound.beep() }
        model.showToast(copied == 1 ? String(localized: "1 glyph copied to clipboard as an SVG file") : String(localized: "\(copied.plain) glyphs copied to clipboard as SVG files"))
    }

    private static func fileFallback(_ cell: Cell) -> String {
        switch cell {
        case .character(let scalar): CharacterCodes.unicode(scalar)
        case .feature(let glyph): ([CharacterCodes.unicode(glyph.character)] + glyph.featureTags).joined(separator: ".")
        case .alternate(let alternate): ([CharacterCodes.unicode(alternate.character)] + alternate.drawnWith).joined(separator: ".")
        case .ligature(let ligature): LigaturesSection.fileFallback(ligature)
        }
    }

    static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    static func text(_ scalar: UInt32) -> String {
        Unicode.Scalar(scalar).map { String(Character($0)) } ?? ""
    }

    private static func cellID(_ cell: Cell) -> String {
        switch cell {
        case .character(let scalar): CharacterCodes.unicode(scalar)
        case .feature(let glyph): "\(CharacterCodes.unicode(glyph.character)), \(glyph.featureNames.listed())"
        case .alternate(let alternate): "\(CharacterCodes.unicode(alternate.character)), \(alternate.listedNames)"
        case .ligature(let ligature): "Ligature of \(ligature.text), \(ligature.localizedFormName)"
        }
    }

    private func gridCell(_ cell: Cell, in font: CTFont, dot: Bool) -> GridCell {
        let id = Self.cellID(cell)
        switch cell {
        case .character(let scalar):
            if let glyph = GlyphVectors.glyph(of: scalar, in: font), Self.isCombining(scalar) || Self.takesNoRoom(glyph, in: font) {
                return GridCell(content: .glyph(glyph), id: id)
            }
            return GridCell(content: .text(Self.text(scalar)), id: id)
        case .feature(let glyph):
            return GridCell(content: .glyph(glyph.glyph), isAlternate: dot && cell.isAlternate, id: id)
        case .alternate(let alternate):
            return GridCell(content: .glyph(alternate.glyph), isAlternate: dot && cell.isAlternate, id: id)
        case .ligature(let ligature):
            return GridCell(content: .glyph(ligature.glyph), id: id)
        }
    }

    private static func takesNoRoom(_ glyph: CGGlyph, in font: CTFont) -> Bool {
        var glyph = glyph
        return CTFontGetAdvancesForGlyphs(font, .horizontal, &glyph, nil, 1) == 0
    }

    private static func isCombining(_ scalar: UInt32) -> Bool {
        switch Unicode.Scalar(scalar)?.properties.generalCategory {
        case .nonspacingMark, .enclosingMark: true
        default: false
        }
    }

    private struct Filter {
        let trimmed: String
        let lower: String
        let characterName: [UInt8]?
        let names: GlyphSection.Names
        let scalars: Set<UInt32>
        let code: UInt32?

        init(_ query: String, names: GlyphSection.Names) {
            self.names = names
            trimmed = query.trimmingCharacters(in: .whitespaces)
            lower = trimmed.lowercased()
            // Unicode names are ASCII capitals and digits, so only an ASCII query can be in one.
            characterName = trimmed.count > 1 && lower.utf8.allSatisfy { $0 < 0x80 } ? Array(lower.uppercased().utf8) : nil
            scalars = Set(trimmed.unicodeScalars.map(\.value))
            code = UInt32(trimmed.uppercased().replacingOccurrences(of: "U+", with: "").replacingOccurrences(of: "0X", with: ""), radix: 16)
        }

        var isEmpty: Bool { trimmed.isEmpty }

        func matches(_ scalar: UInt32) -> Bool {
            scalars.contains(scalar) || scalar == code
                || characterName.map { names.contains($0, in: scalar) } ?? false
        }

        func matches(feature name: String, tag: String) -> Bool {
            trimmed.count > 1 && (name.lowercased().contains(lower) || tag == lower)
        }
    }

    private func shownAlternates(of scalar: UInt32, _ filter: Filter) -> [FeatureAlternate] {
        guard let all = alternates[scalar], !all.isEmpty else { return [] }
        guard !filter.isEmpty, !filter.matches(scalar) else { return all }
        return all.filter { alternate in zip(alternate.allFeatureNames, alternate.allFeatures).contains { filter.matches(feature: $0, tag: $1) } }
    }

    private func filtered(_ sections: [GlyphSection]) -> [GlyphSection] {
        let filter = Filter(query, names: names)
        guard !filter.isEmpty else { return sections }
        return sections.compactMap { section in
            let characters = section.scalars.filter { filter.matches($0) || !shownAlternates(of: $0, filter).isEmpty }
            let glyphs = section.glyphs.filter { glyph in
                filter.matches(glyph.character) || zip(glyph.featureNames + glyph.otherNames, glyph.featureTags + glyph.otherTags).contains { filter.matches(feature: $0, tag: $1) }
            }
            let ligatures = section.ligatures.filter { matches($0, filter) || filter.matches(feature: $0.localizedFormName, tag: "locl") }
            return characters.isEmpty && glyphs.isEmpty && ligatures.isEmpty ? nil
                : GlyphSection(group: section.group, scalars: characters, glyphs: glyphs, ligatures: ligatures)
        }
    }

    private func matches(_ ligature: Ligature, _ filter: Filter) -> Bool {
        let own = ligatureCharacters[ligature.glyph]
        return ligature.text.localizedCaseInsensitiveContains(filter.trimmed)
            || filter.code.map { ligature.characters.contains($0) || own == $0 } ?? false
            || own.flatMap(Unicode.Scalar.init).map { String(Character($0)) == filter.trimmed } ?? false
    }

    private func filtered(_ groups: [LigatureGroup]) -> [LigatureGroup] {
        let filter = Filter(query, names: names)
        guard !filter.isEmpty else { return groups }
        return groups.compactMap { group in
            let matches = group.ligatures.filter { self.matches($0, filter) }
            return matches.isEmpty ? nil : LigatureGroup(tag: group.tag, ligatures: matches, script: group.script)
        }
    }
}

extension FocusedValues {
    @Entry var glyphTileSize: Binding<Double>?
}

@Observable
final class OpenCell {
    var cell: GlyphCell?
}

private struct GlyphRow: View {
    let open: OpenCell
    let selection: GlyphSelection
    let cells: [GlyphCell]
    let row: (_ selected: Int?, _ marked: Set<Int>) -> GlyphGridRow

    var body: some View {
        let items = selection.items
        row(open.cell.flatMap { cells.firstIndex(of: $0) }, items.isEmpty ? [] : Set(cells.indices.filter { items.contains(.cell(cells[$0])) }))
    }
}

private struct CharacterCodesGrid: View {
    let scalar: UInt32

    var body: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 0) {
            GridRow {
                Text("Unicode").foregroundStyle(.secondary).gridColumnAlignment(.trailing)
                Text(CharacterCodes.unicode(scalar)).monospaced().textSelection(.enabled)
            }
            GridRow {
                Text("HTML").foregroundStyle(.secondary)
                HStack(spacing: 10) {
                    if let named = CharacterCodes.namedEntity(scalar) {
                        Text(named).monospaced().textSelection(.enabled)
                    }
                    Text(CharacterCodes.numericReference(scalar)).monospaced().textSelection(.enabled)
                }
            }
        }
        .font(.callout)
    }
}
