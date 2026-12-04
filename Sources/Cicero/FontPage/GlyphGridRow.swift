import AppKit
import CiceroCore
import SwiftUI

struct GridCell: Hashable {
    enum Content: Hashable {
        case text(String)
        case glyph(CGGlyph)
    }

    let content: Content
    var isAlternate = false
    let label: String
}

struct GridRowActions {
    let open: (Int) -> Void
    let details: (Int) -> AnyView
    let closed: () -> Void
    let menu: (Int) -> [GridMenuItem]
    let item: (Int) -> GlyphItem
    let vector: (GlyphItem) -> GlyphVector?
    let hasOutline: ([GlyphItem]) -> Bool
    let copyVectors: ([GlyphItem]) -> Void
    let copyCharacters: ([GlyphItem]) -> Void
    let overlay: (_ items: [GlyphItem], _ solid: GlyphItem) -> AnyView
    let selection: GlyphSelection
    var help: ((Int) -> String)?
    var metricsHeight: ((Int) -> CGFloat?)?
}

struct GridMenuItem {
    let title: String
    var isEnabled = true
    let action: () -> Void
}

struct GlyphGridRow: View {
    let cells: [GridCell]
    let columns: Int
    let face: FontFace
    let generation: Int
    let weight: Double
    let variations: [String: Double]
    var padding: CGFloat = 0
    let selected: Int?
    var marked: Set<Int> = []
    let actions: GridRowActions
    @Environment(\.topRowKeeper) private var keeper
    @State private var rowID = UUID()

    var body: some View {
        let font = FontLoader.shared.font(face, size: GlyphsSection.glyphSize, weight: weight, variations: variations)
        let room = Self.room(for: cells, in: font)
        let drawing = GridRowDrawing(cells: cells, columns: columns, face: face, generation: generation, weight: weight,
                                     variations: variations, padding: padding, selected: selected, marked: marked, room: room)
        drawing.equatable()
            .accessibilityHidden(true)
            // The drawing reaches past the row, over the rows next to it, where it took their clicks: a font with tall glyphs, like STIX Two Math, reaches over whole rows.
            .allowsHitTesting(false)
            .padding(EdgeInsets(top: -room.top, leading: -room.leading, bottom: -room.bottom, trailing: -room.trailing))
            .modifier(SquareRow(columns: columns))
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(TopRowKeeper.space)) } action: { [keeper, rowID, cells] in
                keeper?.moved(rowID, cells: cells, to: $0)
            }
            .onChange(of: cells) { [keeper, rowID] _, new in keeper?.update(rowID, cells: new) }
            .onDisappear { [keeper, rowID] in keeper?.gone(rowID) }
            .overlay {
                GridRowEvents(labels: cells.map(\.label), columns: columns, actions: actions) { index, size, isDark, scale in
                    let cell = GridRowDrawing(cells: [cells[index]], columns: 1, face: face, generation: generation, weight: weight,
                                              variations: variations, padding: padding, selected: nil, room: EdgeInsets())
                    let renderer = ImageRenderer(content: cell.frame(width: size.width, height: size.height)
                        .environment(\.colorScheme, isDark ? .dark : .light))
                    renderer.scale = scale
                    return renderer.nsImage
                }
            }
            // Never shown, but without a popover on each row the page's lazy stack stopped making the glyph rows below the first groups on macOS 26.
            .popover(isPresented: .constant(false)) { EmptyView() }
    }

    nonisolated static func frames(width: CGFloat, columns: Int, count: Int, scale: CGFloat? = nil) -> [CGRect] {
        guard width > 0, columns > 0, count > 0 else { return [] }
        let spacing = GlyphsSection.spacing
        func pixel(_ x: CGFloat) -> CGFloat { scale.map { (x * $0).rounded() / $0 } ?? x }
        var left = max(0, width - spacing * CGFloat(columns - 1))
        var x: CGFloat = 0
        return (0..<count).map { index in
            // As SwiftUI's stack shares out its width, to the last bit: a character can sit exactly between two pixels, where the last bit of the sums decides which one it's drawn on.
            let cell = left / CGFloat(columns - index)
            defer {
                left -= cell
                x += cell + spacing
            }
            return CGRect(x: pixel(x), y: 0, width: max(0, pixel(x + cell) - pixel(x)), height: side(width: width, columns: columns))
        }
    }

    nonisolated static func side(width: CGFloat, columns: Int) -> CGFloat {
        max(1, (width - GlyphsSection.spacing * CGFloat(columns - 1)) / CGFloat(columns))
    }

    nonisolated static func zoom(side: CGFloat) -> CGFloat {
        side / GlyphsSection.cell
    }

    private static let mostZoom: CGFloat = 3

    nonisolated static func baseline(in height: CGFloat, font: CTFont, scale: CGFloat = 1) -> CGFloat {
        ((height / 2 + GlyphDrawing.middle(of: font)) * scale).rounded() / scale
    }

    private static func room(for cells: [GridCell], in font: CTFont) -> EdgeInsets {
        guard cells.contains(where: { if case .text = $0.content { true } else { false } }) else { return EdgeInsets() }
        let box = CTFontGetBoundingBox(font)
        let half = CTFontGetSize(font) / 2
        let baseline = baseline(in: GlyphsSection.cell, font: font)
        let above = max(box.maxY, CTFontGetAscent(font) + half) - baseline
        let below = baseline + max(-box.minY, CTFontGetDescent(font) + half) - GlyphsSection.cell
        return EdgeInsets(top: max(0, (above * mostZoom).rounded(.up)), leading: GlyphsSection.inset,
                          bottom: max(0, (below * mostZoom).rounded(.up)), trailing: GlyphsSection.inset)
    }
}

private struct SquareRow: ViewModifier {
    let columns: Int

    func body(content: Content) -> some View {
        SquareRowLayout(columns: columns) { content }
    }
}

private struct SquareRowLayout: Layout {
    let columns: Int

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let resting = GlyphsSection.cell * CGFloat(columns) + GlyphsSection.spacing * CGFloat(columns - 1)
        let width = proposal.width.flatMap { $0.isFinite ? max(0, $0) : nil } ?? resting
        return CGSize(width: width, height: GlyphGridRow.side(width: width, columns: columns))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for subview in subviews {
            subview.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
        }
    }
}

@MainActor
final class CellPopover: NSObject, NSPopoverDelegate {
    static let shared = CellPopover()

    private struct Shown {
        let popover: NSPopover
        let host: NSHostingController<AnyView>
        weak var row: GridRowEventView?
        let index: Int
        let closed: () -> Void
        let isOverlay: Bool

        var isPlaced: Bool { popover.isShown && host.view.window != nil }
    }

    private var shown: Shown?
    private var lastClosed: (row: ObjectIdentifier, index: Int, event: TimeInterval)?
    private var monitor: Any?
    private var observers: [NSObjectProtocol] = []

    var showsOverlay: Bool { shown?.isOverlay ?? false }

    @discardableResult
    func show(_ content: AnyView, from row: GridRowEventView, index: Int, at rect: CGRect, closed: @escaping () -> Void, isOverlay: Bool = false) -> Bool {
        guard Self.canAnchor(rect, in: row) else {
            close(animated: false)
            return false
        }
        if !isOverlay, let current = shown, current.isPlaced, let window = row.window, current.row?.window === window {
            current.closed()
            current.host.rootView = content
            shown = Shown(popover: current.popover, host: current.host, row: row, index: index, closed: closed, isOverlay: false)
            current.popover.show(relativeTo: rect, of: row, preferredEdge: row.edge(for: index, at: rect, height: current.host.view.fittingSize.height))
            guard shown?.isPlaced == true else {
                close(animated: false)
                return false
            }
            return true
        }
        close(animated: false)
        guard let window = row.window else { return false }
        let host = NSHostingController(rootView: content)
        host.sizingOptions = .preferredContentSize
        let popover = NSPopover()
        // Not transient: a transient popover swallows a click on the rect it points to, so that glyph could not be ⌘-clicked.
        popover.behavior = .applicationDefined
        popover.contentViewController = host
        popover.delegate = self
        let edge = isOverlay ? NSRectEdge.minY : row.edge(for: index, at: rect, height: host.view.fittingSize.height)
        shown = Shown(popover: popover, host: host, row: row, index: index, closed: closed, isOverlay: isOverlay)
        popover.show(relativeTo: rect, of: row, preferredEdge: edge)
        guard shown?.isPlaced == true else {
            forget()
            return false
        }
        let center = NotificationCenter.default
        observers = [NSApplication.didResignActiveNotification, NSWindow.willCloseNotification, NSWindow.willMiniaturizeNotification,
                     NSWindow.willBeginSheetNotification].map { name in
            center.addObserver(forName: name, object: name == NSApplication.didResignActiveNotification ? nil : window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.close(animated: false) }
            }
        }
        observers.append(center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { [weak self] note in
            let key = note.object.map { ObjectIdentifier($0 as AnyObject) }
            MainActor.assumeIsolated {
                guard let self, let shown = self.shown, let key else { return }
                let own = [shown.row?.window, shown.host.view.window].compactMap { $0.map(ObjectIdentifier.init) }
                if !own.contains(key) { self.close(animated: false) }
            }
        })
        // Not bound to NSApp.mainMenu as an object: SwiftUI replaces the whole main menu when it rebuilds its commands.
        observers.append(center.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { [weak self] note in
            let menu = note.object.map { ObjectIdentifier($0 as AnyObject) }
            MainActor.assumeIsolated {
                guard let menu, menu == NSApp.mainMenu.map(ObjectIdentifier.init) else { return }
                self?.close(animated: false)
            }
        })
        monitor = monitor ?? NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .scrollWheel, .leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
            guard let self, let shown = self.shown else { return event }
            if [.leftMouseDown, .rightMouseDown, .otherMouseDown].contains(event.type) {
                if event.window != nil, event.window === shown.host.view.window { return event }
                if let row = Self.selectingRow(at: event), row.cell(at: event) != nil { return event }
                if !shown.isOverlay, let from = shown.row, let row = Self.clickedRow(at: event), let cell = row.cell(at: event),
                   row !== from || cell != shown.index, from.isNeighbor(shown.index, of: cell, in: row) {
                    return event
                }
                if !shown.isOverlay, let row = shown.row { self.lastClosed = (ObjectIdentifier(row), shown.index, event.timestamp) }
                self.close()
                return event
            }
            if event.type == .scrollWheel {
                let page = shown.row?.enclosingScrollView
                let isOnPopover = event.window != nil && event.window === shown.host.view.window
                self.close(animated: false)
                // The popover is a window of its own, so a scroll on it would never reach the page under it.
                guard isOnPopover, let page else { return event }
                page.scrollWheel(with: event)
                return nil
            }
            // Escape would otherwise go to the page and take it back to the fonts.
            guard event.keyCode == 53, let window = event.window ?? NSApp.keyWindow, window === shown.row?.window || window === shown.host.view.window else {
                return event
            }
            self.close()
            return nil
        }
        return true
    }

    func close(animated: Bool = true) {
        guard let shown else { return }
        forget()
        shown.closed()
        shown.popover.animates = animated
        shown.popover.close()
    }

    func showOverlay(_ content: AnyView, from row: GridRowEventView, index: Int, at rect: CGRect) {
        guard let window = row.window, Self.canAnchor(rect, in: row), let current = shown, current.isPlaced, current.row?.window === window else {
            show(content, from: row, index: index, at: rect, closed: {}, isOverlay: true)
            return
        }
        if !current.isOverlay { current.closed() }
        current.host.rootView = content
        shown = Shown(popover: current.popover, host: current.host, row: row, index: index, closed: {}, isOverlay: true)
        current.popover.show(relativeTo: rect, of: row, preferredEdge: .minY)
    }

    func closeOverlay() {
        if showsOverlay { close() }
    }

    func isShown(at event: NSEvent) -> Bool {
        shown != nil || lastClosed?.event == event.timestamp
    }

    func index(shownFrom row: GridRowEventView) -> Int? {
        shown.flatMap { $0.row === row ? $0.index : nil }
    }

    func closed(_ index: Int, of row: GridRowEventView, by event: NSEvent) -> Bool {
        lastClosed.map { $0.row == ObjectIdentifier(row) && $0.index == index && $0.event == event.timestamp } ?? false
    }

    func update(_ content: AnyView?, at rect: CGRect) {
        guard let shown else { return }
        // AppKit throws "window must exist" when positioningRect is set on a popover that has no window of its own.
        guard shown.isPlaced, let row = shown.row, Self.canAnchor(rect, in: row) else { return close(animated: false) }
        if let content { shown.host.rootView = content }
        shown.popover.positioningRect = rect
    }

    private static func canAnchor(_ rect: CGRect, in row: GridRowEventView) -> Bool {
        let visible = row.visibleRect.intersection(rect)
        guard let window = row.window, let content = window.contentView, !row.isHiddenOrHasHiddenAncestor, !visible.isEmpty else { return false }
        let seen = row.convert(visible, to: nil).intersection(window.contentLayoutRect)
        guard !seen.isEmpty else { return false }
        let center = CGPoint(x: seen.midX, y: seen.midY)
        // visibleRect still holds cells under the toolbar, where AppKit does not move a popover, and under a pinned glyph heading, so ask the hit test, which sees what covers a cell as a click would.
        return content.hitTest(content.superview?.convert(center, from: nil) ?? center)?.isDescendant(of: row) == true
    }

    private static func selectingRow(at event: NSEvent) -> GridRowEventView? {
        guard !event.modifierFlags.isDisjoint(with: [.command, .shift]) else { return nil }
        return clickedRow(at: event)
    }

    private static func clickedRow(at event: NSEvent) -> GridRowEventView? {
        guard event.type == .leftMouseDown, !event.modifierFlags.contains(.control), let content = event.window?.contentView else { return nil }
        return content.hitTest(content.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow) as? GridRowEventView
    }

    func popoverWillClose(_ notification: Notification) {
        guard let shown, notification.object as? NSPopover === shown.popover else { return }
        if !shown.isOverlay, let row = shown.row, let event = NSApp.currentEvent {
            lastClosed = (ObjectIdentifier(row), shown.index, event.timestamp)
        }
        forget()
        shown.closed()
    }

    private func forget() {
        shown = nil
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
    }
}

private struct GridRowDrawing: View, Equatable {
    let cells: [GridCell]
    let columns: Int
    let face: FontFace
    let generation: Int
    let weight: Double
    let variations: [String: Double]
    let padding: CGFloat
    let selected: Int?
    var marked: Set<Int> = []
    let room: EdgeInsets

    private static let background: RoundedRectangle = .rect(cornerRadius: 6)

    var body: some View {
        Canvas { context, size in
            let width = size.width - room.leading - room.trailing
            guard width > 0 else { return }
            let side = GlyphGridRow.side(width: width, columns: columns)
            let font = FontLoader.shared.font(face, size: GlyphsSection.glyphSize * GlyphGridRow.zoom(side: side), weight: weight,
                                              variations: variations)
            // Glyphs by ID read from the file before it changed would be the new version's glyphs with those IDs. Characters are drawn by character, which stays right.
            let isCurrent = generation == FontLoader.shared.generation(of: face.path)
            let scale = context.environment.displayScale
            let frames = GlyphGridRow.frames(width: width, columns: columns, count: cells.count, scale: scale)
            let unrounded = GlyphGridRow.frames(width: width, columns: columns, count: cells.count)
            let color = Color.ink.resolve(in: context.environment).cgColor
            let baseline = GlyphGridRow.baseline(in: side, font: font, scale: scale)
            for (index, cell) in cells.enumerated() {
                let frame = frames[index].offsetBy(dx: room.leading, dy: room.top)
                let fill: AnyShapeStyle = index == selected ? AnyShapeStyle(.quaternary.opacity(0.9))
                    : marked.contains(index) ? AnyShapeStyle(Color.accentColor.opacity(0.3)) : AnyShapeStyle(.quaternary.opacity(0.35))
                context.fill(Self.background.path(in: frame), with: .style(fill))
                context.withCGContext { cg in
                    switch cell.content {
                    case .text(let text):
                        GlyphDrawing.draw(text, font: font, in: unrounded[index].offsetBy(dx: room.leading, dy: room.top),
                                          baseline: frame.minY + baseline, scale: scale, color: color, into: cg)
                    case .glyph(let glyph):
                        guard isCurrent else { break }
                        GlyphDrawing.draw(glyph, font: font, in: frame.insetBy(dx: padding, dy: 0), color: color, into: cg)
                    }
                }
                if cell.isAlternate {
                    context.fill(Circle().path(in: CGRect(x: frame.maxX - 11, y: frame.minY + 5, width: 6, height: 6)), with: .color(.accentColor))
                }
            }
        }
    }
}

enum GlyphDrawing {
    static func draw(_ glyph: CGGlyph, font: CTFont, in rect: CGRect, color: CGColor, into context: CGContext) {
        var glyph = glyph
        var bounds = CGRect.zero
        CTFontGetBoundingRectsForGlyphs(font, .horizontal, &glyph, &bounds, 1)
        guard !bounds.isEmpty else { return }
        let (origin, scale) = fit(bounds, font: font, in: rect)
        context.saveGState()
        context.setFillColor(color)
        context.translateBy(x: origin.x, y: origin.y)
        context.scaleBy(x: scale, y: -scale)
        var position = CGPoint.zero
        // Drawn as text, not filled from the outline, which came out lighter than characters beside it, as macOS thickens text a little when it draws it.
        CTFontDrawGlyphs(font, &glyph, &position, 1, context)
        context.restoreGState()
    }

    static func draw(_ text: String, font: CTFont, in rect: CGRect, baseline: CGFloat, scale: CGFloat, color: CGColor,
                     into context: CGContext) {
        let line = TextLine(text, font: font, kerning: 0).line
        let advance = CTLineGetTypographicBounds(line, nil, nil, nil)
        let width = (advance * scale).rounded(.up) / scale
        var fitted = (origin: CGPoint(x: ((rect.minX + (rect.width - width) / 2) * scale).rounded() / scale, y: baseline),
                      scale: CGFloat(1))
        if advance > rect.width {
            fitted = fit(CTLineGetBoundsWithOptions(line, .useGlyphPathBounds), font: font, in: rect)
        }
        context.saveGState()
        context.setFillColor(color)
        context.textMatrix = .identity
        context.translateBy(x: fitted.origin.x, y: fitted.origin.y)
        context.scaleBy(x: fitted.scale, y: -fitted.scale)
        context.textPosition = .zero
        CTLineDraw(line, context)
        context.restoreGState()
    }

    private static let margin: CGFloat = 6

    nonisolated static func middle(of font: CTFont) -> CGFloat {
        let capHeight = CTFontGetCapHeight(font), ascent = CTFontGetAscent(font)
        // A font's ascent can come out a hair below its cap height, like 699.997 for a cap height of 700.
        return capHeight > 0 && capHeight <= ascent + CTFontGetSize(font) / 100 ? capHeight / 2 : (ascent - CTFontGetDescent(font)) / 2
    }

    private static func fit(_ bounds: CGRect, font: CTFont, in rect: CGRect) -> (origin: CGPoint, scale: CGFloat) {
        let ascent = max(CTFontGetAscent(font), bounds.maxY), descent = max(CTFontGetDescent(font), -bounds.minY)
        let scale = min(1, (rect.width - margin) / max(bounds.width, 1), rect.height / max(ascent + descent, 1))
        let baseline = rect.minY + rect.height / 2 + middle(of: font) * scale
        return (CGPoint(x: rect.minX + (rect.width - bounds.width * scale) / 2 - bounds.minX * scale,
                        y: min(max(baseline, rect.minY + bounds.maxY * scale), rect.maxY + bounds.minY * scale)), scale)
    }
}

private struct GridRowEvents: NSViewRepresentable {
    let labels: [String]
    let columns: Int
    let actions: GridRowActions
    let picture: (Int, CGSize, Bool, CGFloat) -> NSImage?

    func makeNSView(context: Context) -> GridRowEventView {
        GridRowEventView()
    }

    func updateNSView(_ view: GridRowEventView, context: Context) {
        view.update(labels: labels, columns: columns, actions: actions, picture: picture)
    }
}

final class GridRowEventView: NSView, NSDraggingSource, NSViewToolTipOwner {
    private var labels: [String] = []
    private var count: Int { labels.count }
    private var columns = 1
    private var actions: GridRowActions?
    private var picture: ((Int, CGSize, Bool, CGFloat) -> NSImage?)?
    private var press: Press?

    private enum Press {
        case cell(Int, CGPoint, wasOpen: Bool)
        case moved
        case passedOn
    }

    // Nonisolated, as a drag of many items asks it from a background thread while it places them.
    nonisolated override var isFlipped: Bool { true }

    fileprivate func update(labels: [String], columns: Int, actions: GridRowActions, picture: @escaping (Int, CGSize, Bool, CGFloat) -> NSImage?) {
        let hadHelp = self.actions?.help != nil
        let changed = labels != self.labels
        if changed, cellElements != nil {
            cellElements = nil
            NSAccessibility.post(element: self, notification: .layoutChanged)
        }
        (self.labels, self.columns, self.actions, self.picture) = (labels, columns, actions, picture)
        if hadHelp || actions.help != nil { updateToolTips() }
        if let index = CellPopover.shared.index(shownFrom: self) {
            let frames = frames
            if changed || !frames.indices.contains(index) {
                CellPopover.shared.close(animated: false)
            } else if CellPopover.shared.showsOverlay {
                if let overlay = overlay(at: index) {
                    CellPopover.shared.update(overlay, at: frames[index])
                } else {
                    CellPopover.shared.close(animated: false)
                }
            } else {
                CellPopover.shared.update(actions.details(index), at: frames[index])
            }
        }
    }

    private func overlay(at index: Int) -> AnyView? {
        guard let actions else { return nil }
        let selected = actions.selection.ordered
        guard selected.count > 1 else { return nil }
        let clicked = actions.item(index)
        return actions.overlay(selected, selected.contains(clicked) ? clicked : selected[0])
    }

    private func showOverlay(at index: Int) {
        var (row, index) = (self, index)
        if let selection = actions?.selection, let item = actions?.item(index), !selection.items.contains(item) {
            guard let found = firstVisible(of: selection.ordered) else { return CellPopover.shared.close() }
            (row, index) = found
        }
        let frames = row.frames
        guard frames.indices.contains(index), let overlay = row.overlay(at: index) else { return CellPopover.shared.close() }
        CellPopover.shared.showOverlay(overlay, from: row, index: index, at: frames[index])
    }

    private func firstVisible(of items: [GlyphItem]) -> (GridRowEventView, Int)? {
        guard let window, let content = window.contentView else { return nil }
        let wanted = Set(items), unobscured = window.contentLayoutRect
        var visible: [GlyphItem: (GridRowEventView, Int)] = [:]
        for row in Self.rows(in: content) where !row.isHiddenOrHasHiddenAncestor {
            guard let actions = row.actions else { continue }
            let shown = row.visibleRect
            for (index, frame) in row.frames.enumerated() where shown.intersects(frame) && wanted.contains(actions.item(index)) {
                let center = row.convert(CGPoint(x: frame.midX, y: frame.midY), to: nil)
                // visibleRect still holds cells under the toolbar and under a pinned glyph heading, so ask the hit test, which sees what covers a cell as a click would.
                guard unobscured.contains(center), content.hitTest(content.superview?.convert(center, from: nil) ?? center)?.isDescendant(of: row) == true else { continue }
                visible[actions.item(index)] = (row, index)
            }
        }
        return items.lazy.compactMap { visible[$0] }.first
    }

    private static func rows(in view: NSView?) -> [GridRowEventView] {
        guard let view else { return [] }
        if let row = view as? GridRowEventView { return [row] }
        return view.subviews.flatMap(rows(in:))
    }

    fileprivate func isNeighbor(_ index: Int, of cell: Int, in row: GridRowEventView) -> Bool {
        let (own, other) = (frames, row.frames)
        guard window != nil, window === row.window, own.indices.contains(index), other.indices.contains(cell) else { return false }
        let a = convert(own[index], to: nil), b = row.convert(other[cell], to: nil)
        return abs(a.midX - b.midX) < a.width * 1.5 && abs(a.midY - b.midY) < a.height * 1.5
    }

    fileprivate func edge(for index: Int, at rect: CGRect, height: CGFloat) -> NSRectEdge {
        guard let heights = actions?.metricsHeight, let own = heights(index), let window, let screen = (window.screen ?? NSScreen.main)?.visibleFrame else {
            return .minY
        }
        let room = screen.maxY - window.convertToScreen(convert(rect, to: nil)).maxY - 16
        let all = (0..<count).compactMap(heights).map { $0 + height - own }
        return all.filter { $0 <= room }.count * 2 >= all.count ? .minY : .maxY
    }

    private static func row(showing item: GlyphItem, in view: NSView?) -> (GridRowEventView, Int)? {
        guard let view else { return nil }
        if let row = view as? GridRowEventView, let actions = row.actions, let index = (0..<row.count).first(where: { actions.item($0) == item }) {
            return (row, index)
        }
        for subview in view.subviews {
            if let found = row(showing: item, in: subview) { return found }
        }
        return nil
    }

    private func open(_ index: Int) {
        let frames = frames
        guard let actions, frames.indices.contains(index) else { return }
        guard CellPopover.shared.show(actions.details(index), from: self, index: index, at: frames[index], closed: actions.closed) else { return }
        actions.open(index)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil, CellPopover.shared.index(shownFrom: self) != nil {
            CellPopover.shared.close(animated: false)
        }
    }

    // MARK: - Accessibility

    private var cellElements: [GridCellElement]?

    private var elements: [GridCellElement] {
        if let cellElements { return cellElements }
        let made = labels.indices.map { GridCellElement(row: self, index: $0, label: labels[$0]) }
        cellElements = made
        return made
    }

    override func isAccessibilityElement() -> Bool { false }

    override func accessibilityChildren() -> [Any]? { elements }

    // AppKit asks on the main thread.
    nonisolated override func accessibilityHitTest(_ point: NSPoint) -> Any? {
        MainActor.assumeIsolated { element(at: point) } ?? super.accessibilityHitTest(point)
    }

    private func element(at point: NSPoint) -> GridCellElement? {
        guard let window, let index = index(at: convert(window.convertPoint(fromScreen: point), from: nil)) else { return nil }
        return elements[index]
    }

    fileprivate func screenFrame(of index: Int) -> CGRect {
        let frames = frames
        guard let window, frames.indices.contains(index) else { return .zero }
        return window.convertToScreen(convert(frames[index], to: nil))
    }

    fileprivate func press(_ index: Int) -> Bool {
        guard let actions, frames.indices.contains(index) else { return false }
        actions.selection.click(actions.item(index))
        if CellPopover.shared.showsOverlay || CellPopover.shared.index(shownFrom: self) != index { open(index) }
        return true
    }

    private var scale: CGFloat { window?.backingScaleFactor ?? 2 }

    private var frames: [CGRect] {
        GlyphGridRow.frames(width: bounds.width, columns: columns, count: count, scale: scale)
    }

    private func index(at point: CGPoint) -> Int? {
        frames.firstIndex { $0.contains(point) }
    }

    fileprivate func cell(at event: NSEvent) -> Int? {
        index(at: point(of: event))
    }

    private func point(of event: NSEvent) -> CGPoint {
        convert(event.locationInWindow, from: nil)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        event.map { index(at: point(of: $0)) != nil } ?? false
    }

    override func mouseDown(with event: NSEvent) {
        let point = point(of: event)
        if event.modifierFlags.contains(.control), index(at: point) != nil, let menu = menu(for: event) {
            press = nil
            NSMenu.popUpContextMenu(menu, with: event, for: self)
            return
        }
        let modifiers = event.modifierFlags.intersection([.command, .shift])
        if let index = index(at: point), let actions, !modifiers.isEmpty, !event.modifierFlags.contains(.control) {
            let isOpen = CellPopover.shared.isShown(at: event)
            let selection = actions.selection
            press = .moved
            if modifiers.contains(.shift) {
                selection.extend(to: actions.item(index), withOpen: isOpen)
            } else {
                selection.toggle(actions.item(index), withOpen: isOpen)
                if isOpen, selection.items.count == 1, let left = selection.items.first, !selection.items.contains(actions.item(index)) {
                    selection.click(left)
                    guard let (row, cell) = Self.row(showing: left, in: window?.contentView) else { return CellPopover.shared.close() }
                    return row.open(cell)
                }
            }
            showOverlay(at: index)
        } else if let index = index(at: point) {
            // CellPopover closes the popover on a mouse down outside it before this view gets the event, so this cell's popover may be closed already.
            let wasOpen = CellPopover.shared.index(shownFrom: self) == index || CellPopover.shared.closed(index, of: self, by: event)
            press = .cell(index, point, wasOpen: wasOpen)
        } else {
            press = .passedOn
            super.mouseDown(with: event)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        switch press {
        case .cell(let index, let start, _):
            let point = point(of: event)
            guard hypot(point.x - start.x, point.y - start.y) >= 3 else { return }
            press = .moved
            CellPopover.shared.close(animated: false)
            guard let actions, frames.indices.contains(index) else { return }
            let pressed = actions.item(index)
            let selection = actions.selection
            let ordered = selection.items.contains(pressed) ? selection.ordered : []
            let dragged = ordered.isEmpty ? [pressed] : ordered
            let vectors = dragged.compactMap { item in actions.vector(item).map { (item, $0) } }
            let files = GlyphVectors.files(vectors.map(\.1))
            let frames = frames
            let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let pressedPicture = picture?(index, frames[index].size, isDark, scale)
            let items = zip(vectors.map(\.0), files).compactMap { item, file -> NSDraggingItem? in
                guard let file else { return nil }
                let dragging = NSDraggingItem(pasteboardWriter: file as NSURL)
                if let shown = (0..<count).first(where: { actions.item($0) == item }) {
                    let picture = shown == index ? pressedPicture : picture?(shown, frames[shown].size, isDark, scale)
                    dragging.setDraggingFrame(frames[shown], contents: picture)
                } else {
                    dragging.setDraggingFrame(frames[index], contents: pressedPicture)
                }
                return dragging
            }
            guard !items.isEmpty else { return }
            let session = beginDraggingSession(with: items, event: event, source: self)
            if items.count > 1 { session.draggingFormation = .pile }
        case .passedOn:
            super.mouseDragged(with: event)
        case .moved, nil:
            break
        }
    }

    override func mouseUp(with event: NSEvent) {
        defer { press = nil }
        switch press {
        case .cell(let index, _, let wasOpen) where index == self.index(at: point(of: event)):
            if let actions { actions.selection.click(actions.item(index)) }
            if !wasOpen {
                open(index)
            } else if CellPopover.shared.index(shownFrom: self) == index {
                CellPopover.shared.close()
            }
        case .passedOn:
            super.mouseUp(with: event)
        default:
            break
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let index = index(at: point(of: event)), let actions else { return nil }
        let selection = actions.selection
        let items: [GridMenuItem]
        if selection.items.count > 1, selection.items.contains(actions.item(index)) {
            let ordered = selection.ordered
            items = [GridMenuItem(title: "Copy Characters") { actions.copyCharacters(ordered) },
                     GridMenuItem(title: "Copy \(ordered.count.plain) Glyphs as Vectors", isEnabled: actions.hasOutline(ordered)) {
                         actions.copyVectors(ordered)
                     }]
        } else {
            items = actions.menu(index)
        }
        guard !items.isEmpty else { return nil }
        let menu = NSMenu()
        menu.autoenablesItems = false
        for item in items {
            let action = MenuAction(item.action)
            let menuItem = NSMenuItem(title: item.title, action: #selector(MenuAction.run), keyEquivalent: "")
            // The item holds on to its represented object, but not to its target.
            menuItem.target = action
            menuItem.representedObject = action
            menuItem.image = NSImage(systemSymbolName: "doc.on.clipboard", accessibilityDescription: nil)
            menuItem.isEnabled = item.isEnabled
            menu.addItem(menuItem)
        }
        return menu
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        if actions?.help != nil { updateToolTips() }
        if let index = CellPopover.shared.index(shownFrom: self), frames.indices.contains(index) {
            CellPopover.shared.update(nil, at: frames[index])
        }
    }

    private func updateToolTips() {
        removeAllToolTips()
        guard actions?.help != nil else { return }
        for frame in frames {
            addToolTip(frame, owner: self, userData: nil)
        }
    }

    func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint, userData data: UnsafeMutableRawPointer?) -> String {
        index(at: point).flatMap { actions?.help?($0) } ?? ""
    }
}

nonisolated private final class GridCellElement: NSAccessibilityElement, @unchecked Sendable {
    private weak var row: GridRowEventView?
    private let index: Int

    @MainActor
    init(row: GridRowEventView, index: Int, label: String) {
        self.row = row
        self.index = index
        super.init()
        setAccessibilityRole(.button)
        setAccessibilityLabel(label)
        setAccessibilityParent(row)
    }

    override func isAccessibilityElement() -> Bool { true }

    override func accessibilityFrame() -> NSRect {
        let (row, index) = (row, index)
        return MainActor.assumeIsolated { row?.screenFrame(of: index) ?? .zero }
    }

    override func accessibilityPerformPress() -> Bool {
        let (row, index) = (row, index)
        return MainActor.assumeIsolated { row?.press(index) ?? false }
    }
}

private final class MenuAction: NSObject {
    private let handler: () -> Void

    init(_ handler: @escaping () -> Void) {
        self.handler = handler
    }

    @objc func run() {
        handler()
    }
}
