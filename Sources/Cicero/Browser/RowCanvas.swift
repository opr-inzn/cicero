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
    case toggle
    case text(Text)
    case ending(String, isMonospaced: Bool = false, plus: Bool = false)
    case name(Text, count: Text)
    case styleName(Text)
    case names([String])
    case format(String, isVariable: Bool)
    case checkmark
    case tag(String)
    case preview(RowPreview)

    static func grey(_ text: String) -> RowCell { .ending(text) }
    static func digits(_ text: String) -> RowCell { .ending(text, isMonospaced: true) }

    static func coverage(_ cell: CoverageCell?) -> RowCell {
        switch cell {
        case .largest(let name, _): .text(Text(name).foregroundStyle(.secondary))
        case .missing(0, _): .checkmark
        case .missing(let missing, _): .grey(String(localized: "\(missing.plain) missing"))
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

struct RowSwitch: Equatable {
    let position: SwitchPosition
    let isEnabled: Bool
}

final class RestingPointer {
    @Observable
    final class Row {
        fileprivate(set) var isResting = false
    }

    private struct Shown {
        weak var row: Row?
    }

    weak var area: PointerArea.Area?
    private var rows: [AnyHashable: Shown] = [:]
    private var current: Row?
    private var waiting: Task<Void, Never>?

    func row(_ id: AnyHashable) -> Row {
        if let row = rows[id]?.row { return row }
        if rows.count >= 1000 { rows = rows.filter { $0.value.row != nil } }
        let row = Row()
        rows[id] = Shown(row: row)
        return row
    }

    func moved(to id: @escaping () -> AnyHashable?) {
        waiting?.cancel()
        waiting = Task { [weak self] in
            // Never while a button is down: a row that changes between press and release loses the click.
            repeat { try? await Task.sleep(for: .milliseconds(150)) } while !Task.isCancelled && NSEvent.pressedMouseButtons != 0
            if !Task.isCancelled { self?.rest(on: id()) }
        }
    }

    func reset() {
        waiting?.cancel()
        rest(on: nil)
    }

    func rowsChanged() {
        reset()
        area?.checkSoon()
    }

    private func rest(on id: AnyHashable?) {
        let next = id.map(row)
        guard next !== current else { return }
        current?.isResting = false
        next?.isResting = true
        current = next
    }
}

struct DrawnRow<Parts: View, Waiting: View>: View {
    let id: AnyHashable
    let pointer: RestingPointer
    let columns: [FontListColumn]
    let widths: [FontListColumn: CGFloat]
    let height: CGFloat
    let toggle: RowSwitch
    var isExpanded: Bool?
    var dots: [TagDot] = []
    var tag: StatusTag?
    let waits: Bool
    let cell: (FontListColumn) -> RowCell
    @ViewBuilder let waiting: () -> Waiting
    @ViewBuilder let parts: () -> Parts

    var body: some View {
        let resting = pointer.row(id)
        if resting.isResting {
            parts()
                .padding(.leading, FontListRow.inset)
                .padding(.trailing, FontListRow.spacing)
        } else {
            let sizes = columns.map { widths[$0] ?? $0.defaultWidth }
            RowCanvas(keptAlive: resting, cells: columns.map(cell), toggle: toggle, hasArrow: isExpanded != nil, dots: dots, tag: tag, height: height,
                      widths: RowWidths(values: sizes), knob: toggle.position.knob, angle: isExpanded == true ? 90 : 0)
                .animation(.snappy(duration: 0.15), value: toggle.position)
                .overlay(alignment: .leading) {
                    if waits, let x = Self.start(of: .preview, columns: columns, widths: widths) {
                        waiting().frame(width: widths[.preview] ?? FontListColumn.preview.defaultWidth, alignment: .leading).clipped().offset(x: x)
                    }
                }
        }
    }

    static func start(of column: FontListColumn, columns: [FontListColumn], widths: [FontListColumn: CGFloat]) -> CGFloat? {
        guard columns.contains(column) else { return nil }
        return columns.prefix { $0 != column }.reduce(FontListRow.inset) { $0 + (widths[$1] ?? $1.defaultWidth) + FontListRow.spacing }
    }
}

enum RowPart {
    case toggle, arrow

    static func at(_ x: CGFloat, _ y: CGFloat, columns: [FontListColumn], widths: [FontListColumn: CGFloat], height: CGFloat, hasArrow: Bool) -> RowPart? {
        let size = RowCanvas.switchSize
        if let start = DrawnRow<EmptyView, EmptyView>.start(of: .status, columns: columns, widths: widths),
           CGRect(x: start, y: (height - size.height) / 2, width: size.width, height: size.height).contains(CGPoint(x: x, y: y)) { return .toggle }
        if hasArrow, let start = DrawnRow<EmptyView, EmptyView>.start(of: .name, columns: columns, widths: widths), x >= start, x < start + RowCanvas.arrowWidth { return .arrow }
        return nil
    }
}

private extension SwitchPosition {
    var knob: CGFloat {
        switch self {
        case .off: 0
        case .app: 0.5
        case .on: 1
        }
    }
}

struct RowCanvas: View, Animatable {
    let keptAlive: RestingPointer.Row
    let cells: [RowCell]
    let toggle: RowSwitch
    let hasArrow: Bool
    let dots: [TagDot]
    let tag: StatusTag?
    let height: CGFloat
    nonisolated var widths: RowWidths
    nonisolated var knob: CGFloat
    nonisolated var angle: Double
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale

    static let arrowWidth: CGFloat = 14
    static let switchSize = CGSize(width: 26, height: 15)
    static let nameSpacing: CGFloat = 6
    static let styleIndent: CGFloat = 34

    private enum Symbol { case dots, tag, cell }

    nonisolated var animatableData: AnimatablePair<RowWidths, AnimatablePair<CGFloat, Double>> {
        get { AnimatablePair(widths, AnimatablePair(knob, angle)) }
        set {
            widths = newValue.first
            knob = newValue.second.first
            angle = newValue.second.second
        }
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
            if let text = cellTag { Tag(text: text, tint: .secondary).tag(Symbol.cell) }
        }
        .lineLimit(1)
        .truncationMode(.middle)
        .allowsHitTesting(false)
    }

    private var cellTag: String? {
        for case .tag(let text) in cells { return text }
        return nil
    }

    private func draw(_ cell: RowCell, in rect: CGRect, _ context: GraphicsContext, scale: CGFloat) {
        guard rect.width > 0 else { return }
        var context = context
        if case .empty = cell { return }
        context.clip(to: Path(rect))
        switch cell {
        case .empty: break
        case .toggle: drawSwitch(in: CGRect(origin: CGPoint(x: rect.minX, y: (height - Self.switchSize.height) / 2), size: Self.switchSize), context)
        case .text(let text): draw(text, at: rect.minX, width: rect.width, context, scale: scale)
        case .ending(let text, let isMonospaced, let plus):
            func style(_ string: String) -> Text { (isMonospaced ? Text(string).monospacedDigit() : Text(string)).foregroundStyle(.secondary) }
            func width(_ string: String) -> CGFloat { context.resolve(style(string)).measure(in: Self.unlimited).width }
            let shown = style(Self.shortened(text, to: rect.width - (plus ? width("+") : 0), fits: width))
            draw(plus ? Text("\(shown)\(style("+").foregroundStyle(Color.accentColor))") : shown, at: rect.minX, width: rect.width, context, scale: scale)
        case .name(let name, let count): drawName(name, count: count, in: rect, context, scale: scale)
        case .styleName(let name): drawStyleName(name, in: rect, context, scale: scale)
        case .names(let names): drawNames(names, in: rect, context, scale: scale)
        case .format(let plain, let isVariable):
            var room = rect.width
            let icon = isVariable ? context.resolve(Text(Image(systemName: "slider.horizontal.3")).foregroundStyle(.secondary)) : nil
            let iconSize = icon?.measure(in: Self.unlimited) ?? .zero
            if icon != nil { room -= iconSize.width + 4 }
            func style(_ string: String) -> Text { Text(string).foregroundStyle(.secondary) }
            let shown = context.resolve(style(Self.shortened(plain, to: max(0, room)) { context.resolve(style($0)).measure(in: Self.unlimited).width }))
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
        case .tag:
            guard let mark = context.resolveSymbol(id: Symbol.cell) else { break }
            context.draw(mark, in: CGRect(x: rect.minX, y: Self.top(mark.size.height, in: height, scale: scale), width: mark.size.width, height: mark.size.height))
        case .preview(let preview):
            FontLine.draw(preview.text, font: preview.font, in: &context, rect: rect, lineHeight: preview.lineHeight, scale: scale)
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
        return min(width, size.width)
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

    private func drawSwitch(in rect: CGRect, _ context: GraphicsContext) {
        let alpha = toggle.isEnabled ? 1 : 0.45
        let capsule = Path(roundedRect: rect, cornerRadius: rect.height / 2, style: .continuous)
        var context = context
        if knob < 0.5 {
            context.opacity = alpha * max(0, 1 - 2 * knob)
            context.fill(capsule, with: .style(.quaternary))
        }
        if knob > 0 {
            context.opacity = alpha * (knob < 0.5 ? 0.9 * knob : 0.45 + 0.55 * min(1, 2 * knob - 1))
            context.fill(capsule, with: .style(.tint))
        }
        context.opacity = alpha
        let size = rect.height - 3
        let circle = Path(ellipseIn: CGRect(x: rect.minX + 1.5 + knob * (rect.width - rect.height), y: rect.minY + 1.5, width: size, height: size))
        var shadow = context
        shadow.addFilter(.shadow(color: .black.opacity(0.25), radius: 0.5, y: 0.5, options: .shadowOnly))
        shadow.fill(circle, with: .color(.white))
        context.fill(circle, with: .color(.white))
    }

    private func drawArrow(in rect: CGRect, _ context: GraphicsContext) {
        var context = context
        let arrow = context.resolve(Text(Image(systemName: "chevron.right")).font(.caption2.weight(.semibold)).foregroundStyle(.secondary))
        let size = arrow.measure(in: Self.unlimited)
        context.translateBy(x: rect.minX + Self.arrowWidth / 2, y: height / 2)
        context.rotate(by: .degrees(angle))
        context.draw(arrow, in: CGRect(x: -size.width / 2, y: -size.height / 2, width: size.width, height: size.height))
    }

    private func drawName(_ name: Text, count: Text, in rect: CGRect, _ context: GraphicsContext, scale: CGFloat) {
        if hasArrow { drawArrow(in: rect, context) }
        let marks = [dots.isEmpty ? nil : context.resolveSymbol(id: Symbol.dots), tag == nil ? nil : context.resolveSymbol(id: Symbol.tag)].compactMap(\.self)
        let number = context.resolve(count).measure(in: Self.unlimited).width
        let room = rect.width - Self.arrowWidth - Self.nameSpacing - 4 - number - marks.reduce(0) { $0 + $1.size.width + Self.nameSpacing }
        var x = rect.minX + Self.arrowWidth + Self.nameSpacing
        x += draw(name, at: x, width: max(0, room), context, scale: scale) + 4
        x += draw(count, at: Self.snapped(x, scale: scale), width: number, context, scale: scale)
        draw(marks, after: x, context, scale: scale)
    }

    private func drawStyleName(_ name: Text, in rect: CGRect, _ context: GraphicsContext, scale: CGFloat) {
        let marks = [tag == nil ? nil : context.resolveSymbol(id: Symbol.tag)].compactMap(\.self)
        let x = rect.minX + Self.styleIndent
        let room = rect.width - Self.styleIndent - marks.reduce(0) { $0 + $1.size.width + Self.nameSpacing }
        draw(marks, after: x + draw(name, at: x, width: max(0, room), context, scale: scale), context, scale: scale)
    }

    private func draw(_ marks: [GraphicsContext.ResolvedSymbol], after x: CGFloat, _ context: GraphicsContext, scale: CGFloat) {
        var x = x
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
