import CiceroCore
import SwiftUI

struct RowPreview {
    let text: String
    let font: CTFont
    let lineHeight: CGFloat

    init(family: Family, style: LibraryFace, weight: Double, model: AppModel, preview: PreviewSettings) {
        let shown = model.scriptSamples.text(preview.text(for: family, face: style.face), for: style.face)
        text = shown.isEmpty ? " " : shown
        font = FontLoader.shared.font(style.face, size: preview.listSize, weight: weight, variations: model.variations(for: family, face: style.id),
                                      features: FontFeatureGroup.resolveFigures(model.searchFeatures, for: style.face))
        lineHeight = FontListRow.lineHeight(preview.listSize)
    }
}

enum RowCell {
    case empty
    case text(Text, truncation: Text.TruncationMode = .middle, plain: String = "", indent: CGFloat = 0)
    case name(Text, count: Text)
    case names([String])
    case format(Text, isVariable: Bool)
    case checkmark
    case preview(RowPreview)

    static func coverage(_ cell: CoverageCell?) -> RowCell {
        switch cell {
        case .largest(let name, _): .text(Text(name).foregroundStyle(.secondary))
        case .missing(0, _): .checkmark
        case .missing(let missing, _): .text(Text("\(missing.plain) missing").foregroundStyle(.secondary))
        case nil: .empty
        }
    }
}

nonisolated struct RowWidths: VectorArithmetic, Sendable {
    var values: [CGFloat]

    static var zero: RowWidths { RowWidths(values: []) }

    static func + (a: RowWidths, b: RowWidths) -> RowWidths { a.with(b, +) }
    static func - (a: RowWidths, b: RowWidths) -> RowWidths { a.with(b, -) }

    private func with(_ other: RowWidths, _ combine: (CGFloat, CGFloat) -> CGFloat) -> RowWidths {
        RowWidths(values: (0..<max(values.count, other.values.count)).map { index in
            combine(index < values.count ? values[index] : 0, index < other.values.count ? other.values[index] : 0)
        })
    }

    mutating func scale(by factor: Double) { for index in values.indices { values[index] *= factor } }

    var magnitudeSquared: Double { values.reduce(0) { $0 + $1 * $1 } }
}

struct DrawnRow<Parts: View, Live: View>: View {
    let columns: [FontListColumn]
    let widths: [FontListColumn: CGFloat]
    let height: CGFloat
    var dots: [TagDot] = []
    var tag: StatusTag?
    let cell: (FontListColumn) -> RowCell
    @ViewBuilder let live: (FontListColumn) -> Live
    @ViewBuilder let parts: () -> Parts
    @State private var hasPointer = false
    @State private var showsParts = false

    #if CICERO_MEASURE
    static var alwaysParts: Bool { ProcessInfo.processInfo.environment["CICERO_LIST"] == "parts" }
    #else
    static var alwaysParts: Bool { false }
    #endif

    var body: some View {
        ZStack(alignment: .leading) {
            if showsParts || Self.alwaysParts {
                parts()
                    .padding(.leading, FontListRow.inset)
                    .padding(.trailing, FontListRow.spacing)
            } else {
                RowCanvas(cells: columns.map(cell), widths: RowWidths(values: columns.map { widths[$0] ?? $0.defaultWidth }), height: height, dots: dots, tag: tag)
                ForEach(columns.filter { [.status, .name, .preview].contains($0) }) { column in
                    ZStack(alignment: .leading) { live(column) }.frame(width: widths[column] ?? column.defaultWidth, height: height, alignment: .leading).clipped()
                        .padding(.leading, columns.prefix { $0 != column }.reduce(FontListRow.inset) { $0 + (widths[$1] ?? $1.defaultWidth) + FontListRow.spacing })
                }
            }
        }
        .onHover { hasPointer = $0 }
        .task(id: hasPointer) {
            guard hasPointer else { return showsParts = false }
            // The real parts, for their tooltips, only under a pointer at rest: rows scrolling past it would cost as much as drawing none of them, and a change between press and release would lose the click.
            repeat { try? await Task.sleep(for: .milliseconds(150)) } while !Task.isCancelled && NSEvent.pressedMouseButtons != 0
            if !Task.isCancelled { showsParts = true }
        }
    }
}

struct RowCanvas: View, Animatable {
    let cells: [RowCell]
    nonisolated var widths: RowWidths
    let height: CGFloat
    var dots: [TagDot] = []
    var tag: StatusTag?
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale

    static let arrowWidth: CGFloat = 14
    private static let nameSpacing: CGFloat = 6

    private enum Symbol { case dots, tag }

    nonisolated var animatableData: RowWidths {
        get { widths }
        set { widths = newValue }
    }

    var body: some View {
        let scheme = colorScheme, scale = displayScale
        Canvas { context, _ in
            _ = scheme
            var x = FontListRow.inset
            for (cell, width) in zip(cells, widths.values) {
                draw(cell, in: CGRect(x: x, y: 0, width: width, height: height), context, scale: scale)
                x += width + FontListRow.spacing
            }
        } symbols: {
            if !dots.isEmpty { TagDots(dots: dots).tag(Symbol.dots) }
            if let tag { tag.tag(Symbol.tag) }
        }
        .lineLimit(1)
        .truncationMode(.middle)
        .allowsHitTesting(false)
    }

    private func draw(_ cell: RowCell, in rect: CGRect, _ context: GraphicsContext, scale: CGFloat) {
        guard rect.width > 0 else { return }
        var context = context
        if case .empty = cell { return }
        context.clip(to: Path(rect))
        switch cell {
        case .empty: break
        case .text(let text, .tail, let plain, let indent):
            func style(_ string: String) -> Text { Text(string).monospacedDigit().foregroundStyle(.secondary) }
            let shown = Self.shortened(plain, to: rect.width - indent) { context.resolve(style($0)).measure(in: Self.unlimited).width }
            draw(shown == plain ? text : style(shown), at: rect.minX + indent, width: rect.width - indent, context, scale: scale)
        case .text(let text, _, _, let indent):
            draw(text, at: rect.minX + indent, width: rect.width - indent, context, scale: scale)
        case .name(let name, let count): drawName(name, count: count, in: rect, context, scale: scale)
        case .names(let names): drawNames(names, in: rect, context, scale: scale)
        case .format(let text, let isVariable):
            var room = rect.width
            let icon = isVariable ? context.resolve(Text(Image(systemName: "slider.horizontal.3")).foregroundStyle(.secondary)) : nil
            let iconSize = icon?.measure(in: Self.unlimited) ?? .zero
            if icon != nil { room -= iconSize.width + 4 }
            let shown = context.resolve(text)
            let size = shown.measure(in: CGSize(width: max(0, room), height: height))
            let baseline = max(shown.firstBaseline(in: size), icon?.firstBaseline(in: iconSize) ?? 0)
            let below = max(size.height - shown.firstBaseline(in: size), iconSize.height - (icon?.firstBaseline(in: iconSize) ?? 0))
            let top = Self.top(baseline + below, in: height, scale: scale)
            context.draw(shown, in: CGRect(x: rect.minX, y: top + baseline - shown.firstBaseline(in: size), width: size.width, height: size.height))
            if let icon {
                context.draw(icon, in: CGRect(x: Self.snapped(rect.minX + size.width + 4, scale: scale), y: top + baseline - icon.firstBaseline(in: iconSize), width: iconSize.width, height: iconSize.height))
            }
        case .checkmark:
            var image = context.resolve(Image(systemName: "checkmark"))
            image.shading = .style(.secondary)
            context.draw(image, in: CGRect(x: rect.minX, y: Self.top(image.size.height, in: height, scale: scale), width: image.size.width, height: image.size.height))
        case .preview(let preview):
            FontLine.draw(preview.text, font: preview.font, in: &context, at: CGPoint(x: rect.minX, y: (height - preview.lineHeight) / 2), width: rect.width, height: preview.lineHeight, scale: scale)
        }
    }

    private static let unlimited = CGSize(width: CGFloat.infinity, height: .infinity)

    private static func top(_ content: CGFloat, in height: CGFloat, scale: CGFloat) -> CGFloat { ((height - content) / 2 * scale).rounded(.down) / scale }

    private static func snapped(_ x: CGFloat, scale: CGFloat) -> CGFloat { (x * scale).rounded() / scale }

    @discardableResult
    private func draw(_ text: Text, at x: CGFloat, width: CGFloat, _ context: GraphicsContext, scale: CGFloat) -> CGFloat {
        guard width > 0 else { return 0 }
        let shown = context.resolve(text)
        let size = shown.measure(in: CGSize(width: width, height: height))
        context.draw(shown, in: CGRect(x: x, y: Self.top(size.height, in: height, scale: scale), width: min(width, size.width), height: size.height))
        return size.width
    }

    private static func shortened(_ text: String, to width: CGFloat, fits: (String) -> CGFloat) -> String {
        guard fits(text) > width else { return text }
        let characters = Array(text)
        func cut(_ count: Int) -> String { String(characters[..<count]).trimmingCharacters(in: .whitespaces) + "…" }
        var low = 0, high = characters.count
        while low < high {
            let middle = (low + high + 1) / 2
            if fits(cut(middle)) <= width { low = middle } else { high = middle - 1 }
        }
        return cut(low)
    }

    private func drawName(_ name: Text, count: Text, in rect: CGRect, _ context: GraphicsContext, scale: CGFloat) {
        let marks = [dots.isEmpty ? nil : context.resolveSymbol(id: Symbol.dots), tag == nil ? nil : context.resolveSymbol(id: Symbol.tag)].compactMap(\.self)
        let number = context.resolve(count).measure(in: Self.unlimited).width
        let room = rect.width - Self.arrowWidth - Self.nameSpacing - 4 - number - marks.reduce(0) { $0 + $1.size.width + Self.nameSpacing }
        var x = rect.minX + Self.arrowWidth + Self.nameSpacing
        x += draw(name, at: x, width: max(0, room), context, scale: scale) + 4
        x += draw(count, at: Self.snapped(x, scale: scale), width: number, context, scale: scale)
        for mark in marks {
            x += Self.nameSpacing
            context.draw(mark, in: CGRect(x: Self.snapped(x, scale: scale), y: Self.top(mark.size.height, in: height, scale: scale), width: mark.size.width, height: mark.size.height))
            x += mark.size.width
        }
    }

    private func drawNames(_ names: [String], in rect: CGRect, _ context: GraphicsContext, scale: CGFloat) {
        func style(_ string: String) -> Text { Text(string).foregroundStyle(.secondary) }
        guard let first = names.first else { return }
        func width(_ string: String) -> CGFloat { context.resolve(style(string)).measure(in: Self.unlimited).width }
        for shown in (1...names.count).reversed() {
            let text = NameList.text(names, shown)
            if width(text) <= rect.width {
                draw(style(text), at: rect.minX, width: rect.width, context, scale: scale)
                return
            }
        }
        let more = names.count > 1 ? ", +\((names.count - 1).plain)" : ""
        let room = rect.width - (more.isEmpty ? 0 : width(more))
        let used = draw(style(Self.shortened(first, to: room, fits: width)), at: rect.minX, width: max(0, room), context, scale: scale)
        if !more.isEmpty { draw(style(more), at: Self.snapped(rect.minX + used, scale: scale), width: rect.width - used, context, scale: scale) }
    }
}
