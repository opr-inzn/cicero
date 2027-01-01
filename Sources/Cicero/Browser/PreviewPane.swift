import AppKit
import CiceroCore
import SwiftUI

enum PreviewPaneSettings {
    static let isShownKey = "fontList.showsPreviewPane"
    static let heightKey = "fontList.previewPaneHeight"
    static let defaultHeight = 300.0
    static let minHeight: CGFloat = 120
    static let minListHeight: CGFloat = 160
    static let closingHeight: CGFloat = 60
    static let closedDropHeight: CGFloat = 120
    static let dividerHeight: CGFloat = 1
    static let snapDistance: CGFloat = 12

    static func shownHeight(_ saved: Double, total: CGFloat) -> CGFloat {
        guard total > 0 else { return max(CGFloat(saved), minHeight) }
        return min(max(CGFloat(saved), minHeight), maxHeight(total: total))
    }

    static func maxHeight(total: CGFloat) -> CGFloat {
        max(minHeight, total - minListHeight)
    }
}

struct PaneStyle {
    let family: Family
    let face: LibraryFace

    var id: SelectedStyle { SelectedStyle(familyID: family.id, faceID: face.id) }
}

extension AppModel {
    func selectedStyles(in families: [Family]) -> [(family: Family, face: LibraryFace)] {
        let chosen = Set(selectedStyles)
        return families.flatMap { family in
            family.faces.filter { chosen.contains(SelectedStyle(familyID: family.id, faceID: $0.id)) }.map { (family, $0) }
        }
    }

    func previewPaneStyles(in families: [Family]) -> [PaneStyle] {
        if !selectedStyles.isEmpty {
            return selectedStyles(in: families).map { PaneStyle(family: $0.family, face: $0.face) }
        }
        let shown = shownSelection
        guard !shown.isEmpty else { return [] }
        return families.filter { shown.contains($0.id) }.flatMap { family in family.faces.map { PaneStyle(family: family, face: $0) } }
    }

    func select(_ drags: [FontDrag]) -> Bool {
        let shown = Set(visibleFamilies.map(\.id))
        var styles: [SelectedStyle] = []
        var families: Set<String> = []
        for drag in drags {
            guard shown.contains(drag.family) else { continue }
            if drag.style != nil {
                if let face = family(drag.family)?.faces.first(where: drag.isStyle) {
                    styles.append(SelectedStyle(familyID: drag.family, faceID: face.id))
                }
            } else {
                families.insert(drag.family)
            }
        }
        if !styles.isEmpty {
            selectedStyles = styles
        } else if !families.isEmpty {
            selectedIDs = families
        }
        return !styles.isEmpty || !families.isEmpty
    }
}

struct PreviewPaneAction: Equatable {
    let id: ObjectIdentifier
    let isShown: Bool
    let toggle: () -> Void

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id && lhs.isShown == rhs.isShown }

    func callAsFunction() { toggle() }
}

extension FocusedValues {
    @Entry var previewPane: PreviewPaneAction?
}

@Observable
final class PaneDrag {
    var height: CGFloat?
}

@Observable
final class PaneDropZone {
    static let shared = PaneDropZone()
    var rect: CGRect?
    var isOver = false
}

struct PaneDropArea: View {
    let height: CGFloat
    let isPaneShown: Bool

    var body: some View {
        let zone = PaneDropZone.shared
        Color.clear
            .frame(height: height)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { zone.rect = $0 }
            .onDisappear { zone.rect = nil }
            .overlay {
                if zone.isOver {
                    RoundedRectangle(cornerRadius: 12)
                        .fill(Color.canvas)
                        .overlay { RoundedRectangle(cornerRadius: 12).fill(Color.accentColor.opacity(0.12)) }
                        .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(Color.accentColor, lineWidth: 2) }
                        .overlay {
                            Label(isPaneShown ? "Replace Preview" : "Show in Preview Pane", systemImage: "rectangle.split.1x2")
                                .font(.headline)
                                .foregroundStyle(Color.accentColor)
                        }
                        .padding(4)
                        .transition(isPaneShown ? .identity : .move(edge: .bottom))
                }
            }
            .animation(isPaneShown ? nil : .snappy(duration: 0.25), value: zone.isOver)
            .allowsHitTesting(false)
    }
}

struct PreviewPane: View {
    @AppStorage(PreviewPaneSettings.isShownKey) private var isShown = false
    @AppStorage(PreviewPaneSettings.heightKey) private var savedHeight = PreviewPaneSettings.defaultHeight
    @Environment(PaneDrag.self) private var paneDrag: PaneDrag?
    @State private var dragHeight: CGFloat?
    let families: [Family]
    let totalHeight: CGFloat

    var body: some View {
        let maxHeight = PreviewPaneSettings.maxHeight(total: totalHeight)
        let height = dragHeight.map { min(max($0, 0), maxHeight) } ?? PreviewPaneSettings.shownHeight(savedHeight, total: totalHeight)
        VStack(spacing: 0) {
            Divider()
                .ignoresSafeArea(.container, edges: .trailing)
            PreviewPaneContent(families: families)
                .frame(height: height)
        }
        .background(Color.canvas)
        .overlay(alignment: .top) {
            PaneDivider { start, translation in
                let middle = (totalHeight / 2).rounded() - PreviewPaneSettings.dividerHeight
                let proposed = start - translation
                let snaps = abs(proposed - middle) < PreviewPaneSettings.snapDistance
                if snaps, dragHeight != middle {
                    NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
                }
                dragHeight = snaps ? middle : proposed
                paneDrag?.height = min(max(snaps ? middle : proposed, 0), maxHeight)
            } endResize: {
                paneDrag?.height = nil
                guard let proposed = dragHeight else { return }
                dragHeight = nil
                if proposed < PreviewPaneSettings.closingHeight {
                    isShown = false
                } else {
                    savedHeight = Double(min(max(proposed, PreviewPaneSettings.minHeight), maxHeight))
                }
            } startHeight: {
                height
            }
            .offset(y: -PaneDivider.hitHeight / 2)
        }
        .onDisappear { paneDrag?.height = nil }
    }
}

private struct PreviewPaneContent: View {
    @Environment(AppModel.self) private var model
    @Environment(PreviewSettings.self) private var preview
    let families: [Family]

    @State private var order: [SelectedStyle] = []
    @State private var moving: (id: SelectedStyle, translation: CGFloat)?
    @State private var heights = PaneItemHeights()
    @State private var trailingRoom: CGFloat = 0
    @GestureState private var isMoving = false

    var body: some View {
        let selected = model.previewPaneStyles(in: families)
        let styles = ordered(selected)
        let itemHeight = (preview.paneSize * 1.35).rounded(.up) + 44
        let height = { (id: SelectedStyle) in heights.values[id] ?? itemHeight }
        let from = moving.flatMap { moving in styles.firstIndex { $0.id == moving.id } }
        let target = from.map { place(from: $0, by: moving?.translation ?? 0, in: styles, height: height) }
        Group {
            if styles.isEmpty {
                ViewThatFits(in: .vertical) {
                    VStack(spacing: 8) {
                        Image(systemName: "textformat")
                            .font(.system(size: 36))
                            .foregroundStyle(.tertiary)
                        Text("Select fonts to see them here.")
                    }
                    Text("Select fonts to see them here.")
                }
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
            } else {
                ScrollView(.vertical) {
                    // No item shorter than one line of the sample: a lazy stack with items of very different heights can loop forever while it estimates them.
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(styles.enumerated()), id: \.element.id) { index, style in
                            let isMoving = moving?.id == style.id
                            PreviewPaneItem(family: style.family, style: style.face, trailingRoom: trailingRoom)
                                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { heights.values[style.id] = $0 }
                                .background(isMoving ? Color.canvas : .clear)
                                .clipped()
                                .shadow(color: .black.opacity(isMoving ? 0.15 : 0), radius: 8, y: 2)
                                .offset(y: isMoving ? moving?.translation ?? 0 : shift(index, from: from, target: target, by: moving.map { height($0.id) } ?? 0))
                                .zIndex(isMoving ? 1 : 0)
                                .animation(isMoving ? nil : .snappy(duration: 0.2), value: target)
                                .gesture(DragGesture(minimumDistance: 4, coordinateSpace: .global)
                                    .updating($isMoving) { _, state, _ in state = true }
                                    .onChanged { drag in moving = (style.id, drag.translation.height) }
                                    .onEnded { _ in move(styles, from: from, to: target) })
                        }
                    }
                }
                .ignoresSafeArea(.container, edges: .trailing)
                .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.trailing } action: { trailingRoom = $0 }
                .id(selected.first?.id)
                .onChange(of: styles.prefix(40).map(\.id), initial: true) {
                    FontLoader.shared.prefetch(styles.prefix(40).filter { model.library.onlineOnlyFamilies[$0.id.familyID]?.contains($0.face.face.path) != true }.map(\.face.face))
                }
            }
        }
        // A cancelled drag never ends. Here, not on the scroll view, which goes away when the selection empties mid-drag.
        .onChange(of: isMoving) { _, now in if !now { move(styles, from: from, to: target) } }
    }

    private func ordered(_ styles: [PaneStyle]) -> [PaneStyle] {
        guard !order.isEmpty else { return styles }
        let places = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        return styles.enumerated()
            .sorted { (places[$0.element.id] ?? Int.max, $0.offset) < (places[$1.element.id] ?? Int.max, $1.offset) }
            .map(\.element)
    }

    private func place(from start: Int, by translation: CGFloat, in styles: [PaneStyle], height: (SelectedStyle) -> CGFloat) -> Int {
        var index = start
        var rest = translation
        while rest > 0, index + 1 < styles.count, rest >= height(styles[index + 1].id) / 2 {
            rest -= height(styles[index + 1].id)
            index += 1
        }
        while translation < 0, rest < 0, index > 0, -rest >= height(styles[index - 1].id) / 2 {
            rest += height(styles[index - 1].id)
            index -= 1
        }
        return index
    }

    private func shift(_ index: Int, from: Int?, target: Int?, by distance: CGFloat) -> CGFloat {
        guard let from, let target else { return 0 }
        if from < target, index > from, index <= target { return -distance }
        if target < from, index >= target, index < from { return distance }
        return 0
    }

    private func move(_ styles: [PaneStyle], from: Int?, to target: Int?) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            if let from, let target, styles.indices.contains(from) {
                var ids = styles.map(\.id)
                ids.move(fromOffsets: [from], toOffset: target > from ? target + 1 : target)
                order = ids
            }
            moving = nil
        }
    }
}

private final class PaneItemHeights {
    var values: [SelectedStyle: CGFloat] = [:]
}

private struct PreviewPaneItem: View {
    @Environment(AppModel.self) private var model
    @Environment(PreviewSettings.self) private var preview
    let family: Family
    let style: LibraryFace
    let trailingRoom: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("\(family.name) \(style.face.styleName)")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .padding(.trailing, ListRowBackground.contentInset)
            let text = model.scriptSamples.text(preview.text(for: family, face: style.face), for: style.face)
            let variations = model.variations(for: family, face: style.id)
            if model.library.onlineOnlyFamilies[family.id]?.contains(style.face.path) == true {
                Label("Online only", systemImage: "icloud").foregroundStyle(.secondary)
            } else if !preview.paneSingleLine {
                FontText(
                    text: text, face: style.face,
                    size: preview.paneSize, weight: style.face.styleWeight, variations: variations,
                    features: model.searchFeatures, resolvesFigures: true, lineLimit: nil, lineHeight: preview.paneSize * preview.paneLineSpacing / 100,
                    showsPlaceholder: true, keepsDescenders: true
                )
                .fixedSize(horizontal: false, vertical: true)
                .padding(.trailing, ListRowBackground.contentInset)
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                FontLine(
                    text: text, face: style.face, size: preview.paneSize, weight: style.face.styleWeight, variations: variations,
                    features: model.searchFeatures, resolvesFigures: true, height: (preview.paneSize * 1.35).rounded(.up)
                )
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.leading, ListRowBackground.contentInset)
        .padding(.trailing, trailingRoom)
        .padding(.top, (preview.paneSize * 0.05).rounded() + 10)
        .padding(.bottom, (preview.paneSize * 0.1).rounded() + 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .bottom) { Divider() }
        .contentShape(.rect)
        .onTapGesture(count: 2) {
            model.openFamilyID = family.id
            model.pageStyleID = style.id
        }
        .contextMenu { StyleMenu(family: family, faces: [style], model: model) }
    }
}

private struct PaneDivider: View {
    static let hitHeight: CGFloat = 8
    let resize: (CGFloat, CGFloat) -> Void
    let endResize: () -> Void
    let startHeight: () -> CGFloat
    @GestureState private var isResizing = false
    @State private var isOver = false
    @State private var start: CGFloat?

    var body: some View {
        Color.clear
            .frame(maxWidth: .infinity)
            .frame(height: Self.hitHeight)
            .contentShape(.rect)
            .onPointer(everyMove: true, isDragged: isResizing) { isInside in
                if isInside {
                    isOver = true
                    NSCursor.resizeUpDown.set()
                } else {
                    isOver = false
                    if !isResizing { NSCursor.resizeUpDown.giveBack() }
                }
            }
            // Measured in the window, where the point doesn't move with the divider.
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .updating($isResizing) { _, state, _ in state = true }
                .onChanged { drag in
                    NSCursor.resizeUpDown.set()
                    let begin = start ?? startHeight()
                    start = begin
                    resize(begin, drag.translation.height)
                }
                .onEnded { _ in finish() })
            // A cancelled drag never ends.
            .onChange(of: isResizing) { _, now in
                if !now {
                    finish()
                    if !isOver { NSCursor.resizeUpDown.giveBack() }
                }
            }
            .onDisappear {
                if isOver || isResizing { NSCursor.resizeUpDown.giveBack() }
            }
    }

    private func finish() {
        guard start != nil else { return }
        start = nil
        endResize()
    }
}
