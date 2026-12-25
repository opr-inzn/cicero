import CiceroCore
import CoreText
import SwiftUI

struct LigaturesSection: View {
    @Environment(AppModel.self) private var model
    let family: String
    let face: FontFace
    let weight: Double
    let variations: [String: Double]
    let columns: Int
    let groups: [LigatureGroup]
    let characters: [CGGlyph: UInt32]
    let generation: Int
    let selection: GlyphSelection
    let vector: (GlyphItem) -> GlyphVector?
    let hasOutline: ([GlyphItem]) -> Bool
    let copyVectors: ([GlyphItem]) -> Void
    let copyCharacters: ([GlyphItem]) -> Void
    let overlay: (_ items: [GlyphItem], _ solid: GlyphItem) -> AnyView
    let firstIndex: Int
    let category: String
    let after: String?
    let previousIsBar: Bool?
    let categories: [String]
    let lifted: Set<Int>
    @State private var popover: (tag: String, ligature: Ligature)?

    private static var spacing: CGFloat { GlyphsSection.spacing }
    private static var inset: CGFloat { GlyphsSection.inset }

    var body: some View {
        ForEach(Array(groups.enumerated()), id: \.element.id) { index, group in
            let heading = GlyphHeading(index: firstIndex + index, category: category, name: group.name,
                                       detail: "– \(group.ligatures.count.plain)", after: index == 0 ? after : category,
                                       previousIsBar: index == 0 ? previousIsBar : groups[index - 1].name == category)
            Section {
                let rows = (group.ligatures.count + columns - 1) / columns
                ForEach(0..<rows, id: \.self) { row in
                    ligatureRow(group.ligatures[row * columns ..< min((row + 1) * columns, group.ligatures.count)], in: group)
                        .padding(.horizontal, Self.inset)
                        .padding(.bottom, row == rows - 1 ? GlyphsSection.bottom(of: firstIndex + index, in: categories, lifted: lifted) : Self.spacing)
                        .id(GlyphsSection.LigatureRowID(group: group.id, row: row))
                }
            } header: {
                GlyphHeader(heading: heading)
            }
        }
    }

    private func ligatureRow(_ ligatures: ArraySlice<Ligature>, in group: LigatureGroup) -> some View {
        let column = popover.flatMap { shown in
            shown.tag == group.tag ? ligatures.firstIndex(of: shown.ligature) : nil
        }.map { $0 - ligatures.startIndex }
        let shown = Array(ligatures)
        let actions = GridRowActions(open: { popover = (group.tag, shown[$0]) },
                                     details: { AnyView(details(shown[$0], in: group).environment(model)) },
                                     closed: { popover = nil }, menu: { menu(shown[$0], in: group) },
                                     item: { .ligature(tag: group.tag, shown[$0]) }, vector: vector, hasOutline: hasOutline, copyVectors: copyVectors,
                                     copyCharacters: copyCharacters, overlay: overlay, selection: selection, help: { shown[$0].text })
        let items = selection.items
        let marked = items.isEmpty ? [] : Set(shown.indices.filter { items.contains(.ligature(tag: group.tag, shown[$0])) })
        return GlyphGridRow(cells: shown.map { Self.cell(of: $0, in: group) }, columns: columns,
                            face: face, generation: generation, weight: weight, variations: variations, padding: 2, selected: column,
                            marked: marked, actions: actions)
    }

    static func cell(of ligature: Ligature, in group: LigatureGroup) -> GridCell {
        GridCell(content: .glyph(ligature.glyph), id: "Ligature of \(ligature.text) in \(group.id)")
    }

    private func menu(_ ligature: Ligature, in group: LigatureGroup) -> [GridMenuItem] {
        var items = [
            GridMenuItem(title: String(localized: "Copy Characters")) { copyCharacters(ligature, in: group) },
            GridMenuItem(title: String(localized: "Copy as Vector"), isEnabled: outline(ligature) != nil) { copyVector(ligature, in: group) },
        ]
        if let character = characters[ligature.glyph] {
            items.append(GridMenuItem(title: String(localized: "Copy Unicode")) { copy(CharacterCodes.unicode(character), shown: CharacterCodes.unicode(character)) })
        }
        return items
    }

    private func details(_ ligature: Ligature, in group: LigatureGroup) -> some View {
        VStack(spacing: 10) {
            GlyphMetrics(face: face, glyph: ligature.glyph, weight: weight, variations: variations)
                .frame(maxWidth: .infinity)
                .contentShape(.rect)
                .onDrag { dragItem(ligature) }
            VStack(spacing: 0) {
                Text(ligature.characters.compactMap(Unicode.Scalar.init).map { String(Character($0)) }.joined(separator: " + "))
                Text("\(group.name(of: ligature)) (\(group.tag))").foregroundStyle(.secondary)
            }
            .font(.callout)
            if let character = characters[ligature.glyph] {
                Text("\(CharacterCodes.unicode(character))\(GlyphSection.shownName(of: character).map { ", \($0)" } ?? "")")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .textSelection(.enabled)
            }
            VStack {
                Button("Copy Characters", systemImage: "doc.on.doc") { copyCharacters(ligature, in: group) }
                    .help(group.tag == "locl" && !ligature.languages.isEmpty
                        ? String(localized: "Copy “\(ligature.text)” (appears as this ligature in the preview above, and in other apps in \(group.name(of: ligature)) text)")
                        : String(localized: "Copy “\(ligature.text)” (appears as this ligature in the preview above, and in other apps with \(group.name) on)"))
                Button("Copy as Vector", systemImage: "doc.on.doc") { copyVector(ligature, in: group) }
                    .disabled(outline(ligature) == nil)
                    .help("Copy the ligature’s outline as an editable vector shape or SVG code")
            }
            .buttonStyle(StillPushButtonStyle())
        }
        .multilineTextAlignment(.center)
        .padding(GlyphsSection.popoverPadding)
        .frame(width: GlyphMetrics.popoverWidth(face: face, glyph: ligature.glyph, weight: weight, variations: variations))
    }

    private func copy(_ text: String, shown: String) {
        GlyphsSection.copy(text)
        CellPopover.shared.close()
        model.showToast(String(localized: "\(shown) copied to clipboard"))
    }

    private func copyCharacters(_ ligature: Ligature, in group: LigatureGroup) {
        sampleClip(ligature, in: group).copy()
        CellPopover.shared.close()
        model.showToast(String(localized: "“\(ligature.text)” copied to clipboard"))
    }

    private func sampleClip(_ ligature: Ligature, in group: LigatureGroup) -> SampleClip {
        Self.sampleClip(ligature, tag: group.tag, family: family, face: face)
    }

    static func sampleClip(_ ligature: Ligature, tag: String, family: String, face: FontFace) -> SampleClip {
        SampleClip(text: ligature.text, glyph: SampleGlyph(family: family, characters: ligature.text, face: face, glyph: ligature.glyph, features: [tag]))
    }

    private func copyVector(_ ligature: Ligature, in group: LigatureGroup) {
        guard let outline = outline(ligature) else { return NSSound.beep() }
        guard GlyphVectors.copy(outline, style: face.fullName, fallback: Self.fileFallback(ligature), clip: sampleClip(ligature, in: group)) else { return NSSound.beep() }
        CellPopover.shared.close()
        model.showToast(String(localized: "“\(ligature.text)” copied to clipboard as a vector"))
    }

    private func outline(_ ligature: Ligature) -> GlyphOutline? {
        GlyphVectors.outline(ligature.glyph, face: face, weight: weight, variations: variations)
    }

    private func dragItem(_ ligature: Ligature) -> NSItemProvider {
        GlyphVectors.dragItem(outline(ligature), style: face.fullName, fallback: Self.fileFallback(ligature))
    }

    static func fileFallback(_ ligature: Ligature) -> String {
        ligature.characters.compactMap(Unicode.Scalar.init).map { String(Character($0)) }.joined(separator: "_")
    }
}

struct GlyphImage: View {
    let face: FontFace
    let glyph: CGGlyph
    let size: CGFloat
    var weight: Double = 400
    var variations: [String: Double] = [:]

    var body: some View {
        Canvas { context, area in
            let font = FontLoader.shared.font(face, size: size, weight: weight, variations: variations)
            let color = Color.ink.resolve(in: context.environment).cgColor
            context.withCGContext { cg in
                GlyphDrawing.draw(glyph, font: font, in: CGRect(origin: .zero, size: area), color: color, into: cg)
            }
        }
    }
}
