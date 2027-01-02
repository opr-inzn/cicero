import AppKit
import SwiftUI

struct HoverArea: NSViewRepresentable {
    class Area: NSView {
        var onHover: ((Bool) -> Void)?

        init(options: NSTrackingArea.Options = []) {
            super.init(frame: .zero)
            // SwiftUI’s onHover stops in the whole app on macOS 27 once something is typed in the toolbar’s search field.
            addTrackingArea(NSTrackingArea(rect: .zero, options: options.union([.mouseEnteredAndExited, .activeAlways, .inVisibleRect]), owner: self))
        }

        required init?(coder: NSCoder) { nil }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func mouseEntered(with event: NSEvent) { onHover?(true) }
        override func mouseExited(with event: NSEvent) { onHover?(false) }
    }

    var place: FeatureRowPlace?
    let onHover: (Bool) -> Void

    func makeNSView(context: Context) -> Area { Area() }

    func updateNSView(_ view: Area, context: Context) {
        place?.view = view
        view.onHover = onHover
    }
}

struct PointerArea: NSViewRepresentable {
    final class Area: HoverArea.Area {
        var onEvent: ((Area) -> Void)?
        weak var resting: RestingPointer?
        var isCovered = false
        var isDragged = false
        fileprivate var wasOver = false
        private var isInside = false
        private var isTesting = false
        private var isWaiting = false
        private var asksForFront = false

        override var isFlipped: Bool { true }

        var place: CGPoint? {
            guard isInside, let window, let frame = window.contentView?.superview else { return nil }
            let point = window.mouseLocationOutsideOfEventStream
            isTesting = true
            defer { isTesting = false }
            return frame.hitTest(point) === self ? convert(point, from: nil) : nil
        }

        override func hitTest(_ point: NSPoint) -> NSView? {
            isTesting && visibleRect.contains(convert(point, from: superview)) ? self : nil
        }

        override func mouseEntered(with event: NSEvent) { moved(inside: true) }
        override func mouseMoved(with event: NSEvent) { moved(inside: true) }
        override func mouseExited(with event: NSEvent) { moved(inside: false) }

        private func moved(inside: Bool) {
            isInside = inside
            onEvent?(self)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self, name: NSView.boundsDidChangeNotification, object: nil)
            if window == nil {
                isInside = false
                checkSoon()
                return
            }
            if let resting {
                resting.area = self
                checkSoon()
            }
            if let clip = enclosingScrollView?.contentView {
                NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: clip)
            }
        }

        // Scrolling under a pointer that rests sends no mouse events.
        @objc private func scrolled() {
            let isOver = isInside ? isInBounds : isInFront
            guard isOver || isInside else { return }
            isInside = isOver
            reportSoon()
        }

        private var isInBounds: Bool {
            window.map { visibleRect.contains(convert($0.mouseLocationOutsideOfEventStream, from: nil)) } ?? false
        }

        private var isInFront: Bool {
            isInBounds && NSWindow.windowNumber(at: NSEvent.mouseLocation, belowWindowWithWindowNumber: 0) == window?.windowNumber
        }

        func checkSoon() {
            asksForFront = true
            reportSoon()
        }

        private func reportSoon() {
            guard !isWaiting else { return }
            isWaiting = true
            DispatchQueue.main.async { [self] in
                isWaiting = false
                if asksForFront { isInside = isInFront }
                asksForFront = false
                onEvent?(self)
            }
        }
    }

    var resting: RestingPointer?
    var isDragged = false
    let onEvent: (Area) -> Void

    func makeNSView(context: Context) -> Area {
        let view = Area(options: .mouseMoved)
        view.resting = resting
        return view
    }

    func updateNSView(_ view: Area, context: Context) {
        view.onEvent = onEvent
        guard view.isCovered != context.environment.isCovered || view.isDragged != isDragged else { return }
        view.isCovered = context.environment.isCovered
        view.isDragged = isDragged
        view.checkSoon()
    }
}

extension NSCursor {
    func giveBack() {
        if NSCursor.current == self { NSCursor.arrow.set() }
    }
}

extension View {
    func onPointer(everyMove: Bool = false, isDragged: Bool = false, _ action: @escaping (Bool) -> Void) -> some View {
        overlay(PointerArea(isDragged: isDragged) { area in
            guard area.window != nil || !everyMove else { return }
            let isOver = area.place != nil
            guard isOver != area.wasOver || isOver && everyMove else { return }
            area.wasOver = isOver
            action(isOver)
        })
    }
}
