import AppKit
import CiceroCore
import SwiftUI
import UniformTypeIdentifiers

struct SidebarView: View {
    @Environment(AppModel.self) private var model
    @Environment(Updates.self) private var updates
    @State private var pendingSelection: Set<SidebarItem>?
    @State private var pace = SelectionPace()
    @State private var highlight = SidebarHighlight()
    @State private var drag = SidebarDrag()
    @State private var fit = SidebarFit()
    @State private var moreBelow = false

    var body: some View {
        let indicator = model.syncIndicator
        let shown = pendingSelection ?? model.selectedItems
        // The rows are a view of their own: a list's selection updates whatever makes the list, and this way that's just this, not every section and row.
        let rows = List(selection: Binding(get: { shown }, set: select)) {
            SidebarContent(highlight: highlight, drag: drag, fit: fit)
        }
        .listStyle(.sidebar)
        .outsideFileDrops(isOver: { if highlight.filesOver != $0 { highlight.filesOver = $0 } }) { urls in
            highlight.filesOver = false
            model.openOnSidebar(urls)
        }
        .overlay {
            if highlight.filesOver {
                fileDropFrame
            }
        }
        .scrollIndicatorsFlash(onAppear: false)
        let bar = ZStack(alignment: .bottom) {
            if let indicator {
                SidebarSyncButton(state: indicator)
                    .padding(.vertical, 8)
            }
            SidebarUpdateButton()
        }
        .contentShape(Rectangle())
        .background { Color.clear.contentShape(Rectangle()).onTapGesture {} }
        .contextMenu { EditSidebarButton(model: model) }
        VStack(spacing: 0) {
            if #available(macOS 26, *) {
                rows
                    .softBottomScrollEdge(indicator != nil || updates.offeredVersion != nil)
                    .bottomBar { bar }
            } else {
                rows
                    .onScrollGeometryChange(for: Bool.self) {
                        $0.contentSize.height + $0.contentInsets.bottom > $0.contentOffset.y + $0.containerSize.height + 0.5
                    } action: { moreBelow = $1 }
                    .mask {
                        VStack(spacing: 0) {
                            Color.black.ignoresSafeArea(edges: .top)
                            if indicator != nil && moreBelow {
                                LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                                    .frame(height: 14)
                            }
                        }
                    }
                    .safeAreaInset(edge: .bottom, spacing: 0) {
                        if indicator == nil { SidebarUpdateButton() }
                    }
                if indicator != nil { bar }
            }
        }
        .background { SidebarSnapReader(fit: fit) }
        .onAppear(perform: takeFolderDrops)
        .onChange(of: shown, initial: true) { highlight.selected = shown }
        .contextMenu { EditSidebarButton(model: model) }
        .onChange(of: model.selectedItems) {
            guard pendingSelection != nil else { return }
            pace.commit?.cancel()
            pendingSelection = nil
        }
    }

    private func takeFolderDrops() {
        drag.canReparent = { [model] items, parent in model.canDropFolderItems(items, onto: parent.map(SidebarItem.set)) }
        drag.reparent = { [model] items, parent in model.moveFolderItems(items, to: parent) }
        drag.showReparent = { [highlight] target in
            highlight.foldersHeaderTargeted = target == .some(nil)
            if case .some(.some(let id)) = target {
                highlight.dropTarget = .set(id)
            } else if case .set = highlight.dropTarget {
                highlight.dropTarget = nil
            }
        }
    }

    private func select(_ items: Set<SidebarItem>) {
        let now = ContinuousClock.now
        let resting = pace.last.map { now - $0 > .milliseconds(300) } ?? true
        pace.last = now
        pace.commit?.cancel()
        let items = model.sidebarSelection(items, from: pendingSelection ?? model.selectedItems)
        highlight.selected = items
        guard !resting else {
            pendingSelection = nil
            return model.selectSidebarItems(items)
        }
        pendingSelection = items
        pace.commit = Task {
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            pendingSelection = nil
            model.selectSidebarItems(items)
        }
    }
}

private struct SidebarSyncButton: View {
    @Environment(AppModel.self) private var model
    @Environment(Updates.self) private var updates
    @Environment(\.openSettings) private var openSettings
    @Environment(\.appearsActive) private var appearsActive
    @State private var hovered = false
    @State private var showTip = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let state: SyncFlow.Indicator

    private var symbol: String {
        switch state {
        case .synced: "checkmark.icloud"
        case .syncing: "arrow.triangle.2.circlepath"
        case .checking, .waiting, .upload, .fonts: "icloud"
        case .problem: "exclamationmark.triangle"
        }
    }

    var body: some View {
        Button {
            model.showsSyncSettings = true
            openSettings()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: symbol)
                    .symbolEffect(.rotate, options: .repeating, isActive: state == .syncing && !reduceMotion)
                    .frame(width: 17)
                if model.sync.removalNotice { Text("Removed from sync").lineLimit(1) }
                else { Text(state == .problem || model.activePrompt.isEmpty ? state.title(in: model.data.fontLibraryPath) : String(localized: "New active fonts")).lineLimit(1) }
            }
            .font(.callout)
            .foregroundStyle(state == .problem ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: 28)
            .background(.primary.opacity(hovered ? 0.07 : 0), in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onPointer { hovered = $0 }
        .task(id: hovered) {
            showTip = false
            guard hovered else { return }
            try? await Task.sleep(for: .milliseconds(500))
            if !Task.isCancelled { showTip = true }
        }
        .overlay(alignment: .bottomLeading) {
            if appearsActive, hovered, showTip, !updates.showsReadyNotes, let detail = model.syncDetail {
                Text(detail)
                    .font(.caption)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(6)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
                    .shadow(color: .black.opacity(0.16), radius: 3)
                    .offset(y: -33)
                    .allowsHitTesting(false)
            }
        }
        .padding(.horizontal, 10)
    }
}

private struct SidebarUpdateButton: View {
    @Environment(AppModel.self) private var model
    @Environment(Updates.self) private var updates
    @Environment(\.appearsActive) private var appearsActive
    @Environment(\.colorScheme) private var colorScheme
    @State private var pointerTask: Task<Void, Never>?
    @State private var isOver = false

    var body: some View {
        ZStack {
            if updates.offeredVersion != nil {
                let busy = model.job != nil || updates.switching != nil
                button(busy: busy)
                    .disabled(busy)
                    // Set by hand, as the sidebar list's scroll view shows the arrow over .pointerStyle(.link).
                    .onPointer(everyMove: true) { isInside in
                        if isInside {
                            let entered = !isOver
                            isOver = true
                            updatePointer()
                            guard entered else { return }
                            updates.hoverReadyNotes(button: true)
                        } else {
                            isOver = false
                            pointerTask?.cancel()
                            updates.hoverReadyNotes(button: false)
                            updatePointer()
                        }
                    }
                    .onChange(of: updates.showsReadyNotes) {
                        pointerTask?.cancel()
                        guard updates.showsReadyNotes, isOver else { return }
                        pointerTask = Task {
                            // Again once the card has faded in, as its arrival resets the pointer to the arrow.
                            try? await Task.sleep(for: .milliseconds(200))
                            guard !Task.isCancelled else { return }
                            updatePointer()
                        }
                    }
                    .onChange(of: busy) { updatePointer() }
                    .onChange(of: appearsActive) { updatePointer() }
                    .onDisappear {
                        isOver = false
                        pointerTask?.cancel()
                        updates.hideReadyNotes()
                        updatePointer()
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.bottom, 16)
                    .transition(.opacity)
            }
        }
        .animation(.default, value: updates.offeredVersion)
    }

    private func updatePointer() {
        if isOver, appearsActive, model.job == nil, updates.switching == nil {
            NSCursor.pointingHand.set()
        } else if NSCursor.current == NSCursor.pointingHand {
            NSCursor.arrow.set()
        }
    }

    @ViewBuilder
    private func button(busy: Bool) -> some View {
        let label = Label(updates.switching == nil ? "Restart to Update" : "Updating…", systemImage: "arrow.down.circle")
            .font(.callout.weight(.medium))
            .lineLimit(1)
            .foregroundStyle(appearsActive && !busy ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
        if #available(macOS 26, *) {
            Button { updates.restartToUpdate() } label: { label }
                .buttonStyle(.glass)
                .buttonBorderShape(.capsule)
                .controlSize(.large)
                .id(colorScheme)
                .id(appearsActive)
                .overlay {
                    if !appearsActive {
                        Capsule().stroke(.separator, lineWidth: 0.5)
                    }
                }
        } else {
            Button { updates.restartToUpdate() } label: {
                label
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .contentShape(.capsule)
            }
            .buttonStyle(.plain)
            .glass(in: .capsule)
        }
    }
}

struct UpdateNotesCard: View {
    let version: String
    let notes: ReleaseNotes?
    let downloaded: Bool
    let busy: Bool

    private static let maxItems = 6

    private var heading: String {
        if busy {
            return downloaded
                ? String(localized: "Update \(version) downloaded. Cicero can restart when the current task is done.")
                : String(localized: "Update \(version) is available. Cicero can restart when the current task is done.")
        }
        return downloaded
            ? String(localized: "Update \(version) downloaded. Click to restart and install.")
            : String(localized: "Update \(version) is available. Click to download it and restart.")
    }

    var body: some View {
        CappedWidth(max: 340) { content }
            .background(Color.canvas, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(.separator, lineWidth: 0.5))
            .shadow(color: .black.opacity(0.18), radius: 16, y: 6)
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(heading)
                .font(.headline)
            if let notes {
                ForEach(notes.paragraphs.indices, id: \.self) { index in
                    Text(notes.paragraphs[index])
                        .font(.callout)
                }
                if !notes.items.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(Array(notes.items.prefix(Self.maxItems).enumerated()), id: \.offset) { _, item in
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Circle()
                                    .fill(.secondary)
                                    .frame(width: 4, height: 4)
                                    .alignmentGuide(.firstTextBaseline) { $0.height / 2 + 3 }
                                Text(item)
                                    .font(.callout)
                            }
                        }
                    }
                    let extra = notes.items.count - Self.maxItems
                    if extra > 0 {
                        Text(extra == 1 ? "Plus 1 more change." : "Plus \(extra.plain) more changes.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .padding(EdgeInsets(top: 13, leading: 14, bottom: 14, trailing: 14))
    }
}

private struct CappedWidth: Layout {
    let max: CGFloat

    private func width(_ subviews: Subviews) -> CGFloat {
        min(subviews.first?.sizeThatFits(.unspecified).width ?? 0, max)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = width(subviews)
        let height = subviews.first?.sizeThatFits(ProposedViewSize(width: width, height: nil)).height ?? 0
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: bounds.height))
    }
}

private final class SelectionPace {
    var last: ContinuousClock.Instant?
    var commit: Task<Void, Never>?
}

private struct SidebarContent: View {
    @Environment(AppModel.self) private var model
    // Passed in, not through the environment, which a row's background doesn't get.
    let highlight: SidebarHighlight
    let drag: SidebarDrag
    let fit: SidebarFit
    @State private var draggedGroup: String?
    @State private var groupDropTarget: String?

    var body: some View {
        let editing = model.isEditingSidebar
        let coverageGroups = model.characterSetGroups
        let indent = chevronRoom(coverageGroups, editing: editing)
        Section {
            movableRows(model.libraryRows, in: "library", section: nil, indent: indent)
        } header: {
            header
        }
        .notCollapsible()
        ForEach(model.sections) { section in
            if editing || model.isVisible(section.key) {
                let groups = section == .characterSets ? coverageGroups : []
                let rows = section == .characterSets ? [] : model.rows(for: section)
                Section(isExpanded: expansion(section)) {
                    if section == .classifications && model.asksAboutGuessing && !editing {
                        OrganizeRow().padding(.leading, -indent)
                    }
                    if section == .characterSets {
                        characterSetGroups(groups)
                    } else {
                        movableRows(rows, in: section.rawValue, section: section, indent: indent)
                    }
                    if editing && rows.isEmpty && groups.isEmpty {
                        Text("Nothing here yet")
                            .foregroundStyle(.tertiary)
                            .padding(.leading, -indent)
                            .selectionDisabled()
                    }
                } header: {
                    sectionHeader(section)
                }
            }
        }
    }

    private func movableRows(_ rows: [SidebarRow], in list: String, section: SidebarSection?, indent: CGFloat) -> some View {
        let shownRows = shown(rows, in: section)
        if section == .sets { drag.folderRows = shownRows }
        let indent = !model.isEditingSidebar && shownRows.contains(where: \.hasChildren) ? indent - 14 : indent
        let items = shownRows.map(\.item)
        let index = Dictionary(shownRows.enumerated().map { ($1.key, $0) }, uniquingKeysWith: { first, _ in first })
        return ForEach(shownRows) { shownRow in
            let i = index[shownRow.key] ?? 0
            row(shownRow, section: section, previous: i > 0 ? items[i - 1] : nil, next: i + 1 < items.count ? items[i + 1] : nil, indent: indent)
        }
            .onMove { source, destination in
                var transaction = Transaction(animation: nil)
                transaction.disablesAnimations = true
                withTransaction(transaction) {
                    switch section {
                    case .sets:
                        drag.afterDrag {
                            withTransaction(transaction) { model.moveFolderRows(source, to: destination, shown: shownRows) }
                        }
                    case .folders:
                        model.moveLocationRows(source, to: destination, shown: shownRows)
                    default:
                        model.data.sidebar.move(source, to: destination, shown: shownRows.map(\.key), all: rows.map(\.key), in: list)
                    }
                }
            }
    }

    private func characterSetGroups(_ groups: [(id: String, title: String, rows: [SidebarRow])]) -> some View {
        let shownGroups = groups.filter { !shown($0.rows).isEmpty }
        func key(_ id: String) -> String { "charsetgroup.\(id)" }
        func move(_ dragged: String, onto target: String) {
            let keys = shownGroups.map { key($0.id) }
            guard let from = keys.firstIndex(of: key(dragged)), let to = keys.firstIndex(of: key(target)), from != to else { return }
            model.data.sidebar.move([from], to: from < to ? to + 1 : to, shown: keys, all: groups.map { key($0.id) },
                                    in: SidebarSection.characterSets.rawValue)
        }
        return ForEach(shownGroups, id: \.id) { group in
            DisclosureGroup(isExpanded: Binding(
                get: { model.isGroupExpanded(group.id) },
                set: { model.setGroupExpanded(group.id, $0) }
            )) {
                movableRows(group.rows, in: key(group.id), section: .characterSets, indent: 0)
            } label: {
                // In a selectable list only the chevron toggles a group: a tap, not a button, so the title doesn't dim while pressed. SidebarGroupLabel sets its colour, or the list greys it on its own while another window is in front.
                SidebarGroupLabel(title: group.title, key: key(group.id), fit: fit)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(.rect)
                    .onTapGesture {
                        withAnimation(.snappy) { model.setGroupExpanded(group.id, !model.isGroupExpanded(group.id)) }
                    }
                    .background {
                        if groupDropTarget == group.id {
                            RoundedRectangle(cornerRadius: 6).fill(.tint.opacity(0.2)).padding(.horizontal, -6)
                        }
                    }
                    .modifier(GroupDragSource { beginDrag(of: group.id) })
                    .modifier(GroupDrop(group: group.id, dragged: draggedGroup, target: $groupDropTarget) { dragged in
                        withAnimation(.snappy) { move(dragged, onto: group.id) }
                    })
                    .contextMenu {
                        if group.rows.contains(where: { model.isVisible($0.key) }) {
                            Button("Hide from Sidebar", systemImage: "eye.slash") { model.hideGroup(group.id) }
                        }
                    }
            }
        }
    }

    private func beginDrag(of group: String) -> GroupDrag {
        draggedGroup = group
        Task {
            while NSEvent.pressedMouseButtons & 1 != 0 { try? await Task.sleep(for: .milliseconds(100)) }
            try? await Task.sleep(for: .milliseconds(250))
            if draggedGroup == group {
                draggedGroup = nil
                groupDropTarget = nil
            }
        }
        return GroupDrag(group: group)
    }

    private func shown(_ rows: [SidebarRow], in section: SidebarSection? = nil) -> [SidebarRow] {
        if model.isEditingSidebar {
            return section == .folders ? rows.filter { $0.depth == 0 } : rows
        }
        let parents = section == .sets ? model.setParents() : [:]
        return rows.filter { model.isVisible($0.key) && model.hasVisibleAncestors($0, parents: parents) }
    }

    private func expansion(_ section: SidebarSection) -> Binding<Bool> {
        Binding(get: { model.isExpanded(section) }, set: { model.setExpanded(section, $0) })
    }

    // MARK: Headers

    private var header: some View {
        HStack {
            Text("Library")
            Spacer()
            Button(model.isEditingSidebar ? "Done" : "Edit") { model.isEditingSidebar.toggle() }
            .buttonStyle(StillButtonStyle())
            .font(.subheadline.weight(model.isEditingSidebar ? .semibold : .regular))
            .foregroundStyle(model.isEditingSidebar ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
            .help(model.isEditingSidebar ? "Finish editing the sidebar" : "Choose which items appear in the sidebar")
        }
        .padding(.trailing, 10)
        // Behind a header inside the list, so the outline view is among its superviews.
        .background(OutlineViewSetup(drag: drag, highlight: highlight, isPageOpen: { [model] in model.openFamilyID != nil }, isEditing: { [model] in model.isEditingSidebar }, reselect: { [model] in if model.openFamilyID != nil { model.openFamilyID = nil } else { model.scrollsToTop += 1 } }) { [model] in model.dragOutOfSidebar($0) })
    }

    @ViewBuilder
    private func sectionHeader(_ section: SidebarSection) -> some View {
        let header = SectionHeader(title: section.title, key: section.key, fit: fit, isExpanded: expansion(section),
                                   isDimmed: model.isEditingSidebar && !model.isVisible(section.key)) {
            if model.isEditingSidebar {
                checkbox(section.key, section.title)
            }
        } trailing: {
            if !model.isEditingSidebar { addButton(section) }
        }
        if section == .sets {
            header
                .background {
                    if highlight.foldersHeaderTargeted {
                        RoundedRectangle(cornerRadius: 6).fill(.tint.opacity(0.2)).padding(.horizontal, -6)
                    }
                }
        } else {
            header
        }
    }

    @ViewBuilder
    private func addButton(_ section: SidebarSection) -> some View {
        switch section {
        case .folders:
            plus(String(localized: "Add a location")) { model.presentAddFolderPanel() }
        case .sets:
            Menu {
                Button("New Folder", systemImage: "folder") { model.prompt(String(localized: "New Folder"), confirm: String(localized: "Create")) { model.addSet(named: $0) } }
                Button("New Smart Folder", systemImage: "gearshape") { model.ask { $0.editingSmartSet = SmartSet(name: "") } }
                Button("New App Folder", systemImage: "app.badge.checkmark") { model.newApplicationSet() }
            } label: {
                Label("New folder, smart folder or app folder", systemImage: "plus")
                    .labelStyle(.iconOnly)
            }
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .fixedSize()
            .help("New folder, smart folder or app folder")
        case .tags:
            plus(String(localized: "New Tag")) { model.newTag() }
        case .characterSets:
            plus(String(localized: "New Coverage Set")) { model.ask { $0.editingCharacterSet = CustomCharacterSet(name: "", characters: "") } }
        case .classifications:
            plus(String(localized: "New Classification")) { model.newClassification() }
        case .foundries:
            EmptyView()
        }
    }

    private func plus(_ help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(help, systemImage: "plus")
                .labelStyle(.iconOnly)
        }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help(help)
    }

    private func checkbox(_ key: String, _ title: String) -> some View {
        Toggle(title, isOn: Binding(get: { model.isVisible(key) }, set: { model.setVisible(key, $0) }))
            .toggleStyle(.checkbox)
            .labelsHidden()
    }

    // MARK: Rows

    // The list indents every row as far as a disclosure chevron only while a row with a chevron, a coverage group, is in it, not inside a closed section.
    private static let systemArrow = (NSOutlineView().makeView(withIdentifier: NSOutlineView.disclosureButtonIdentifier, owner: nil) as? NSButton)?.image

    private var disclosureArrow: Image {
        if let arrow = Self.systemArrow { Image(nsImage: arrow).renderingMode(.template) } else { Image(systemName: "chevron.right") }
    }

    private func chevronRoom(_ coverageGroups: [(id: String, title: String, rows: [SidebarRow])], editing: Bool) -> CGFloat {
        let coverage = SidebarSection.characterSets
        let hasGroup = (editing || model.isVisible(coverage.key)) && model.isExpanded(coverage)
            && coverageGroups.contains { !shown($0.rows).isEmpty }
        return hasGroup ? 14 : 0
    }

    @ViewBuilder
    private func row(_ row: SidebarRow, section: SidebarSection?, previous: SidebarItem?, next: SidebarItem?, indent: CGFloat) -> some View {
        let hidden = !model.isVisible(row.key) || (section.map { !model.isVisible($0.key) } ?? false)
        let content = HStack(spacing: 4) {
            if model.isEditingSidebar { checkbox(row.key, row.title).disabled(!row.canHide) }
            SidebarLabel(row: row, highlight: highlight, fit: fit)
        }
        .overlay(alignment: .leading) {
            if row.hasChildren, !model.isEditingSidebar {
                disclosureArrow
                    .foregroundStyle(highlight.dropTarget == row.item ? AnyShapeStyle(.white) : AnyShapeStyle(.secondary))
                    .rotationEffect(.degrees(row.isExpanded ? 90 : 0))
                    .transaction { $0.animation = nil }
                    .frame(width: 16, height: 22)
                    .background(SidebarChevronHitTarget { model.toggleExpanded(for: row) })
                    .offset(x: -14)
            }
        }
        .padding(.leading, CGFloat(row.depth) * 14)
        .opacity(model.isEditingSidebar && hidden ? 0.45 : 1)
        .padding(.leading, -indent)
        .listRowBackground(SidebarRowBackground(item: row.item, previous: previous, next: next, highlight: highlight))
        .tag(row.item)
        .moveDisabled(!row.canMove)
        .contextMenu { SidebarRowMenu(row: row, model: model, highlight: highlight) }
        // Asked for as the list starts dragging the row, which tells which rows a drag has.
        .itemProvider { drag.provider(for: row) }
        // Only rows that take families, files or child folders are drop targets: being one makes a row much slower to appear.
        if case .set(let setID) = row.item {
            content
                .background {
                    FontDropTarget(isOver: { isOver in
                        setDropTarget(isOver, for: row)
                    }, files: .init(isOver: { isOver in
                        setDropTarget(isOver, for: row)
                    }) { urls in
                        clearDropTarget(for: row)
                        model.dropFiles(urls, into: setID)
                    }) { drags in
                        clearDropTarget(for: row)
                        model.handleDrop(drags, on: row.item)
                    }
                }
        } else if model.takesFamilies(row.item) {
            content
                .background(FontDropTarget(isOver: { isOver in
                    setDropTarget(isOver, for: row)
                }, files: .init(isOver: { if highlight.filesOver != $0 { highlight.filesOver = $0 } }) { urls in
                    highlight.filesOver = false
                    model.openOnSidebar(urls)
                }) { drags in
                    clearDropTarget(for: row)
                    model.handleDrop(drags, on: row.item)
                })
        } else {
            content
        }
    }

    private func setDropTarget(_ isOver: Bool, for row: SidebarRow) {
        if isOver {
            if highlight.dropTarget != row.item { highlight.dropTarget = row.item }
            if row.hasChildren && !row.isExpanded {
                highlight.scheduleSpringLoad(for: row.item) { model.toggleExpanded(for: row) }
            }
        } else if highlight.dropTarget == row.item {
            highlight.dropTarget = nil
            highlight.cancelSpringLoad()
        }
    }

    private func clearDropTarget(for row: SidebarRow) {
        if highlight.dropTarget == row.item { highlight.dropTarget = nil }
        highlight.cancelSpringLoad()
    }
}

private struct SidebarRowMenu: View {
    let row: SidebarRow
    let model: AppModel
    let highlight: SidebarHighlight

    private enum Group: CaseIterable {
        case search, activation, edit, files, hide, destructive
    }

    var body: some View {
        let rows = model.menuTargets(of: row, selected: highlight.selected)
        if rows.count > 1 {
            Text(countTitle(rows.count))
        }
        let shown = Set(Group.allCases.filter { has($0, rows) })
        if shown.contains(.search) {
            items(.search, rows)
        }
        if shown.contains(.activation) {
            if Self.follows(.activation, shown) { Divider() }
            items(.activation, rows)
        }
        if shown.contains(.edit) {
            if Self.follows(.edit, shown) { Divider() }
            items(.edit, rows)
        }
        if shown.contains(.files) {
            if Self.follows(.files, shown) { Divider() }
            items(.files, rows)
        }
        if shown.contains(.hide) {
            if Self.follows(.hide, shown) { Divider() }
            items(.hide, rows)
        }
        if shown.contains(.destructive) {
            if Self.follows(.destructive, shown) { Divider() }
            items(.destructive, rows)
        }
    }

    private static func follows(_ group: Group, _ shown: Set<Group>) -> Bool {
        Group.allCases.prefix { $0 != group }.contains(where: shown.contains)
    }

    private func has(_ group: Group, _ rows: [SidebarRow]) -> Bool {
        switch group {
        case .search:
            return model.isRulesPanelShown && model.openFamilyID == nil && rows.count == 1 && !model.selectedItems.contains(row.item) && model.data.smartRule(for: row.item, isExcluded: false) != nil
        case .activation:
            switch row.item {
            case .temporary: return rows.count == 1 && (model.library.hasFacesOnUntilQuit || !model.lastSessionFamilies.isEmpty)
            case .folder, .subfolder: return !ownLocations(rows).isEmpty || isAdobeFontsLocation(rows)
            case .set, .smartSet: return true
            default: return false
            }
        case .edit:
            switch row.item {
            case .folder, .subfolder: return rows.count == 1 && !rows.compactMap(\.folderID).isEmpty
            case .set, .smartSet: return rows.count == 1 || canMoveFolders(rows)
            case .tag: return true
            case .foundry, .classification: return rows.count == 1
            case .characterSet: return rows.count == 1 && !customSets(rows).isEmpty
            default: return false
            }
        case .files:
            return rows.contains { model.canExport($0.item) } || !revealed(rows).isEmpty
        case .hide:
            return rows.contains { $0.canHide && model.isVisible($0.key) }
        case .destructive:
            switch row.item {
            case .folder, .subfolder: return !removableLocations(rows).isEmpty
            case .set, .smartSet, .tag: return true
            case .classification: return !ownClassifications(rows).isEmpty
            case .characterSet: return !customSets(rows).isEmpty
            default: return false
            }
        }
    }

    @ViewBuilder
    private func items(_ group: Group, _ rows: [SidebarRow]) -> some View {
        switch group {
        case .search:
            Button("Add “\(row.title)” to Search", systemImage: "line.3.horizontal.decrease") { model.addSearchPlace(row.item, isExcluded: false) }
            Button("Remove “\(row.title)” from Search", systemImage: "minus.circle") { model.addSearchPlace(row.item, isExcluded: true) }
        case .activation:
            activationItems(rows)
        case .edit:
            editItems(rows)
        case .files:
            let shown = revealed(rows)
            if !shown.isEmpty {
                Button("Reveal in Finder", systemImage: "finder") {
                    NSWorkspace.shared.activateFileViewerSelecting(shown.flatMap(model.finderURLs(of:)))
                }
            }
            let exported = rows.filter { model.canExport($0.item) }
            if !exported.isEmpty {
                Button("Export Fonts", systemImage: "square.and.arrow.up") { model.exportFonts(in: exported) }
            }
        case .hide:
            Button("Hide from Sidebar", systemImage: "eye.slash") { model.hide(rows.filter { $0.canHide && model.isVisible($0.key) }.map(\.key)) }
        case .destructive:
            destructiveItems(rows)
        }
    }

    @ViewBuilder
    private func activationItems(_ rows: [SidebarRow]) -> some View {
        switch row.item {
        case .temporary:
            let last = model.lastSessionFamilies.count
            if last > 0 {
                Button("Activate Last Session (\(last.plain))", systemImage: "clock") { model.activateLastSession() }
            }
            if model.library.hasFacesOnUntilQuit {
                Button("Activate Permanently", systemImage: "checkmark.seal") { model.activateFonts(in: rows) }
                Button("Deactivate", systemImage: "xmark.seal") { model.deactivateFonts(in: [row.item]) }
            }
        case .folder, .subfolder:
            let own = ownLocations(rows)
            if !own.isEmpty {
                activateButtons(own)
                Button("Deactivate", systemImage: "xmark.seal") { model.deactivateFonts(in: own.map(\.item)) }
                if rows.count == 1, case .folder(let id) = own[0].item {
                    Button(model.linkedApps(of: id).isEmpty ? "Activate with Apps" : "Edit Linked Apps", systemImage: "app.badge.checkmark") { model.ask { $0.editingApps = id } }
                    if model.data.folders.first(where: { $0.id == id })?.appName == nil, model.data.fontLibraryLocation?.id != id {
                        if model.importsIntoLibrary || model.canKeepLibraryCurrent(id) { Divider() }
                        if model.importsIntoLibrary {
                            let isBusy = model.syncBusy || model.isWorking || !model.syncReady || !model.canCopyLocation
                            Button("Copy to Cicero’s Library", systemImage: "doc.on.doc") { model.requestLocationCopy(id) }
                                .disabled(isBusy)
                            Button("Move to Cicero’s Library", systemImage: "folder") { model.requestLocationCopy(id, moving: true) }
                                .disabled(isBusy)
                        }
                        if model.canKeepLibraryCurrent(id) {
                            Toggle("Keep Library Up to Date", systemImage: "arrow.triangle.2.circlepath",
                                   isOn: Binding { model.keepsLibraryCurrent(id) } set: { model.setKeepsLibraryCurrent(id, $0) })
                        }
                    }
                }
            }
            if isAdobeFontsLocation(rows) {
                Button("Manage in Creative Cloud", systemImage: "arrow.up.forward.app") { CreativeCloud.open() }
            }
        case .set, .smartSet:
            let single = singleFolder(rows)
            activateButtons(rows)
            Button("Deactivate", systemImage: "xmark.seal") { model.deactivateFonts(in: rows.map(\.item)) }
            if let single, !single.apps.isEmpty || model.data.canLinkApps(toSet: single.id) {
                Button(single.apps.isEmpty ? "Activate with Apps" : "Edit Linked Apps", systemImage: "app.badge.checkmark") { model.ask { $0.editingApps = single.id } }
            }
        default:
            EmptyView()
        }
    }

    @ViewBuilder
    private func activateButtons(_ rows: [SidebarRow]) -> some View {
        if model.data.activatesTemporarily {
            Button("Activate", systemImage: "clock") { model.activateFontsTemporarily(in: rows.map(\.item)) }
            Button("Activate Permanently", systemImage: "checkmark.seal") { model.activateFonts(in: rows) }
        } else {
            Button("Activate", systemImage: "checkmark.seal") { model.activateFonts(in: rows) }
            Button("Activate Temporarily", systemImage: "clock") { model.activateFontsTemporarily(in: rows.map(\.item)) }
        }
    }

    @ViewBuilder
    private func editItems(_ rows: [SidebarRow]) -> some View {
        switch row.item {
        case .folder, .subfolder:
            if let id = rows.compactMap(\.folderID).first {
                Button("Rename", systemImage: "pencil") { highlight.renaming = .folder(id) }
            }
        case .set, .smartSet:
            if rows.count == 1 {
                if let single = singleFolder(rows) {
                    Button("Rename", systemImage: "pencil") { highlight.renaming = .set(single.id) }
                    if model.data.canHoldFolders(single.id) {
                        Button("New Subfolder", systemImage: "folder.badge.plus") {
                            model.prompt(String(localized: "New Folder"), confirm: String(localized: "Create")) { model.addSet(named: $0, parentID: single.id) }
                        }
                    }
                } else if case .smartSet(let id) = row.item, let smartSet = model.data.smartSets.first(where: { $0.id == id }) {
                    Button("Edit Smart Folder", systemImage: "slider.horizontal.3") { model.ask { $0.editingSmartSet = smartSet } }
                }
            }
            moveToMenu(rows)
        case .tag:
            let names = rows.compactMap(\.tagName)
            if names.count == 1, let name = names.first {
                Button("Rename", systemImage: "pencil") { highlight.renaming = .tag(name) }
            }
            colorMenu(names)
        case .foundry(let name):
            Button("Rename", systemImage: "pencil") {
                model.prompt(String(localized: "Rename Foundry"), text: name, confirm: String(localized: "Rename")) { model.renameFoundry(name, to: $0) }
            }
        case .classification(let name):
            Button("Rename", systemImage: "pencil") {
                let shown = Classification.localizedName(name)
                model.prompt(String(localized: "Rename Classification"), text: shown, confirm: String(localized: "Rename")) { new in
                    if new.trimmingCharacters(in: .whitespacesAndNewlines) != shown { model.renameClassification(name, to: new) }
                }
            }
        case .characterSet:
            if let set = customSets(rows).first {
                Button("Edit Coverage Set", systemImage: "pencil") { model.ask { $0.editingCharacterSet = set } }
            }
        default:
            EmptyView()
        }
    }

    @ViewBuilder
    private func destructiveItems(_ rows: [SidebarRow]) -> some View {
        switch row.item {
        case .folder, .subfolder:
            let removable = removableLocations(rows)
            Button(Self.title(count: removable.count, of: rows.count, one: String(localized: "Remove Location"), many: String(localized: "Remove Locations"),
                              someOne: String(localized: "Remove 1 Location"), someMany: String(localized: "Remove \(removable.count.plain) Locations")), systemImage: "folder.badge.minus") {
                model.removeFolders(Set(removable))
            }
        case .set, .smartSet:
            let sets = Set(rows.compactMap(\.setID))
            let smartSets = Set(rows.compactMap(\.smartSetID))
            let title = sets.isEmpty
                ? rows.count == 1 ? String(localized: "Delete Smart Folder") : String(localized: "Delete Smart Folders")
                : rows.count == 1 ? String(localized: "Delete Folder") : String(localized: "Delete Folders")
            Button(title, systemImage: "trash") {
                model.deleteFolders(sets, smart: smartSets)
            }
        case .tag:
            let names = rows.compactMap(\.tagName)
            Button(names.count == 1 ? "Delete Tag" : "Delete Tags", systemImage: "trash") { model.deleteTags(Set(names)) }
        case .classification:
            let own = ownClassifications(rows)
            Button(Self.title(count: own.count, of: rows.count, one: String(localized: "Delete Classification"), many: String(localized: "Delete Classifications"),
                              someOne: String(localized: "Delete 1 Classification"), someMany: String(localized: "Delete \(own.count.plain) Classifications")), systemImage: "trash") {
                model.deleteClassifications(Set(own))
            }
        case .characterSet:
            let custom = customSets(rows)
            Button(Self.title(count: custom.count, of: rows.count, one: String(localized: "Delete Coverage Set"), many: String(localized: "Delete Coverage Sets"),
                              someOne: String(localized: "Delete 1 Coverage Set"), someMany: String(localized: "Delete \(custom.count.plain) Coverage Sets")), systemImage: "trash") {
                model.ask { $0.deletingCharacterSets = custom }
            }
        default:
            EmptyView()
        }
    }

    private static func title(count: Int, of total: Int, one: String, many: String, someOne: String, someMany: String) -> String {
        count < total ? count == 1 ? someOne : someMany : count == 1 ? one : many
    }

    private func ownLocations(_ rows: [SidebarRow]) -> [SidebarRow] {
        rows.filter { if case .folder(let id) = $0.item { model.data.folders.contains { $0.id == id } } else { false } }
    }

    private func isAdobeFontsLocation(_ rows: [SidebarRow]) -> Bool {
        rows.count == 1 && rows.compactMap(\.folderID).first == WatchedFolder.adobeFontsID
    }

    private func removableLocations(_ rows: [SidebarRow]) -> [UUID] {
        rows.compactMap(\.folderID).filter(model.isRemovableFolder)
    }

    private func revealed(_ rows: [SidebarRow]) -> [SidebarItem] {
        switch row.item {
        case .folder, .subfolder:
            if rows.count == 1, let id = rows.compactMap(\.folderID).first {
                switch id {
                case WatchedFolder.adobeFontsID: return []
                case WatchedFolder.adobeAppsID, WatchedFolder.addedFilesID: return [.folder(id)]
                default: return model.folder(id) != nil ? [.folder(id)] : []
                }
            }
            return rows.map(\.item).filter { $0 != .folder(WatchedFolder.adobeFontsID) }
        default:
            return []
        }
    }

    private func singleFolder(_ rows: [SidebarRow]) -> FontSet? {
        guard rows.count == 1, case .set(let id) = row.item else { return nil }
        return model.data.sets.first { $0.id == id }
    }

    private func folderDestinations(_ rows: [SidebarRow]) -> [(id: UUID, path: String)] {
        let folders = model.allRows(for: .sets).compactMap { if case .set(let id) = $0.item { id } else { nil } }
        return model.data.folderDestinations(for: rows.map(\.item), among: folders)
    }

    private func canMoveFolders(_ rows: [SidebarRow]) -> Bool {
        rows.contains { $0.depth > 0 } || !folderDestinations(rows).isEmpty
    }

    @ViewBuilder
    private func moveToMenu(_ rows: [SidebarRow]) -> some View {
        let items = rows.map(\.item)
        let destinations = folderDestinations(rows)
        let hasNested = rows.contains { $0.depth > 0 }
        if hasNested || !destinations.isEmpty {
            Menu("Move To", systemImage: "folder") {
                if hasNested {
                    Button("Top Level") { model.moveFolderItems(items, to: nil) }
                    if !destinations.isEmpty { Divider() }
                }
                ForEach(destinations, id: \.id) { dest in
                    Button(dest.path) { model.moveFolderItems(items, to: dest.id) }
                }
            }
        }
    }

    private func ownClassifications(_ rows: [SidebarRow]) -> [String] {
        rows.compactMap { if case .classification(let name) = $0.item { name } else { nil } }.filter(model.isUserClassification)
    }

    private func customSets(_ rows: [SidebarRow]) -> [CustomCharacterSet] {
        let ids = Set(rows.compactMap { if case .characterSet(let id) = $0.item { id } else { nil } })
        return model.data.customCharacterSets.filter { ids.contains($0.setID) }
    }

    private func countTitle(_ count: Int) -> String {
        switch row.item {
        case .folder, .subfolder: String(localized: "\(count.plain) Locations")
        case .set, .smartSet: String(localized: "\(count.plain) Folders")
        case .tag: String(localized: "\(count.plain) Tags")
        case .foundry: String(localized: "\(count.plain) Foundries")
        case .classification: String(localized: "\(count.plain) Classifications")
        case .characterSet: String(localized: "\(count.plain) Coverage Sets")
        case .all, .active, .inactive, .temporary, .system, .recent, .problems: String(localized: "\(count.plain) Items")
        }
    }

    private func colorMenu(_ names: [String]) -> some View {
        Menu {
            Toggle("None", isOn: Binding(
                get: { names.allSatisfy { model.data.tagColors[$0] == nil } },
                set: { if $0 { model.setColor(nil, forTags: names) } }
            ))
            Divider()
            ForEach(TagColor.allCases, id: \.self) { color in
                Toggle(isOn: Binding(
                    get: { names.allSatisfy { model.data.tagColors[$0] == color } },
                    set: { if $0 { model.setColor(color, forTags: names) } }
                )) {
                    Label { Text(color.title) } icon: { Image(nsImage: color.menuImage) }
                        .labelStyle(.titleAndIcon)
                }
            }
        } label: {
            Label("Color", systemImage: "paintpalette")
        }
    }
}

private struct EditSidebarButton: View {
    let model: AppModel

    var body: some View {
        Button(model.isEditingSidebar ? "Done Editing Sidebar" : "Edit Sidebar",
               systemImage: model.isEditingSidebar ? "checkmark" : "sidebar.left") { model.isEditingSidebar.toggle() }
    }
}

private struct SectionHeader<Leading: View, Trailing: View>: View {
    let title: String
    let key: String
    let fit: SidebarFit
    @Binding var isExpanded: Bool
    let isDimmed: Bool
    @ViewBuilder let leading: Leading
    @ViewBuilder let trailing: Trailing
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 6) {
            leading
            Text(title)
                .sidebarTitle(title, key: key, fit: fit)
                .opacity(isDimmed ? 0.45 : 1)
            Image(systemName: "chevron.right")
                .foregroundStyle(.secondary)
                .rotationEffect(.degrees(isExpanded ? 90 : 0))
                .transaction { $0.animation = nil }
                .frame(width: 14)
                .padding(.trailing, 4)
                .opacity(isHovered ? 1 : 0)
            trailing
        }
        .padding(.trailing, 10)
        .contentShape(.rect)
        .onPointer { isHovered = $0 }
        .onTapGesture(perform: toggle)
    }

    private func toggle() {
        withAnimation(.snappy) { isExpanded.toggle() }
    }
}

@Observable
final class SidebarHighlight {
    var selected: Set<SidebarItem> = []
    var dropTarget: SidebarItem?
    var filesOver = false
    var foldersHeaderTargeted = false
    var renaming: SidebarItem?
    @ObservationIgnored private var springTarget: SidebarItem?
    @ObservationIgnored private var springTask: Task<Void, Never>?

    func scheduleSpringLoad(for item: SidebarItem, expand: @escaping () -> Void) {
        guard springTarget != item else { return }
        springTarget = item
        springTask?.cancel()
        springTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(650))
            guard !Task.isCancelled, self?.springTarget == item else { return }
            self?.springTarget = nil
            expand()
        }
    }

    func cancelSpringLoad() {
        springTarget = nil
        springTask?.cancel()
        springTask = nil
    }
}

private struct OrganizeRow: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Button { model.ask { $0.showsGuessingQuestion = true } } label: {
            Label { Text("Classify Fonts").fontWeight(.semibold).foregroundStyle(Color.solar) } icon: {
                Image(systemName: "character.magnify").foregroundStyle(Color.solar)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .selectionDisabled()
        .help("Let Cicero classify fonts without a classification")
    }
}

private struct SidebarLabel: View {
    @Environment(\.appearsActive) private var appearsActive
    let row: SidebarRow
    let highlight: SidebarHighlight
    let fit: SidebarFit

    var body: some View {
        let style: AnyShapeStyle = highlight.dropTarget == row.item ? AnyShapeStyle(.white)
            : highlight.selected.contains(row.item) ? AnyShapeStyle((row.color?.color ?? .accentColor).opacity(appearsActive ? 1 : 0.45))
            : appearsActive ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary)
        // On the symbol too: a sidebar styles symbols itself. A tag's dot keeps its own colour.
        Label {
            if highlight.renaming == row.item {
                SidebarRenameField(row: row, highlight: highlight)
            } else {
                Text(row.title).lineLimit(1).foregroundStyle(style).sidebarTitle(row.title, key: row.key, fit: fit)
            }
        } icon: { SidebarIcon(row: row).foregroundStyle(style).opacity(row.color != nil && !appearsActive ? 0.45 : 1) }
    }
}

private struct SidebarGroupLabel: View {
    @Environment(\.appearsActive) private var appearsActive
    let title: String
    let key: String
    let fit: SidebarFit

    var body: some View {
        let style: AnyShapeStyle = appearsActive ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary)
        // On the symbol too: a sidebar styles symbols itself.
        Label {
            Text(title).lineLimit(1).foregroundStyle(style).sidebarTitle(title, key: key, fit: fit)
        } icon: {
            Image(systemName: "character.book.closed").foregroundStyle(style)
        }
    }
}

private struct SidebarRenameField: View {
    @Environment(AppModel.self) private var model
    let row: SidebarRow
    let highlight: SidebarHighlight
    @State private var name: String
    @State private var editor = UUID()

    init(row: SidebarRow, highlight: SidebarHighlight) {
        self.row = row
        self.highlight = highlight
        _name = State(initialValue: row.title)
    }

    var body: some View {
        RenameTextField(text: $name, onBegin: { model.syncEditors.insert(editor) },
                        onEnd: { model.syncEditors.remove(editor) }, onCommit: commit, onCancel: {
                            if highlight.renaming == row.item { highlight.renaming = nil }
                        })
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func commit() {
        guard highlight.renaming == row.item else { return }
        highlight.renaming = nil
        guard name != row.title else { return }
        switch row.item {
        case .set(let id): model.renameSet(id, to: name)
        case .folder(let id): model.renameFolder(id, to: name)
        case .tag(let old): model.renameTag(old, to: name)
        default: break
        }
    }
}

private struct RenameTextField: NSViewRepresentable {
    @Binding var text: String
    let onBegin: () -> Void
    let onEnd: () -> Void
    let onCommit: () -> Void
    let onCancel: () -> Void

    func makeNSView(context: Context) -> FittingTextField {
        let field = FittingTextField(string: text)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .exterior
        field.font = .systemFont(ofSize: NSFont.systemFontSize)
        field.lineBreakMode = .byClipping
        field.cell?.isScrollable = true
        field.delegate = context.coordinator
        return field
    }

    func updateNSView(_ field: FittingTextField, context: Context) {
        context.coordinator.parent = self
        if field.currentEditor() == nil, field.stringValue != text { field.stringValue = text }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView field: FittingTextField, context: Context) -> CGSize? {
        let size = field.fittingSize(for: text)
        return CGSize(width: min(size.width, proposal.width ?? size.width), height: size.height)
    }

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    static func dismantleNSView(_ field: FittingTextField, coordinator: Coordinator) {
        coordinator.end()
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: RenameTextField
        var editing = false

        func controlTextDidBeginEditing(_ note: Notification) {
            editing = true
            parent.onBegin()
        }

        func end() {
            guard editing else { return }
            editing = false
            parent.onEnd()
        }

        init(parent: RenameTextField) { self.parent = parent }

        func controlTextDidChange(_ note: Notification) {
            guard let field = note.object as? NSTextField else { return }
            parent.text = field.stringValue
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            if selector == #selector(NSResponder.cancelOperation(_:)) {
                end()
                parent.onCancel()
                return true
            }
            return false
        }

        func controlTextDidEndEditing(_ note: Notification) {
            end()
            parent.onCommit()
        }
    }
}

private final class FittingTextField: NSTextField {
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = self.window else { return }
            window.makeFirstResponder(self)
        }
    }

    func fittingSize(for text: String) -> CGSize {
        let measure = NSTextFieldCell(textCell: text.isEmpty ? " " : text)
        measure.font = font
        let size = measure.cellSize
        return CGSize(width: ceil(size.width) + 6, height: ceil(size.height))
    }
}

private extension SidebarItem {
    var isLibrary: Bool {
        switch self {
        case .all, .active, .inactive, .temporary, .recent, .system, .problems: true
        default: false
        }
    }

    var isRenamable: Bool {
        switch self {
        case .set, .tag, .folder: true
        default: false
        }
    }
}

private struct SidebarRowBackground: View {
    let item: SidebarItem
    let previous: SidebarItem?
    let next: SidebarItem?
    let highlight: SidebarHighlight

    var body: some View {
        let isTarget = highlight.dropTarget == item
        let isSelected = highlight.selected.contains(item)
        if isTarget {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.accentColor)
                .padding(.horizontal, 10)
        } else if isSelected {
            let joinsAbove = joins(previous)
            let joinsBelow = joins(next)
            UnevenRoundedRectangle(topLeadingRadius: joinsAbove ? 0 : 8, bottomLeadingRadius: joinsBelow ? 0 : 8,
                                   bottomTrailingRadius: joinsBelow ? 0 : 8, topTrailingRadius: joinsAbove ? 0 : 8,
                                   style: .continuous)
                // Not .quaternary, which turns white on a selected row once a text field inside the sidebar takes focus.
                .fill(Color.sidebarSelection)
                .overlay(alignment: .top) {
                    if joinsAbove {
                        Rectangle().fill(Color.selectionSeparator).frame(height: 1).padding(.horizontal, 10)
                    }
                }
                .padding(.horizontal, 10)
        }
    }

    private func joins(_ neighbour: SidebarItem?) -> Bool {
        guard let neighbour else { return false }
        return highlight.selected.contains(neighbour) && highlight.dropTarget != neighbour
    }
}

struct SidebarIcon: View {
    let row: SidebarRow

    var body: some View {
        if let color = row.color {
            // A picture, not a symbol in the colour, which the list darkens on the accent colour behind a row families are over.
            Image(nsImage: color.menuImage)
        } else {
            Image(systemName: row.icon)
        }
    }
}

private nonisolated struct GroupDrag: Codable, Transferable {
    var group: String

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .ciceroSidebarGroup)
    }
}

private extension UTType {
    nonisolated static let ciceroSidebarGroup = UTType(exportedAs: "com.maximilianinzinger.cicero.sidebar-group")
}

private extension NSView {
    func containsSidebarPoint(_ point: NSPoint) -> Bool {
        guard let clip = enclosingScrollView?.contentView else { return true }
        let insets = clip.contentInsets
        let visible = NSRect(
            x: clip.bounds.minX + insets.left,
            y: clip.bounds.minY + (clip.isFlipped ? insets.top : insets.bottom),
            width: max(0, clip.bounds.width - insets.left - insets.right),
            height: max(0, clip.bounds.height - insets.top - insets.bottom)
        )
        return visible.contains(clip.convert(point, from: nil))
    }
}

private struct SidebarChevronHitTarget: NSViewRepresentable {
    var toggle: () -> Void

    func makeNSView(context: Context) -> HitView {
        let view = HitView()
        view.toggle = toggle
        return view
    }

    func updateNSView(_ view: HitView, context: Context) {
        view.toggle = toggle
    }

    final class HitView: NSView {
        var toggle: () -> Void = {}
        private static let targets = NSHashTable<HitView>.weakObjects()
        private static var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil {
                Self.targets.add(self)
                Self.installMonitor()
            } else {
                Self.targets.remove(self)
            }
        }

        // The chevron is drawn outside the cell view's leading edge, so AppKit's cell hitTest rejects clicks on it.
        private static func installMonitor() {
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { event in
                guard let window = event.window, window.attachedSheet == nil else { return event }
                for view in targets.allObjects {
                    guard view.window === window, !view.isHiddenOrHasHiddenAncestor else { continue }
                    guard view.containsSidebarPoint(event.locationInWindow) else { continue }
                    if view.bounds.contains(view.convert(event.locationInWindow, from: nil)) {
                        view.toggle()
                        return nil
                    }
                }
                return event
            }
        }
    }
}

private struct GroupDragSource: ViewModifier {
    let payload: @MainActor () -> GroupDrag

    func body(content: Content) -> some View {
        if #available(macOS 26, *) {
            content.draggable(payload())
        } else {
            let make = payload
            // On macOS 15 a title dragged with `draggable` never leaves the list.
            content.onDrag {
                let provider = NSItemProvider()
                provider.register(MainActor.assumeIsolated { make() })
                return provider
            }
        }
    }
}

private struct GroupDrop: ViewModifier {
    let group: String
    let dragged: String?
    @Binding var target: String?
    let move: (String) -> Void

    func body(content: Content) -> some View {
        if #available(macOS 26, *) {
            content
                .dragConfiguration(DragConfiguration(operationsWithinApp: .init(allowCopy: false, allowMove: true),
                                                     operationsOutsideApp: .init(allowCopy: false)))
                .dropDestination(for: GroupDrag.self) { drags, _ in
                    guard let dragged = drags.first?.group, dragged != group else { return }
                    move(dragged)
                }
                .dropConfiguration { _ in DropConfiguration(operation: dragged == group ? .forbidden : .move) }
                .onDropSessionUpdated { session in
                    switch session.phase {
                    case .entering, .active:
                        if dragged != group { target = group }
                    default:
                        if target == group { target = nil }
                    }
                }
        } else {
            content.onDrop(of: [.ciceroSidebarGroup], delegate: Delegate(group: group, dragged: dragged, target: $target, move: move))
        }
    }

    private struct Delegate: DropDelegate {
        let group: String
        let dragged: String?
        @Binding var target: String?
        let move: (String) -> Void

        func dropUpdated(info: DropInfo) -> DropProposal? {
            DropProposal(operation: dragged == group ? .forbidden : .move)
        }

        func dropEntered(info: DropInfo) {
            if dragged != group { target = group }
        }

        func dropExited(info: DropInfo) {
            if target == group { target = nil }
        }

        func performDrop(info: DropInfo) -> Bool {
            if target == group { target = nil }
            guard let dragged, dragged != group else { return false }
            move(dragged)
            return true
        }
    }
}

private struct OutlineViewSetup: NSViewRepresentable {
    let drag: SidebarDrag
    let highlight: SidebarHighlight
    let isPageOpen: () -> Bool
    let isEditing: () -> Bool
    let reselect: () -> Void
    let hide: ([SidebarRow]) -> Void

    func makeNSView(context: Context) -> NSView {
        drag.hide = hide
        return Marker(drag: drag, highlight: highlight, isPageOpen: isPageOpen, isEditing: isEditing, reselect: reselect)
    }

    func updateNSView(_ nsView: NSView, context: Context) { drag.hide = hide }

    private final class Marker: NSView {
        let drag: SidebarDrag
        let highlight: SidebarHighlight
        let isPageOpen: () -> Bool
        let isEditing: () -> Bool
        let reselect: () -> Void

        init(drag: SidebarDrag, highlight: SidebarHighlight, isPageOpen: @escaping () -> Bool, isEditing: @escaping () -> Bool, reselect: @escaping () -> Void) {
            self.drag = drag
            self.highlight = highlight
            self.isPageOpen = isPageOpen
            self.isEditing = isEditing
            self.reselect = reselect
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil else { return }
            var view = superview
            while let current = view, !(current is NSOutlineView) { view = current.superview }
            guard let outline = view as? NSOutlineView else { return }
            // Only when it isn't yet: setting it reloads the list and selects its row again, which SwiftUI's split view takes for a new choice, closing the open font page.
            if outline.selectionHighlightStyle != .none { outline.selectionHighlightStyle = .none }
            outline.refusesFirstResponder = true
            // Without the answers, a row dragged out of the list stops Cicero.
            if SidebarDataSource.answer(for: outline, drag: drag), !drag.hasOtherFeedback { outline.draggingDestinationFeedbackStyle = .gap }
            // A click on the row already selected doesn't reach the list's selection at all.
            let click = (outline.gestureRecognizers.first { $0 is ReselectClick } as? ReselectClick) ?? {
                let created = ReselectClick()
                created.delaysPrimaryMouseButtonEvents = false
                outline.addGestureRecognizer(created)
                return created
            }()
            click.onReselect = reselect
            click.drag = drag
            click.isReselectable = { [highlight, isPageOpen, isEditing] in
                !isEditing() && highlight.renaming == nil && highlight.selected.count == 1 && (isPageOpen() || highlight.selected.allSatisfy(\.isLibrary))
            }
            click.waitsForDoubleClick = { [highlight] in
                highlight.selected.count == 1 && highlight.selected.first?.isRenamable == true
            }
            SidebarDoubleClick.install(on: outline, highlight: highlight, isEditing: isEditing, onSecondClick: { [weak click] in click?.cancelPending() })
            SidebarDrag.prepare(in: outline)
        }
    }
}

private final class SidebarDoubleClick {
    private static let key = UnsafeMutableRawPointer.allocate(byteCount: 1, alignment: 1)
    private weak var outline: NSOutlineView?
    private nonisolated(unsafe) var monitor: Any?
    var highlight: SidebarHighlight?
    var isEditing: () -> Bool = { false }
    var onSecondClick: () -> Void = {}

    static func install(on outline: NSOutlineView, highlight: SidebarHighlight, isEditing: @escaping () -> Bool, onSecondClick: @escaping () -> Void) {
        let handler = (objc_getAssociatedObject(outline, key) as? SidebarDoubleClick) ?? {
            let created = SidebarDoubleClick(outline: outline)
            objc_setAssociatedObject(outline, key, created, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
            return created
        }()
        handler.highlight = highlight
        handler.isEditing = isEditing
        handler.onSecondClick = onSecondClick
    }

    private init(outline: NSOutlineView) {
        self.outline = outline
        // Local monitor instead of NSClickGestureRecognizer: NSOutlineView keeps mouseUp in its tracking loop, and trackpads follow mouseUp with pressure events.
        monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            self?.handle(event)
            return event
        }
    }

    deinit {
        if let monitor { NSEvent.removeMonitor(monitor) }
    }

    private func handle(_ event: NSEvent) {
        guard event.clickCount >= 2, let outline, let window = outline.window, event.window === window,
              outline.containsSidebarPoint(event.locationInWindow) else { return }
        onSecondClick()
        guard event.clickCount == 2, !isEditing(), window.isKeyWindow,
              event.modifierFlags.isDisjoint(with: [.command, .shift, .control, .option]) else { return }
        let point = outline.convert(event.locationInWindow, from: nil)
        guard outline.visibleRect.contains(point) else { return }
        if let superview = outline.superview,
           let hit = outline.hitTest(superview.convert(event.locationInWindow, from: nil)),
           hit is NSButton || hit is NSTextView {
            return
        }
        let row = outline.row(at: point)
        guard row >= 0, let item = outline.item(atRow: row),
              outline.delegate?.outlineView?(outline, isGroupItem: item) != true else { return }
        let start = NSEvent.mouseLocation
        RunLoop.main.perform(inModes: [.default]) { [weak self, weak outline] in
            MainActor.assumeIsolated {
                guard let self, let outline, !self.isEditing(), outline.window?.isKeyWindow == true,
                      hypot(NSEvent.mouseLocation.x - start.x, NSEvent.mouseLocation.y - start.y) < 6,
                      outline.selectedRowIndexes == IndexSet(integer: row),
                      let highlight = self.highlight, highlight.renaming == nil,
                      highlight.selected.count == 1, let selected = highlight.selected.first, selected.isRenamable
                else { return }
                highlight.renaming = selected
            }
        }
    }
}

private final class ReselectClick: NSClickGestureRecognizer {
    var onReselect: () -> Void = {}
    var isReselectable: () -> Bool = { false }
    var waitsForDoubleClick: () -> Bool = { false }
    var drag: SidebarDrag?
    private var pending: DispatchWorkItem?
    private var generation = 0

    override func mouseDown(with event: NSEvent) {
        super.mouseDown(with: event)
        // Never recognized, so it can't hold back the double click that renames.
        state = .failed
        cancelPending()
        guard event.clickCount == 1, let outline = view as? NSOutlineView, outline.window?.isKeyWindow == true, isReselectable(),
              outline.containsSidebarPoint(event.locationInWindow),
              event.modifierFlags.isDisjoint(with: [.command, .shift, .control, .option]) else { return }
        if let superview = outline.superview,
           let hit = outline.hitTest(superview.convert(event.locationInWindow, from: nil)),
           hit is NSButton || hit is NSTextView || (hit as? NSTextField)?.isEditable == true {
            return
        }
        let row = outline.row(at: outline.convert(event.locationInWindow, from: nil))
        guard row >= 0, outline.selectedRowIndexes == IndexSet(integer: row) else { return }
        let start = NSEvent.mouseLocation
        let drags = drag?.sessionCount ?? 0
        let token = generation
        let wait = waitsForDoubleClick()
        // The outline view keeps mouseUp in its tracking loop and another event (appKitDefined, pressure) can replace NSApp.currentEvent before .default runs.
        RunLoop.main.perform(inModes: [.default]) { [weak self, weak outline] in
            MainActor.assumeIsolated {
                guard let self, self.generation == token,
                      let outline, outline.window?.isKeyWindow == true, self.isReselectable(),
                      NSEvent.pressedMouseButtons & 1 == 0, (self.drag?.sessionCount ?? 0) == drags,
                      outline.selectedRowIndexes == IndexSet(integer: row),
                      hypot(NSEvent.mouseLocation.x - start.x, NSEvent.mouseLocation.y - start.y) < 6 else { return }
                guard wait else {
                    self.onReselect()
                    return
                }
                let work = DispatchWorkItem { [weak self, weak outline] in
                    MainActor.assumeIsolated {
                        guard let self, self.generation == token, RunLoop.main.currentMode != .eventTracking,
                              let outline, outline.window?.isKeyWindow == true, self.isReselectable(),
                              NSEvent.pressedMouseButtons == 0, (self.drag?.sessionCount ?? 0) == drags,
                              outline.selectedRowIndexes == IndexSet(integer: row) else { return }
                        self.pending = nil
                        self.onReselect()
                    }
                }
                self.pending = work
                DispatchQueue.main.asyncAfter(deadline: .now() + NSEvent.doubleClickInterval, execute: work)
            }
        }
    }

    func cancelPending() {
        generation += 1
        pending?.cancel()
        pending = nil
    }
}

final class SidebarDrag {
    var hide: ([SidebarRow]) -> Void = { _ in }
    private(set) var sessionCount = 0
    private var rows: [SidebarRow] = []
    private var lastAsked: ContinuousClock.Instant?
    private var session: NSDraggingSession?
    private var listFrame = NSRect.zero
    private var pictures: [NSImage?] = []
    private var dropped: (() -> Void)?
    private var pendingDrop: (() -> Void)?

    var draggedItems: [SidebarItem] { session == nil ? [] : rows.map(\.item) }

    func afterDrag(_ change: @escaping () -> Void) {
        guard session != nil else { return change() }
        dropped = change
    }

    var folderRows: [SidebarRow] = []
    weak var section: AnyObject?
    var canReparent: ([SidebarItem], UUID?) -> Bool = { _, _ in false }
    var reparent: ([SidebarItem], UUID?) -> Void = { _, _ in }
    var showReparent: (UUID??) -> Void = { _ in }
    private var proposal: (row: AnyObject?, parent: UUID?)?
    var droppedOnRow = false
    var holdsGap = false
    private var feedback: NSTableView.DraggingDestinationFeedbackStyle?
    var hasOtherFeedback: Bool { feedback != nil }

    func lineFeedback(in outline: NSOutlineView) {
        guard !rows.isEmpty, rows.allSatisfy({ if case .set = $0.item { true } else if case .smartSet = $0.item { true } else { false } }) else { return }
        feedback = feedback ?? outline.draggingDestinationFeedbackStyle
        // With the gap the list opens under the pointer, the pointer is never on a row, so a folder couldn't be dropped into one.
        outline.draggingDestinationFeedbackStyle = .regular
    }

    func prepareForUpdates(in outline: NSOutlineView) {
        guard holdsGap, feedback == nil, outline.draggingDestinationFeedbackStyle == .gap else { return }
        // Even an empty removal resets the gap, which AppKit forbids between beginUpdates and endUpdates.
        section = nil
        feedback = .gap
        outline.draggingDestinationFeedbackStyle = .regular
    }

    func restoreFeedback(in outline: NSOutlineView) {
        holdsGap = false
        guard let feedback else { return }
        outline.draggingDestinationFeedbackStyle = feedback
        self.feedback = nil
    }

    func keepsReparent(item: AnyObject?, index: Int) -> Bool {
        guard index == NSOutlineViewDropOnItemIndex, let proposal else { return false }
        return item === proposal.row
    }

    func proposeReparent(at point: NSPoint, in outline: NSOutlineView) -> Bool {
        let inList = outline.convert(point, from: nil)
        guard outline.containsSidebarPoint(point), feedback != nil, let section, !draggedItems.isEmpty else { return endReparent() }
        let sectionRow = outline.row(forItem: section)
        let lastRow = min(sectionRow + folderRows.count, outline.numberOfRows - 1)
        // Not row(at:): while a drag holds a gap open in the list, it finds no row.
        guard sectionRow >= 0, sectionRow <= lastRow, let row = (sectionRow...lastRow).first(where: { row in
            let frame = outline.rect(ofRow: row)
            return frame.minY <= inList.y && inList.y < frame.maxY
        }) else { return endReparent() }
        let rowItem = outline.item(atRow: row) as AnyObject?
        var parent: UUID??
        if row == sectionRow {
            parent = .some(nil)
        } else {
            let frame = outline.rect(ofRow: row)
            let child = row - sectionRow - 1
            if abs(inList.y - frame.midY) < frame.height / 4, folderRows.indices.contains(child), case .set(let id) = folderRows[child].item {
                parent = .some(id)
            }
        }
        guard let parent, canReparent(draggedItems, parent) else { return endReparent() }
        proposal = (rowItem, parent)
        showReparent(.some(parent))
        outline.setDropItem(rowItem, dropChildIndex: NSOutlineViewDropOnItemIndex)
        return true
    }

    func acceptReparent() -> Bool {
        guard let proposal else { return false }
        let parent = proposal.parent
        let change = reparent
        let items = draggedItems
        afterDrag { change(items, parent) }
        endReparent()
        return true
    }

    @discardableResult
    func endReparent() -> Bool {
        if proposal != nil {
            proposal = nil
            showReparent(nil)
        }
        return false
    }

    func provider(for row: SidebarRow) -> NSItemProvider {
        let now = ContinuousClock.now
        // The list asks each row it drags for an item, and on macOS 26 also as the mouse goes down on one, so a drag's rows are the last ones asked for.
        if lastAsked.map({ now - $0 > .milliseconds(500) }) ?? true { rows = [] }
        lastAsked = now
        rows.append(row)
        return NSItemProvider()
    }

    func began(_ session: NSDraggingSession, count: Int, in outline: NSOutlineView) {
        sessionCount += 1
        droppedOnRow = false
        guard count <= rows.count, let frame = Self.frame(of: outline) else { return rows = [] }
        rows = Array(rows.suffix(count))
        self.session = session
        listFrame = frame
        // Let go where nothing changes, the rows are there again at once: AppKit slid the picture back there and faded it out first, with the place empty.
        session.animatesToStartingPositionsOnCancelOrFail = false
        pictures = []
        session.enumerateDraggingItems(options: [], for: outline, classes: [NSPasteboardItem.self], searchOptions: [:]) { item, index, _ in
            self.dress(item, at: index, in: outline)
        }
    }

    func redraw(_ info: NSDraggingInfo, in outline: NSOutlineView) {
        guard session != nil, info.draggingSource as AnyObject? === outline else { return }
        info.enumerateDraggingItems(options: [], for: outline, classes: [NSPasteboardItem.self], searchOptions: [:]) { item, index, _ in
            self.dress(item, at: index, in: outline)
        }
    }

    private func dress(_ item: NSDraggingItem, at index: Int, in outline: NSOutlineView) {
        guard rows.indices.contains(index) else { return }
        let size = item.draggingFrame.size
        while pictures.count <= index { pictures.append(nil) }
        if pictures[index]?.size != size { pictures[index] = Self.picture(of: rows[index], size: size, in: outline) }
        guard let picture = pictures[index] else { return }
        item.imageComponentsProvider = {
            let component = NSDraggingImageComponent(key: .icon)
            component.contents = picture
            component.frame = NSRect(origin: .zero, size: size)
            return [component]
        }
    }

    static func prepare(in outline: NSOutlineView) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak outline] in
            guard let outline else { return }
            _ = picture(of: SidebarRow(key: "", title: "Aa", icon: "folder", item: .all), size: NSSize(width: 120, height: 28), in: outline)?
                .cgImage(forProposedRect: nil, context: nil, hints: nil)
        }
    }

    private static func picture(of row: SidebarRow, size: NSSize, in outline: NSOutlineView) -> NSImage? {
        let (fontSize, leading): (CGFloat, CGFloat) = switch outline.effectiveRowSizeStyle {
        case .small: (11, 3.5)
        case .large: (15, 3.5)
        default: (13, 4.5)
        }
        let isDark = outline.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let renderer = ImageRenderer(content: Label { Text(row.title).lineLimit(1) } icon: { SidebarIcon(row: row) }
            .font(.system(size: fontSize))
            .foregroundStyle(.primary)
            .padding(.leading, leading + CGFloat(row.depth) * 14)
            .frame(width: size.width, height: size.height, alignment: .leading)
            .opacity(0.88)
            .environment(\.colorScheme, isDark ? .dark : .light))
        renderer.scale = outline.window?.backingScaleFactor ?? 2
        return renderer.nsImage
    }

    func moved(to point: NSPoint) {
        guard session != nil, rows.contains(where: \.canHide) else { return }
        let isOutside = !listFrame.contains(point)
        if isOutside {
            if NSCursor.current != NSCursor.disappearingItem { NSCursor.disappearingItem.set() }
        } else if NSCursor.current == NSCursor.disappearingItem {
            NSCursor.arrow.set()
        }
    }

    func ended(at point: NSPoint, operation: NSDragOperation) {
        endReparent()
        section = nil
        let handled = dropped
        if let dropped {
            self.dropped = nil
            pendingDrop = dropped
            // Only once the drag is over: AppKit closes the dragged rows' gap by the rows as they were, and crashes if they changed before.
            DispatchQueue.main.async { [weak self] in
                let run = self?.pendingDrop
                self?.pendingDrop = nil
                run?()
            }
        }
        let rows = session == nil || handled != nil ? [] : rows.filter(\.canHide)
        session = nil
        self.rows = []
        pictures = []
        lastAsked = nil
        if NSCursor.current == NSCursor.disappearingItem { NSCursor.arrow.set() }
        // With the button still down, Escape ended the drag.
        guard !rows.isEmpty, operation.isEmpty, NSEvent.pressedMouseButtons & 1 == 0, !listFrame.contains(point) else { return }
        hide(rows)
    }

    private static func frame(of outline: NSOutlineView) -> NSRect? {
        let list = outline.enclosingScrollView ?? outline
        return list.window?.convertToScreen(list.convert(list.bounds, to: nil))
    }
}

private enum SidebarDataSource {
    private typealias Validate = @convention(c) (AnyObject, Selector, NSOutlineView, AnyObject, AnyObject?, Int) -> NSDragOperation
    private typealias Accept = @convention(c) (AnyObject, Selector, NSOutlineView, AnyObject, AnyObject?, Int) -> Bool
    private typealias BeginUpdates = @convention(c) (NSOutlineView, Selector) -> Void
    private typealias DraggingUpdated = @convention(c) (NSOutlineView, Selector, NSDraggingInfo) -> NSDragOperation
    private typealias DraggingExited = @convention(c) (NSOutlineView, Selector, NSDraggingInfo?) -> Void
    private typealias Began = @convention(c) (AnyObject, Selector, NSOutlineView, NSDraggingSession, NSPoint, NSArray) -> Void
    private typealias Ended = @convention(c) (AnyObject, Selector, NSOutlineView, NSDraggingSession, NSPoint, NSDragOperation) -> Void
    private typealias Moved = @convention(c) (NSOutlineView, Selector, AnyObject?, NSPoint) -> Void
    private typealias SessionEnded = @convention(c) (NSOutlineView, Selector, NSDraggingSession, NSPoint, NSDragOperation) -> Void
    private typealias Update = @convention(c) (AnyObject, Selector, NSOutlineView, AnyObject) -> Void
    private typealias SessionMoved = @convention(c) (NSOutlineView, Selector, NSDraggingSession, NSPoint) -> Void
    private typealias OutlineCellFrame = @convention(c) (NSOutlineView, Selector, Int) -> NSRect
    private static var answering: Set<ObjectIdentifier> = []
    private static var hidingDisclosure: Set<ObjectIdentifier> = []
    private static let dragKey = UnsafeMutableRawPointer.allocate(byteCount: 1, alignment: 1)

    static func answer(for outline: NSOutlineView, drag: SidebarDrag) -> Bool {
        objc_setAssociatedObject(outline, dragKey, drag, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        followMoves(of: outline)
        hideGroupDisclosure(in: outline)
        guard let source = outline.dataSource, let type = object_getClass(source) else { return false }
        if answering.contains(ObjectIdentifier(type)) { return true }

        let validate = #selector(NSOutlineViewDataSource.outlineView(_:validateDrop:proposedItem:proposedChildIndex:))
        guard let validateMethod = class_getInstanceMethod(type, validate) else { return false }
        let swiftUIValidate = unsafeBitCast(method_getImplementation(validateMethod), to: Validate.self)
        let validateAnswer: @convention(block) (AnyObject, NSOutlineView, AnyObject, AnyObject?, Int) -> NSDragOperation = { source, outline, info, item, index in
            // As a drag leaves, AppKit asks about a drop at child index -2, its nowhere, which SwiftUI's data source looks up as a row and stops Cicero.
            guard index != -2 else {
                sidebarDrag(of: outline)?.endReparent()
                return []
            }
            if sidebarDrag(of: outline)?.keepsReparent(item: item, index: index) == true { return .move }
            return swiftUIValidate(source, validate, outline, info, item, index)
        }
        replace(type, validate, method: validateMethod, with: imp_implementationWithBlock(validateAnswer))

        let accept = #selector(NSOutlineViewDataSource.outlineView(_:acceptDrop:item:childIndex:))
        if let acceptMethod = class_getInstanceMethod(type, accept) {
            let swiftUIAccept = unsafeBitCast(method_getImplementation(acceptMethod), to: Accept.self)
            let acceptAnswer: @convention(block) (AnyObject, NSOutlineView, AnyObject, AnyObject?, Int) -> Bool = { source, outline, info, item, index in
                if index == NSOutlineViewDropOnItemIndex, let drag = sidebarDrag(of: outline), drag.acceptReparent() {
                    drag.droppedOnRow = true
                    return true
                }
                let drag = sidebarDrag(of: outline)
                drag?.holdsGap = false
                let accepted = swiftUIAccept(source, accept, outline, info, item, index)
                drag?.holdsGap = !accepted
                return accepted
            }
            replace(type, accept, method: acceptMethod, with: imp_implementationWithBlock(acceptAnswer))
        }

        let update = #selector(NSOutlineViewDataSource.outlineView(_:updateDraggingItemsForDrag:))
        if let updateMethod = class_getInstanceMethod(type, update) {
            let swiftUIUpdate = unsafeBitCast(method_getImplementation(updateMethod), to: Update.self)
            let updateAnswer: @convention(block) (AnyObject, NSOutlineView, AnyObject) -> Void = { source, outline, info in
                swiftUIUpdate(source, update, outline, info)
                // SwiftUI draws the dragged rows again as the drag comes over the list, with a white symbol.
                if let info = info as? NSDraggingInfo { sidebarDrag(of: outline)?.redraw(info, in: outline) }
            }
            replace(type, update, method: updateMethod, with: imp_implementationWithBlock(updateAnswer))
        }

        let begin = #selector(NSOutlineViewDataSource.outlineView(_:draggingSession:willBeginAt:forItems:))
        let end = #selector(NSOutlineViewDataSource.outlineView(_:draggingSession:endedAt:operation:))
        if let beginMethod = class_getInstanceMethod(type, begin), let endMethod = class_getInstanceMethod(type, end) {
            let swiftUIBegin = unsafeBitCast(method_getImplementation(beginMethod), to: Began.self)
            let beginAnswer: @convention(block) (AnyObject, NSOutlineView, NSDraggingSession, NSPoint, NSArray) -> Void = { source, outline, session, point, items in
                sidebarDrag(of: outline)?.restoreFeedback(in: outline)
                sidebarDrag(of: outline)?.holdsGap = true
                swiftUIBegin(source, begin, outline, session, point, items)
                sidebarDrag(of: outline)?.began(session, count: items.count, in: outline)
                sidebarDrag(of: outline)?.section = items.firstObject.flatMap { outline.parent(forItem: $0) as AnyObject? }
                sidebarDrag(of: outline)?.lineFeedback(in: outline)
            }
            replace(type, begin, method: beginMethod, with: imp_implementationWithBlock(beginAnswer))
            let swiftUIEnd = unsafeBitCast(method_getImplementation(endMethod), to: Ended.self)
            let endAnswer: @convention(block) (AnyObject, NSOutlineView, NSDraggingSession, NSPoint, NSDragOperation) -> Void = { source, outline, session, point, operation in
                swiftUIEnd(source, end, outline, session, point, operation)
                sidebarDrag(of: outline)?.ended(at: point, operation: operation)
            }
            replace(type, end, method: endMethod, with: imp_implementationWithBlock(endAnswer))
        }
        answering.insert(ObjectIdentifier(type))
        return true
    }

    private static func followMoves(of outline: NSOutlineView) {
        guard let type = object_getClass(outline), !answering.contains(ObjectIdentifier(type)) else { return }
        let begin = #selector(NSTableView.beginUpdates)
        if let method = class_getInstanceMethod(type, begin) {
            let beginUpdates = unsafeBitCast(method_getImplementation(method), to: BeginUpdates.self)
            let updates: @convention(block) (NSOutlineView) -> Void = { outline in
                sidebarDrag(of: outline)?.prepareForUpdates(in: outline)
                beginUpdates(outline, begin)
            }
            replace(type, begin, method: method, with: imp_implementationWithBlock(updates))
        }
        let move = NSSelectorFromString("draggedImage:movedTo:")
        if let inherited = class_getInstanceMethod(type, move) {
            let appKit = unsafeBitCast(method_getImplementation(inherited), to: Moved.self)
            let moved: @convention(block) (NSOutlineView, AnyObject?, NSPoint) -> Void = { outline, image, point in
                appKit(outline, move, image, point)
                sidebarDrag(of: outline)?.moved(to: point)
            }
            replace(type, move, method: inherited, with: imp_implementationWithBlock(moved))
        }
        // macOS 26 tells a drag's source of its moves this way, and there SwiftUI's outline view has the method itself.
        let movedTo = #selector(NSDraggingSource.draggingSession(_:movedTo:))
        if let own = class_getInstanceMethod(type, movedTo) {
            let swiftUIMoved = unsafeBitCast(method_getImplementation(own), to: SessionMoved.self)
            let sessionMoved: @convention(block) (NSOutlineView, NSDraggingSession, NSPoint) -> Void = { outline, session, point in
                swiftUIMoved(outline, movedTo, session, point)
                sidebarDrag(of: outline)?.moved(to: point)
            }
            replace(type, movedTo, method: own, with: imp_implementationWithBlock(sessionMoved))
        } else {
            let sessionMoved: @convention(block) (NSOutlineView, NSDraggingSession, NSPoint) -> Void = { outline, session, point in
                sidebarDrag(of: outline)?.moved(to: point)
            }
            class_addMethod(type, movedTo, imp_implementationWithBlock(sessionMoved), "v@:@{CGPoint=dd}")
        }
        let updated = #selector(NSDraggingDestination.draggingUpdated(_:))
        if let inheritedUpdated = class_getInstanceMethod(type, updated) {
            let appKitUpdated = unsafeBitCast(method_getImplementation(inheritedUpdated), to: DraggingUpdated.self)
            let draggingUpdated: @convention(block) (NSOutlineView, NSDraggingInfo) -> NSDragOperation = { outline, info in
                let operation = appKitUpdated(outline, updated, info)
                // The list asks its data source only as the drop moves to another gap, near a row's edge, so a drop on a folder's middle is found here, on every move.
                return sidebarDrag(of: outline)?.proposeReparent(at: info.draggingLocation, in: outline) == true ? .move : operation
            }
            replace(type, updated, method: inheritedUpdated, with: imp_implementationWithBlock(draggingUpdated))
        }
        let exited = #selector(NSDraggingDestination.draggingExited(_:))
        if let inheritedExited = class_getInstanceMethod(type, exited) {
            let appKitExited = unsafeBitCast(method_getImplementation(inheritedExited), to: DraggingExited.self)
            let draggingExited: @convention(block) (NSOutlineView, NSDraggingInfo?) -> Void = { outline, info in
                appKitExited(outline, exited, info)
                sidebarDrag(of: outline)?.endReparent()
            }
            replace(type, exited, method: inheritedExited, with: imp_implementationWithBlock(draggingExited))
        }
        let end = #selector(NSDraggingSource.draggingSession(_:endedAt:operation:))
        if let inheritedEnd = class_getInstanceMethod(type, end) {
            let appKitEnd = unsafeBitCast(method_getImplementation(inheritedEnd), to: SessionEnded.self)
            let ended: @convention(block) (NSOutlineView, NSDraggingSession, NSPoint, NSDragOperation) -> Void = { outline, session, point, operation in
                // A drop on a row, not between rows, ends for AppKit as a cancel: it would close the dragged rows' gap at a row that doesn't exist and crash.
                let drag = sidebarDrag(of: outline)
                let operation: NSDragOperation = drag?.droppedOnRow == true ? [] : operation
                drag?.droppedOnRow = false
                // AppKit closes its gap after SwiftUI has put the dropped rows in place, which, animated, opens another gap the rows below slide into.
                guard !operation.isEmpty else {
                    appKitEnd(outline, end, session, point, operation)
                    drag?.restoreFeedback(in: outline)
                    return
                }
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0
                    context.allowsImplicitAnimation = false
                    CATransaction.setDisableActions(true)
                    appKitEnd(outline, end, session, point, operation)
                    // Only now: until AppKit is done with the drag, the gap opens at the dragged row's first place, and crashes if the list got shorter.
                    drag?.restoreFeedback(in: outline)
                }
            }
            replace(type, end, method: inheritedEnd, with: imp_implementationWithBlock(ended))
        }
        answering.insert(ObjectIdentifier(type))
    }

    private static func hideGroupDisclosure(in outline: NSOutlineView) {
        if let type = object_getClass(outline), !hidingDisclosure.contains(ObjectIdentifier(type)),
           let inherited = class_getInstanceMethod(type, #selector(NSOutlineView.frameOfOutlineCell(atRow:))) {
            let selector = #selector(NSOutlineView.frameOfOutlineCell(atRow:))
            let appKit = unsafeBitCast(method_getImplementation(inherited), to: OutlineCellFrame.self)
            let frame: @convention(block) (NSOutlineView, Int) -> NSRect = { outline, row in
                // An empty frame keeps AppKit from making the section header's hover chevron, which would cover the header's +.
                if sidebarDrag(of: outline) != nil, let item = outline.item(atRow: row), outline.delegate?.outlineView?(outline, isGroupItem: item) == true { return .zero }
                return appKit(outline, selector, row)
            }
            replace(type, selector, method: inherited, with: imp_implementationWithBlock(frame))
            hidingDisclosure.insert(ObjectIdentifier(type))
        }
        // AppKit made the chevron before this ran and keeps a pointer to it: removing it ourselves crashes when AppKit recycles it, so let AppKit drop it on a layout pass.
        DispatchQueue.main.async { [weak outline] in
            guard let outline else { return }
            var rows = IndexSet()
            outline.enumerateAvailableRowViews { rowView, row in
                if rowView.subviews.contains(where: { $0.identifier == NSOutlineView.showHideButtonIdentifier }) { rows.insert(row) }
            }
            guard !rows.isEmpty else { return }
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0
                outline.noteHeightOfRows(withIndexesChanged: rows)
            }
        }
    }

    private static func sidebarDrag(of outline: NSOutlineView) -> SidebarDrag? {
        objc_getAssociatedObject(outline, dragKey) as? SidebarDrag
    }
}
