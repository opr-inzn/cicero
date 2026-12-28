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
    // ScrollViewProxy, not .scrollPosition: in a sectioned LazyVGrid, SwiftUI's ScrollPosition jumps to the top when any view inside updates, such as on window resign-key or click.
    let proxy: ScrollViewProxy
    let order: FamilyOrder
    var reflowsOnResize = true
    var rowHeight: CGFloat?
    var recentMoves: Int?
    @State private var scroll = ScrollViewRef()
    @State private var tracker = ScrollOrderTracker()
    @State private var topID: String?
    @State private var topItem: String?
    @State private var isAtTop = true
    @State private var width: CGFloat = 0
    @State private var held: Held?
    @State private var rowHold: RowHold?
    @State private var settling: Task<Void, Never>?
    @State private var hasAppeared = false
    @State private var beforeSearch: SearchSnapshot?
    private static var closedAt: (items: Set<SidebarItem>, id: String)?
    private static var isClosing = false

    private struct SavedOffset {
        var y: CGFloat
        var width: CGFloat
    }

    private struct InsetPlace: Equatable {
        var y: CGFloat
        var top: CGFloat
    }

    private struct RowHold {
        var y: CGFloat
        var token = UUID()
    }

    private struct Held {
        var id: String
        var item: String?
        var offset: SavedOffset?
        var usedOffset = false
        var appliedY: CGFloat?
    }

    private struct PreviewSnapshot: Equatable {
        var size: Double
        var sampleText: String
        var gridLineSpacing: Double
        var rowHeight: CGFloat?

        init(_ preview: PreviewSettings, rowHeight: CGFloat?) {
            size = preview.size
            self.rowHeight = rowHeight
            sampleText = preview.sampleText
            gridLineSpacing = preview.gridLineSpacing
        }
    }

    private struct SearchSnapshot {
        var items: Set<SidebarItem>
        var id: String?
        var y: CGFloat?
        var width: CGFloat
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
                if !SearchState(model).isActive {
                    tracker.unfilteredOrder = new
                    tracker.unfilteredFingerprint = model.shownLibrary.fingerprint
                }
            }
            // Needs .scrollTargetLayout() on the content, and macOS 26 can report visible IDs out of layout order.
            .onScrollTargetVisibilityChange(idType: String.self) { items in
                let ids = items.map(AppModel.familyID)
                tracker.visibleIDs = Set(ids)
                if model.showsTemporary {
                    let visible = Set(items)
                    topItem = model.temporaryRows.first { visible.contains($0.itemID) }?.itemID
                    if let topItem {
                        topID = AppModel.familyID(ofItem: topItem)
                        if !SearchState(model).isActive { tracker.unfilteredTopID = topID }
                    }
                    return
                }
                let dir = libraryOrderDirection
                if let first = tracker.first(among: ids, in: order, library: dir != nil ? model.shownLibrary : nil, ascending: dir ?? true) {
                    topID = first
                    if !SearchState(model).isActive { tracker.unfilteredTopID = first }
                }
            }
            .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.contentInsets.top < 1 } action: { _, new in
                isAtTop = new
                if !SearchState(model).isActive { tracker.unfilteredIsAtTop = new }
            }
            // Reported before the visible families update, so `topID` is still the one from before.
            .onScrollGeometryChange(for: CGFloat.self) { $0.containerSize.width - $0.contentInsets.leading - $0.contentInsets.trailing } action: { old, new in
                guard reflowsOnResize else { return }
                width = new
                if !SearchState(model).isActive { tracker.unfilteredWidth = new }
                guard old > 0, new > 0, abs(new - old) >= 0.5 else { return }
                keep()
            }
            .onScrollGeometryChange(for: InsetPlace.self) { InsetPlace(y: $0.contentOffset.y, top: $0.contentInsets.top) } action: { old, new in
                let delta = new.top - old.top
                if abs(delta) < 0.5 {
                    let isSelf = tracker.selfMoveTarget.map { abs(new.y - $0) < 1 } ?? false
                    tracker.selfMoveTarget = nil
                    tracker.lastIdleMove = !tracker.isScrolling && !isSelf && abs(new.y - old.y) >= 0.5 ? (old.y, new.y, .now) : nil
                    if !SearchState(model).isActive { tracker.unfilteredY = scroll.y }
                    return
                }
                // Changing the top inset shifts the scroll offset by its height, and in a grid SwiftUI sometimes bounces the offset by the same amount right before the inset grows.
                let baseY = tracker.selfMoveTarget ?? old.y
                tracker.selfMoveTarget = nil
                let preBounce = delta > 0 ? tracker.lastIdleMove.flatMap {
                    Date.now.timeIntervalSince($0.date) < 0.2 && abs($0.to - baseY) < 1 && abs($0.to - $0.from - delta) < 1 ? $0.from : nil
                } : nil
                tracker.lastIdleMove = nil
                let anchorY = preBounce ?? baseY
                let insetShifted = if delta > 0 {
                    new.y + new.top >= 1 && abs(new.y - (baseY - delta)) < 1
                } else {
                    new.y > baseY + 0.5 && new.y <= baseY - delta + 1
                }
                if anchorY + old.top >= 1, insetShifted, abs(new.y - anchorY) >= 1 {
                    scrollTo(y: anchorY)
                }
                if var moved = held, moved.appliedY != nil {
                    moved.appliedY = scroll.y
                    held = moved
                }
                if !SearchState(model).isActive { tracker.unfilteredY = scroll.y }
                if held?.offset != nil { applyHeld() }
                // The scroll view keeps its offset as the rules panel grows, which leaves the first row under the panel.
                if SearchState(model).isActive || model.isRulesPanelShown, held == nil, let y = scroll.y, y + min(old.top, new.top) < 1 { toTop() }
            }
            .onScrollGeometryChange(for: CGFloat.self) { $0.contentSize.height } action: { old, new in
                guard abs(new - old) >= 0.5 else { return }
                if rowHold != nil { applyRowHold() }
                if held != nil { applyHeld() }
            }
            .onScrollPhaseChange { _, phase in
                let active = phase == .interacting || phase == .decelerating
                tracker.isScrolling = active
                if active {
                    tracker.lastIdleMove = nil
                    clearHeld()
                    rowHold = nil
                }
            }
            .onChange(of: model.selectedItems) {
                beforeSearch = nil
                endHolds()
                topID = nil
                tracker.unfilteredTopID = nil
                tracker.unfilteredY = nil
                tracker.unfilteredIsAtTop = true
                tracker.unfilteredWidth = width
                tracker.lastIdleMove = nil
                tracker.selfMoveTarget = nil
                DispatchQueue.main.async { syncUnfiltered() }
            }
            .onChange(of: model.selectedIDs) { endHolds() }
            .onChange(of: model.selectedStyles) { endHolds() }
            .onChange(of: model.shownSort) { endHolds() }
            .onChange(of: model.sortsAscending) { endHolds() }
            .onChange(of: model.scrollsToTop) { endHolds() }
            .onChange(of: model.jumpTargets) { endHolds() }
            .onChange(of: recentMoves) { old, new in
                if old != nil, new != nil { keep() }
            }
            .onChange(of: rowHeight) { old, new in
                clearHeld()
                guard let old, let new, old > 0, !isAtTop, let view = scroll.view, view.contentView.isFlipped else { return }
                let top = view.contentView.contentInsets.top
                let hold = RowHold(y: ((rowHold?.y ?? view.contentView.bounds.origin.y) + top) * new / old - top)
                rowHold = hold
                DispatchQueue.main.async { applyRowHold() }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                    if rowHold?.token == hold.token { rowHold = nil }
                }
            }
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
                rowHold = nil
                if !old.isActive, new.isActive {
                    // SwiftUI can run layout and report search-result visibility before this onChange fires, so read the last unfiltered scroll state.
                    let id = tracker.unfilteredIsAtTop ? nil : tracker.unfilteredTopID
                    let base = tracker.unfilteredOrder
                    let dir = libraryOrderDirection
                    let useLibrary = dir != nil && tracker.unfilteredFingerprint == model.shownLibrary.fingerprint
                    let index = id.flatMap { id in base.flatMap { tracker.position(of: id, in: $0, library: useLibrary ? model.shownLibrary : nil, ascending: dir ?? true) } }
                    let prefix = index.flatMap { i in base.map { Self.prefixFingerprint(before: i, in: $0.families, sort: model.shownSort) } }
                    beforeSearch = SearchSnapshot(
                        items: model.selectedItems, id: id, y: tracker.unfilteredIsAtTop ? nil : tracker.unfilteredY,
                        width: tracker.unfilteredWidth,
                        sort: model.shownSort, ascending: model.sortsAscending, similar: model.similarFamilyID,
                        preview: PreviewSnapshot(preview, rowHeight: rowHeight), count: base?.families.count, index: index, prefix: prefix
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
                                before.preview == PreviewSnapshot(preview, rowHeight: rowHeight),
                                before.count == order.families.count,
                                let index = position(of: id),
                                before.index == index,
                                before.prefix == Self.prefixFingerprint(before: index, in: order.families, sort: model.shownSort) {
                                SavedOffset(y: y, width: before.width)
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
        if settling == nil { held = isAtTop ? nil : topID.map { Held(id: $0, item: topItem) } }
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
        if let offset = current.offset, !reflowsOnResize || abs(width - offset.width) < 0.5 {
            current.usedOffset = true
            scrollTo(y: offset.y)
            current.appliedY = scroll.y
            held = current
        } else {
            current.usedOffset = false
            current.appliedY = nil
            held = current
            proxy.scrollTo(model.showsTemporary ? current.item ?? model.itemID(of: current.id) : current.id, anchor: .topLeading)
        }
    }

    private func scrollTo(y: CGFloat) {
        let before = scroll.y
        scroll.scrollTo(y: y)
        if let before, let after = scroll.y, abs(after - before) >= 0.5 {
            tracker.selfMoveTarget = after
        }
    }

    private var libraryOrderDirection: Bool? {
        guard model.listsInLibraryOrder else { return nil }
        switch model.shownSort {
        case nil: return true
        case .name: return model.sortsAscending
        default: return nil
        }
    }

    private func position(of id: String) -> Int? {
        let dir = libraryOrderDirection
        return tracker.position(of: id, in: order, library: dir != nil ? model.shownLibrary : nil, ascending: dir ?? true)
    }

    private func syncUnfiltered() {
        guard !SearchState(model).isActive else { return }
        tracker.unfilteredOrder = order
        tracker.unfilteredFingerprint = model.shownLibrary.fingerprint
        tracker.unfilteredTopID = topID.flatMap { position(of: $0) != nil ? $0 : nil }
        tracker.unfilteredIsAtTop = scroll.isAtTop ?? isAtTop
        tracker.unfilteredY = scroll.y
        tracker.unfilteredWidth = width
    }

    private func toTop() {
        guard model.jumpTargets == nil, !FamilyKeys.jumpedRecently else { return }
        endHolds()
        tracker.lastIdleMove = nil
        tracker.selfMoveTarget = nil
        proxy.scrollTo(ScrollTop.id, anchor: .topLeading)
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
               position(of: finished.id) != nil,
               topID != finished.id || !tracker.visibleIDs.contains(finished.id),
               model.jumpTargets == nil, !FamilyKeys.jumpedRecently {
                restore(finished.id)
            }
        }
    }

    private func applyRowHold() {
        guard let hold = rowHold else { return }
        scroll.scrollTo(y: hold.y)
    }

    private func clearHeld() {
        settling?.cancel()
        settling = nil
        held = nil
    }

    private func endHolds() {
        clearHeld()
        rowHold = nil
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
    var unfilteredFingerprint: Int?
    var unfilteredTopID: String?
    var unfilteredY: CGFloat?
    var unfilteredIsAtTop = true
    var unfilteredWidth: CGFloat = 0
    var isScrolling = false
    var lastIdleMove: (from: CGFloat, to: CGFloat, date: Date)?
    var selfMoveTarget: CGFloat?

    func position(of id: String, in order: FamilyOrder, library: Library?, ascending: Bool) -> Int? {
        if let library {
            return Self.libraryOrderIndex(of: id, in: order.families, library: library, ascending: ascending)
        }
        return map(for: order)[id]
    }

    func first(among ids: [String], in order: FamilyOrder, library: Library?, ascending: Bool) -> String? {
        let positions = library == nil ? map(for: order) : nil
        var bestID: String?
        var bestIndex = Int.max
        for id in ids {
            let index = if let library { Self.libraryOrderIndex(of: id, in: order.families, library: library, ascending: ascending) } else { positions?[id] }
            if let index, index < bestIndex {
                bestIndex = index
                bestID = id
            }
        }
        return bestID
    }

    private static func libraryOrderIndex(of id: String, in families: [Family], library: Library, ascending: Bool) -> Int? {
        guard let target = library.position(of: id) else { return nil }
        if families.count == library.families.count {
            let index = ascending ? target : (families.count - 1 - target)
            return families.indices.contains(index) && families[index].id == id ? index : nil
        }
        var low = 0, high = families.count - 1
        while low <= high {
            let mid = (low + high) >> 1
            guard let midPos = library.position(of: families[mid].id) else { return nil }
            if midPos == target { return families[mid].id == id ? mid : nil }
            if ascending ? (midPos < target) : (midPos > target) {
                low = mid + 1
            } else {
                high = mid - 1
            }
        }
        return nil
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
        if let open = model.openFamily {
            FamilyInfo(family: open, face: open.regular)
        } else if model.selectedStyles.count > 1 {
            EmptyState("\(model.selectedStyles.count.plain) Styles Selected", systemImage: "info.circle",
                       description: Text("Select a single family to see its info."))
        } else if let selected = model.selectedStyle, let family = model.family(selected.familyID),
                  let face = family.faces.first(where: { $0.id == selected.faceID }) {
            FamilyInfo(family: family, face: face, showsStyle: true)
        } else if let family = model.inspectedFamily {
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

    private var location: String? {
        guard model.syncOn, model.waitingForLibrary == nil else { return nil }
        let online = model.library.onlineOnlyFamilies[family.id] ?? []
        let paths = showsStyle ? online.filter { $0 == face.face.path || face.otherCopies.contains($0) } : online
        switch model.engine.syncLocation(showsStyle ? [face] : family.faces, records: model.data.records, onlineOnly: paths) {
        case .local: return String(localized: "Local")
        case .synced: return String(localized: "Synced")
        case .partial: return String(localized: "Partly Synced")
        case nil: return nil
        }
    }

    let family: Family
    let face: LibraryFace
    var showsStyle = false

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(family.name)
                        .font(.headline)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    if let location {
                        Spacer(minLength: 0)
                        Tag(text: location, tint: .secondary).fixedSize()
                    }
                }
                if showsStyle {
                    Text(face.face.styleName)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding([.horizontal, .top], 16)
            Spacer().frame(height: 12)
            Divider()
            ScrollView { InfoRows(family: family, face: face, showsStyle: showsStyle) }
        }
    }
}

private struct InfoRows: View {
    @Environment(AppModel.self) private var model
    let family: Family
    let face: LibraryFace
    let showsStyle: Bool
    @State private var info: Loaded<CiceroCore.FontInfo>?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            NoteRow(family: family)
            row(String(localized: "Status"), face.state.label)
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
                    label(String(localized: "Location"))
                    Text(face.face.path).font(.callout).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    Button("Reveal in Finder") { model.reveal(paths: [face.face.path]) }
                        .controlSize(.small)
                        .padding(.top, 2)
                }
            }
            if !face.otherCopies.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    label(String(localized: "Other Copies"))
                    ForEach(face.otherCopies, id: \.self) { path in
                        Button(path) { model.reveal(paths: [path]) }
                            .buttonStyle(.link)
                            .font(.callout)
                            .multilineTextAlignment(.leading)
                    }
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .loading($info, for: model.fileFace(face.face), cached: { [face = face.face] in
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

private func changeHeader(_ title: LocalizedStringKey, @ViewBuilder items: () -> some View) -> some View {
    HStack {
        Text(title).font(.caption).foregroundStyle(.secondary)
        Spacer()
        Menu("Change", content: items)
            .menuStyle(.button)
            .buttonStyle(.borderless)
            .controlSize(.small)
            .fixedSize()
    }
}

private struct ClassificationRow: View {
    @Environment(AppModel.self) private var model
    let family: Family

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            changeHeader("Classification") { ClassificationMenuItems(families: [family], model: model) }
            Text(Classification.localizedName(model.classificationName(of: family))).font(.callout)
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
            changeHeader("Tags") { TagMenuItems(families: [family], model: model) }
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
                    .help(stars == rating ? String(localized: "Remove rating") : Rating.description(stars))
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
    @State private var editor = UUID()
    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Note").font(.caption).foregroundStyle(.secondary)
            TextField("Note", text: $text, prompt: Text("Add a note"), axis: .vertical)
                .noAutoFill()
                .textFieldStyle(.plain)
                .font(.callout)
                .lineLimit(1...12)
                .focused($isFocused)
                .labelsHidden()
                .onKeyPress(.return, action: newLine)
                .onKeyPress(.escape) {
                    guard isFocused, !isComposing else { return .ignored }
                    isFocused = false
                    return .handled
                }
        }
        .onAppear(perform: load)
        .onChange(of: family.id) {
            save()
            load()
        }
        .onChange(of: model.note(of: family)) { if editing == family.id, !isComposing, !isFocused || text == loaded { load() } }
        .onChange(of: isFocused) { if !isFocused { save(); load() } }
        .onChange(of: text) {
            model.noteDraft = text == loaded ? nil : editing.map { (family: $0, text: text) }
            if text != loaded { model.syncEditors.insert(editor) } else { model.syncEditors.remove(editor) }
        }
        .onDisappear { save(); model.syncEditors.remove(editor) }
        .task(id: text) {
            repeat { try? await Task.sleep(for: .seconds(1)) } while !Task.isCancelled && isComposing
            if !Task.isCancelled { save() }
        }
    }

    private var isComposing: Bool { isFocused && (NSApp.keyWindow?.firstResponder as? NSTextView)?.hasMarkedText() == true }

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
        defer { model.syncEditors.remove(editor) }
        guard text != loaded, let editing else { return }
        model.setNote(text, forFamily: editing)
        loaded = model.data.familyNotes[editing] ?? ""
        model.noteDraft = nil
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
    func loading<ID: Hashable, Value>(_ state: Binding<Loaded<Value>?>, for id: ID, cached: @escaping @MainActor () -> Value?,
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

