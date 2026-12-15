import AppKit
import CiceroCore
import SwiftUI

private struct FeatureChoices {
    let model: AppModel
    let family: Family
    let face: FontFace

    var settings: [FeatureSetting] { model.familyFeatures[family.id] ?? [] }

    func shown(_ control: FontFeatureGroup.Control) -> String? { control.shown(in: model.features(for: family, face: face)) }

    func isDisabled(_ choice: FontFeatureGroup.Choice, in control: FontFeatureGroup.Control) -> Bool {
        control.isDisabled(choice, in: model.features(for: family, face: face))
    }

    func toUnset(_ choice: FontFeatureGroup.Choice, in control: FontFeatureGroup.Control) {
        if let paired = control.choosing(choice, in: settings, over: model.searchFeatures(for: face)) {
            return change(to: paired)
        }
        if isSearched(control), choice.setting != nil { return choose(choice, in: control) }
        chooseOverSearch(control.choices[0], in: control)
    }

    func toDefault(_ control: FontFeatureGroup.Control) {
        if let paired = control.choosing(control.choices[0], in: settings, over: model.searchFeatures(for: face)) {
            return change(to: paired)
        }
        chooseOverSearch(control.choices[0], in: control)
    }

    private func isSearched(_ control: FontFeatureGroup.Control) -> Bool {
        model.searchFeatures(for: face).contains { control.settings.contains($0) && !control.isAlwaysNeutral($0) }
    }

    private func chooseOverSearch(_ choice: FontFeatureGroup.Choice, in control: FontFeatureGroup.Control) {
        let list = control.choosing(choice, in: settings)
        guard choice.setting == nil, isSearched(control), let resting = control.defaultSetting else { return change(to: list) }
        change(to: list + [resting])
    }

    func hasEffect(in groups: [FontFeatureGroup]) -> Bool {
        let controls = groups.flatMap(\.controls)
        let searched = Set(model.searchFeatures(for: face).map(\.feature))
        return settings.contains { setting in
            if let control = controls.first(where: { $0.settings.contains(setting) }) {
                return !control.isAlwaysNeutral(setting) || isSearched(control)
            }
            return !controls.contains { $0.resting == setting } || searched.contains(setting.feature)
        }
    }

    func isOn(_ control: FontFeatureGroup.Control) -> Bool {
        shown(control) == control.choices[1].id
    }

    func set(_ control: FontFeatureGroup.Control, on: Bool) {
        if on { chooseOverSearch(control.choices[1], in: control) } else { toDefault(control) }
    }

    func chosen(_ control: FontFeatureGroup.Control) -> String { control.chosen(in: settings).id }

    func choose(id: String, in control: FontFeatureGroup.Control) {
        if let choice = control.choices.first(where: { $0.id == id }) { choose(choice, in: control) }
    }

    func choose(_ choice: FontFeatureGroup.Choice, in control: FontFeatureGroup.Control) {
        change(to: control.choosing(choice, in: settings, over: model.searchFeatures(for: face)) ?? control.choosing(choice, in: settings))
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
        let choices = FeatureChoices(model: model, family: family, face: face)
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
                                    .disabled(!choices.hasEffect(in: groups))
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
            checkboxed(group).flatMap { control in control.choices.dropFirst().map { FeatureSamples.Shown(control: control, choice: $0) } }
                + group.controls.filter(\.isSwitch).map { FeatureSamples.Shown(control: $0, choice: $0.choices[1]) }
        }
    }

    private func controls(_ group: FontFeatureGroup, _ choices: FeatureChoices, _ samples: [String: SamplePair.Images]) -> some View {
        let blocks = Self.checkboxed(group)
        let pickers = group.controls.filter { !$0.isSwitch && !blocks.map(\.id).contains($0.id) }
        let isFigures = group.kind == .figures
        let shown = blocks.flatMap { control in control.choices.dropFirst().map { FeatureSamples.key(control, $0) } }
            + group.controls.filter(\.isSwitch).map { FeatureSamples.key($0, $0.choices[1]) }
        let columns = SamplePair.columns(for: shown.compactMap { samples[$0] })
        let column = isFigures ? columns?.afterOnly : columns
        return VStack(alignment: .leading, spacing: 6) {
            ForEach(blocks) { control in
                if control.id != blocks.first?.id { Divider() }
                if control.isFigurePair, control.defaultChoice == nil {
                    Toggle(isOn: Binding { choices.shown(control) == control.choices[0].id } set: { if $0 { choices.toDefault(control) } }) {
                        label("Default", tag: nil, sample: Self.plain(control.choices.dropFirst().compactMap { samples[FeatureSamples.key(control, $0)] }), column: column)
                    }
                    .toggleStyle(.checkbox)
                    .disabled(choices.isDisabled(control.choices[0], in: control))
                }
                ForEach(control.choices.dropFirst().sorted { $0.id == control.defaultChoice && $1.id != control.defaultChoice }) { choice in
                    let isDefault = choice.id == control.defaultChoice
                    let hasOff = control.choices[0].setting != nil
                    Toggle(isOn: Binding {
                        choices.shown(control) == choice.id
                    } set: {
                        if $0 {
                            if !hasOff && isDefault {
                                choices.toUnset(choice, in: control)
                            } else {
                                choices.choose(choice, in: control)
                            }
                        } else if hasOff {
                            choices.choose(control.choices[0], in: control)
                        } else {
                            choices.toDefault(control)
                        }
                    }) {
                        label(choice.checkboxName, tag: choice.tag, sample: samples[FeatureSamples.key(control, choice)], column: column, isDefault: isDefault)
                    }
                    .toggleStyle(.checkbox)
                    .disabled(choices.isDisabled(choice, in: control))
                }
            }
            if !pickers.isEmpty {
                Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 6) {
                    ForEach(pickers) { control in
                        GridRow {
                            Text(control.name).lineLimit(1).gridColumnAlignment(.trailing)
                            picker(control, choices)
                        }
                    }
                }
            }
            if !blocks.isEmpty, group.controls.contains(where: \.isSwitch) { Divider() }
            ForEach(group.controls.filter(\.isSwitch)) { row($0, choices, samples[FeatureSamples.key($0, $0.choices[1])], column: column) }
        }
    }

    private static func plain(_ pairs: [SamplePair.Images]) -> SamplePair.Images? {
        pairs.first(where: \.isBeforePlain).map { SamplePair.Images(before: $0.before, after: $0.before, baseline: $0.baseline, isBeforePlain: true) }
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

    private static func checkboxed(_ group: FontFeatureGroup) -> [FontFeatureGroup.Control] {
        group.controls.filter { !$0.isSwitch && $0.choices.contains { $0.setting == nil } }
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

    private func label(_ name: String, tag: String?, sample: SamplePair.Images? = nil, column: SamplePair.Columns? = nil, isDefault: Bool = false) -> some View {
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
            if isDefault, name != "Default" { Text("default").lineLimit(1).fixedSize().foregroundStyle(.tertiary) }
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
        let isBeforePlain: Bool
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
        let lead = sample.lead.map { line($0, face: face, features: []) }
        let leadWidth = lead.map { CGFloat(CTLineGetTypographicBounds($0, nil, nil, nil)) } ?? 0
        let leadInk = lead.map { CTLineGetBoundsWithOptions($0, .useGlyphPathBounds) } ?? .null
        let lines = [sample.off, sample.on].map { line(sample.text, face: face, features: $0) }
        let pieces = lines.map { line in sample.focus.map { glyphs(of: line, in: $0) } }
        let starts = pieces.map { pieces in leadWidth - (pieces?.flatMap { $0.positions.map(\.x) }.min() ?? 0) }
        let inks = zip(zip(lines, pieces), starts).map { drawing, start in
            let (line, pieces) = drawing
            return leadInk.union((pieces.map(ink) ?? CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)).offsetBy(dx: start, dy: 0))
        }.map { $0.isNull ? .zero : $0 }
        let inkTop = inks.map(\.maxY).max() ?? 0
        let inkBottom = inks.map(\.minY).min() ?? 0
        guard inkTop > inkBottom else { return nil }
        let top = max(0, inkTop) + 2
        let bottom = min(0, inkBottom) - 2
        let wide = (inks.map(\.width).max() ?? 0) + 4
        let scale = min(1, tallest / (top - bottom), widest / max(1, wide))
        let height = min(tallest, max(1, ((top - bottom) * scale).rounded(.up)))
        let drawn = zip(zip(lines, pieces), zip(starts, inks)).map { drawing, placing in
            let (line, pieces) = drawing
            let (start, ink) = placing
            let image = NSImage(size: NSSize(width: max(1, ((ink.width + 4) * scale).rounded(.up)), height: height), flipped: false) { _ in
                guard let context = NSGraphicsContext.current?.cgContext else { return false }
                context.scaleBy(x: scale, y: scale)
                context.setFillColor(NSColor.black.cgColor)
                let x = 2 - ink.minX
                if let lead {
                    context.textPosition = CGPoint(x: x, y: -bottom)
                    CTLineDraw(lead, context)
                }
                guard let pieces else {
                    context.textPosition = CGPoint(x: x + start, y: -bottom)
                    CTLineDraw(line, context)
                    return true
                }
                // CTLineDraw leaves the text position at the end of the line, and CTFontDrawGlyphs adds it to every position.
                context.textPosition = .zero
                for piece in pieces {
                    let positions = piece.positions.map { CGPoint(x: $0.x + x + start, y: $0.y - bottom) }
                    CTFontDrawGlyphs(piece.font, piece.glyphs, positions, piece.glyphs.count, context)
                }
                return true
            }
            image.isTemplate = true
            return image
        }
        return Images(before: drawn[0], after: drawn[1], baseline: height + bottom * scale, isBeforePlain: sample.off.isEmpty)
    }

    private nonisolated static func line(_ text: String, face: FontFace, features: [FeatureSetting]) -> CTLine {
        let font = FontLoader.shared.font(face, size: size, features: features, cached: features.isEmpty)
        return CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
            .font: font as NSFont, NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true,
        ]) as CFAttributedString)
    }

    private nonisolated static func glyphs(of line: CTLine, in focus: Range<Int>) -> [(font: CTFont, glyphs: [CGGlyph], positions: [CGPoint])] {
        (CTLineGetGlyphRuns(line) as? [CTRun] ?? []).compactMap { run in
            let count = CTRunGetGlyphCount(run)
            var glyphs = [CGGlyph](repeating: 0, count: count), positions = [CGPoint](repeating: .zero, count: count)
            var indices = [CFIndex](repeating: 0, count: count)
            CTRunGetGlyphs(run, CFRange(), &glyphs)
            CTRunGetPositions(run, CFRange(), &positions)
            CTRunGetStringIndices(run, CFRange(), &indices)
            let kept = (0..<count).filter { focus.contains(indices[$0]) }
            guard !kept.isEmpty, let font = (CTRunGetAttributes(run) as NSDictionary)[kCTFontAttributeName] else { return nil }
            return (font as! CTFont, kept.map { glyphs[$0] }, kept.map { positions[$0] })
        }
    }

    private nonisolated static func ink(of pieces: [(font: CTFont, glyphs: [CGGlyph], positions: [CGPoint])]) -> CGRect {
        pieces.reduce(CGRect.null) { ink, piece in
            var rects = [CGRect](repeating: .zero, count: piece.glyphs.count)
            CTFontGetBoundingRectsForGlyphs(piece.font, .default, piece.glyphs, &rects, piece.glyphs.count)
            return zip(rects, piece.positions).reduce(ink) { ink, placed in
                placed.0.isEmpty ? ink : ink.union(placed.0.offsetBy(dx: placed.1.x, dy: placed.1.y))
            }
        }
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
            return
        }
        if panel.isShown(Self.panelID) || FeatureSampleStore.shared.isReady(for: face) {
            panel.toggle(Self.panelID, content)
            return
        }
        let face = face
        let shown = FeatureList.sampled(groups)
        let changes = panel.changes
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
