import AppKit
import CiceroCore
import SwiftUI

@Observable
final class FeatureCard {
    struct Subject {
        let family: Family
        let face: FontFace
        let control: FontFeatureGroup.Control
        let choice: FontFeatureGroup.Choice
        let name: String
        let tag: String?

        init(family: Family, face: FontFace, control: FontFeatureGroup.Control, choice: FontFeatureGroup.Choice) {
            self.family = family
            self.face = face
            self.control = control
            self.choice = choice
            name = FontFeatureGroup.shownName(control.isSwitch ? control.name : choice.checkboxName)
            tag = control.isSwitch ? choice.tag ?? control.choices[0].tag : choice.tag
        }

        var id: String { FeatureSamples.key(control, choice) }
    }

    enum Tab { case preview, glyphs, rules }

    private(set) var subject: Subject?
    private(set) var details: FeatureDetails?
    private(set) var isPinned = false
    private(set) var tab = Tab.preview
    var isOverlaid = false
    var usesSampleText = false
    var filter = ""
    var picked: FeatureDetails.Pair?

    var tabs: [Tab] {
        guard let details else { return [.preview] }
        return [.preview] + (details.pairs.isEmpty ? [] : [.glyphs]) + (details.code.isEmpty ? [] : [.rules])
    }

    var shownTab: Tab { tabs.contains(tab) ? tab : .preview }

    @ObservationIgnored private var window: FeatureCardWindow?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var opening: (id: String, task: Task<Void, Never>)?
    @ObservationIgnored private var updating: Task<Void, Never>?
    @ObservationIgnored private var closing: Task<Void, Never>?
    @ObservationIgnored private var isInside = false
    @ObservationIgnored private var rowUnderPointer: String?
    @ObservationIgnored private var sizes: [Bool: NSSize] = [true: NSSize(width: 360, height: 292), false: NSSize(width: 360, height: 440)]
    @ObservationIgnored private var recent: [(key: String, details: FeatureDetails)] = []

    func enter(_ subject: Subject, row: FeatureRowPlace, model: AppModel, panel: PopoverPanel) {
        rowUnderPointer = subject.id
        closing?.cancel()
        closing = nil
        if opening?.id == subject.id { return }
        opening?.task.cancel()
        opening = nil
        if window != nil, self.subject?.id == subject.id { return }
        let pointer = NSEvent.mouseLocation.y
        let isSwitching = window != nil
        opening = (subject.id, Task {
            try? await Task.sleep(for: .milliseconds(isSwitching ? 120 : 350))
            guard !Task.isCancelled else { return }
            let found = await read(subject)
            guard !Task.isCancelled else { return }
            opening = nil
            guard let found else { return }
            updating?.cancel()
            updating = nil
            if isPinned { return use(subject, found) }
            guard let popover = panel.window, let parent = panel.anchorWindow else { return }
            show(subject, found, model: model, beside: popover, of: parent, row: row.middle ?? pointer)
        })
    }

    func leave(_ id: String) {
        if rowUnderPointer == id { rowUnderPointer = nil }
        if opening?.id == id {
            opening?.task.cancel()
            opening = nil
        }
        closeSoon()
    }

    func hover(_ isInside: Bool) {
        self.isInside = isInside
        if isInside {
            closing?.cancel()
            closing = nil
            opening?.task.cancel()
            opening = nil
        } else {
            closeSoon()
        }
    }

    private var isTyping: Bool { window?.isKeyWindow == true && (window?.firstResponder as? NSTextView)?.isEditable == true }

    private func closeSoon() {
        guard window != nil, !isPinned, !isInside, rowUnderPointer == nil, !isTyping else { return }
        closing?.cancel()
        closing = Task {
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled, !isPinned, !isInside, rowUnderPointer == nil, !isTyping else { return }
            close()
        }
    }

    func panelClosed() {
        rowUnderPointer = nil
        guard isPinned else { return close() }
        opening?.task.cancel()
        opening = nil
    }

    func update(face: FontFace, family: Family, groups: [FontFeatureGroup]) {
        rowUnderPointer = nil
        guard isPinned, let subject else { return close() }
        for control in groups.flatMap(\.controls) where control.id == subject.control.id && control.isSwitch == subject.control.isSwitch {
            guard let choice = control.choices.dropFirst().first(where: { control.isSwitch || $0.id == subject.choice.id }) else { continue }
            let next = Subject(family: family, face: face, control: control, choice: choice)
            opening?.task.cancel()
            opening = nil
            updating?.cancel()
            updating = Task {
                let found = await read(next)
                guard !Task.isCancelled else { return }
                updating = nil
                guard let found, isPinned else { return close() }
                use(next, found)
            }
            return
        }
        close()
    }

    func choose(_ tab: Tab) {
        guard tab != self.tab else { return }
        self.tab = tab
        fit()
    }

    func pick(_ pair: FeatureDetails.Pair) {
        picked = pair
        tab = .preview
        // A smaller window would leave the pointer outside, and close.
        if isPinned { fit() }
    }

    private func pin() { isPinned = true }

    func togglePin() {
        isPinned.toggle()
        if !isPinned { closeSoon() }
    }

    func close() {
        opening?.task.cancel()
        opening = nil
        updating?.cancel()
        updating = nil
        closing?.cancel()
        closing = nil
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        isPinned = false
        isInside = false
        guard let window else { return }
        self.window = nil
        window.parent?.removeChildWindow(window)
        window.orderOut(nil)
        window.contentView = nil
        subject = nil
        details = nil
        picked = nil
        filter = ""
    }

    private func read(_ subject: Subject) async -> FeatureDetails? {
        let key = "\(FileFace(subject.face)) \(subject.id)"
        if let known = recent.first(where: { $0.key == key }) { return known.details }
        let work = Task.detached(priority: .userInitiated) { FeatureDetails.read(subject.control, subject.choice, face: subject.face) }
        let found = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
        guard let found, !Task.isCancelled else { return nil }
        recent.append((key, found))
        if recent.count > 24 { recent.removeFirst() }
        return found
    }

    private func use(_ subject: Subject, _ details: FeatureDetails) {
        self.subject = subject
        self.details = details
        picked = nil
        filter = ""
        if let window, window.frame.size != sizes[shownTab == .preview] { fit() }
    }

    private func show(_ subject: Subject, _ details: FeatureDetails, model: AppModel, beside popover: NSWindow, of parent: NSWindow, row: CGFloat) {
        use(subject, details)
        let window = window ?? makeWindow(model: model, parent: parent)
        self.window = window
        let size = sizes[shownTab == .preview]!
        let screen = (popover.screen ?? NSScreen.main)?.visibleFrame ?? popover.frame
        let isRight = popover.frame.maxX + Self.gap + size.width <= screen.maxX
        let x = isRight ? popover.frame.maxX + Self.gap : max(screen.minX, popover.frame.minX - Self.gap - size.width)
        let y = min(max(row + 70 - size.height, screen.minY + 8), screen.maxY - 8 - size.height)
        window.setFrame(NSRect(origin: NSPoint(x: x, y: y), size: size), display: true)
        if window.parent == nil { parent.addChildWindow(window, ordered: .above) }
        window.orderFront(nil)
    }

    private static let gap: CGFloat = 4

    private func fit() {
        guard let window else { return }
        let size = sizes[shownTab == .preview]!
        var frame = window.frame
        frame.origin.y = frame.maxY - size.height
        frame.size = size
        if let screen = window.screen?.visibleFrame { frame.origin.y = max(frame.origin.y, min(screen.minY + 8, screen.maxY - size.height)) }
        window.setFrame(frame, display: true)
    }

    private func makeWindow(model: AppModel, parent: NSWindow) -> FeatureCardWindow {
        let window = FeatureCardWindow(contentRect: NSRect(origin: .zero, size: sizes[true]!), styleMask: [.borderless, .nonactivatingPanel, .resizable],
                                       backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.becomesKeyOnlyIfNeeded = true
        window.hidesOnDeactivate = false
        window.animationBehavior = .none
        window.minSize = NSSize(width: 352, height: 260)
        window.onCancel = { [weak self] in self?.close() }
        let background = NSVisualEffectView()
        background.material = .popover
        background.state = .active
        background.maskImage = Self.mask
        let host = NSHostingView(rootView: FeatureCardView(card: self).environment(model))
        host.sizingOptions = []
        host.frame = background.bounds
        host.autoresizingMask = [.width, .height]
        background.addSubview(host)
        window.contentView = background
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: NSWindow.didEndLiveResizeNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, let window = self.window else { return }
                    self.sizes[self.shownTab == .preview] = window.frame.size
                    self.pin()
                }
            },
            center.addObserver(forName: NSWindow.didResignKeyNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.closeSoon() }
            },
            center.addObserver(forName: NSWindow.willMoveNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.pin() }
            },
            center.addObserver(forName: NSWindow.willCloseNotification, object: parent, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.close() }
            },
        ]
        return window
    }

    private static let mask: NSImage = {
        let radius: CGFloat = 12
        let image = NSImage(size: NSSize(width: radius * 2 + 1, height: radius * 2 + 1), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        return image
    }()
}

final class FeatureCardWindow: NSPanel {
    var onCancel: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func cancelOperation(_ sender: Any?) { onCancel?() }
}

// MARK: - Card

private struct FeatureCardView: View {
    let card: FeatureCard

    var body: some View {
        VStack(spacing: 10) {
            if let subject = card.subject, let details = card.details {
                header(subject, details)
                if card.tabs.count > 1 {
                    Picker("Show", selection: Binding { card.shownTab } set: { card.choose($0) }) {
                        Text("Preview").tag(FeatureCard.Tab.preview)
                        if card.tabs.contains(.glyphs) { Text("Glyphs").tag(FeatureCard.Tab.glyphs) }
                        if card.tabs.contains(.rules) { Text("Rules").tag(FeatureCard.Tab.rules) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }
                switch card.shownTab {
                case .preview: FeaturePreviewTab(card: card, subject: subject, details: details)
                case .glyphs: FeatureGlyphsTab(card: card, subject: subject, details: details)
                case .rules: FeatureRulesTab(details: details)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(.background.opacity(0.7))
        .background(HoverArea { card.hover($0) })
    }

    private func header(_ subject: FeatureCard.Subject, _ details: FeatureDetails) -> some View {
        HStack(spacing: 6) {
            HStack(spacing: 6) {
                if let tag = subject.tag { FeatureChip(text: tag, isTinted: true) }
                Text(subject.name).fontWeight(.semibold).lineLimit(1).truncationMode(.tail)
                ForEach(details.tables, id: \.self) { FeatureChip(text: $0) }
                Spacer(minLength: 0)
            }
            .contentShape(.rect)
            .gesture(WindowDragGesture())
            HStack(spacing: 2) {
                Button { card.togglePin() } label: { icon(card.isPinned ? "Unpin" : "Pin", card.isPinned ? "pin.fill" : "pin").offset(y: 0.5) }
                    .foregroundStyle(card.isPinned ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                    .help(card.isPinned ? "Let this window close by itself" : "Keep this window open")
                if card.isPinned {
                    Button { card.close() } label: { icon("Close", "xmark") }.foregroundStyle(.secondary)
                }
            }
            .buttonStyle(.plain)
        }
        .frame(height: 20)
    }

    private func icon(_ title: LocalizedStringKey, _ name: String) -> some View {
        Label(title, systemImage: name).labelStyle(.iconOnly).imageScale(.small).frame(width: 20, height: 20).contentShape(.rect)
    }
}

private struct FeatureChip: View {
    let text: String
    var isTinted = false

    var body: some View {
        Text(verbatim: text)
            .font(.caption.monospaced())
            .fixedSize()
            .foregroundStyle(isTinted ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(isTinted ? AnyShapeStyle(.tint.opacity(0.14)) : AnyShapeStyle(.quaternary.opacity(0.6)), in: .rect(cornerRadius: 4))
    }
}

private struct FeatureFonts {
    let off: CTFont
    let on: CTFont
    let plain: CTFont

    init(_ subject: FeatureCard.Subject, _ details: FeatureDetails, model: AppModel) {
        let (shown, weight) = model.previewStyle(of: subject.family)
        let isShown = shown.face.id == subject.face.id
        let variations = isShown ? model.variations(for: subject.family, face: shown.id) : [:]
        func font(_ features: [FeatureSetting]) -> CTFont {
            FontLoader.shared.font(subject.face, size: FeaturePiece.size, weight: isShown ? weight : nil, variations: variations, features: features)
        }
        let controls = subject.control.isFigurePair ? model.pageFeatures.features(ensuring: subject.face)?.flatMap(\.controls) ?? [] : []
        if let other = controls.first(where: { $0.isFigurePair && $0.id != subject.control.id }) {
            let choices = FeatureChoices(model: model, family: subject.family, face: subject.face)
            off = font(choices.figureFeatures(for: details.off, in: subject.control, other: other))
            on = font(choices.figureFeatures(for: subject.choice, in: subject.control, other: other))
        } else {
            off = font(details.offFeatures)
            on = font(details.onFeatures)
        }
        plain = font([])
    }
}

// MARK: - Preview

private struct FeaturePreviewTab: View {
    @Environment(AppModel.self) private var model
    @Bindable var card: FeatureCard
    let subject: FeatureCard.Subject
    let details: FeatureDetails
    @State private var found: (subject: String, text: String, changes: Bool?)?

    private struct Wanted: Equatable {
        let subject: String
        let face: FileFace
        let text: String
    }

    private var pageText: String {
        let family = subject.family
        let tester = StyleTesterStore.shared.shown(in: family, whole: model.library.family(family.id) ?? family).first
        let saved = tester?.text ?? TesterTextStore.shared.text
        let shown = model.scriptSamples.text(saved, for: subject.face, long: true)
        guard shown != saved, let own = TesterTextStore.shared.ownScript, own.family == family.id else { return shown }
        return own.text
    }

    var body: some View {
        let fonts = FeatureFonts(subject, details, model: model)
        let isText = card.usesSampleText || details.texts.isEmpty
        let wanted = isText && card.picked == nil ? Wanted(subject: subject.id, face: FileFace(subject.face), text: pageText) : nil
        let excerpt = wanted == nil || found?.subject != subject.id ? nil : found
        let texts = wanted == nil ? details.texts : excerpt.map { [$0.text] } ?? []
        let off = card.picked.map { [FeaturePiece($0.glyphs, font: fonts.plain, isRightToLeft: $0.isRightToLeft)] } ?? texts.map { FeaturePiece($0, font: fonts.off) }
        let on = card.picked.map { pair in pair.results.map { FeaturePiece($0, font: fonts.plain, isRightToLeft: pair.isRightToLeft) } }
            ?? texts.map { FeaturePiece($0, font: fonts.on) }
        let choices = FeatureChoices(model: model, family: subject.family, face: subject.face)
        let shown = choices.shown(subject.control)
        let isOn = shown == subject.choice.id
        let isUnset = shown == nil || details.off.setting == nil && shown == subject.control.defaultChoice
        let isOff = !isOn && (shown == details.off.id || isPlainOff && isUnset)
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Toggle("Overlay", systemImage: "square.on.square", isOn: $card.isOverlaid)
                    .foregroundStyle(card.isOverlaid ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                    .help("Draw both on top of each other")
                if let picked = card.picked {
                    Button { card.picked = nil } label: { Label(picked.text ?? picked.glyphNames, systemImage: "xmark").lineLimit(1) }
                        .help("Show the feature’s own sample again")
                } else if !details.texts.isEmpty {
                    Toggle("Sample Text", systemImage: "text.quote", isOn: $card.usesSampleText)
                        .foregroundStyle(card.usesSampleText ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                        .help("Try the feature on the text of the font page")
                }
                Spacer(minLength: 0)
                if let groups = model.pageFeatures.features(ensuring: subject.face), let css = FeatureCSS.code(for: subject.control, subject.choice, in: groups) {
                    Button("Copy CSS", systemImage: "chevron.left.forwardslash.chevron.right") { model.copyCSS(css) }
                        .fixedSize()
                        .help("Copy the CSS that turns on this feature")
                }
            }
            .toggleStyle(.button)
            .controlSize(.small)
            if excerpt?.changes == false { Text("No change in this text").font(.caption).foregroundStyle(.secondary).lineLimit(1) }
            if card.isOverlaid {
                FeatureBox(isCurrent: false) {
                    HStack(spacing: 10) {
                        legend(offName, .blue)
                        legend(onName, .red)
                    }
                } content: {
                    FeatureFigure(off: off, on: on, layers: .both)
                }
            } else {
                Button {
                    if isOff { return }
                    if isPlainOff { choices.turnOff(subject.control) } else { choices.select(details.off, in: subject.control) }
                } label: {
                    FeatureBox(isCurrent: isOff) {
                        Text(offName).foregroundStyle(.secondary)
                    } content: {
                        FeatureFigure(off: off, on: on, layers: .off)
                    }
                }
                .buttonStyle(.plain)
                .disabled(choices.isDisabled(details.off, in: subject.control))
                Button {
                    if isOn { return }
                    if subject.control.isSwitch { choices.set(subject.control, on: true) } else { choices.select(subject.choice, in: subject.control) }
                } label: {
                    FeatureBox(isCurrent: isOn) {
                        Text(onName).foregroundStyle(.secondary)
                    } content: {
                        FeatureFigure(off: off, on: on, layers: .on)
                    }
                }
                .buttonStyle(.plain)
                .disabled(choices.isDisabled(subject.choice, in: subject.control))
            }
        }
        .task(id: wanted) {
            guard let wanted else { return }
            let work = Task.detached(priority: .userInitiated) { [details, face = subject.face] in details.excerpt(of: wanted.text, face: face) }
            let excerpt = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
            guard !Task.isCancelled else { return }
            found = (wanted.subject, excerpt.text, excerpt.changes)
        }
    }

    private var isPlainOff: Bool { details.off.id == subject.control.choices[0].id }
    private var offName: String { isPlainOff ? String(localized: "Off") : FontFeatureGroup.shownName(details.off.checkboxName) }
    private var onName: String { isPlainOff ? String(localized: "On") : subject.name }

    private func legend(_ name: String, _ color: Color) -> some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(name).foregroundStyle(.secondary)
        }
    }
}

private struct FeatureBox<Label: View, Content: View>: View {
    let isCurrent: Bool
    @ViewBuilder let label: Label
    @ViewBuilder let content: Content

    var body: some View {
        content
            .padding(.horizontal, 12)
            .padding(.top, 20)
            .padding(.bottom, 8)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(alignment: .topLeading) { label.lineLimit(1).padding(.leading, 8).padding(.top, 5) }
            .overlay(alignment: .topTrailing) {
                if isCurrent { Text("Current").foregroundStyle(.tint).padding(.trailing, 8).padding(.top, 5) }
            }
            .font(.caption)
            .background(isCurrent ? AnyShapeStyle(.tint.opacity(0.12)) : AnyShapeStyle(.background.opacity(0.6)), in: .rect(cornerRadius: 8))
            .contentShape(.rect(cornerRadius: 8))
            .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(isCurrent ? AnyShapeStyle(.tint.opacity(0.6)) : AnyShapeStyle(.separator)) }
    }
}

struct FeaturePiece {
    static let size: CGFloat = 48

    private let runs: [(font: CTFont, glyphs: [CGGlyph], positions: [CGPoint])]
    let width: CGFloat
    let ink: CGRect

    init(_ text: String, font: CTFont) {
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font as NSFont]) as CFAttributedString)
        runs = (CTLineGetGlyphRuns(line) as? [CTRun] ?? []).compactMap { run in
            let count = CTRunGetGlyphCount(run)
            var glyphs = [CGGlyph](repeating: 0, count: count), positions = [CGPoint](repeating: .zero, count: count)
            CTRunGetGlyphs(run, CFRange(), &glyphs)
            CTRunGetPositions(run, CFRange(), &positions)
            guard let used = (CTRunGetAttributes(run) as NSDictionary)[kCTFontAttributeName] else { return nil }
            return (used as! CTFont, glyphs, positions)
        }
        width = CTLineGetTypographicBounds(line, nil, nil, nil)
        ink = Self.ink(of: runs)
    }

    init(_ glyphs: [CGGlyph], font: CTFont, isRightToLeft: Bool) {
        let glyphs = isRightToLeft ? glyphs.reversed() : glyphs
        var advances = [CGSize](repeating: .zero, count: glyphs.count)
        CTFontGetAdvancesForGlyphs(font, .horizontal, glyphs, &advances, glyphs.count)
        var x: CGFloat = 0
        let positions = advances.map { advance in
            defer { x += advance.width }
            return CGPoint(x: x, y: 0)
        }
        runs = [(font, glyphs, positions)]
        width = x
        ink = Self.ink(of: runs)
    }

    // A mark can have no width, or draw outside it.
    var extent: ClosedRange<CGFloat> {
        ink.isEmpty ? 0...max(width, 1) : min(0, ink.minX)...max(width, ink.maxX, 1)
    }

    private static func ink(of runs: [(font: CTFont, glyphs: [CGGlyph], positions: [CGPoint])]) -> CGRect {
        let ink = runs.reduce(CGRect.null) { ink, run in
            var rects = [CGRect](repeating: .zero, count: run.glyphs.count)
            CTFontGetBoundingRectsForGlyphs(run.font, .default, run.glyphs, &rects, run.glyphs.count)
            return zip(rects, run.positions).reduce(ink) { $1.0.isEmpty ? $0 : $0.union($1.0.offsetBy(dx: $1.1.x, dy: $1.1.y)) }
        }
        // A broken font can have infinite, huge or NaN bounds.
        guard !ink.isNull, [ink.minX, ink.minY, ink.maxX, ink.maxY].allSatisfy({ abs($0) < size * 200 }) else { return .zero }
        return ink
    }

    func draw(in context: CGContext, at point: CGPoint) {
        for run in runs {
            // CTFontDrawGlyphs adds the context's text position to every position.
            context.textPosition = .zero
            CTFontDrawGlyphs(run.font, run.glyphs, run.positions.map { CGPoint(x: $0.x + point.x, y: $0.y + point.y) }, run.glyphs.count, context)
        }
    }
}

private struct FeatureFigure: View {
    enum Layers { case off, on, both }

    @Environment(\.self) private var environment
    let off: [FeaturePiece]
    let on: [FeaturePiece]
    let layers: Layers
    var gap: CGFloat = 16
    var largest: CGFloat = 2

    // Smoothing draws a little outside the glyph's bounds, and Canvas cuts off what is outside it.
    private static let margin: CGFloat = 2

    var body: some View {
        let ink = (off + on).reduce(CGRect.null) { $1.ink.isEmpty ? $0 : $0.union($1.ink) }
        let columns = columns(layers)
        let total = width(of: columns)
        let widest = layers == .both ? total : max(width(of: self.columns(.off)), width(of: self.columns(.on)))
        Canvas { context, size in
            guard !ink.isNull, ink.height > 0, total > 0 else { return }
            let scale = min(largest, max(1, size.width - 2 * Self.margin) / widest, max(1, size.height - 2 * Self.margin) / ink.height)
            context.withCGContext { cg in
                cg.translateBy(x: (size.width - total * scale) / 2, y: size.height / 2)
                cg.scaleBy(x: scale, y: -scale)
                var x: CGFloat = 0
                for column in columns {
                    for (piece, color) in column.pieces {
                        cg.setFillColor(color.resolve(in: environment).cgColor)
                        piece.draw(in: cg, at: CGPoint(x: x - column.extent.lowerBound, y: -ink.midY))
                    }
                    x += column.extent.upperBound - column.extent.lowerBound + gap
                }
            }
        }
    }

    private struct Column {
        let pieces: [(FeaturePiece, Color)]
        let extent: ClosedRange<CGFloat>
    }

    private func width(of columns: [Column]) -> CGFloat {
        columns.reduce(0) { $0 + $1.extent.upperBound - $1.extent.lowerBound } + gap * CGFloat(max(0, columns.count - 1))
    }

    private func columns(_ layers: Layers) -> [Column] {
        func union(_ a: FeaturePiece, _ b: FeaturePiece) -> ClosedRange<CGFloat> {
            min(a.extent.lowerBound, b.extent.lowerBound)...max(a.extent.upperBound, b.extent.upperBound)
        }
        let isPaired = off.count == on.count
        switch layers {
        case .off:
            return off.enumerated().map { Column(pieces: [($1, .primary)], extent: isPaired ? union($1, on[$0]) : $1.extent) }
        case .on:
            return on.enumerated().map { Column(pieces: [($1, .primary)], extent: isPaired ? union(off[$0], $1) : $1.extent) }
        case .both:
            guard let first = off.first else { return [] }
            return on.enumerated().map { index, piece in
                let under = isPaired ? off[index] : first
                return Column(pieces: [(under, .blue.opacity(0.6)), (piece, .red.opacity(0.6))], extent: union(under, piece))
            }
        }
    }
}

// MARK: - Glyphs

private struct FeatureGlyphsTab: View {
    @Environment(AppModel.self) private var model
    @Bindable var card: FeatureCard
    let subject: FeatureCard.Subject
    let details: FeatureDetails

    private struct Row: Identifiable {
        let pairs: [FeatureDetails.Pair]
        var id: Int { pairs[0].id }
    }

    private static let cellHeight: CGFloat = 76
    private static let mostResults = 5

    var body: some View {
        let filter = card.filter.trimmingCharacters(in: .whitespaces)
        let pairs = filter.isEmpty ? details.pairs : details.pairs.filter { $0.matches(filter) }
        let font = FeatureFonts(subject, details, model: model).plain
        VStack(spacing: 8) {
            HStack {
                Text(pairs.count == 1 ? String(localized: "1 substitution") : String(localized: "\(pairs.count.plain) substitutions"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Toggle("Overlay", systemImage: "square.on.square", isOn: $card.isOverlaid)
                    .foregroundStyle(card.isOverlaid ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                    .toggleStyle(.button)
                    .controlSize(.small)
                    .help("Draw both on top of each other")
            }
            TextField("Character, Unicode or glyph name", text: $card.filter)
                .textFieldStyle(.roundedBorder)
                .controlSize(.small)
            if pairs.isEmpty {
                Text("No Matching Glyphs").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(Self.rows(pairs)) { row in
                            HStack(spacing: 8) {
                                ForEach(row.pairs) { cell($0, font: font) }
                                if row.pairs.count == 1, row.pairs[0].results.count == 1 { Color.clear }
                            }
                            .frame(height: Self.cellHeight)
                        }
                    }
                }
            }
        }
    }

    private static func rows(_ pairs: [FeatureDetails.Pair]) -> [Row] {
        var rows: [Row] = [], waiting: FeatureDetails.Pair?
        for pair in pairs {
            if pair.results.count > 1 {
                if let first = waiting { rows.append(Row(pairs: [first])) }
                waiting = nil
                rows.append(Row(pairs: [pair]))
            } else if let first = waiting {
                rows.append(Row(pairs: [first, pair]))
                waiting = nil
            } else {
                waiting = pair
            }
        }
        if let waiting { rows.append(Row(pairs: [waiting])) }
        return rows
    }

    private func cell(_ pair: FeatureDetails.Pair, font: CTFont) -> some View {
        Button { card.pick(pair) } label: {
            let before = FeaturePiece(pair.glyphs, font: font, isRightToLeft: pair.isRightToLeft)
            let after = pair.results.prefix(Self.mostResults).map { FeaturePiece($0, font: font, isRightToLeft: pair.isRightToLeft) }
            VStack(spacing: 4) {
                HStack(spacing: 6) {
                    if card.isOverlaid {
                        ForEach(after.indices, id: \.self) { box(FeatureFigure(off: [before], on: [after[$0]], layers: .both, largest: 0.6), isTinted: true) }
                    } else {
                        box(FeatureFigure(off: [before], on: Array(after.prefix(1)), layers: .off, largest: 0.6), isTinted: false)
                        Image(systemName: "arrow.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(.tertiary)
                        ForEach(after.indices, id: \.self) { index in
                            box(FeatureFigure(off: [after[index]], on: [before], layers: .off, largest: 0.6), isTinted: true)
                        }
                    }
                    if pair.results.count > Self.mostResults {
                        Text(verbatim: "+\((pair.results.count - Self.mostResults).plain)").font(.caption).foregroundStyle(.secondary)
                    }
                }
                Text(verbatim: "\(pair.glyphNames) → \(pair.resultNames)")
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(6)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.background.opacity(0.6), in: .rect(cornerRadius: 8))
            .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(.separator) }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help("Show it larger in Preview")
    }

    private func box(_ figure: FeatureFigure, isTinted: Bool) -> some View {
        figure
            .padding(4)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(isTinted ? AnyShapeStyle(.tint.opacity(0.12)) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 6))
    }
}

// MARK: - Rules

private struct FeatureRulesTab: View {
    @Environment(AppModel.self) private var model
    let details: FeatureDetails

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                Text("Rebuilt from the font’s compiled rules").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                Button("Copy", systemImage: "doc.on.doc") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(details.code, forType: .string)
                    model.showToast(String(localized: "Feature code copied to clipboard"))
                }
                .controlSize(.small)
                .help("Copy the feature code")
            }
            FeatureCodeView(code: details.code)
                .clipShape(.rect(cornerRadius: 8))
                .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(.separator) }
        }
    }
}

private struct FeatureCodeView: NSViewRepresentable {
    let code: String

    final class Coordinator {
        var code: String?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSTextView.scrollableTextView()
        scrollView.hasHorizontalScroller = true
        scrollView.scrollerStyle = .overlay
        scrollView.drawsBackground = false
        let text = scrollView.documentView as! NSTextView
        text.isEditable = false
        text.drawsBackground = false
        text.textContainerInset = NSSize(width: 4, height: 6)
        text.isHorizontallyResizable = true
        text.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        text.textContainer?.widthTracksTextView = false
        text.textContainer?.size = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard context.coordinator.code != code, let text = scrollView.documentView as? NSTextView else { return }
        context.coordinator.code = code
        text.textStorage?.setAttributedString(Self.colored(code))
        text.scroll(.zero)
    }

    private static let keywords = /\b(feature|lookup|lookupflag|sub|pos|rsub|by|from|ignore|script|language|exclude_dflt)\b/

    private static func colored(_ code: String) -> NSAttributedString {
        let font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        let bold = NSFont.monospacedSystemFont(ofSize: 11, weight: .semibold)
        let result = NSMutableAttributedString()
        for line in code.split(separator: "\n", omittingEmptySubsequences: false) {
            let comment = line.firstIndex(of: "#") ?? line.endIndex
            let rule = line[..<comment]
            let colored = NSMutableAttributedString(string: String(rule), attributes: [.font: font, .foregroundColor: NSColor.labelColor])
            for match in rule.matches(of: keywords) {
                colored.addAttributes([.font: bold, .foregroundColor: NSColor.controlAccentColor], range: NSRange(match.range, in: rule))
            }
            colored.append(NSAttributedString(string: line[comment...] + "\n", attributes: [.font: font, .foregroundColor: NSColor.secondaryLabelColor]))
            result.append(colored)
        }
        return result
    }
}
