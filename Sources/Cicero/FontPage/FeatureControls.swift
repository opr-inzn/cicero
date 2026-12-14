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
        let list = control.choosing(choice, in: settings)
        model.familyFeatures[family.id] = list.isEmpty ? nil : list
        endPreview()
    }

    func reset() {
        model.familyFeatures[family.id] = nil
        endPreview()
    }

    func preview(_ choice: FontFeatureGroup.Choice, in control: FontFeatureGroup.Control, id: String, hovering: Bool) {
        if hovering {
            let isChosen = control.chosen(in: settings).id == choice.id
            let shown = isChosen ? settings : control.choosing(choice, in: settings)
            let compared = isChosen ? control.choosing(control.choices[0], in: settings) : settings
            let preview = FeaturePreview(family: family.id, control: id, settings: shown, compared: compared)
            if model.featurePreview != preview { model.featurePreview = preview }
        } else if let shown = model.featurePreview, shown.family == family.id, shown.control == id {
            model.featurePreview = nil
        }
    }

    func endPreview() {
        if model.featurePreview != nil { model.featurePreview = nil }
    }
}

// MARK: - List

private struct FeatureList: View {
    @Environment(AppModel.self) private var model
    let family: Family
    let groups: [FontFeatureGroup]
    let maxHeight: CGFloat

    var body: some View {
        let choices = FeatureChoices(model: model, family: family)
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
                        controls(group, choices)
                    }
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(OverlayScrollers())
        }
        .scrollIndicatorsFlash(onAppear: false)
        .frame(maxHeight: maxHeight)
        .fixedSize(horizontal: false, vertical: true)
        .onDisappear { FeatureChoices(model: model, family: family).endPreview() }
    }

    private func controls(_ group: FontFeatureGroup, _ choices: FeatureChoices) -> some View {
        let paired = group.controls.filter(isPaired)
        let pickers = group.controls.filter { !$0.isSwitch && !isPaired($0) }
        let isFigures = group.kind == .figures
        return VStack(alignment: .leading, spacing: 6) {
            if isFigures {
                ForEach(pickers) { segments($0, choices) }
            }
            ForEach(paired) { control in
                ForEach(control.choices.dropFirst()) { choice in
                    Toggle(isOn: Binding { choices.chosen(control) == choice.id } set: { choices.choose($0 ? choice : control.choices[0], in: control) }) {
                        label(choice.name, tag: choice.tag)
                    }
                    .toggleStyle(.checkbox)
                    .previewing(choice, in: control, id: "\(control.id) \(choice.id)", choices)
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
            ForEach(group.controls.filter(\.isSwitch)) { row($0, choices) }
        }
    }

    private func header(_ group: FontFeatureGroup) -> some View {
        Text(group.name).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
    }

    private func row(_ control: FontFeatureGroup.Control, _ choices: FeatureChoices) -> some View {
        Toggle(isOn: Binding { choices.isOn(control) } set: { choices.set(control, on: $0) }) {
            label(control.name, tag: control.choices[1].tag ?? control.choices[0].tag)
        }
        .toggleStyle(.checkbox)
        .previewing(control.choices[1], in: control, id: control.id, choices)
    }

    private static let pairedIDs: Set<String> = ["\(kNumberSpacingType)", "\(kNumberCaseType)"]

    private func isPaired(_ control: FontFeatureGroup.Control) -> Bool {
        Self.pairedIDs.contains(control.id) && control.choices.count == 3 && control.choices[0].setting == nil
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

    private func label(_ name: String, tag: String?) -> some View {
        HStack(spacing: 6) {
            Text(name).lineLimit(1)
            if let tag, tag != name { Text(tag).foregroundStyle(.secondary) }
        }
    }
}

private extension View {
    func previewing(_ choice: FontFeatureGroup.Choice, in control: FontFeatureGroup.Control, id: String, _ choices: FeatureChoices) -> some View {
        frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.rect)
            .onHover { choices.preview(choice, in: control, id: id, hovering: $0) }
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
        NSSegmentedControl(labels: [], trackingMode: .selectOne, target: context.coordinator, action: #selector(Target.clicked(_:)))
    }

    func updateNSView(_ control: NSSegmentedControl, context: Context) {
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
        if choice.setting == nil { return choice.name == "Normal" ? "1" : choice.name }
        let name = choice.name.lowercased()
        switch choice.tag {
        case "sups": return "x²"
        case "subs": return "x₂"
        case "sinf": return "H₂O"
        case "ordn": return "1ˢᵗ"
        case "numr": return "¹⁄"
        case "dnom": return "⁄₂"
        case "frac": return "½"
        default:
            if name.contains("scientific") { return "H₂O" }
            if name.contains("super") { return "x²" }
            if name.contains("sub") || name.contains("inferior") { return "x₂" }
            if name.contains("ordinal") { return "1ˢᵗ" }
            if name.contains("numerator") { return "¹⁄" }
            if name.contains("denominator") { return "⁄₂" }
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
    let groups: [FontFeatureGroup]
    let groupsID: AnyHashable
    @StateObject private var panel = PopoverPanel()

    var body: some View {
        Button {
            panel.toggle(content)
        } label: {
            HStack(spacing: 6) {
                Text("Features")
                Image(systemName: "chevron.down")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
        }
        .buttonStyle(StillPushButtonStyle())
        .background(PanelAnchor(panel: panel))
        .help("Show the font’s OpenType features")
        .onAppear { panel.onClose = { [model] in if model.featurePreview != nil { model.featurePreview = nil } } }
        .onChange(of: family.id) { panel.close() }
        .onChange(of: groupsID) {
            if model.featurePreview != nil { model.featurePreview = nil }
            panel.update(content)
        }
        .onDisappear { panel.close() }
    }

    private var content: AnyView {
        AnyView(FeatureList(family: family, groups: groups, maxHeight: 460)
            .frame(width: 300)
            .environment(model))
    }
}

struct PanelAnchor: NSViewRepresentable {
    let panel: PopoverPanel

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        panel.anchor = view
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        panel.anchor = view
    }
}

@MainActor
final class PopoverPanel: NSObject, NSPopoverDelegate, ObservableObject {
    weak var anchor: NSView?
    private var popover: NSPopover?
    private var host: NSHostingController<AnyView>?
    private var monitor: Any?
    private var observers: [NSObjectProtocol] = []
    private var isInMenu = false
    var onClose: (() -> Void)?

    private var isShown: Bool { popover?.isShown == true }

    func toggle(_ content: AnyView) {
        if isShown { close() } else { show(content) }
    }

    func update(_ content: @autoclosure () -> AnyView) {
        guard isShown else { return }
        host?.rootView = content()
    }

    private func show(_ content: AnyView) {
        guard let anchor, let window = anchor.window else { return }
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
        popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: anchor.isFlipped ? .maxY : .minY)
        guard isShown else { return }
        host.view.window?.makeFirstResponder(nil)
        DispatchQueue.main.async { [weak host] in host?.view.window?.makeFirstResponder(nil) }
        watch(window)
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
                if event.type == .leftMouseDown, !event.modifierFlags.contains(.control), let anchor = self.anchor, event.window === anchor.window,
                   anchor.bounds.contains(anchor.convert(event.locationInWindow, from: nil)) { return event }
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
        onClose?()
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        isInMenu = false
    }
}
