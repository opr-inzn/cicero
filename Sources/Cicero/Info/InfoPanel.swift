import AppKit
import CiceroCore
import SwiftUI

struct InfoPanelOverlay: ViewModifier {
    @Environment(AppModel.self) private var model
    nonisolated static let width: CGFloat = 300
    nonisolated static let gap: CGFloat = 8
    static let top: CGFloat = 16
    static let slide = Animation.easeInOut(duration: 0.25)

    nonisolated static func room(shown: CGFloat, scale: CGFloat) -> CGFloat {
        ((width + gap * 2) * shown * scale).rounded() / scale
    }

    func body(content: Content) -> some View {
        content.animation(Self.slide) { $0.modifier(Panel(shown: model.isInfoShown ? 1 : 0)) }
    }

    private struct Panel: ViewModifier, Animatable {
        var shown: CGFloat

        var animatableData: CGFloat {
            get { shown }
            set { shown = newValue }
        }

        func body(content: Content) -> some View {
            content.overlay(alignment: .trailing) {
                if shown > 0 {
                    let shape = InfoPanelOverlay.shape
                    InfoPanel()
                        // Under the slide, the rows filled in as the panel opened faded in with it, and took as long.
                        .transaction { if $0.animation == InfoPanelOverlay.slide { $0.animation = nil } }
                        .frame(width: InfoPanelOverlay.width)
                        .frame(maxHeight: .infinity)
                        .background {
                            shape.fill(Color.canvas)
                            shape.fill(.quaternary.opacity(0.5))
                        }
                        .clipShape(shape)
                        .padding([.horizontal, .bottom], InfoPanelOverlay.gap)
                        .padding(.top, InfoPanelOverlay.top)
                        .offset(x: (1 - shown) * (InfoPanelOverlay.width + InfoPanelOverlay.gap))
                        .transition(.identity)
                }
            }
        }
    }

    private static var shape: AnyShape {
        if #available(macOS 27, *) {
            AnyShape(ConcentricRectangle(corners: .concentric(minimum: 12), isUniform: true))
        } else {
            AnyShape(RoundedRectangle(cornerRadius: 20))
        }
    }
}

struct InfoPanelInset: ViewModifier {
    @Environment(AppModel.self) private var model
    var isCovered = false
    @State private var coveredShown: CGFloat?
    nonisolated static let narrowestPage: CGFloat = 600

    func body(content: Content) -> some View {
        let shown: CGFloat = model.isInfoShown ? 1 : 0
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .animation(InfoPanelOverlay.slide) { $0.modifier(Room(shown: isCovered ? coveredShown ?? shown : shown)) }
            .onChange(of: isCovered, initial: true) { coveredShown = isCovered ? shown : nil }
            .onGeometryChange(for: Bool.self) { proxy in
                let page = proxy.size.width - proxy.safeAreaInsets.leading - proxy.safeAreaInsets.trailing
                return page - InfoPanelOverlay.room(shown: 1, scale: 1) >= Self.narrowestPage
            } action: { [isCovered] fits in
                if !isCovered { model.infoFits = fits }
            }
            .background(Color.canvas)
    }

    private struct Room: ViewModifier, Animatable {
        @Environment(\.displayScale) private var scale
        var shown: CGFloat

        var animatableData: CGFloat {
            get { shown }
            set { shown = newValue }
        }

        func body(content: Content) -> some View {
            content
                // Safe area, not padding, so the page still runs under the toolbar from edge to edge and the search field keeps the look it has over the page.
                .safeAreaPadding(.trailing, InfoPanelOverlay.room(shown: shown, scale: scale))
                .environment(\.infoPanelShown, shown)
        }
    }
}

extension EnvironmentValues {
    @Entry var infoPanelShown: CGFloat = 0
}

struct KeepsTopOnResize: ViewModifier {
    @Environment(AppModel.self) private var model
    @Environment(PreviewSettings.self) private var preview
    @Environment(\.isRulesPanelOpen) private var isRulesPanelOpen
    // ScrollViewProxy, not .scrollPosition: in a sectioned LazyVGrid, SwiftUI's ScrollPosition jumps to the top when any view inside updates, such as on window resign-key or click.
    let proxy: ScrollViewProxy
    let order: FamilyOrder
    @State private var scroll = ScrollViewRef()
    @State private var tracker = ScrollOrderTracker()
    @State private var topID: String?
    @State private var isAtTop = true
    @State private var width: CGFloat = 0
    @State private var topInset: CGFloat = 0
    @State private var held: Held?
    @State private var settling: Task<Void, Never>?
    @State private var hasAppeared = false
    @State private var beforeSearch: SearchSnapshot?
    private static var closedAt: (items: Set<SidebarItem>, id: String)?
    private static var isClosing = false

    private struct SavedOffset {
        var y: CGFloat
        var width: CGFloat
        var topInset: CGFloat
    }

    private struct Held {
        var id: String
        var offset: SavedOffset?
        var usedOffset = false
        var appliedY: CGFloat?
    }

    private struct PreviewSnapshot: Equatable {
        var size: Double
        var sampleText: String
        var gridLineSpacing: Double

        init(_ preview: PreviewSettings) {
            size = preview.size
            sampleText = preview.sampleText
            gridLineSpacing = preview.gridLineSpacing
        }
    }

    private struct SearchSnapshot {
        var items: Set<SidebarItem>
        var id: String?
        var y: CGFloat?
        var width: CGFloat
        var topInset: CGFloat
        var sort: FontListColumn?
        var ascending: Bool
        var similar: String?
        var preview: PreviewSnapshot
        var count: Int?
        var index: Int?
        var prefix: Int?
    }

    func body(content: Content) -> some View {
        content
            .environment(\.scrollViewRef, scroll)
            .onChange(of: order, initial: true) { _, new in
                if tracksUnfiltered { tracker.unfilteredOrder = new }
            }
            // Needs .scrollTargetLayout() on the content, and macOS 26 can report visible IDs out of layout order.
            .onScrollTargetVisibilityChange(idType: String.self) { ids in
                tracker.visibleIDs = Set(ids)
                if let first = tracker.first(among: ids, in: order) {
                    topID = first
                    if tracksUnfiltered { tracker.unfilteredTopID = first }
                }
            }
            .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.contentInsets.top < 1 } action: { _, new in
                isAtTop = new
                if tracksUnfiltered { tracker.unfilteredIsAtTop = new }
            }
            .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y } action: { _, _ in
                if tracksUnfiltered { tracker.unfilteredY = scroll.y }
            }
            // Reported before the visible families update, so `topID` is still the one from before.
            .onScrollGeometryChange(for: CGFloat.self) { $0.containerSize.width - $0.contentInsets.leading - $0.contentInsets.trailing } action: { old, new in
                width = new
                if tracksUnfiltered { tracker.unfilteredWidth = new }
                guard old > 0, new > 0, abs(new - old) >= 0.5 else { return }
                keep()
            }
            .onScrollGeometryChange(for: CGFloat.self) { $0.contentInsets.top } action: { old, new in
                topInset = new
                if tracksUnfiltered { tracker.unfilteredTopInset = new }
                if let offset = held?.offset, abs(new - offset.topInset) < 0.5 { applyHeld() }
                // The scroll view keeps its offset as the rules panel grows, which leaves the first row under the panel.
                if SearchState(model).isActive || isRulesPanelOpen || new < old, held == nil, let y = scroll.y, y + min(old, new) < 1 { toTop() }
            }
            .onScrollGeometryChange(for: CGFloat.self) { $0.contentSize.height } action: { old, new in
                guard held != nil, abs(new - old) >= 0.5 else { return }
                applyHeld()
            }
            .onScrollPhaseChange { _, phase in
                if phase == .interacting || phase == .decelerating { clearHeld() }
                if phase == .interacting, isRulesPanelOpen, !tracker.scrolledUnderRules, !SearchState(model).isActive {
                    tracker.scrolledUnderRules = true
                    syncUnfiltered()
                }
            }
            .onChange(of: isRulesPanelOpen) { _, open in
                if !open { tracker.scrolledUnderRules = false }
            }
            .onChange(of: model.selectedItems) {
                beforeSearch = nil
                clearHeld()
                topID = nil
                tracker.unfilteredTopID = nil
                tracker.unfilteredY = nil
                tracker.unfilteredIsAtTop = true
                tracker.unfilteredWidth = width
                tracker.unfilteredTopInset = topInset
                DispatchQueue.main.async { syncUnfiltered() }
            }
            .onChange(of: model.selectedIDs) { clearHeld() }
            .onChange(of: model.shownSort) { clearHeld() }
            .onChange(of: model.sortsAscending) { clearHeld() }
            .onChange(of: model.scrollsToTop) { clearHeld() }
            .onChange(of: model.jumpTargets) { clearHeld() }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { note in
                guard let window = note.object as? NSWindow, window === TextEditingKeys.mainWindow else { return }
                Self.closedAt = isAtTop ? nil : topID.map { (model.selectedItems, $0) }
                Self.isClosing = true
            }
            .onAppear {
                Self.isClosing = false
                guard !hasAppeared else { return }
                hasAppeared = true
                guard let place = Self.closedAt, place.items == model.selectedItems else { return }
                restore(place.id)
            }
            .onChange(of: SearchState(model)) { old, new in
                if !old.isActive, new.isActive {
                    // SwiftUI can run layout and report search-result visibility before this onChange fires, so read the last unfiltered scroll state.
                    let id = tracker.unfilteredIsAtTop ? nil : tracker.unfilteredTopID
                    let base = tracker.unfilteredOrder
                    let index = id.flatMap { id in base.flatMap { tracker.position(of: id, in: $0) } }
                    let prefix = index.flatMap { i in base.map { Self.prefixFingerprint(before: i, in: $0.families, sort: model.shownSort) } }
                    beforeSearch = SearchSnapshot(
                        items: model.selectedItems, id: id, y: tracker.unfilteredIsAtTop ? nil : tracker.unfilteredY,
                        width: tracker.unfilteredWidth, topInset: tracker.unfilteredTopInset,
                        sort: model.shownSort, ascending: model.sortsAscending, similar: model.similarFamilyID,
                        preview: PreviewSnapshot(preview), count: base?.families.count, index: index, prefix: prefix
                    )
                } else if old.isActive, !new.isActive {
                    syncUnfiltered()
                    let before = beforeSearch
                    beforeSearch = nil
                    if let before, before.items == model.selectedItems {
                        if let id = before.id {
                            let offset: SavedOffset? = if let y = before.y,
                                before.sort == model.shownSort,
                                before.ascending == model.sortsAscending,
                                before.similar == model.similarFamilyID,
                                before.preview == PreviewSnapshot(preview),
                                before.count == order.families.count,
                                let index = tracker.position(of: id, in: order),
                                before.index == index,
                                before.prefix == Self.prefixFingerprint(before: index, in: order.families, sort: model.shownSort) {
                                SavedOffset(y: y, width: before.width, topInset: before.topInset)
                            } else {
                                nil
                            }
                            restore(id, offset: offset)
                        } else {
                            toTop()
                        }
                    }
                    DispatchQueue.main.async { syncUnfiltered() }
                    return
                }
                if new.isActive { toTop() }
            }
            // SwiftUI makes the browser twice as the window opens and removes the first only after the second has appeared.
            .onDisappear {
                clearHeld()
                if !Self.isClosing { Self.closedAt = nil }
            }
    }

    private func keep() {
        if settling == nil { held = isAtTop ? nil : topID.map { Held(id: $0) } }
        guard let held else { return }
        hold(held)
        // A turn later, after FontGrid's onGeometryChange updates its column count and rows reflow.
        DispatchQueue.main.async {
            guard self.held?.id == held.id else { return }
            applyHeld()
        }
    }

    private func restore(_ id: String, offset: SavedOffset? = nil) {
        guard model.jumpTargets == nil else { return }
        hold(Held(id: id, offset: offset))
        DispatchQueue.main.async {
            guard held?.id == id, !FamilyKeys.jumpedRecently else { return }
            applyHeld()
        }
    }

    private func applyHeld() {
        guard var current = held else { return }
        if let applied = current.appliedY, let y = scroll.y, abs(y - applied) >= 1 {
            clearHeld()
            return
        }
        if let offset = current.offset,
           abs(width - offset.width) < 0.5,
           abs(topInset - offset.topInset) < 0.5 {
            current.usedOffset = true
            scroll.scrollTo(y: offset.y)
            current.appliedY = scroll.y
            held = current
        } else {
            current.usedOffset = false
            current.appliedY = nil
            held = current
            proxy.scrollTo(current.id, anchor: .top)
        }
    }

    private var tracksUnfiltered: Bool {
        !SearchState(model).isActive && (!isRulesPanelOpen || tracker.scrolledUnderRules)
    }

    private func syncUnfiltered() {
        guard tracksUnfiltered else { return }
        tracker.unfilteredOrder = order
        tracker.unfilteredTopID = topID.flatMap { tracker.position(of: $0, in: order) != nil ? $0 : nil }
        tracker.unfilteredIsAtTop = scroll.isAtTop ?? isAtTop
        tracker.unfilteredY = scroll.y
        tracker.unfilteredWidth = width
        tracker.unfilteredTopInset = topInset
    }

    private func toTop() {
        guard model.jumpTargets == nil, !FamilyKeys.jumpedRecently else { return }
        clearHeld()
        proxy.scrollTo(ScrollTop.id, anchor: .top)
    }

    private func hold(_ next: Held) {
        held = next
        settling?.cancel()
        settling = Task {
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            let finished = held
            held = nil
            settling = nil
            let moved = finished?.appliedY.flatMap { applied in scroll.y.map { abs($0 - applied) >= 1 } } ?? false
            if let finished, finished.usedOffset, !moved,
               tracker.position(of: finished.id, in: order) != nil,
               topID != finished.id || !tracker.visibleIDs.contains(finished.id),
               model.jumpTargets == nil, !FamilyKeys.jumpedRecently {
                restore(finished.id)
            }
        }
    }

    private func clearHeld() {
        settling?.cancel()
        settling = nil
        held = nil
    }

    private static func prefixFingerprint(before index: Int, in families: [Family], sort: FontListColumn?) -> Int {
        var hasher = Hasher()
        for family in families.prefix(index) {
            hasher.combine(family.id)
            if sort == .added { hasher.combine(family.dateAdded) }
            else if sort == .year { hasher.combine(family.year) }
        }
        return hasher.finalize()
    }
}

private final class ScrollOrderTracker {
    private struct Index {
        var order: FamilyOrder?
        var positions: [String: Int] = [:]

        mutating func positions(for order: FamilyOrder) -> [String: Int] {
            if self.order != order {
                self.order = order
                var map = [String: Int](minimumCapacity: order.families.count)
                for (index, family) in order.families.enumerated() where map[family.id] == nil {
                    map[family.id] = index
                }
                positions = map
            }
            return positions
        }
    }

    private var current = Index()
    private var unfiltered = Index()
    var visibleIDs: Set<String> = []
    var unfilteredOrder: FamilyOrder?
    var unfilteredTopID: String?
    var unfilteredY: CGFloat?
    var unfilteredIsAtTop = true
    var unfilteredWidth: CGFloat = 0
    var unfilteredTopInset: CGFloat = 0
    var scrolledUnderRules = false

    func position(of id: String, in order: FamilyOrder) -> Int? {
        map(for: order)[id]
    }

    func first(among ids: [String], in order: FamilyOrder) -> String? {
        let positions = map(for: order)
        var bestID: String?
        var bestIndex = Int.max
        for id in ids {
            if let index = positions[id], index < bestIndex {
                bestIndex = index
                bestID = id
            }
        }
        return bestID
    }

    private func map(for order: FamilyOrder) -> [String: Int] {
        if order == unfilteredOrder { return unfiltered.positions(for: order) }
        return current.positions(for: order)
    }
}

private struct SearchState: Equatable {
    let text: String
    let rules: [SmartRule]
    let matchAll: Bool

    init(_ model: AppModel) {
        text = model.appliedSearch
        rules = model.searchRules
        matchAll = model.searchMatchAll
    }

    var isActive: Bool { !text.isEmpty || !rules.isEmpty }
}

private struct InfoPanel: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        // The same view from one family to the next, so what its rows work out stays until the next family's is ready.
        if let family = model.inspectedFamily {
            FamilyInfo(family: family, face: family.regular)
        } else {
            let count = model.shownSelection.count
            EmptyState(count > 1 ? "\(count.plain) Families Selected" : "No Selection", systemImage: "info.circle",
                       description: Text("Select a single family to see its info."))
        }
    }
}

private struct FamilyInfo: View {
    @Environment(AppModel.self) private var model
    let family: Family
    let face: LibraryFace

    var body: some View {
        VStack(spacing: 0) {
            Text(family.name)
                .font(.headline)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding([.horizontal, .top], 16)
            Picker("Info Section", selection: tab) {
                ForEach(tabs, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .tabsPickerStyle()
            .labelsHidden()
            .padding(12)
            Divider()
            switch tab.wrappedValue {
            case .info: ScrollView { InfoRows(family: family, face: face) }
            case .features: FeatureControls(family: family, face: face.face)
            case .axes: AxisControls(family: family)
            }
        }
    }

    private var tabs: [InfoTab] { family.isVariable ? InfoTab.allCases : InfoTab.allCases.filter { $0 != .axes } }

    private var tab: Binding<InfoTab> {
        Binding { model.shownInfoTab } set: { model.infoTab = $0 }
    }
}

private struct InfoRows: View {
    @Environment(AppModel.self) private var model
    let family: Family
    let face: LibraryFace
    @State private var info: Loaded<CiceroCore.FontInfo>?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            NoteRow(family: family)
            row("Status", face.state.label)
            TagsRow(family: family)
            RatingRow(family: family)
            ClassificationRow(family: family)
            if let info = info?.value {
                ForEach(Array(info.rows.enumerated()), id: \.offset) { _, row in
                    self.row(row.label, row.value)
                }
            } else {
                ProgressView().controlSize(.small)
            }
            LanguagesRow(face: face.face)
            CharacterSetsRow(face: face.face)
            UnicodeBlocksRow(face: face.face)
            if !face.isMissingFile {
                VStack(alignment: .leading, spacing: 4) {
                    label("Location")
                    Text(face.face.path).font(.callout).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    Button("Reveal in Finder") { model.reveal(path: face.face.path) }
                        .controlSize(.small)
                        .padding(.top, 2)
                }
            }
            if !face.otherCopies.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    label("Other Copies")
                    ForEach(face.otherCopies, id: \.self) { path in
                        Button(path) { model.reveal(path: path) }
                            .buttonStyle(.link)
                            .font(.callout)
                            .multilineTextAlignment(.leading)
                    }
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .loading($info, for: FileFace(face.face), cached: { [face = face.face] in
            CiceroCore.FontInfo.cached(face) ?? (FontLoader.shared.wouldWait(for: face.path) ? nil : CiceroCore.FontInfo.read(face))
        }) { [face = face.face] in
            await Task.detached(priority: .userInitiated) { CiceroCore.FontInfo.read(face) }.value
        }
    }

    private func label(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary)
    }

    private func row(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            label(title)
            Text(value).font(.callout).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct ClassificationRow: View {
    @Environment(AppModel.self) private var model
    let family: Family

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Classification").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Menu("Change") { ClassificationMenuItems(families: [family], model: model) }
                    .menuStyle(.button)
                    .buttonStyle(.borderless)
                    .controlSize(.small)
                    .fixedSize()
            }
            Text(model.classificationName(of: family)).font(.callout)
            if model.data.classificationOverrides[family.id] == nil, let guess = model.guessedClassification(of: family) {
                Text(guess.source == .name ? "Recognized from its name by Apple Intelligence" : "Recognized from the shapes of its letters")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

private struct TagsRow: View {
    @Environment(AppModel.self) private var model
    let family: Family

    var body: some View {
        let tags = model.data.tags(of: family.id)
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Tags").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Menu("Change") { TagMenuItems(families: [family], model: model) }
                    .menuStyle(.button)
                    .buttonStyle(.borderless)
                    .controlSize(.small)
                    .fixedSize()
            }
            if tags.isEmpty {
                Text("None").font(.callout).foregroundStyle(.secondary)
            } else {
                FlowLayout(spacing: 10, lineSpacing: 4) {
                    ForEach(tags, id: \.self) { tag in
                        HStack(spacing: 4) {
                            TagDots(dots: [TagDot(color: model.data.tagColors[tag])])
                            Text(tag).font(.callout)
                        }
                    }
                }
            }
        }
    }
}

private struct RatingRow: View {
    @Environment(AppModel.self) private var model
    let family: Family

    var body: some View {
        let rating = model.rating(of: family) ?? 0
        VStack(alignment: .leading, spacing: 4) {
            Text("Rating").font(.caption).foregroundStyle(.secondary)
            HStack(spacing: 2) {
                ForEach(1...5, id: \.self) { stars in
                    Button {
                        model.setRating(stars == rating ? nil : stars, for: [family])
                    } label: {
                        Image(systemName: stars <= rating ? "star.fill" : "star")
                            .foregroundStyle(stars <= rating ? AnyShapeStyle(.primary) : AnyShapeStyle(.tertiary))
                            .contentShape(.rect)
                    }
                    .buttonStyle(.borderless)
                    .help(stars == rating ? "Remove rating" : Rating.description(stars))
                }
            }
            .font(.callout)
        }
    }
}

private struct NoteRow: View {
    @Environment(AppModel.self) private var model
    let family: Family
    @State private var text = ""
    @State private var loaded = ""
    @State private var editing: String?
    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Note").font(.caption).foregroundStyle(.secondary)
            TextField("Note", text: $text, prompt: Text("Add a note"), axis: .vertical)
                .textFieldStyle(.plain)
                .font(.callout)
                .lineLimit(1...12)
                .focused($isFocused)
                .labelsHidden()
                .onKeyPress(.return, action: newLine)
        }
        .onAppear(perform: load)
        .onChange(of: family.id) {
            save()
            load()
        }
        .onChange(of: model.note(of: family)) { if editing == family.id, !isFocused || text == loaded { load() } }
        .onChange(of: isFocused) { if !isFocused { save() } }
        .onDisappear(perform: save)
        .task(id: text) {
            try? await Task.sleep(for: .seconds(1))
            if !Task.isCancelled { save() }
        }
    }

    private func load() {
        editing = family.id
        loaded = model.note(of: family) ?? ""
        text = loaded
    }

    private func newLine() -> KeyPress.Result {
        guard let editor = NSApp.keyWindow?.firstResponder as? NSTextView, !editor.hasMarkedText() else { return .ignored }
        editor.insertNewlineIgnoringFieldEditor(nil)
        return .handled
    }

    private func save() {
        guard text != loaded, let editing, let family = model.family(editing) else { return }
        model.setNote(text, for: family)
        loaded = model.note(of: family) ?? ""
    }
}

// MARK: - Features

private struct FeatureControls: View {
    @Environment(AppModel.self) private var model
    @AppStorage("features.showsOther") private var showsOther = false
    let family: Family
    let face: FontFace
    @State private var loaded: Loaded<[FontFeatureGroup]>?

    var body: some View {
        let groups = loaded?.value
        Group {
            if let groups, groups.isEmpty {
                EmptyState("No Features", systemImage: "textformat.abc",
                           description: Text("This font has no optional OpenType features."))
            } else if let groups {
                form(groups)
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .loading($loaded, for: FileFace(face), cached: { [model, face] in model.pageFeatures.features(of: face) }) { [model, face] in
            if model.openFamilyID == family.id { return await model.pageFeatures.features(loading: face) }
            return await Task.detached(priority: .userInitiated) { FontFeatureGroup.load(for: face) }.value
        }
    }

    private func form(_ groups: [FontFeatureGroup]) -> some View {
        Form {
            ForEach(groups) { group in
                let isFirst = group.id == groups.first?.id
                if group.kind == .other {
                    let isOpen = showsOther || groups.count == 1
                    Section {
                        if isOpen { ForEach(group.controls) { row($0) } }
                    } header: {
                        HStack {
                            otherHeader(group, isOpen: isOpen).disabled(groups.count == 1)
                            if isFirst { resetAllButton }
                        }
                    }
                } else {
                    Section {
                        ForEach(group.controls) { row($0) }
                    } header: {
                        HStack {
                            Text(group.name)
                            if isFirst {
                                Spacer()
                                resetAllButton
                            }
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
    }

    @ViewBuilder private func row(_ control: FontFeatureGroup.Control) -> some View {
        let chosen = control.chosen(in: settings)
        if control.isSwitch {
            Toggle(isOn: Binding { chosen.id == control.choices[1].id } set: { choose(control.choices[$0 ? 1 : 0], in: control) }) {
                label(control.name, tag: control.choices[1].tag ?? control.choices[0].tag)
            }
            .toggleStyle(.switch)
        } else {
            Picker(selection: Binding { chosen.id } set: { id in
                if let choice = control.choices.first(where: { $0.id == id }) { choose(choice, in: control) }
            }) {
                ForEach(control.choices) { choice in
                    (choice.tag.map { Text("\(choice.name)  ") + Text($0).foregroundStyle(.secondary) } ?? Text(choice.name))
                        .tag(choice.id)
                }
            } label: {
                label(control.name, tag: nil)
            }
            .pickerStyle(.menu)
        }
    }

    private func label(_ name: String, tag: String?) -> some View {
        HStack(spacing: 6) {
            Text(name).lineLimit(1)
            if let tag { Text(tag).foregroundStyle(.secondary) }
        }
    }

    private func otherHeader(_ group: FontFeatureGroup, isOpen: Bool) -> some View {
        Button {
            showsOther.toggle()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(isOpen ? 90 : 0))
                Text(group.name)
                Text(group.controls.count.plain).foregroundStyle(.secondary)
                Spacer()
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(isOpen ? "Collapse other features" : "Show other features")
    }

    private var resetAllButton: some View {
        Button("Reset All") { model.familyFeatures[family.id] = nil }
            .buttonStyle(.borderless)
            .disabled(settings.isEmpty)
            .help("Turn every feature back to the font’s default")
    }

    private var settings: [FeatureSetting] { model.familyFeatures[family.id] ?? [] }

    private func choose(_ choice: FontFeatureGroup.Choice, in control: FontFeatureGroup.Control) {
        let list = control.choosing(choice, in: settings)
        model.familyFeatures[family.id] = list.isEmpty ? nil : list
    }
}

struct FileFace: Hashable {
    let id: FaceID
    let generation: Int

    init(_ face: FontFace) {
        id = face.id
        generation = FontLoader.shared.generation(of: face.path)
    }
}

struct Loaded<Value> {
    let id: AnyHashable
    let value: Value
}

extension View {
    func loading<ID: Hashable, Value>(_ state: Binding<Loaded<Value>?>, for id: ID, cached: @escaping @MainActor () -> Value? = { nil },
                                      _ work: @escaping @MainActor () async -> Value) -> some View {
        let useCached = {
            if state.wrappedValue?.id != AnyHashable(id), let value = cached() { state.wrappedValue = Loaded(id: id, value: value) }
        }
        return onAppear(perform: useCached)
            .onChange(of: id) { useCached() }
            .task(id: id) {
                guard state.wrappedValue?.id != AnyHashable(id) else { return }
                let value = await work()
                if !Task.isCancelled { state.wrappedValue = Loaded(id: id, value: value) }
            }
            .task(id: id) {
                guard state.wrappedValue?.id != AnyHashable(id) else { return }
                try? await Task.sleep(for: .milliseconds(250))
                if !Task.isCancelled, state.wrappedValue?.id != AnyHashable(id) { state.wrappedValue = nil }
            }
    }
}

private extension View {
    @ViewBuilder func tabsPickerStyle() -> some View {
        if #available(macOS 27, *) { pickerStyle(.tabs) } else { pickerStyle(.segmented) }
    }
}
