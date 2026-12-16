import AppKit
import CiceroCore
import SwiftUI

private struct FeatureChoices {
    let model: AppModel
    let family: Family

    var settings: [FeatureSetting] { model.familyFeatures[family.id] ?? [] }

    func isOn(_ control: FontFeatureGroup.Control) -> Bool {
        control.chosen(in: settings).id == control.choices[1].id
    }

    func set(_ control: FontFeatureGroup.Control, on: Bool) {
        choose(control.choices[on ? 1 : 0], in: control)
    }

    func chosen(_ control: FontFeatureGroup.Control) -> String { control.chosen(in: settings).id }

    func choose(id: String, in control: FontFeatureGroup.Control) {
        if let choice = control.choices.first(where: { $0.id == id }) { choose(choice, in: control) }
    }

    func choose(_ choice: FontFeatureGroup.Choice, in control: FontFeatureGroup.Control) {
        change(to: control.choosing(choice, in: settings))
    }

    func reset() { change(to: []) }

    private func change(to list: [FeatureSetting]) {
        let former = settings
        model.familyFeatures[family.id] = list.isEmpty ? nil : list
        if list != former { model.flashFeatures(of: family.id, from: former) }
    }
}

// MARK: - List

private struct FeatureList: View {
    @Environment(AppModel.self) private var model
    let family: Family
    let face: FontFace
    let groups: [FontFeatureGroup]
    let maxHeight: CGFloat

    var body: some View {
        let choices = FeatureChoices(model: model, family: family)
        let found = FeatureSampleStore.shared.samples(for: face, shown: Self.sampled(groups))
        let samples = found.pairs
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                ForEach(groups) { group in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            header(group)
                            if group.id == groups.first?.id {
                                Spacer()
                                Button("Reset All") { choices.reset() }
                                    .buttonStyle(.borderless)
                                    .controlSize(.small)
                                    .disabled(choices.settings.isEmpty)
                                    .help("Turn every feature back to the font’s default")
                            }
                        }
                        controls(group, choices, samples)
                    }
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(OverlayScrollers())
        }
        .modifier(QuietScrollIndicators())
        .frame(maxHeight: maxHeight)
        .fixedSize(horizontal: false, vertical: true)
    }

    static func sampled(_ groups: [FontFeatureGroup]) -> [FeatureSamples.Shown] {
        groups.flatMap { group in
            group.controls.filter(isPaired).flatMap { control in control.choices.dropFirst().map { FeatureSamples.Shown(control: control, choice: $0) } }
                + group.controls.filter(\.isSwitch).map { FeatureSamples.Shown(control: $0, choice: $0.choices[1]) }
        }
    }

    private func controls(_ group: FontFeatureGroup, _ choices: FeatureChoices, _ samples: [String: SamplePair.Images]) -> some View {
        let paired = group.controls.filter(Self.isPaired)
        let pickers = group.controls.filter { !$0.isSwitch && !Self.isPaired($0) }
        let isFigures = group.kind == .figures
        let shown = paired.flatMap { control in control.choices.dropFirst().map { FeatureSamples.key(control, $0) } }
            + group.controls.filter(\.isSwitch).map { FeatureSamples.key($0, $0.choices[1]) }
        let columns = SamplePair.columns(for: shown.compactMap { samples[$0] })
        let column = isFigures ? columns?.afterOnly : columns
        return VStack(alignment: .leading, spacing: 6) {
            if isFigures {
                ForEach(pickers) { segments($0, choices) }
            }
            ForEach(paired) { control in
                ForEach(control.choices.dropFirst()) { choice in
                    Toggle(isOn: Binding { choices.chosen(control) == choice.id } set: { choices.choose($0 ? choice : control.choices[0], in: control) }) {
                        label(choice.name, tag: choice.tag, sample: samples[FeatureSamples.key(control, choice)], column: column)
                    }
                    .toggleStyle(.checkbox)
                }
            }
            if !pickers.isEmpty, !isFigures {
                Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 6) {
                    ForEach(pickers) { control in
                        GridRow {
                            Text(control.name).lineLimit(1).gridColumnAlignment(.trailing)
                            picker(control, choices)
                        }
                    }
                }
            }
            ForEach(group.controls.filter(\.isSwitch)) { row($0, choices, samples[FeatureSamples.key($0, $0.choices[1])], column: column) }
        }
    }

    private func header(_ group: FontFeatureGroup) -> some View {
        Text(group.name).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
    }

    private func row(_ control: FontFeatureGroup.Control, _ choices: FeatureChoices, _ sample: SamplePair.Images?, column: SamplePair.Columns?) -> some View {
        Toggle(isOn: Binding { choices.isOn(control) } set: { choices.set(control, on: $0) }) {
            label(control.name, tag: control.choices[1].tag ?? control.choices[0].tag, sample: sample, column: column)
        }
        .toggleStyle(.checkbox)
    }

    private static let pairedIDs: Set<String> = ["\(kNumberSpacingType)", "\(kNumberCaseType)"]

    private static func isPaired(_ control: FontFeatureGroup.Control) -> Bool {
        pairedIDs.contains(control.id) && control.choices.count == 3 && control.choices[0].setting == nil
    }

    private func picker(_ control: FontFeatureGroup.Control, _ choices: FeatureChoices) -> some View {
        Menu {
            Picker(control.name, selection: Binding { choices.chosen(control) } set: { choices.choose(id: $0, in: control) }) {
                ForEach(control.choices) { choice in
                    Text(choice.tag.map { "\(choice.name)  \($0)" } ?? choice.name).tag(choice.id)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            Text(control.chosen(in: choices.settings).name)
        }
        .fixedSize()
    }

    private func segments(_ control: FontFeatureGroup.Control, _ choices: FeatureChoices) -> some View {
        ViewThatFits(in: .horizontal) {
            FigureSegments(choices: control.choices, selected: control.choices.firstIndex { $0.id == choices.chosen(control) } ?? 0) { index in
                choices.choose(control.choices[index], in: control)
            }
            picker(control, choices)
        }
    }

    private func label(_ name: String, tag: String?, sample: SamplePair.Images? = nil, column: SamplePair.Columns? = nil) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            if let column {
                ZStack {
                    Color.clear.frame(width: column.width, height: 1)
                    if let sample { SamplePair(images: sample, columns: column) }
                }
                .alignmentGuide(.firstTextBaseline) { dimensions in
                    sample?.baseline ?? dimensions[.bottom]
                }
            }
            Text(name).lineLimit(1)
            if let tag, tag != name { Text(tag).lineLimit(1).fixedSize().foregroundStyle(.secondary) }
        }
    }
}

struct SamplePair: View {
    struct Columns {
        let before: CGFloat
        let after: CGFloat
        var showsBefore = true
        var width: CGFloat { showsBefore ? before + after + SamplePair.arrow + 2 * SamplePair.gap : after }

        var afterOnly: Columns {
            var columns = self
            columns.showsBefore = false
            return columns
        }
    }

    struct Images: @unchecked Sendable {
        let before: NSImage
        let after: NSImage
        let baseline: CGFloat
    }

    struct Found: @unchecked Sendable {
        var pairs: [String: Images] = [:]
    }

    let images: Images
    let columns: Columns

    static let arrow: CGFloat = 9
    static let gap: CGFloat = 3
    private static let size: CGFloat = 15
    private static let tallest: CGFloat = 22
    private static let widest: CGFloat = 40

    var body: some View {
        HStack(spacing: Self.gap) {
            if columns.showsBefore {
                Image(nsImage: images.before).frame(width: columns.before)
                Image(systemName: "arrow.right")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(.tertiary)
                    .frame(width: Self.arrow)
            }
            Image(nsImage: images.after).frame(width: columns.after)
        }
    }

    nonisolated static func found(_ samples: [String: FeatureSample], face: FontFace) -> Found {
        Found(pairs: samples.compactMapValues { images(for: $0, face: face) })
    }

    static func columns(for pairs: [Images]) -> Columns? {
        guard !pairs.isEmpty else { return nil }
        let side = pairs.flatMap { [$0.before.size.width, $0.after.size.width] }.max() ?? 0
        return Columns(before: side, after: side)
    }

    private nonisolated static func images(for sample: FeatureSample, face: FontFace) -> Images? {
        let lines = [sample.off, sample.on].map { features in
            let font = FontLoader.shared.font(face, size: size, features: features, cached: features.isEmpty)
            return CTLineCreateWithAttributedString(NSAttributedString(string: sample.text, attributes: [
                .font: font as NSFont, NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true,
            ]) as CFAttributedString)
        }
        let inks = lines.map { CTLineGetBoundsWithOptions($0, .useGlyphPathBounds) }.map { $0.isNull ? .zero : $0 }
        let inkTop = inks.map(\.maxY).max() ?? 0
        let inkBottom = inks.map(\.minY).min() ?? 0
        guard inkTop > inkBottom else { return nil }
        let top = max(0, inkTop) + 2
        let bottom = min(0, inkBottom) - 2
        let wide = (inks.map(\.width).max() ?? 0) + 4
        let scale = min(1, tallest / (top - bottom), widest / max(1, wide))
        let height = min(tallest, max(1, ((top - bottom) * scale).rounded(.up)))
        let drawn = zip(lines, inks).map { line, ink in
            let image = NSImage(size: NSSize(width: max(1, ((ink.width + 4) * scale).rounded(.up)), height: height), flipped: false) { _ in
                guard let context = NSGraphicsContext.current?.cgContext else { return false }
                context.scaleBy(x: scale, y: scale)
                context.setFillColor(NSColor.black.cgColor)
                context.textPosition = CGPoint(x: 2 - ink.minX, y: -bottom)
                CTLineDraw(line, context)
                return true
            }
            image.isTemplate = true
            return image
        }
        return Images(before: drawn[0], after: drawn[1], baseline: height + bottom * scale)
    }
}

@Observable
final class FeatureSampleStore {
    static let shared = FeatureSampleStore()
    private var ready: [FileFace: SamplePair.Found] = [:]
    @ObservationIgnored private var recent: [FileFace] = []
    @ObservationIgnored private var loading: [FileFace: Task<Void, Never>] = [:]
    private static let kept = 16

    func isReady(for face: FontFace) -> Bool {
        ready[FileFace(face)] != nil
    }

    func prepare(for face: FontFace, shown: [FeatureSamples.Shown]) {
        _ = start(for: face, shown: shown)
    }

    func wait(for face: FontFace, shown: [FeatureSamples.Shown], timeout: Duration) async {
        let key = FileFace(face)
        if ready[key] != nil { return }
        guard let task = start(for: face, shown: shown) else { return }
        let (ended, end) = AsyncStream.makeStream(of: Void.self)
        let done = Task {
            await task.value
            end.finish()
        }
        let timer = Task {
            try? await Task.sleep(for: timeout)
            end.finish()
        }
        await withTaskCancellationHandler {
            for await _ in ended {}
        } onCancel: {
            end.finish()
        }
        done.cancel()
        timer.cancel()
    }

    func samples(for face: FontFace, shown: [FeatureSamples.Shown]) -> SamplePair.Found {
        let key = FileFace(face)
        if let found = ready[key] { return found }
        _ = start(for: face, shown: shown)
        return SamplePair.Found()
    }

    private func start(for face: FontFace, shown: [FeatureSamples.Shown]) -> Task<Void, Never>? {
        let key = FileFace(face)
        if ready[key] != nil { return nil }
        if let task = loading[key] { return task }
        let task = Task {
            let work = Task.detached(priority: .userInitiated) { () -> SamplePair.Found? in
                guard let samples = FeatureSamples.find(shown, face: face), !Task.isCancelled else { return nil }
                return SamplePair.found(samples, face: face)
            }
            let found = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
            guard loading[key] != nil else { return }
            loading[key] = nil
            guard let found, key == FileFace(face) else { return }
            ready[key] = found
            recent.append(key)
            if recent.count > Self.kept { ready[recent.removeFirst()] = nil }
        }
        loading[key] = task
        return task
    }

    func forget(paths: Set<String>) {
        guard !paths.isEmpty else { return }
        for (key, task) in loading where paths.contains(key.id.path) {
            task.cancel()
            loading[key] = nil
        }
        for key in ready.keys where paths.contains(key.id.path) { ready[key] = nil }
        recent.removeAll { paths.contains($0.id.path) }
    }
}

private struct FigureSegments: NSViewRepresentable {
    let choices: [FontFeatureGroup.Choice]
    let selected: Int
    let choose: (Int) -> Void

    final class Target: NSObject {
        var choose: (Int) -> Void = { _ in }
        var choices: [FontFeatureGroup.Choice] = []

        @objc func clicked(_ sender: NSSegmentedControl) {
            if sender.selectedSegment >= 0 { choose(sender.selectedSegment) }
        }
    }

    func makeNSView(context: Context) -> NSSegmentedControl {
        let control = NSSegmentedControl(labels: [], trackingMode: .selectOne, target: context.coordinator, action: #selector(Target.clicked(_:)))
        configure(control, context: context)
        return control
    }

    func updateNSView(_ control: NSSegmentedControl, context: Context) {
        configure(control, context: context)
    }

    private func configure(_ control: NSSegmentedControl, context: Context) {
        if context.coordinator.choices != choices {
            context.coordinator.choices = choices
            control.segmentCount = choices.count
            for (index, choice) in choices.enumerated() {
                if let image = Self.image(for: choice) {
                    control.setImage(image, forSegment: index)
                    control.setLabel("", forSegment: index)
                } else {
                    control.setImage(nil, forSegment: index)
                    control.setLabel(Self.sample(for: choice), forSegment: index)
                }
                control.setToolTip(choice.tag.map { "\(choice.name)  \($0)" } ?? choice.name, forSegment: index)
            }
            control.invalidateIntrinsicContentSize()
        }
        control.selectedSegment = selected
        context.coordinator.choose = choose
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSSegmentedControl, context: Context) -> CGSize? {
        nsView.intrinsicContentSize
    }

    func makeCoordinator() -> Target { Target() }

    private static func sample(for choice: FontFeatureGroup.Choice) -> String {
        if choice.setting == nil { return choice.name == "Default" ? "1" : choice.name }
        let name = choice.name.lowercased()
        switch choice.tag {
        case "sups": return "x²"
        case "subs": return "x₂"
        case "sinf": return "H₂O"
        case "ordn": return "1ˢᵗ"
        case "frac": return "½"
        default:
            if name.contains("scientific") { return "H₂O" }
            if name.contains("super") { return "x²" }
            if name.contains("sub") || name.contains("inferior") { return "x₂" }
            if name.contains("ordinal") { return "1ˢᵗ" }
            if name.contains("diagonal") { return "½" }
            return choice.name
        }
    }

    private static func image(for choice: FontFeatureGroup.Choice) -> NSImage? {
        let name = choice.name.lowercased()
        guard choice.setting != nil, choice.tag == "afrc" || name.contains("stacked") || name.contains("vertical") else { return nil }
        let font = NSFont.systemFont(ofSize: 8.5, weight: .medium)
        let image = NSImage(size: NSSize(width: 10, height: 18), flipped: true) { rect in
            let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.black]
            for (text, y) in [("1", 0.0), ("2", 9.5)] {
                let size = (text as NSString).size(withAttributes: attributes)
                (text as NSString).draw(at: NSPoint(x: (rect.width - size.width) / 2, y: y), withAttributes: attributes)
            }
            NSColor.black.setFill()
            NSRect(x: 1.5, y: 9, width: rect.width - 3, height: 1).fill()
            return true
        }
        image.isTemplate = true
        return image
    }
}

// MARK: - Panel

struct QuietScrollIndicators: ViewModifier {
    @State private var scrolled = false

    func body(content: Content) -> some View {
        content
            .scrollIndicators(scrolled ? .automatic : .hidden)
            .scrollIndicatorsFlash(onAppear: false)
            .onScrollPhaseChange { _, phase in
                if phase != .idle { scrolled = true }
            }
            .onDisappear { scrolled = false }
    }
}

struct OverlayScrollers: NSViewRepresentable {
    final class Marker: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToSuperview() {
            super.viewDidMoveToSuperview()
            useOverlay()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            useOverlay()
        }

        private func useOverlay() {
            guard let scrollView = enclosingScrollView, scrollView.scrollerStyle != .overlay else { return }
            scrollView.scrollerStyle = .overlay
        }
    }

    func makeNSView(context: Context) -> Marker { Marker() }

    func updateNSView(_ view: Marker, context: Context) {}
}

struct FeaturesButton: View {
    @Environment(AppModel.self) private var model
    let family: Family
    let face: FontFace
    let groups: [FontFeatureGroup]
    let groupsID: AnyHashable
    @ObservedObject var panel: PopoverPanel
    @State private var opening: Task<Void, Never>?
    @State private var openingChanges = 0

    var body: some View {
        Button {
            toggle()
        } label: {
            HStack(spacing: 6) {
                Text("Features")
                Image(systemName: "chevron.down")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
        }
        .buttonStyle(StillPushButtonStyle())
        .background(PanelAnchor(panel: panel, id: Self.panelID))
        .help("Show the font’s OpenType features")
        .onAppear { FeatureSampleStore.shared.prepare(for: face, shown: FeatureList.sampled(groups)) }
        .onChange(of: groupsID) {
            cancelOpening()
            FeatureSampleStore.shared.prepare(for: face, shown: FeatureList.sampled(groups))
            panel.update(Self.panelID, content)
        }
        .onChange(of: family.id) {
            cancelOpening()
            panel.close(Self.panelID)
        }
        .onDisappear {
            cancelOpening()
            panel.close(Self.panelID)
        }
    }

    private static let panelID = "features"

    private func toggle() {
        if opening != nil {
            cancelOpening()
            if panel.changes == openingChanges { return }
        }
        if panel.isShown(Self.panelID) || FeatureSampleStore.shared.isReady(for: face) {
            panel.toggle(Self.panelID, content)
            return
        }
        let face = face
        let shown = FeatureList.sampled(groups)
        let changes = panel.changes
        openingChanges = changes
        opening = Task {
            await FeatureSampleStore.shared.wait(for: face, shown: shown, timeout: .milliseconds(120))
            guard !Task.isCancelled else { return }
            opening = nil
            guard panel.changes == changes else { return }
            panel.toggle(Self.panelID, content)
        }
    }

    private func cancelOpening() {
        opening?.cancel()
        opening = nil
    }

    private var content: AnyView {
        AnyView(FeatureList(family: family, face: face, groups: groups, maxHeight: 460)
            .frame(width: 340)
            .environment(model))
    }
}

struct PanelAnchor: NSViewRepresentable {
    let panel: PopoverPanel
    let id: String

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        panel.setAnchor(view, for: id)
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        panel.setAnchor(view, for: id)
    }
}

@MainActor
final class PopoverPanel: NSObject, NSPopoverDelegate, ObservableObject {
    private let anchors = NSMapTable<NSString, NSView>.strongToWeakObjects()
    private var shownID: String?
    private var popover: NSPopover?
    private var host: NSHostingController<AnyView>?
    private var monitor: Any?
    private var observers: [NSObjectProtocol] = []
    private var isInMenu = false
    private(set) var changes = 0

    private var isShown: Bool { popover?.isShown == true }

    private var anchor: NSView? { shownID.flatMap { anchors.object(forKey: $0 as NSString) } }

    func setAnchor(_ view: NSView, for id: String) {
        anchors.setObject(view, forKey: id as NSString)
    }

    func isShown(_ id: String) -> Bool { isShown && shownID == id }

    func toggle(_ id: String, _ content: AnyView) {
        if isShown(id) { close() } else { show(id, content) }
    }

    func update(_ id: String, _ content: @autoclosure () -> AnyView) {
        guard isShown(id) else { return }
        host?.rootView = content()
    }

    func close(_ id: String) {
        if shownID == id { close() }
    }

    private func show(_ id: String, _ content: AnyView) {
        guard let anchor = anchors.object(forKey: id as NSString), let window = anchor.window else { return }
        changes += 1
        if isShown { host?.view.window?.makeFirstResponder(nil) }
        shownID = id
        let host = host ?? NSHostingController(rootView: content)
        host.rootView = content
        host.sizingOptions = .preferredContentSize
        self.host = host
        let popover = popover ?? NSPopover()
        // Not transient: a transient popover closes on the mouse-down on its own button, and the mouse-up then opens it again.
        popover.behavior = .applicationDefined
        popover.animates = false
        popover.contentViewController = host
        popover.delegate = self
        self.popover = popover
        host.view.layoutSubtreeIfNeeded()
        let size = host.view.fittingSize
        if size.width > 0, size.height > 0 {
            host.preferredContentSize = size
            popover.contentSize = size
        }
        popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: anchor.isFlipped ? .maxY : .minY)
        guard isShown else { return }
        host.view.window?.makeFirstResponder(nil)
        DispatchQueue.main.async { [weak host] in host?.view.window?.makeFirstResponder(nil) }
        if monitor == nil { watch(window) }
    }

    private func isOnAnchor(_ event: NSEvent) -> Bool {
        anchors.objectEnumerator()?.contains { item in
            guard let view = item as? NSView, let window = view.window, event.window === window else { return false }
            return view.bounds.contains(view.convert(event.locationInWindow, from: nil))
        } ?? false
    }

    private func watch(_ window: NSWindow) {
        let center = NotificationCenter.default
        observers = [NSApplication.didResignActiveNotification, NSWindow.willCloseNotification, NSWindow.willMiniaturizeNotification,
                     NSWindow.willBeginSheetNotification].map { name in
            center.addObserver(forName: name, object: name == NSApplication.didResignActiveNotification ? nil : window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.close() }
            }
        }
        observers.append(center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { [weak self] note in
            let key = note.object as? NSWindow
            MainActor.assumeIsolated {
                // Not for an untitled panel that can't be a main window, like the AutoFill window macOS shows beside a text field in the popover.
                guard let self, let key, key.canBecomeMain || key.styleMask.contains(.titled), key !== self.anchor?.window, key !== self.host?.view.window else { return }
                self.close()
            }
        })
        // Not bound to NSApp.mainMenu as an object: SwiftUI replaces the whole main menu when it rebuilds its commands.
        observers.append(center.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main) { [weak self] note in
            let isMainMenu = (note.object as? NSMenu).map { $0 === NSApp.mainMenu } ?? false
            MainActor.assumeIsolated {
                if isMainMenu { self?.close() } else { self?.isInMenu = true }
            }
        })
        observers.append(center.addObserver(forName: NSMenu.didEndTrackingNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.isInMenu = false }
        })
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel, .keyDown]) { [weak self] event in
            guard let self, self.isShown, !self.isInMenu else { return event }
            let own = event.window != nil && event.window === self.host?.view.window
            switch event.type {
            case .keyDown:
                guard event.keyCode == 53, event.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty,
                      let window = event.window ?? NSApp.keyWindow, own || window === self.anchor?.window,
                      !(window.firstResponder is NSText) else { return event }
                self.close()
                return nil
            case .scrollWheel:
                if !own, event.window === self.anchor?.window, event.scrollingDeltaX != 0 || event.scrollingDeltaY != 0 { self.close() }
                return event
            default:
                if own {
                    if let window = event.window, let editor = window.firstResponder as? NSTextView, let field = editor.delegate as? NSView,
                       !field.bounds.contains(field.convert(event.locationInWindow, from: nil)) {
                        window.makeFirstResponder(nil)
                    }
                    return event
                }
                if event.type == .leftMouseDown, !event.modifierFlags.contains(.control), self.isOnAnchor(event) { return event }
                self.close()
                return event
            }
        }
    }

    func close() {
        popover?.close()
        stopWatching()
    }

    func popoverDidClose(_ notification: Notification) {
        stopWatching()
    }

    private func stopWatching() {
        changes += 1
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        isInMenu = false
        if !isShown {
            popover?.contentViewController = nil
            host = nil
            shownID = nil
        }
    }
}
