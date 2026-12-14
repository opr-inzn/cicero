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
    }

    func reset() { model.familyFeatures[family.id] = nil }
}

// MARK: - List

private struct FeatureList: View {
    @Environment(AppModel.self) private var model
    @AppStorage("features.showsOther") private var showsOther = false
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
                        if group.kind != .other || showsOther || groups.count == 1 {
                            controls(group, choices)
                        }
                    }
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxHeight: maxHeight)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func controls(_ group: FontFeatureGroup, _ choices: FeatureChoices) -> some View {
        let pickers = group.controls.filter { !$0.isSwitch }
        return VStack(alignment: .leading, spacing: 6) {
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
            ForEach(group.controls.filter(\.isSwitch)) { row($0, choices) }
        }
    }

    @ViewBuilder private func header(_ group: FontFeatureGroup) -> some View {
        let title = Text(group.name).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
        if group.kind == .other && groups.count > 1 {
            Button {
                showsOther.toggle()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(showsOther ? 90 : 0))
                    title
                    Text(group.controls.count.plain).font(.subheadline).foregroundStyle(.tertiary)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help(showsOther ? "Collapse other features" : "Show other features")
        } else {
            title
        }
    }

    private func row(_ control: FontFeatureGroup.Control, _ choices: FeatureChoices) -> some View {
        Toggle(isOn: Binding { choices.isOn(control) } set: { choices.set(control, on: $0) }) {
            label(control.name, tag: control.choices[1].tag ?? control.choices[0].tag)
        }
        .toggleStyle(.checkbox)
    }

    private static let segmented: Set<String> = ["\(kNumberSpacingType)", "\(kNumberCaseType)"]

    @ViewBuilder private func picker(_ control: FontFeatureGroup.Control, _ choices: FeatureChoices) -> some View {
        if Self.segmented.contains(control.id), control.choices.count == 3, control.choices[0].setting == nil {
            let options = Array(control.choices.dropFirst())
            ChoiceSegments(labels: options.map(\.name), tooltips: options.map { $0.tag ?? "" },
                           selected: options.firstIndex { $0.id == choices.chosen(control) }) { index in
                choices.choose(index.map { options[$0] } ?? control.choices[0], in: control)
            }
        } else {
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
    }

    private func label(_ name: String, tag: String?) -> some View {
        HStack(spacing: 6) {
            Text(name).lineLimit(1)
            if let tag { Text(tag).foregroundStyle(.secondary) }
        }
    }
}

private struct ChoiceSegments: NSViewRepresentable {
    let labels: [String]
    let tooltips: [String]
    let selected: Int?
    let choose: (Int?) -> Void

    final class Target: NSObject {
        var selected: Int?
        var choose: (Int?) -> Void = { _ in }

        @objc func clicked(_ sender: NSSegmentedControl) {
            let index = sender.selectedSegment
            guard index >= 0 else { return }
            selected = index == selected ? nil : index
            sender.selectedSegment = selected ?? -1
            choose(selected)
        }
    }

    func makeNSView(context: Context) -> NSSegmentedControl {
        NSSegmentedControl(labels: labels, trackingMode: .selectOne, target: context.coordinator, action: #selector(Target.clicked(_:)))
    }

    func updateNSView(_ control: NSSegmentedControl, context: Context) {
        if control.segmentCount != labels.count { control.segmentCount = labels.count }
        var changed = false
        for (index, label) in labels.enumerated() where control.label(forSegment: index) != label {
            control.setLabel(label, forSegment: index)
            changed = true
        }
        for (index, tooltip) in tooltips.enumerated() {
            control.setToolTip(tooltip.isEmpty ? nil : tooltip, forSegment: index)
        }
        if changed { control.invalidateIntrinsicContentSize() }
        control.selectedSegment = selected ?? -1
        context.coordinator.selected = selected
        context.coordinator.choose = choose
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSSegmentedControl, context: Context) -> CGSize? {
        nsView.intrinsicContentSize
    }

    func makeCoordinator() -> Target { Target() }
}

// MARK: - Panel

struct FeaturesButton: View {
    @Environment(AppModel.self) private var model
    let family: Family
    let groups: [FontFeatureGroup]
    let groupsID: AnyHashable?
    @StateObject private var panel = FeaturePanel()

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
        .background(PanelAnchor(panel: panel))
        .disabled(groups.isEmpty)
        .help(groups.isEmpty && groupsID != nil ? "This style has no OpenType features" : "Show the font’s OpenType features")
        .onChange(of: groupsID) { if groups.isEmpty { panel.close() } else { panel.update(content) } }
        .onChange(of: family.id) { panel.close() }
        .onDisappear { panel.close() }
    }

    private var content: AnyView {
        AnyView(FeatureList(family: family, groups: groups, maxHeight: 420)
            .frame(width: 300)
            .environment(model))
    }
}

private struct PanelAnchor: NSViewRepresentable {
    let panel: FeaturePanel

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
private final class FeaturePanel: NSObject, NSPopoverDelegate, ObservableObject {
    weak var anchor: NSView?
    private var popover: NSPopover?
    private var host: NSHostingController<AnyView>?
    private var monitor: Any?
    private var observers: [NSObjectProtocol] = []
    private var isInMenu = false

    private var isShown: Bool { popover?.isShown == true }

    func toggle(_ content: AnyView) {
        if isShown { close() } else { show(content) }
    }

    func update(_ content: AnyView) {
        guard isShown else { return }
        host?.rootView = content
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
        popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .maxY)
        guard isShown else { return }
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
                guard let self, let key, key !== self.anchor?.window, key !== self.host?.view.window else { return }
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
                guard event.keyCode == 53, let window = event.window ?? NSApp.keyWindow,
                      own || window === self.anchor?.window else { return event }
                self.close()
                return nil
            case .scrollWheel:
                if !own, event.window === self.anchor?.window, event.scrollingDeltaX != 0 || event.scrollingDeltaY != 0 { self.close() }
                return event
            default:
                if own { return event }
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
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        isInMenu = false
    }
}
