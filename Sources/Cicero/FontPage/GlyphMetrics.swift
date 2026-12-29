import CiceroCore
import SwiftUI

struct GlyphMetrics: View {
    let face: FontFace
    let glyph: CGGlyph
    var weight: Double = 400
    var variations: [String: Double] = [:]
    var behind: [CGGlyph] = []
    var showsSides = true
    @AppStorage(TextDirection.key) private var direction = TextDirection.leftToRight

    private static func labelRoom(_ layout: Layout) -> CGFloat { layout.isVertical ? 90 : 58 }
    private static let topRoom: CGFloat = 14
    private static let bottomRoom: CGFloat = 18
    private static let labelHeight: CGFloat = 14

    static func ascenderHeight(of font: CTFont) -> CGFloat? {
        var characters = Array("bdhkl".utf16), glyphs = [CGGlyph](repeating: 0, count: characters.count)
        CTFontGetGlyphsForCharacters(font, &characters, &glyphs, characters.count)
        return glyphs.filter { $0 != 0 }.compactMap { glyph -> CGFloat? in
            guard let path = CTFontCreatePathForGlyph(font, glyph, nil), !path.boundingBoxOfPath.isNull else { return nil }
            return path.boundingBoxOfPath.maxY
        }.max()
    }

    private struct Layout {
        let font: CTFont
        let units: CGFloat
        let bounds: CGRect
        let width: CGFloat
        let lines: [(value: CGFloat, names: [String])]
        let numbers: [String: CGFloat]
        let isVertical: Bool
        let top: CGFloat, bottom: CGFloat, left: CGFloat, right: CGFloat
        let scale: CGFloat
        let height: CGFloat

        init(face: FontFace, glyph: CGGlyph, behind: [CGGlyph], weight: Double, variations: [String: Double], vertical: Bool) {
            let unitsPerEm = CGFloat(CTFontGetUnitsPerEm(FontLoader.shared.font(face, size: 12, weight: weight, variations: variations)))
            units = unitsPerEm > 0 ? unitsPerEm : 1000
            font = FontLoader.shared.font(face, size: units, weight: weight, variations: variations)
            var glyph = glyph
            var bounds = CGRect.zero
            CTFontGetBoundingRectsForGlyphs(font, .horizontal, &glyph, &bounds, 1)
            var advance = CGSize.zero
            CTFontGetAdvancesForGlyphs(font, .horizontal, &glyph, &advance, 1)
            width = advance.width.rounded()
            let capHeight = CTFontGetCapHeight(font).rounded()
            var lines: [(value: CGFloat, names: [String])] = [("Cap Height", capHeight), ("x-Height", CTFontGetXHeight(font).rounded()),
                                                              ("Baseline", 0), ("Descender", -CTFontGetDescent(font).rounded())]
                .filter { $0.0 == "Baseline" || $0.1 != 0 }
                .map { ($0.1, [$0.0]) }
            if let ascender = GlyphMetrics.ascenderHeight(of: font)?.rounded() {
                if capHeight != 0, abs(ascender - capHeight) <= units / 100 {
                    lines[0].names.insert("Ascender", at: 0)
                } else {
                    lines.append((ascender, ["Ascender"]))
                }
            }
            isVertical = vertical && FontFeatureGroup.canBeVertical(font)
            if isVertical {
                var verticalAdvance = CGSize.zero, translation = CGSize.zero
                CTFontGetAdvancesForGlyphs(font, .vertical, &glyph, &verticalAdvance, 1)
                CTFontGetVerticalTranslationsForGlyphs(font, &glyph, &translation, 1)
                let origin = (-translation.height).rounded(), length = verticalAdvance.width.rounded()
                lines = []
                for (value, name) in [(origin, "Vertical Origin"), (0, "Baseline"), (origin - length, "Vertical Advance")] {
                    if let same = lines.firstIndex(where: { $0.value == value }) { lines[same].names.append(name) } else { lines.append((value, [name])) }
                }
                numbers = ["Vertical Advance": length]
            } else {
                numbers = [:]
            }
            lines.sort { $0.value > $1.value }
            self.bounds = bounds
            self.lines = lines
            var others = [CGRect](repeating: .zero, count: behind.count)
            CTFontGetBoundingRectsForGlyphs(font, .horizontal, behind, &others, behind.count)
            var advances = [CGSize](repeating: .zero, count: behind.count)
            CTFontGetAdvancesForGlyphs(font, .horizontal, behind, &advances, behind.count)
            let ink = ([bounds] + others).filter { !$0.isEmpty }.reduce(CGRect.null) { $0.union($1) }
            let lineTop = lines.map(\.value).max() ?? 0, lineBottom = lines.map(\.value).min() ?? 0
            top = max(ink.isNull ? 0 : ink.maxY, lineTop)
            bottom = min(ink.isNull ? 0 : ink.minY, lineBottom)
            let span = lineTop > 0 ? lineTop - lineBottom : CTFontGetAscent(font) + CTFontGetDescent(font)
            scale = (GlyphsSection.metricsHeight - GlyphMetrics.topRoom - GlyphMetrics.bottomRoom) / max(span, units / 2, 1)
            let tallest = (GlyphMetrics.screen?.height ?? 900) * 0.6
            height = min(((top - bottom) * scale).rounded(.up) + GlyphMetrics.topRoom + GlyphMetrics.bottomRoom, max(tallest, GlyphsSection.metricsHeight))
            let spans = [(bounds, width)] + zip(others, advances.map { $0.width.rounded() })
            let edges = spans.map { box, advance in (min(0, box.isEmpty ? 0 : box.minX), max(advance, box.isEmpty ? 0 : box.maxX)) }
            left = edges.map(\.0).min() ?? 0
            right = edges.map(\.1).max() ?? 0
        }
    }

    private static func title(of line: String) -> String {
        switch line {
        case "Cap Height": String(localized: "Cap Height")
        case "x-Height": String(localized: "x-Height")
        case "Baseline": String(localized: "Baseline")
        case "Descender": String(localized: "Descender")
        case "Ascender": String(localized: "Ascender")
        case "Vertical Origin": String(localized: "Vertical Origin")
        case "Vertical Advance": String(localized: "Vertical Advance")
        default: line
        }
    }

    private static var screen: CGRect? { (NSApp.mainWindow?.screen ?? NSScreen.main)?.visibleFrame }

    private static var isVerticalText: Bool { UserDefaults.standard.string(forKey: TextDirection.key) == TextDirection.topToBottom.rawValue }

    static func height(face: FontFace, glyph: CGGlyph, weight: Double, variations: [String: Double]) -> CGFloat {
        Layout(face: face, glyph: glyph, behind: [], weight: weight, variations: variations, vertical: isVerticalText).height
    }

    static func popoverWidth(face: FontFace, glyph: CGGlyph?, behind: [CGGlyph] = [], weight: Double, variations: [String: Double]) -> CGFloat {
        guard let glyph else { return GlyphsSection.popoverWidth }
        let layout = Layout(face: face, glyph: glyph, behind: behind, weight: weight, variations: variations, vertical: isVerticalText)
        let wanted = (layout.right - layout.left) * layout.scale + 2 * labelRoom(layout) + 2 * GlyphsSection.popoverPadding
        let widest = max(GlyphsSection.widestPopover, (screen?.width ?? 0) - 80)
        return min(max(GlyphsSection.popoverWidth, wanted.rounded(.up)), widest)
    }

    var body: some View {
        let layout = Layout(face: face, glyph: glyph, behind: behind, weight: weight, variations: variations, vertical: direction == .topToBottom)
        Canvas { context, area in
            let (font, bounds, width, lines) = (layout.font, layout.bounds, layout.width, layout.lines)
            let (top, bottom, left, right) = (layout.top, layout.bottom, layout.left, layout.right)
            var glyph = glyph
            var scale = layout.scale
            if top > bottom { scale = min(scale, (area.height - Self.topRoom - Self.bottomRoom) / (top - bottom)) }
            if right > left { scale = min(scale, (area.width - 2 * Self.labelRoom(layout)) / (right - left)) }
            let baseline = (Self.topRoom + (area.height - Self.topRoom - Self.bottomRoom + (top - bottom) * scale) / 2 + bottom * scale).rounded()
            let origin = ((area.width - (right - left) * scale) / 2 - left * scale).rounded()
            let label = Font.caption2.weight(.medium), light = Color.primary.opacity(0.15)
            var used = area.height
            for line in lines.reversed() {
                let y = baseline - line.value * scale + 0.5
                let isBaseline = line.names.contains("Baseline")
                let ink = isBaseline ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.secondary)
                let isVerticalLine = line.names.contains { layout.numbers[$0] != nil || $0 == "Vertical Origin" }
                context.stroke(Path { $0.move(to: CGPoint(x: 0, y: y)); $0.addLine(to: CGPoint(x: area.width, y: y)) },
                               with: .color(isBaseline ? .accentColor : isVerticalLine ? Color.primary.opacity(0.4) : light),
                               style: StrokeStyle(lineWidth: 1, dash: isVerticalLine ? [3, 2] : []))
                for name in line.names.reversed() {
                    let below = !["Ascender", "Descender", "Vertical Advance"].contains(name) && y + 2 + Self.labelHeight <= used
                    let labelY = below ? y + 2 : min(y - 2, used)
                    used = below ? y : labelY - Self.labelHeight
                    context.draw(Text(Self.title(of: name)).font(label).foregroundStyle(ink), at: CGPoint(x: 0, y: labelY), anchor: below ? .topLeading : .bottomLeading)
                    guard name == line.names.last else { continue }
                    context.draw(Text(Int(layout.numbers[name] ?? line.value).plain).font(label).foregroundStyle(ink),
                                 at: CGPoint(x: area.width, y: labelY), anchor: below ? .topTrailing : .bottomTrailing)
                }
            }
            if showsSides, !layout.isVertical {
                let leftX = origin.rounded() + 0.5, rightX = (origin + width * scale).rounded() + 0.5
                for x in [leftX, rightX] {
                    context.stroke(Path { $0.move(to: CGPoint(x: x, y: 0)); $0.addLine(to: CGPoint(x: x, y: area.height)) }, with: .color(light), lineWidth: 1)
                }
                func number(_ value: CGFloat, at x: CGFloat, _ anchor: UnitPoint) {
                    context.draw(Text(Int(value.rounded()).plain).font(label).foregroundStyle(.secondary), at: CGPoint(x: x, y: area.height), anchor: anchor)
                }
                number(width, at: (leftX + rightX) / 2, .bottom)
                if !bounds.isEmpty {
                    number(bounds.minX, at: leftX - 3, .bottomTrailing)
                    number(width - bounds.maxX, at: rightX + 3, .bottomLeading)
                }
            }
            let color = Color.ink.resolve(in: context.environment).cgColor
            let alpha = max(0.03, min(0.35, 1 - pow(0.3, 1 / CGFloat(max(behind.count, 1)))))
            context.withCGContext { cg in
                cg.translateBy(x: origin, y: baseline)
                cg.scaleBy(x: scale, y: -scale)
                var position = CGPoint.zero
                cg.setFillColor(color.copy(alpha: color.alpha * alpha) ?? color)
                for var other in behind {
                    CTFontDrawGlyphs(font, &other, &position, 1, cg)
                }
                cg.setFillColor(color)
                CTFontDrawGlyphs(font, &glyph, &position, 1, cg)
            }
        }
        .frame(height: layout.height)
    }
}
