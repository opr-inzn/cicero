import AppKit
import CiceroCore
import SwiftUI
import UniformTypeIdentifiers

nonisolated struct FontDrag: Codable {
    var families: [String]
    var style: String?

    init(families: [String]) {
        self.families = families
    }

    init(family: String, style: String) {
        families = [family]
        self.style = style
    }
}

extension UTType {
    nonisolated static let ciceroFontStyle = UTType(exportedAs: "com.maximilianinzinger.cicero.font-style")
}

struct FamilyDragPreview: View {
    let family: Family

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            FontText(text: "Aa", face: family.regular.face, size: 16, weight: family.regular.face.styleWeight)
            Text(family.name)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.background, in: .rect(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
    }
}

private struct PlainCard: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 8)
            .fill(.background)
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
    }
}

private struct Flight {
    var card: CGImage
    var cardSize: CGSize
    var plain: CGImage?
    var row: CGRect
    var slot: CGRect
    var isFront: Bool
    var order: Int
}

private struct Flock {
    static let margin: CGFloat = 12
    static let liftDuration: CFTimeInterval = 0.28
    static let returnDuration: CFTimeInterval = 0.26
    static let settleDuration: CFTimeInterval = 0.14
    var flights: [Flight]
    var frontSize: CGSize
    var scale: CGFloat
    var homeX: CGFloat
    var rowXRange: ClosedRange<CGFloat>?

    func rest() -> (frame: CGRect, image: NSImage)? {
        var box = CGRect.null
        for flight in flights where flight.isFront || flight.plain != nil {
            box = box.union(flight.slot)
        }
        guard !box.isNull else { return nil }
        box = box.insetBy(dx: -Self.margin, dy: -Self.margin).integral
        let image = NSImage(size: box.size, flipped: false) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            let shadow = NSShadow()
            shadow.shadowColor = .black.withAlphaComponent(0.2)
            shadow.shadowBlurRadius = 6
            shadow.shadowOffset = NSSize(width: 0, height: -3)
            shadow.set()
            context.beginTransparencyLayer(auxiliaryInfo: nil)
            for flight in flights {
                let rect = flight.slot.offsetBy(dx: -box.minX, dy: -box.minY)
                if flight.isFront {
                    context.draw(flight.card, in: rect)
                } else if let plain = flight.plain {
                    context.draw(plain, in: rect)
                }
            }
            context.endTransparencyLayer()
            return true
        }
        return (box, image)
    }

    static func springEase(_ t: CGFloat) -> CGFloat {
        let clamped = min(max(t, 0), 1)
        let k: CGFloat = 6.5
        let norm = 1 - (1 + k) * exp(-k)
        return (1 - (1 + k * clamped) * exp(-k * clamped)) / norm
    }

    static func smoothstep(_ t: CGFloat) -> CGFloat {
        let clamped = min(max(t, 0), 1)
        return clamped * clamped * (3 - 2 * clamped)
    }

    func gatherState(for flight: Flight, elapsed: CFTimeInterval) -> (progress: CGFloat, alpha: CGFloat, scale: CGFloat) {
        let delay = min(Double(flight.order) * 0.011, 0.055)
        let span = max(Self.liftDuration - delay, 0.01)
        let raw = CGFloat(min(max((elapsed - delay) / span, 0), 1))
        let eased = Self.springEase(raw)
        let fadeIn = Self.smoothstep(raw / 0.22)
        let fadeOut = 1 - Self.smoothstep((eased - 0.35) / 0.55)
        return (eased, fadeIn * fadeOut, 0.94 + 0.06 * fadeIn - 0.08 * eased)
    }
}

private struct FlightLayer {
    var flight: Flight
    var container: CALayer
    var plain: CALayer?
    var card: CALayer
}

private struct Stage {
    var panel: NSPanel
    var shadow: CALayer
    var layers: [FlightLayer]

    static func make(for flock: Flock, frame: CGRect) -> Stage {
        let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.isReleasedWhenClosed = false
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        let host = NSView(frame: NSRect(origin: .zero, size: frame.size))
        host.wantsLayer = true
        let root = CALayer()
        root.frame = host.bounds
        root.contentsScale = flock.scale
        host.layer = root
        panel.contentView = host
        let shadow = CALayer()
        shadow.frame = root.bounds
        shadow.shadowColor = NSColor.black.cgColor
        shadow.shadowRadius = 3
        shadow.shadowOffset = CGSize(width: 0, height: -3)
        shadow.shadowOpacity = 0
        root.addSublayer(shadow)
        var layers: [FlightLayer] = []
        for flight in flock.flights {
            let container = CALayer()
            container.bounds = .zero
            container.contentsScale = flock.scale
            var plainLayer: CALayer?
            if let plain = flight.plain {
                let layer = CALayer()
                layer.contents = plain
                layer.contentsScale = flock.scale
                layer.contentsCenter = CGRect(x: 0.35, y: 0.35, width: 0.3, height: 0.3)
                layer.bounds = CGRect(origin: .zero, size: flight.cardSize)
                layer.position = .zero
                container.addSublayer(layer)
                plainLayer = layer
            }
            let cardLayer = CALayer()
            cardLayer.contents = flight.card
            cardLayer.contentsScale = flock.scale
            cardLayer.bounds = CGRect(origin: .zero, size: flight.cardSize)
            cardLayer.position = .zero
            container.addSublayer(cardLayer)
            shadow.addSublayer(container)
            layers.append(FlightLayer(flight: flight, container: container, plain: plainLayer, card: cardLayer))
        }
        return Stage(panel: panel, shadow: shadow, layers: layers)
    }

    func resize(to frame: CGRect) {
        guard panel.frame != frame else { return }
        panel.setFrame(frame, display: false)
        let bounds = CGRect(origin: .zero, size: frame.size)
        panel.contentView?.frame = bounds
        panel.contentView?.layer?.frame = bounds
        shadow.frame = bounds
    }

    func position(of pointInWindow: CGPoint, in window: NSWindow) -> CGPoint {
        let screen = window.convertPoint(toScreen: pointInWindow)
        return CGPoint(x: screen.x - panel.frame.minX, y: screen.y - panel.frame.minY)
    }

    func close() {
        panel.orderOut(nil)
    }
}

final class FontDragSource: NSObject, NSDraggingSource {
    struct Entry {
        var key: AnyHashable
        var drag: FontDrag
        var paths: () -> [String]
        var preview: () -> AnyView
    }

    private struct Lift {
        var window: NSWindow
        var flock: Flock
        var stage: Stage?
        var start: CFTimeInterval
        var link: CADisplayLink?
        var finished: Bool
    }

    private struct Return {
        var stage: Stage
        var flock: Flock
        var pointer: CGPoint
        var window: NSWindow
        var from: [(progress: CGFloat, alpha: CGFloat)]
        var duration: CFTimeInterval
        var fadeStart: CGFloat
        var start: CFTimeInterval
        var link: CADisplayLink
    }

    static let shared = FontDragSource()
    var rows: [UUID: (key: AnyHashable, frame: CGRect, window: DragWindow?)] = [:]
    private var started: CGPoint?
    private var draggedPaths: Set<String> = []
    private var leftOut: (count: Int, report: (Int) -> Void)?
    private var lift: Lift?
    private var back: Return?
    fileprivate var droppedInCicero = false

    var isDragging: Bool { !draggedPaths.isEmpty }

    func isDragging(_ url: URL) -> Bool {
        draggedPaths.contains(url.path)
    }

    func begin(_ entries: [Entry], front: Int = 0, from start: CGPoint, leftOut: (() -> Int)? = nil, report: @escaping (Int) -> Void = { _ in }) {
        guard start != started, !entries.isEmpty, let event = NSApp.currentEvent, event.type == .leftMouseDragged,
              let window = event.window, let view = window.contentView else { return }
        let isDark = view.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let point = event.locationInWindow
        let front = entries.indices.contains(front) ? front : 0
        guard let flock = flock(entries, front: front, grabbedAt: start, pointer: point, in: window, dark: isDark),
              let rest = flock.rest() else { return }
        let corner = view.convert(NSRect(x: point.x + flock.frontSize.width / 2 - 1, y: point.y + flock.frontSize.height / 2 - 1, width: 1, height: 1), from: nil)
        var items: [NSDraggingItem] = []
        var dragged = Set<String>()
        for entry in entries {
            guard let data = try? JSONEncoder().encode(entry.drag) else { continue }
            let paths = entry.paths().filter { dragged.insert($0).inserted }
            let first = NSPasteboardItem()
            first.setData(data, forType: NSPasteboard.PasteboardType(UTType.ciceroFontStyle.identifier))
            let writers = [first] + paths.dropFirst().map { _ in NSPasteboardItem() }
            for (writer, path) in zip(writers, paths) {
                writer.setString(URL(fileURLWithPath: path, isDirectory: false).absoluteString, forType: .fileURL)
            }
            for writer in writers {
                let dragging = NSDraggingItem(pasteboardWriter: writer)
                dragging.setDraggingFrame(corner, contents: nil)
                items.append(dragging)
            }
        }
        guard let first = items.first else { return }
        let hasOthers = flock.flights.count > 1
        let restFrame = rest.frame.offsetBy(dx: point.x, dy: point.y)
        first.setDraggingFrame(view.convert(restFrame, from: nil), contents: rest.image)
        started = start
        draggedPaths = dragged
        droppedInCicero = false
        self.leftOut = leftOut.map { ($0(), report) }
        endLift()
        endReturn()
        let session = view.beginDraggingSession(with: items, event: event, source: self)
        // Without this, several items make a pile: AppKit moves the picture off the pointer and tilts it.
        session.draggingFormation = .none
        session.draggingLeaderIndex = 0
        session.animatesToStartingPositionsOnCancelOrFail = false
        let stage = Stage.make(for: flock, frame: Self.stageFrame(for: window, around: NSEvent.mouseLocation))
        if hasOthers {
            let link = Self.displayLink(for: window, target: self, selector: #selector(gather))
            lift = Lift(window: window, flock: flock, stage: stage, start: CACurrentMediaTime(), link: link, finished: false)
            updateGather(at: 0)
        } else {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            stage.shadow.isHidden = true
            CATransaction.commit()
            lift = Lift(window: window, flock: flock, stage: stage, start: CACurrentMediaTime(), link: nil, finished: true)
        }
        stage.panel.orderFront(nil)
        CATransaction.flush()
    }

    private static func displayLink(for window: NSWindow, target: Any, selector: Selector) -> CADisplayLink {
        let link = window.displayLink(target: target, selector: selector)
        // The common modes, or the display link pauses while AppKit tracks the drag.
        link.add(to: .main, forMode: .common)
        return link
    }

    private static func stageFrame(for window: NSWindow, around screenPoint: CGPoint) -> CGRect {
        let base = window.screen?.frame ?? window.frame
        if base.contains(screenPoint) { return base }
        return base.union(CGRect(x: screenPoint.x - 300, y: screenPoint.y - 300, width: 600, height: 600))
    }

    private func rowFrames(for key: AnyHashable, in window: NSWindow) -> [CGRect] {
        rows.values.filter { $0.key == key && $0.window?.window === window }.map(\.frame)
    }

    private func flock(_ entries: [Entry], front: Int, grabbedAt start: CGPoint, pointer: CGPoint, in window: NSWindow, dark: Bool) -> Flock? {
        let scale = window.backingScaleFactor
        func render(_ content: some View) -> (image: CGImage, size: CGSize)? {
            let renderer = ImageRenderer(content: content.environment(\.colorScheme, dark ? .dark : .light))
            renderer.scale = scale
            return renderer.cgImage.map { ($0, CGSize(width: CGFloat($0.width) / scale, height: CGFloat($0.height) / scale)) }
        }
        let grabbedFrames = rowFrames(for: entries[front].key, in: window)
        let grabbed = grabbedFrames.first { $0.contains(start) } ?? grabbedFrames.first
        func row(_ key: AnyHashable) -> CGRect? {
            guard let grabbed else { return nil }
            return rowFrames(for: key, in: window).min { hypot($0.midX - grabbed.midX, $0.midY - grabbed.midY) < hypot($1.midX - grabbed.midX, $1.midY - grabbed.midY) }
        }
        guard let frontCard = render(entries[front].preview()) else { return nil }
        let slot = CGRect(x: -frontCard.size.width / 2, y: -frontCard.size.height / 2, width: frontCard.size.width, height: frontCard.size.height)
        let home = slot.offsetBy(dx: pointer.x, dy: pointer.y)
        var flights = [Flight(card: frontCard.image, cardSize: frontCard.size, plain: nil, row: home, slot: slot, isFront: true, order: 0)]
        let others = entries.indices.filter { $0 != front }
            .map { (index: $0, row: row(entries[$0].key)) }
            .sorted { ($0.row == nil ? 1 : 0, abs($0.index - front)) < ($1.row == nil ? 1 : 0, abs($1.index - front)) }
            .prefix(9)
        let plains = (0..<min(others.count, 2)).map { number in
            render(PlainCard().frame(width: max(slot.width - 8 * CGFloat(number + 1), 1), height: slot.height))?.image
        }
        for (number, other) in others.enumerated() {
            guard let rendered = render(entries[other.index].preview()) else { continue }
            let depth = CGFloat(min(number + 1, 2))
            let spot = slot.insetBy(dx: 4 * depth, dy: 0).offsetBy(dx: 0, dy: -4 * depth)
            var origin = home
            if let grabbed, let own = other.row {
                origin = home.offsetBy(dx: own.minX - grabbed.minX, dy: grabbed.minY - own.minY)
            }
            flights.insert(Flight(card: rendered.image, cardSize: rendered.size, plain: number < plains.count ? plains[number] : nil,
                                  row: origin, slot: spot, isFront: false, order: number), at: 0)
        }
        let rowXRange: ClosedRange<CGFloat>? = grabbed.map {
            let inset = min(frontCard.size.width / 2, $0.width / 2)
            let low = $0.minX + inset
            return low...max(low, $0.maxX - inset)
        }
        return Flock(flights: flights, frontSize: frontCard.size, scale: scale, homeX: home.midX, rowXRange: rowXRange)
    }

    @objc private func gather(_ link: CADisplayLink) {
        guard let current = lift, current.window.isVisible else { return endLift() }
        let elapsed = CACurrentMediaTime() - current.start
        if elapsed >= Flock.liftDuration { return finishLift() }
        updateGather(at: elapsed)
    }

    private func updateGather(at elapsed: CFTimeInterval) {
        guard let current = lift, let stage = current.stage else { return }
        let pointer = current.window.convertPoint(fromScreen: NSEvent.mouseLocation)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        stage.shadow.shadowOpacity = Float(0.2 * min(elapsed / 0.16, 1))
        for item in stage.layers {
            if item.flight.isFront {
                item.container.isHidden = true
                continue
            }
            item.container.isHidden = false
            let state = current.flock.gatherState(for: item.flight, elapsed: elapsed)
            let target = CGPoint(x: item.flight.slot.midX + pointer.x, y: item.flight.slot.midY + pointer.y)
            let center = CGPoint(x: item.flight.row.midX + (target.x - item.flight.row.midX) * state.progress,
                                 y: item.flight.row.midY + (target.y - item.flight.row.midY) * state.progress)
            item.container.position = stage.position(of: center, in: current.window)
            item.container.opacity = Float(state.alpha)
            item.container.transform = CATransform3DMakeScale(state.scale, state.scale, 1)
            item.plain?.opacity = 0
            item.card.opacity = 1
        }
        CATransaction.commit()
    }

    private func finishLift() {
        guard var current = lift, !current.finished else { return }
        current.link?.invalidate()
        current.link = nil
        current.finished = true
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        current.stage?.shadow.isHidden = true
        CATransaction.commit()
        lift = current
    }

    fileprivate func landed() {
        lift?.link?.invalidate()
        lift?.link = nil
        lift?.stage?.close()
        lift?.stage = nil
        droppedInCicero = true
    }

    private func endLift() {
        lift?.link?.invalidate()
        lift?.stage?.close()
        lift = nil
    }

    private func sendBack() {
        guard var current = lift, current.window.isVisible else { return }
        let elapsed = CACurrentMediaTime() - current.start
        let from: [(progress: CGFloat, alpha: CGFloat)] = current.flock.flights.map { flight in
            if flight.isFront || flight.plain != nil {
                return (1, 1)
            }
            if current.finished {
                return (1, 0)
            }
            let state = current.flock.gatherState(for: flight, elapsed: elapsed)
            return (state.progress, state.alpha)
        }
        let mouse = NSEvent.mouseLocation
        let frame = Self.stageFrame(for: current.window, around: mouse)
        let stage: Stage
        if let existing = current.stage {
            existing.resize(to: frame)
            stage = existing
            current.stage = nil
            lift = current
        } else {
            stage = Stage.make(for: current.flock, frame: frame)
            stage.panel.orderFront(nil)
        }
        let pointer = current.window.convertPoint(fromScreen: mouse)
        let landingBaseX = current.flock.rowXRange.map { min(max(pointer.x, $0.lowerBound), $0.upperBound) } ?? pointer.x
        let shiftX = landingBaseX - current.flock.homeX
        let maxTravel = zip(current.flock.flights, from).reduce(CGFloat(0)) { best, pair in
            let (flight, start) = pair
            let target = CGPoint(x: flight.slot.midX + pointer.x, y: flight.slot.midY + pointer.y)
            let land = CGPoint(x: flight.row.midX + shiftX, y: flight.row.midY)
            return max(best, hypot(target.x - land.x, target.y - land.y) * start.progress)
        }
        let short = maxTravel < 8
        let link = Self.displayLink(for: current.window, target: self, selector: #selector(fly))
        back = Return(stage: stage, flock: current.flock, pointer: pointer, window: current.window, from: from,
                      duration: short ? Flock.settleDuration : Flock.returnDuration, fadeStart: short ? 0 : 0.35,
                      start: CACurrentMediaTime(), link: link)
        updateReturn(at: 0)
        CATransaction.flush()
    }

    @objc private func fly(_ link: CADisplayLink) {
        guard let back, back.window.isVisible else { return endReturn() }
        let elapsed = CACurrentMediaTime() - back.start
        if elapsed >= back.duration { return endReturn() }
        updateReturn(at: elapsed)
    }

    private func updateReturn(at elapsed: CFTimeInterval) {
        guard let back else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        back.stage.shadow.isHidden = false
        back.stage.shadow.shadowOpacity = Float(0.2 * max(1 - elapsed / (back.duration * 0.65), 0))
        let landingBaseX = back.flock.rowXRange.map { min(max(back.pointer.x, $0.lowerBound), $0.upperBound) } ?? back.pointer.x
        let shiftX = landingBaseX - back.flock.homeX
        for (item, start) in zip(back.stage.layers, back.from) {
            item.container.isHidden = false
            let delay = item.flight.isFront ? 0 : min(Double(item.flight.order + 1) * 0.009, 0.045)
            let span = max(back.duration - delay, 0.01)
            let raw = CGFloat(min(max((elapsed - delay) / span, 0), 1))
            let eased = Flock.springEase(raw)
            let p = start.progress * (1 - eased)
            let target = CGPoint(x: item.flight.slot.midX + back.pointer.x, y: item.flight.slot.midY + back.pointer.y)
            let landX = item.flight.row.midX + shiftX
            let center = CGPoint(x: landX + (target.x - landX) * p,
                                 y: item.flight.row.midY + (target.y - item.flight.row.midY) * p)
            let fadeT = Flock.smoothstep((raw - back.fadeStart) / max(1 - back.fadeStart, 0.01))
            let settleAlpha = 1 - fadeT
            let settleScale = 1 - 0.04 * fadeT
            item.container.position = back.stage.position(of: center, in: back.window)
            if item.flight.isFront {
                item.card.opacity = 1
                item.container.opacity = Float(settleAlpha)
                item.container.transform = CATransform3DMakeScale(settleScale, settleScale, 1)
            } else if let plain = item.plain {
                let morph = min(p * 1.6, 1)
                let width = item.flight.cardSize.width + (item.flight.slot.width - item.flight.cardSize.width) * morph
                let height = item.flight.cardSize.height + (item.flight.slot.height - item.flight.cardSize.height) * morph
                plain.bounds = CGRect(origin: .zero, size: CGSize(width: width, height: height))
                plain.opacity = 1
                item.card.opacity = Float(max(1 - p * 1.8, 0))
                item.container.opacity = Float(min(start.alpha, 1) * settleAlpha)
                item.container.transform = CATransform3DMakeScale(settleScale, settleScale, 1)
            } else {
                let emerge = max(start.alpha, Flock.smoothstep((raw - 0.04) / 0.24))
                item.card.opacity = 1
                item.container.opacity = Float(emerge * settleAlpha)
                let scale = (0.92 + 0.08 * emerge) * settleScale
                item.container.transform = CATransform3DMakeScale(scale, scale, 1)
            }
        }
        CATransaction.commit()
    }

    private func endReturn() {
        back?.link.invalidate()
        back?.stage.close()
        back = nil
    }

    // Copy only, also to Finder: a move would take the font files out of the library, and the Trash takes no copy.
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        if let leftOut, leftOut.count > 0, !operation.isEmpty, !droppedInCicero { leftOut.report(leftOut.count) }
        if operation.isEmpty { sendBack() }
        endLift()
        started = nil
        draggedPaths = []
        leftOut = nil
    }

    static func paths(of family: Family, including: @escaping (LibraryFace) -> Bool = { _ in true }) -> [String] {
        FontExportPlan(families: [family]) { including($1) }.items.flatMap(\.paths)
    }
}

private struct DragRow: ViewModifier {
    let key: AnyHashable
    @State private var token = UUID()
    @Environment(\.dragWindow) private var window

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { FontDragSource.shared.rows[token] = (key, $0, window) }
            .onChange(of: key) { _, key in
                guard let row = FontDragSource.shared.rows[token] else { return }
                FontDragSource.shared.rows[token] = (key, row.frame, window)
            }
            .onDisappear { FontDragSource.shared.rows[token] = nil }
    }
}

final class DragWindow {
    weak var window: NSWindow?
}

extension EnvironmentValues {
    @Entry var dragWindow: DragWindow?
}

private struct DragWindowRoot: ViewModifier {
    @State private var box = DragWindow()

    func body(content: Content) -> some View {
        content
            .environment(\.dragWindow, box)
            .background(DragWindowReader(box: box).frame(width: 0, height: 0))
    }
}

private struct DragWindowReader: NSViewRepresentable {
    let box: DragWindow

    func makeNSView(context: Context) -> Reader { Reader(box: box) }
    func updateNSView(_ view: Reader, context: Context) { view.box = box }

    final class Reader: NSView {
        var box: DragWindow

        init(box: DragWindow) {
            self.box = box
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            box.window = window
        }
    }
}

extension View {
    func dragWindow() -> some View {
        modifier(DragWindowRoot())
    }

    func styleDrag(of family: Family, grabbing grabbed: LibraryFace, _ faces: @escaping () -> [LibraryFace], @ViewBuilder preview: @escaping (LibraryFace) -> some View) -> some View {
        styleDrag(grabbing: grabbed, { faces().map { (family, $0) } }, preview: { preview($1) })
    }

    func styleDrag(grabbing grabbed: LibraryFace, _ styles: @escaping () -> [(family: Family, face: LibraryFace)], @ViewBuilder preview: @escaping (Family, LibraryFace) -> some View) -> some View {
        modifier(DragRow(key: grabbed.id)).simultaneousGesture(DragGesture(minimumDistance: 3, coordinateSpace: .global).onChanged { value in
            let styles = styles()
            let entries = styles.map { family, face in
                FontDragSource.Entry(key: face.id, drag: FontDrag(family: family.id, style: face.face.postScriptName),
                                     paths: { FontDragSource.paths(of: family) { $0.id == face.id } }, preview: { AnyView(preview(family, face)) })
            }
            FontDragSource.shared.begin(entries, front: styles.firstIndex { $0.face.id == grabbed.id } ?? 0, from: value.startLocation)
        })
    }

    func familyDrag(in places: Set<SidebarItem>? = nil, grabbing grabbed: String, _ families: @escaping () -> [Family]) -> some View {
        modifier(FamilyDrag(places: places, grabbed: grabbed, families: families))
    }
}

private struct FamilyDrag: ViewModifier {
    let places: Set<SidebarItem>?
    let grabbed: String
    let families: () -> [Family]
    @Environment(AppModel.self) private var model

    func body(content: Content) -> some View {
        content.modifier(DragRow(key: grabbed)).simultaneousGesture(DragGesture(minimumDistance: 3, coordinateSpace: .global).onChanged { value in
            let families = families(), isStillReading = families.contains { model.isStillReading($0.id) }
            let entries = families.map { family in
                FontDragSource.Entry(key: family.id, drag: FontDrag(families: [family.id]), paths: { isStillReading ? [] : FontDragSource.paths(of: family) },
                                     preview: { AnyView(FamilyDragPreview(family: family)) })
            }
            let model = model, places = places
            FontDragSource.shared.begin(entries, front: families.firstIndex { $0.id == grabbed } ?? 0, from: value.startLocation, leftOut: { [model] in model.onlineOnlyStylePaths(of: families, in: places).count }) { [weak model] count in
                model?.showToast(count == 1 ? String(localized: "1 font file is online only, so it was left out. Download it first")
                    : String(localized: "\(count.plain) font files are online only, so they were left out. Download them first"))
            }
        })
    }
}

struct FontDropTarget: NSViewRepresentable {
    var isOver: ((Bool) -> Void)?
    var files: FileDrops?
    var perform: (([FontDrag]) -> Void)?
    var accepts: ((CGPoint, CGSize) -> Bool)?

    init(isOver: ((Bool) -> Void)? = nil, files: FileDrops? = nil, accepts: ((CGPoint, CGSize) -> Bool)? = nil, perform: @escaping ([FontDrag]) -> Void) {
        self.isOver = isOver
        self.files = files
        self.accepts = accepts
        self.perform = perform
    }

    init(files: FileDrops) {
        self.files = files
    }

    struct FileDrops {
        var isOver: (Bool) -> Void
        var perform: ([URL]) -> Void
    }

    func makeNSView(context: Context) -> TargetView {
        let view = TargetView()
        view.registerForDraggedTypes(TargetView.types)
        return view
    }

    func updateNSView(_ view: TargetView, context: Context) {
        view.isOver = isOver
        view.files = files
        view.perform = perform
        view.accepts = accepts
    }

    final class TargetView: NSView {
        static let types = [NSPasteboard.PasteboardType(UTType.ciceroFontStyle.identifier), .string, .fileURL]
        var isOver: ((Bool) -> Void)?
        var files: FileDrops?
        var perform: (([FontDrag]) -> Void)?
        var accepts: ((CGPoint, CGSize) -> Bool)?

        // Clicks go to the view in front, and drags still find this one: AppKit finds where a drag is over by the types registered here.
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation { operation(for: sender) }

        override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation { operation(for: sender) }

        override func draggingExited(_ sender: (any NSDraggingInfo)?) { isOver?(false); files?.isOver(false) }

        override func draggingEnded(_ sender: any NSDraggingInfo) { isOver?(false); files?.isOver(false) }

        // AppKit reads animatesToDestination between prepareForDragOperation and performDragOperation.
        override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool {
            if sender.draggingSource as AnyObject? === FontDragSource.shared, perform != nil {
                sender.animatesToDestination = true
            }
            return true
        }

        override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
            isOver?(false)
            if let files, sender.draggingSource == nil, case let urls = Self.fileURLs(on: sender.draggingPasteboard), !urls.isEmpty {
                files.isOver(false)
                files.perform(urls)
                return true
            }
            let drags = Self.drags(on: sender.draggingPasteboard)
            guard let perform, !drags.isEmpty, isAccepted(sender) else {
                sender.animatesToDestination = false
                return false
            }
            if sender.draggingSource as AnyObject? === FontDragSource.shared {
                let location = convert(sender.draggingLocation, from: nil)
                let target = CGPoint(x: location.x, y: bounds.height <= 60 ? bounds.midY : location.y)
                sender.animatesToDestination = true
                sender.enumerateDraggingItems(options: [], for: self, classes: [NSPasteboardItem.self], searchOptions: [:]) { item, _, _ in
                    let size = item.draggingFrame.size
                    item.draggingFrame = NSRect(x: target.x - size.width * 0.15, y: target.y - size.height * 0.15, width: size.width * 0.3, height: size.height * 0.3)
                }
            }
            FontDragSource.shared.landed()
            perform(drags)
            return true
        }

        private func operation(for sender: any NSDraggingInfo) -> NSDragOperation {
            if let files, sender.draggingSource == nil, sender.draggingPasteboard.availableType(from: [.fileURL]) != nil {
                isOver?(false)
                files.isOver(true)
                sender.draggingFormation = .pile
                return .copy
            }
            let takes = perform != nil && sender.draggingPasteboard.availableType(from: Array(Self.types.prefix(2))) != nil && isAccepted(sender)
            isOver?(takes)
            if takes, case let count = (sender.draggingPasteboard.pasteboardItems ?? []).count(where: { $0.availableType(from: [Self.types[0]]) != nil }), count > 0 {
                sender.numberOfValidItemsForDrop = count
            }
            return takes ? .copy : []
        }

        private func isAccepted(_ sender: any NSDraggingInfo) -> Bool {
            guard let accepts else { return true }
            guard sender.draggingPasteboard.availableType(from: [Self.types[0]]) != nil else { return false }
            let point = convert(sender.draggingLocation, from: nil)
            return accepts(CGPoint(x: point.x, y: isFlipped ? point.y : bounds.height - point.y), bounds.size)
        }

        static func fileURLs(on pasteboard: NSPasteboard) -> [URL] {
            pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        }

        static func drags(on pasteboard: NSPasteboard) -> [FontDrag] {
            (pasteboard.pasteboardItems ?? []).compactMap { item in
                if let data = item.data(forType: types[0]), let drag = try? JSONDecoder().decode(FontDrag.self, from: data) {
                    return drag
                }
                let names = (item.string(forType: .string) ?? "").split(whereSeparator: \.isNewline).map(String.init)
                return names.isEmpty ? nil : FontDrag(families: names)
            }
        }
    }
}
