import CiceroCore
import SwiftUI

struct FontGrid: View {
    @Environment(AppModel.self) private var model
    @Environment(PreviewSettings.self) private var preview
    @Environment(\.infoPanelShown) private var infoShown
    @Environment(\.displayScale) private var scale
    @Environment(\.ignoresStartFocus) private var ignoresStartFocus
    @State private var covered = CoveredRoom()
    @State private var uncoverings = 0
    let families: [Family]
    @State private var anchor = SelectionAnchor()
    @State private var readAhead = ReadAhead()
    @FocusState private var focused: Bool
    @Binding var gridRoom: GridRoom
    @Binding var visibleHeight: CGFloat
    @State private var shown: Shown?

    static let spacing: CGFloat = 12
    static let padding: CGFloat = 10
    static let verticalPadding: CGFloat = 14
    static let mostColumns = 5
    static let sampleHeightPerWidth: CGFloat = 0.36

    struct Measure {
        private struct Key: Hashable {
            var sample: String
            var size: Double
        }
        private static var cache: [Key: Measure] = [:]

        var above: CGFloat
        var below: CGFloat
        var width: CGFloat

        static func of(_ sample: String, size: Double) -> Measure {
            let key = Key(sample: sample, size: size)
            if let cached = cache[key] { return cached }
            let value = Measure(sample, size: size)
            if cache.count >= 32 { cache.removeAll(keepingCapacity: true) }
            cache[key] = value
            return value
        }

        init(_ sample: String, size: Double) {
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: sample, attributes: [.font: NSFont.systemFont(ofSize: size)]))
            let ink = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
            above = ink.isEmpty ? size * 0.7 : max(ink.maxY, 0)
            below = ink.isEmpty ? 0 : max(-ink.minY, 0)
            width = CTLineGetTypographicBounds(line, nil, nil, nil)
        }

        func height(size: Double) -> CGFloat { above + below + size * 0.25 + 44 }

        func fit(size: Double, ratio: CGFloat?, restingTile: CGFloat, drawn: Double) -> SampleFit {
            let room = minimumWidth(size: size, ratio: ratio) - padding * 2 - 8
            return SampleFit(width: max(1, min(room, restingTile - padding * 2 - 8)), factor: drawn / size)
        }

        var baselineBelowCentre: CGFloat { (above - below) / 2 }

        func minimumWidth(size: Double, ratio: CGFloat?) -> CGFloat {
            max(size + 186, width * 1.1 + padding * 2 + 8, (ratio ?? 0) * size + padding * 2 + 8)
        }
    }

    static func infoPanelNarrowing(shown: CGFloat, scale: CGFloat) -> CGFloat {
        InfoPanelOverlay.room(shown: shown, scale: scale) + cardsTrailing(infoShown: shown, scale: scale) - InfoPanelOverlay.top
    }

    static func cardsTrailing(infoShown: CGFloat, scale: CGFloat) -> CGFloat {
        let beside = spacing - InfoPanelOverlay.gap
        return ((InfoPanelOverlay.top + (beside - InfoPanelOverlay.top) * infoShown) * scale).rounded() / scale
    }

    var body: some View {
        let known = shown ?? SampleWidths.shared.ratio(forText: sampleText).map { Shown(text: sampleText, ratio: $0) }
        let shown = known ?? Shown(text: sampleText, ratio: SampleWidths.shared.listRatio)
        let measure = Measure.of(PreviewVariable.filled(shown.text, family: "Family", style: "Regular", name: "Family Name"), size: preview.size)
        let ratio = shown.ratio
        let (count, tile, restingTile) = layout(minimum: measure.minimumWidth(size: preview.size, ratio: ratio))
        let wraps = count == 1
        let sampleHeight = wraps ? measure.height(size: preview.size) : max(measure.height(size: preview.size), restingTile * Self.sampleHeightPerWidth)
        let factor = tile != restingTile ? tile / restingTile : nil
        let restingInner = max(1, restingTile - Self.padding * 2)
        let slide = wraps && factor != nil
            ? SlideScale(restingWidth: restingInner, scale: max(1, tile - Self.padding * 2) / restingInner)
            : nil
        let fit = measure.fit(size: preview.size, ratio: ratio, restingTile: restingTile,
                              drawn: factor.map { GridScale.drawn(preview.size, factor: $0) } ?? preview.size)
        let inputs = Self.sampleInputs(model: model, preview: preview)
        let pinned = model.similarFamilyID.flatMap { id in families.first?.id == id ? families.first : nil }
        let rowWidth = CGFloat(count) * (tile + Self.spacing) - Self.spacing
        let groups = model.showsTemporary ? model.temporaryGroups(model.temporaryRows) : model.showsRecentDates ? model.recentGroups : FamilyGroup.groups(pinned == nil ? families[...] : families.dropFirst(), sort: model.shownSort)
        let recentMoves = model.showsRecentDates ? model.recentArrivals.moves : nil
        ScrollViewReader { proxy in
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(tile), spacing: Self.spacing), count: count), spacing: Self.spacing) {
                    ForEach(groups) { group in
                        Section {
                            ForEach(group.families, id: group.temporary == .earlier ? \.earlierID : \.id) { family in
                                Tile(family: family, sampleText: shown.text, sampleHeight: sampleHeight, baselineBelowCentre: measure.baselineBelowCentre, fit: fit,
                                     wraps: wraps, slide: slide, model: model)
                                    .modifier(FamilyItem(family: family, order: FamilyOrder(families), model: model, anchor: $anchor, itemID: group.itemID(of: family)) { focused = true })
                                    .onAppear { readAhead.around(family, in: families) }
                            }
                        } header: {
                            if group.title != nil { FamilyGroupHeader(group: group, isFirst: group.id == groups.first?.id) }
                        }
                    }
                }
                .scrollTargetLayout()
                // A new grid for Temporary and for the dates in Recents: a lazy grid keeps the old contents of a tile whose id moves to another section.
                .id(model.showsTemporary ? -1 : recentMoves.map { $0 + 1 } ?? 0)
                .opacity(known == nil ? 0 : 1)
                .frame(width: rowWidth)
                // As wide as the scroll view leaves, never the tiles': measured from the tiles, a grid as wide as before the Info panel opened kept its columns and pushed the window's panes aside.
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: GridRoom.self) { [infoShown, padding = InfoPanelOverlay.top] in
                    GridRoom(width: $0.size.width, infoShown: infoShown, start: $0.frame(in: .global).minX - padding)
                } action: { room in
                    if room.width > 0, room != gridRoom { gridRoom = room }
                }
                .padding(pinned == nil ? [.leading, .vertical] : [.leading, .bottom], InfoPanelOverlay.top)
                .padding(.trailing, FontGrid.cardsTrailing(infoShown: infoShown, scale: scale))
                .scrollTopAnchor()
                .modifier(DeselectsOnEmptyClick(model: model, height: visibleHeight) { focused = true })
            }
            .modifier(PinnedBar(isShown: pinned != nil, infoShown: infoShown, scale: scale) {
                if let pinned {
                    Tile(family: pinned, sampleText: shown.text, sampleHeight: measure.height(size: preview.size), baselineBelowCentre: measure.baselineBelowCentre, fit: fit,
                         wraps: false, slide: nil, model: model)
                        .modifier(FamilyItem(family: pinned, order: FamilyOrder(families), model: model, anchor: $anchor) { focused = true })
                        .frame(width: rowWidth)
                        .opacity(known == nil ? 0 : 1)
                }
            })
            .visibleHeight($visibleHeight)
            .task(id: inputs) { await measureSamples(inputs) }
            .onChange(of: factor, initial: true) { GridScale.shared.factor = factor }
            .modifier(HoldsRoomCovered(covered: covered) { uncoverings += 1 })
            .onDisappear { GridScale.shared.factor = nil }
            .modifier(KeepsTopOnResize(proxy: proxy, order: FamilyOrder(families), recentMoves: recentMoves))
            .background(Color.canvas)
            .focusable(!ignoresStartFocus || focused)
            .focused($focused)
            .focusEffectDisabled()
            .modifier(TakesStartFocus(focused: $focused))
            .modifier(FamilyKeys(order: FamilyOrder(families), anchor: $anchor, proxy: proxy, layout: .grid(columns: count, groups: FamilyGroup.starts(groups)), pinned: pinned?.id))
        }
    }

    private var sampleText: String { Self.sampleText(preview) }

    static func sampleInputs(model: AppModel, preview: PreviewSettings) -> Int {
        var hasher = Hasher()
        hasher.combine(model.library.fingerprint)
        hasher.combine(model.listsSystemFonts)
        hasher.combine(model.listsCreativeCloudFonts)
        hasher.combine(preview.sampleText)
        return hasher.finalize()
    }

    static func sampleText(_ preview: PreviewSettings) -> String {
        preview.sampleText.isEmpty ? PreviewSettings.tileSample : preview.sampleText
    }

    static func samples(model: AppModel, text: String, priority: TaskPriority) async -> [SampleWidths.Sample] {
        let families = model.library.families, data = model.data
        let axes = model.familyAxes.mapValues { (face: $0.face, values: $0.values) }
        return await Task.detached(priority: priority) {
            SampleWidths.measured(of: families.filter(data.lists)).map { family in
                let (style, weight) = family.previewStyle(for: SearchQuery(""))
                let variations = axes[family.id].flatMap { style.hasID($0.face) ? $0.values : nil } ?? [:]
                return SampleWidths.Sample(face: style.face, family: family.name, text: text, weight: weight, variations: variations, features: [])
            }
        }.value
    }

    private func measureSamples(_ inputs: Int) async {
        let text = sampleText
        if let ratio = SampleWidths.shared.ratio(for: inputs) {
            shown = Shown(text: text, ratio: ratio)
            return
        }
        if let shown, shown.text != text {
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
        }
        let priority: TaskPriority = SampleWidths.shared.ratio(forText: text) != nil ? .utility : .userInitiated
        let samples = await Self.samples(model: model, text: text, priority: priority)
        guard !Task.isCancelled else { return }
        let meanwhile = Task {
            try? await Task.sleep(for: .milliseconds(300))
            if !Task.isCancelled { shown = Shown(text: text, ratio: SampleWidths.shared.ratio(forText: text) ?? SampleWidths.shared.listRatio) }
        }
        defer { meanwhile.cancel() }
        // A `Task` isn't cancelled with the one that made it: left to run, it would show this text after newer text.
        let scriptSamples = model.scriptSamples
        let ratio = await withTaskCancellationHandler {
            await SampleWidths.shared.measure(inputs, text: text, samples: samples, scriptSamples: scriptSamples)
        } onCancel: {
            meanwhile.cancel()
        }
        guard !Task.isCancelled else { return }
        shown = Shown(text: text, ratio: ratio)
    }

    private func layout(minimum: CGFloat) -> (columns: Int, width: CGFloat, restingWidth: CGFloat) {
        let gridWidth = gridRoom.width
        _ = uncoverings
        let current = gridRoom.start.map(SidebarRoom.shared.hiddenWidth) ?? 0
        let hidden = covered.hidden ?? current
        let resting = gridWidth + Self.infoPanelNarrowing(shown: gridRoom.infoShown, scale: scale) - hidden
        guard gridWidth > 0, resting > 0 else { return (1, minimum, minimum) }
        let count = min(Self.mostColumns, max(1, Int((resting + Self.spacing) / (minimum + Self.spacing))))
        let width = { (row: CGFloat) in max(1, (row - Self.spacing * CGFloat(count - 1)) / CGFloat(count)) }
        return (count, width(gridWidth), width(resting))
    }

    nonisolated struct GridRoom: Equatable {
        var width: CGFloat
        var infoShown: CGFloat
        var start: CGFloat?
    }

    struct Shown {
        var text: String
        var ratio: CGFloat?
    }
}

private final class CoveredRoom {
    var hidden: CGFloat?
}

private struct HoldsRoomCovered: ViewModifier {
    let covered: CoveredRoom
    let moved: () -> Void
    @Environment(\.isCovered) private var isCovered

    func body(content: Content) -> some View {
        content.onChange(of: isCovered, initial: true) {
            let held = covered.hidden, now = SidebarRoom.shared.hiddenWidth
            covered.hidden = isCovered ? now : nil
            if !isCovered, let held, held != now { moved() }
        }
    }
}

@Observable
final class GridScale {
    static let shared = GridScale()
    var factor: CGFloat?

    static func drawn(_ size: Double, factor: CGFloat) -> Double {
        max(1, (size * factor + 1e-6).rounded(.down))
    }

    static func chosen(drawing drawn: Double, factor: CGFloat) -> Double {
        (drawn / factor - 1e-6).rounded(.up)
    }
}

@Observable
final class SidebarRoom {
    static let shared = SidebarRoom()
    var detailStart: CGFloat? {
        didSet { moved() }
    }
    var sidebar: CGRect? {
        didSet {
            if let sidebar, sidebar.minX > inset { inset = sidebar.minX }
            moved()
        }
    }
    // Set from AppKit the moment the sidebar starts to slide: SwiftUI's column visibility changes only once it has, and on macOS 15 SwiftUI's sidebar stays put while AppKit's view around it narrows.
    private(set) var isCollapsed = false
    @ObservationIgnored private(set) var changedByHand = false
    @ObservationIgnored private var isSetting = false
    private var isShowing = false
    private var beside: CGFloat?
    private var inset: CGFloat = 0
    @ObservationIgnored private var observation: NSKeyValueObservation?
    @ObservationIgnored private weak var item: NSSplitViewItem?
    @ObservationIgnored private var settling: Task<Void, Never>?

    var hiddenWidth: CGFloat { detailStart.map(hiddenWidth) ?? 0 }

    // With the start measured together with a view's width: detailStart can come a frame before or after it, and the count of columns would flicker.
    func hiddenWidth(from start: CGFloat) -> CGFloat {
        guard let room else { return 0 }
        let hidden = room - start
        return hidden >= 1 ? hidden : 0
    }

    var isSliding: Bool {
        guard isCollapsed || isShowing, let room, let detailStart else { return false }
        return room - detailStart >= 1 && detailStart >= 0.5
    }

    private var room: CGFloat? {
        sidebar.map { $0.width + (beside ?? inset) }
    }

    func setCollapsed(_ collapsed: Bool) {
        guard let item, item.isCollapsed != collapsed else { return }
        let window = item.viewController.view.window ?? TextEditingKeys.mainWindow, frame = window?.frame
        isSetting = true
        // Not toggleSidebar: SwiftUI hears of that only after the slide, and a resize meanwhile puts its old state back, which leaves the content wider than the window.
        item.isCollapsed = collapsed
        isSetting = false
        // AppKit widens the window by the sidebar's width in there, whatever the item's collapseBehavior says.
        if let window, let frame, window.frame != frame { window.setFrame(frame, display: true) }
    }

    func watch(_ item: NSSplitViewItem) {
        self.item = item
        changedByHand = false
        isCollapsed = item.isCollapsed
        observation = item.observe(\.isCollapsed, options: [.new]) { [weak self] _, change in
            guard let collapsed = change.newValue else { return }
            MainActor.assumeIsolated { self?.collapsedChanged(collapsed) }
        }
    }

    private func collapsedChanged(_ collapsed: Bool) {
        guard collapsed != isCollapsed else { return }
        if collapsed, !isShowing { measureBeside() }
        changedByHand = !isSetting
        isCollapsed = collapsed
        isShowing = !collapsed
        if isShowing { settleSoon() }
    }

    private func moved() {
        if isShowing {
            if let room, let detailStart, detailStart >= room - 0.5 { isShowing = false } else { settleSoon() }
        }
        if !isCollapsed, !isShowing { measureBeside() }
    }

    private func measureBeside() {
        guard let sidebar, let detailStart, detailStart >= 1 else { return }
        beside = detailStart - sidebar.width
    }

    private func settleSoon() {
        settling?.cancel()
        settling = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, let self, isShowing else { return }
            isShowing = false
            moved()
        }
    }
}

struct SidebarItemReader: NSViewRepresentable {
    func makeNSView(context: Context) -> ReaderView { ReaderView() }
    func updateNSView(_ view: ReaderView, context: Context) {}

    final class ReaderView: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil else { return }
            var view = superview
            while let current = view, !(current is NSSplitView) { view = current.superview }
            guard let controller = (view as? NSSplitView)?.delegate as? NSSplitViewController,
                  let item = controller.splitViewItems.first(where: { $0.behavior == .sidebar }) else { return }
            SidebarRoom.shared.watch(item)
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

struct SampleFit: Equatable {
    var width: CGFloat
    var factor: CGFloat

    func scale(_ sample: SampleWidths.Sample, text: String, in font: CTFont) -> CGFloat {
        let wide = SampleWidths.ratio(of: sample, text: text, in: font) * CTFontGetSize(font)
        return (wide > width ? width / wide : 1) * factor
    }
}

private struct SlideScale: Equatable {
    var restingWidth: CGFloat
    var scale: CGFloat
}

private struct ScaledSampleLayout: Layout {
    var slide: SlideScale?

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let subview = subviews.first else { return .zero }
        guard let slide else { return subview.sizeThatFits(proposal) }
        let size = subview.sizeThatFits(ProposedViewSize(width: slide.restingWidth, height: nil))
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? size.width * slide.scale
        return CGSize(width: width, height: size.height * slide.scale)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let subview = subviews.first else { return }
        guard let slide else {
            subview.place(at: CGPoint(x: bounds.midX, y: bounds.midY), anchor: .center, proposal: ProposedViewSize(bounds.size))
            return
        }
        let size = subview.sizeThatFits(ProposedViewSize(width: slide.restingWidth, height: nil))
        subview.place(at: CGPoint(x: bounds.midX, y: bounds.midY), anchor: .center,
                      proposal: ProposedViewSize(width: slide.restingWidth, height: size.height))
    }
}

private struct OverflowingLine: Layout {
    var rightToLeft: Bool

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let size = subviews.first?.sizeThatFits(.unspecified) else { return .zero }
        return CGSize(width: proposal.width ?? size.width, height: size.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let subview = subviews.first else { return }
        let width = subview.sizeThatFits(.unspecified).width
        let x = width <= bounds.width ? bounds.midX - width / 2 : rightToLeft ? bounds.maxX - width : bounds.minX
        subview.place(at: CGPoint(x: x, y: bounds.minY), anchor: .topLeading, proposal: .unspecified)
    }

    func explicitAlignment(of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGFloat? {
        subviews.first.map { bounds.minY + $0.dimensions(in: .unspecified)[guide] }
    }
}

private struct Tile: View {
    @Environment(PreviewSettings.self) private var preview
    let family: Family
    let sampleText: String
    let sampleHeight: CGFloat
    let baselineBelowCentre: CGFloat
    let fit: SampleFit
    let wraps: Bool
    let slide: SlideScale?
    let model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 4) {
                StatusTag(family: family)
                Spacer()
                ActivationSwitch(family: family, model: model)
            }
            let (style, weight) = model.previewStyle(of: family)
            let sample = SampleWidths.Sample(face: style.face, family: family.name, text: sampleText, weight: weight,
                                             variations: model.variations(for: family, face: style.id), features: model.searchFeatures)
            let text = model.scriptSamples.text(sample.filledText, for: style.face)
            if model.library.onlineOnlyFamilies[family.id]?.contains(style.face.path) == true {
                Image(systemName: "icloud.and.arrow.down")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: sampleHeight)
            } else if wraps {
                let drawnFactor = slide == nil ? fit.factor : 1
                ScaledSampleLayout(slide: slide) {
                    FontText(
                        text: text, face: style.face,
                        size: preview.size, weight: weight, variations: sample.variations, features: sample.features, resolvesFigures: true,
                        lineLimit: nil, lineHeight: preview.size * drawnFactor * preview.gridLineSpacing / 100, scale: { _ in drawnFactor },
                        showsPlaceholder: true
                    )
                    .foregroundStyle(Color.ink)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .scaleEffect(slide?.scale ?? 1)
                }
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, minHeight: sampleHeight)
            } else {
                Color.clear
                    .frame(maxWidth: .infinity)
                    .frame(height: sampleHeight)
                    .alignmentGuide(.firstTextBaseline) { $0.height / 2 + baselineBelowCentre }
                    .overlay(alignment: Alignment(horizontal: .center, vertical: .firstTextBaseline)) {
                        OverflowingLine(rightToLeft: !text.utf8.allSatisfy { $0 < 0x80 } && CTLineCreateWithAttributedString(NSAttributedString(string: text)).isRightToLeft) {
                            FontText(
                                text: text, face: style.face,
                                size: preview.size, weight: weight, variations: sample.variations, features: sample.features, resolvesFigures: true,
                                scale: { fit.scale(sample, text: text, in: $0) }, showsPlaceholder: true
                            )
                            .foregroundStyle(Color.ink)
                        }
                        .mask { Rectangle().padding(.horizontal, -FontGrid.padding).padding(.vertical, -sampleHeight) }
                    }
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(family.name)
                        .font(.callout.weight(.medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    TagDots(dots: model.tagDots(of: family))
                    TileMarks(family: family, model: model)
                }
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    if let online = model.onlineOnlyNote(of: family) {
                        let onlineText = Self.onlineOnlyText(online)
                        Text("\(family.rangeLabel) · \(Image(systemName: "icloud.and.arrow.down")) \(onlineText)")
                            .lineLimit(1)
                            // Small, or the symbol makes the line taller than a card without it.
                            .imageScale(.small)
                            .help("\(family.rangeLabel) · \(onlineText)")
                    } else {
                        let label = model.showsTemporary && family.faces.count == 1 ? family.faces[0].face.styleName : family.rangeLabel
                        Text(label)
                            .lineLimit(1)
                            .help(label)
                    }
                    Spacer(minLength: 0)
                    HStack(alignment: .firstTextBaseline, spacing: 3) {
                        VariableTag(family: family)
                        Text(family.fileKinds)
                    }
                    .foregroundStyle(.tertiary)
                    .fixedSize()
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, FontGrid.padding)
        .padding(.vertical, FontGrid.verticalPadding)
        .modifier(SelectableCard(familyID: family.id, model: model))
    }

    private static func onlineOnlyText(_ online: OnlineOnlyCardNote) -> String {
        switch online.service {
        case .iCloudDrive: String(localized: "\(online.count.plain) in iCloud")
        case .dropbox: String(localized: "\(online.count.plain) in Dropbox")
        case .googleDrive: String(localized: "\(online.count.plain) in Google Drive")
        case .other, nil: String(localized: "\(online.count.plain) online only")
        }
    }
}

private struct TileMarks: View {
    let family: Family
    let model: AppModel

    var body: some View {
        let note = model.note(of: family), rating = model.rating(of: family)
        if note != nil || rating != nil {
            Spacer(minLength: 8)
            NoteMark(note: note)
            RatingStars(rating: rating)
        }
    }
}

private struct SelectableCard: ViewModifier {
    let familyID: String
    let model: AppModel

    func body(content: Content) -> some View {
        content.modifier(FamilyCard(isSelected: model.selectedIDs.contains(familyID)))
    }
}

struct FamilyCard: ViewModifier {
    let isSelected: Bool

    func body(content: Content) -> some View {
        content
            .background(isSelected ? AnyShapeStyle(Color.accentColor.opacity(0.14)) : AnyShapeStyle(.quaternary.opacity(0.4)), in: .rect(cornerRadius: 14))
            // Opaque, so a card dragged to the sidebar looks as it does here rather than all but see-through.
            .background(Color.canvas, in: .rect(cornerRadius: 14))
            .overlay {
                if isSelected { RoundedRectangle(cornerRadius: 14).strokeBorder(Color.accentColor, lineWidth: 2) }
            }
    }
}
