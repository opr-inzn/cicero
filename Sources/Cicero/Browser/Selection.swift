import AppKit
import CiceroCore
import SwiftUI

extension AppModel {
    func click(_ family: Family, itemID: String? = nil, in families: [Family], anchor: inout SelectionAnchor) {
        let isFirstClickAfterSearch = selectedBySearch == family.id
        selectedBySearch = nil
        if FamilySelection.isPlainSingleClick, !isFirstClickAfterSearch, selectedIDs.contains(family.id),
           !families.contains(where: { $0.id != family.id && selectedIDs.contains($0.id) }) {
            deselectAll()
            anchor = SelectionAnchor()
            return
        }
        guard showsTemporary, let itemID else {
            return FamilySelection.click(family.id, in: families.map(\.id), selection: &selectedIDs, anchor: &anchor)
        }
        let items = temporaryRows.map(\.itemID)
        if NSEvent.modifierFlags.contains(.shift), !NSEvent.modifierFlags.contains(.command), let id = anchor.id, selectedIDs.contains(id),
           let start = anchor.item.flatMap(items.firstIndex) ?? items.firstIndex(of: self.itemID(of: id)), let end = items.firstIndex(of: itemID) {
            if !anchor.base.isSubset(of: selectedIDs) { anchor.base = [] }
            selectedIDs = anchor.base.union(items[min(start, end)...max(start, end)].map(Self.familyID))
            anchor.head = family.id
            anchor.headItem = itemID
            return
        }
        FamilySelection.click(family.id, in: families.map(\.id), selection: &selectedIDs, anchor: &anchor)
        anchor.item = itemID
    }

    func deselectAll() {
        selectedIDs = []
        selectedStyles = []
    }
}

struct SelectionAnchor {
    var id: String?
    var base: Set<String> = []
    var head: String?
    var item: String?
    var headItem: String?
}

enum FamilySelection {
    static var isPlainSingleClick: Bool {
        NSEvent.modifierFlags.isDisjoint(with: [.command, .shift]) && NSApp.currentEvent?.clickCount == 1
    }

    static func click(_ id: String, in ids: [String], selection: inout Set<String>, anchor: inout SelectionAnchor) {
        let modifiers = NSEvent.modifierFlags
        if modifiers.contains(.command) {
            if selection.contains(id) { selection.remove(id) } else { selection.insert(id) }
            anchor = SelectionAnchor(id: id, base: selection)
            return
        }
        if modifiers.contains(.shift), extend(to: id, in: ids, selection: &selection, anchor: &anchor) { return }
        selection = [id]
        anchor = SelectionAnchor(id: id)
    }

    static func step(_ step: Int, in ids: [String], selection: inout Set<String>, anchor: inout SelectionAnchor, extending: Bool,
                     target: ((Int) -> Int)? = nil) -> String? {
        guard !ids.isEmpty else { return nil }
        let moved = target ?? { $0 + step }
        if extending, let start = anchor.id, selection.contains(start), let a = ids.firstIndex(of: start) {
            let head: Int
            if let id = anchor.head, selection.contains(id), let index = ids.firstIndex(of: id) {
                head = index
            } else {
                let first = ids.firstIndex { selection.contains($0) } ?? a
                head = first < a ? first : ids.lastIndex { selection.contains($0) } ?? a
            }
            let target = ids[min(max(moved(head), 0), ids.count - 1)]
            if extend(to: target, in: ids, selection: &selection, anchor: &anchor) { return target }
        }
        let first = ids.firstIndex { selection.contains($0) }
        let current = ids.lastIndex { selection.contains($0) && $0 != anchor.id } ?? first
        let index = current.map { min(max(moved($0), 0), ids.count - 1) } ?? (step > 0 ? 0 : ids.count - 1)
        selection = [ids[index]]
        anchor = SelectionAnchor(id: ids[index])
        return ids[index]
    }

    static func gridTarget(from index: Int, forward: Bool, columns: Int, groups starts: [Int], count: Int) -> Int {
        let group = starts.lastIndex { $0 <= index } ?? 0
        let start = starts[group], end = group + 1 < starts.count ? starts[group + 1] : count
        let column = (index - start) % columns
        if forward {
            if index + columns < end { return index + columns }
            if index < start + (end - 1 - start) / columns * columns { return end - 1 }
            guard group + 1 < starts.count else { return count - 1 }
            let nextEnd = group + 2 < starts.count ? starts[group + 2] : count
            return min(end + column, nextEnd - 1)
        }
        if index - columns >= start { return index - columns }
        guard group > 0 else { return 0 }
        let previous = starts[group - 1]
        return min(previous + (start - 1 - previous) / columns * columns + column, start - 1)
    }

    private static func extend(to id: String, in ids: [String], selection: inout Set<String>, anchor: inout SelectionAnchor) -> Bool {
        guard !selection.isEmpty, let start = anchor.id, let a = ids.firstIndex(of: start), let b = ids.firstIndex(of: id) else { return false }
        if !anchor.base.isSubset(of: selection) { anchor.base = [] }
        selection = anchor.base.union(ids[min(a, b)...max(a, b)])
        anchor.head = id
        return true
    }
}

enum FamilyLayout {
    case list
    case grid(columns: Int, groups: [Int])
}

struct DeselectsOnEmptyClick: ViewModifier {
    let model: AppModel
    let height: CGFloat
    let focus: () -> Void

    func body(content: Content) -> some View {
        content
            .frame(minWidth: 0, maxWidth: .infinity, minHeight: height, alignment: .topLeading)
            .background {
                Color.clear
                    .contentShape(.rect)
                    .onTapGesture {
                        focus()
                        model.deselectAll()
                    }
            }
    }
}

nonisolated enum ScrollTop: Hashable {
    case id
}

extension View {
    func visibleHeight(_ height: Binding<CGFloat>) -> some View {
        onScrollGeometryChange(for: CGFloat.self) { $0.containerSize.height } action: { _, value in
            if value > 0, value != height.wrappedValue { height.wrappedValue = value }
        }
    }

    func findsScrollView(_ ref: ScrollViewRef) -> some View {
        background(ScrollViewFinder(ref: ref))
    }

    func scrollTopAnchor() -> some View {
        VStack(alignment: .leading, spacing: 0) {
            // 1x1 so ScrollViewProxy does not ignore an empty rect.
            Color.clear.frame(width: 1, height: 1).id(ScrollTop.id).background(ScrollViewAttach()).padding(.bottom, -1)
            self
        }
    }
}

final class ScrollViewRef {
    weak var view: NSScrollView?

    var y: CGFloat? { view?.contentView.bounds.origin.y }

    var isAtTop: Bool? {
        guard let scrollView = view, let document = scrollView.documentView else { return nil }
        let clip = scrollView.contentView
        let insets = clip.contentInsets
        if clip.isFlipped { return clip.bounds.origin.y + insets.top < 1 }
        let topY = max(-insets.bottom, document.bounds.height - clip.bounds.height + insets.top)
        return topY - clip.bounds.origin.y < 1
    }

    func scrollTo(y: CGFloat) {
        guard let scrollView = view, let document = scrollView.documentView else { return }
        let clip = scrollView.contentView
        let insets = clip.contentInsets
        let minY = clip.isFlipped ? -insets.top : -insets.bottom
        let maxY = max(minY, document.bounds.height - clip.bounds.height + (clip.isFlipped ? insets.bottom : insets.top))
        clip.setBoundsOrigin(NSPoint(x: clip.bounds.origin.x, y: min(max(y, minY), maxY)))
        scrollView.reflectScrolledClipView(clip)
    }
}

extension EnvironmentValues {
    @Entry var scrollViewRef: ScrollViewRef?
}

private struct ScrollViewAttach: View {
    @Environment(\.scrollViewRef) private var ref

    var body: some View {
        if let ref { ScrollViewFinder(ref: ref) }
    }
}

private struct ScrollViewFinder: NSViewRepresentable {
    let ref: ScrollViewRef

    func makeNSView(context: Context) -> Marker { Marker(ref: ref) }
    func updateNSView(_ view: Marker, context: Context) { view.ref = ref }

    final class Marker: NSView {
        var ref: ScrollViewRef

        init(ref: ScrollViewRef) {
            self.ref = ref
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil { ref.view = enclosingScrollView }
        }
    }
}

struct FamilyKeys: ViewModifier {
    @Environment(AppModel.self) private var model
    let order: FamilyOrder
    @Binding var anchor: SelectionAnchor
    let proxy: ScrollViewProxy
    var layout = FamilyLayout.list
    var pinned: String?
    var onHorizontalArrow: ((Bool) -> Bool)? = nil
    var onVerticalArrow: ((Int, Bool) -> Bool)? = nil
    @State private var typed = ""
    @State private var lastTyped = Date.distantPast
    @State private var pendingQuickLook: Task<Void, Never>?
    @State private var lastJump: (id: String, date: Date)?
    @State private var lastTop = Date.distantPast
    private static var lastJumpDate = Date.distantPast
    static var jumpedRecently: Bool { Date.now.timeIntervalSince(lastJumpDate) < 1 }

    private var families: [Family] { order.families }

    func body(content: Content) -> some View {
        let quickLook = model.quickLook
        content
            .onKeyPress(.return) {
                guard model.openFamilyID == nil else { return .ignored }
                stopTyping()
                return open()
            }
            .onKeyPress(.escape) {
                guard model.openFamilyID == nil else { return .ignored }
                stopTyping()
                if quickLook.isOpen {
                    quickLook.close()
                    return .handled
                }
                guard !families.isEmpty else { return .ignored }
                model.deselectAll()
                return .handled
            }
            .onKeyPress(.space, phases: [.down, .repeat]) { press in
                guard model.openFamilyID == nil else { return .ignored }
                guard press.modifiers.isDisjoint(with: [.command, .option, .control, .shift]) else { return .ignored }
                guard press.phase == .down else { return .handled }
                if pendingQuickLook == nil, !typed.hasSuffix(" "), !typed.isEmpty, Date.now.timeIntervalSince(lastTyped) <= 1,
                   families.contains(where: {
                       $0.name.range(of: typed + " ", options: [.anchored, .caseInsensitive, .diacriticInsensitive]) != nil
                   }) {
                    typed += " "
                    lastTyped = .now
                    pendingQuickLook = Task {
                        try? await Task.sleep(for: .milliseconds(500))
                        guard !Task.isCancelled else { return }
                        pendingQuickLook = nil
                        typed = ""
                        quickLook.toggle(order: families.map(\.id))
                    }
                    return .handled
                }
                pendingQuickLook?.cancel()
                pendingQuickLook = nil
                typed = ""
                quickLook.toggle(order: families.map(\.id))
                return .handled
            }
            .onKeyPress(keys: [.upArrow, .downArrow, .leftArrow, .rightArrow]) { press in
                guard model.openFamilyID == nil else { return .ignored }
                stopTyping()
                return arrow(press)
            }
            .onKeyPress(characters: .alphanumerics, phases: .down) { press in
                guard model.openFamilyID == nil else { return .ignored }
                if press.modifiers.contains(.command) {
                    guard press.characters == "a", !families.isEmpty else { return .ignored }
                    model.selectedIDs = Set(families.map(\.id))
                    return .handled
                }
                guard press.modifiers.isEmpty || press.modifiers == .shift else { return .ignored }
                pendingQuickLook?.cancel()
                pendingQuickLook = nil
                if Date.now.timeIntervalSince(lastTyped) > 1 { typed = "" }
                typed += press.characters
                lastTyped = .now
                guard let target = families.first(where: {
                    $0.name.range(of: typed, options: [.anchored, .caseInsensitive, .diacriticInsensitive]) != nil
                }) else {
                    if typed.count == 1 { typed = ""; return .ignored }
                    return .handled
                }
                model.selectedIDs = [target.id]
                anchor = SelectionAnchor(id: target.id)
                scrollToTop(target.id)
                return .handled
            }
            .onChange(of: model.appliedSearch) { _, search in
                guard search.isEmpty, model.jumpTargets == nil, let jump = lastJump, Date.now.timeIntervalSince(jump.date) > 0.1 else { return }
                lastJump = nil
                Self.lastJumpDate = .distantPast
            }
            .onChange(of: model.jumpTargets, initial: true) { _, targets in
                guard let targets, let first = families.first(where: { targets.contains($0.id) }) else { return }
                let isBySearch = model.selectedBySearch == first.id
                model.selectedIDs = [first.id]
                if isBySearch { model.selectedBySearch = first.id }
                anchor = SelectionAnchor(id: first.id)
                scrollToTop(first.id)
                lastJump = (first.id, .now)
                Self.lastJumpDate = .now
                model.jumpTargets = nil
            }
            .onScrollGeometryChange(for: CGFloat.self) { $0.contentInsets.top } action: { _, _ in
                if Date.now.timeIntervalSince(lastTop) < 1 { return proxy.scrollTo(ScrollTop.id, anchor: .top) }
                guard let jump = lastJump, Date.now.timeIntervalSince(jump.date) < 1 else { return }
                scrollToTop(jump.id)
            }
            .onChange(of: quickLook.isOpen, initial: true) { _, isOpen in
                if isOpen { quickLook.updateOrder(families.map(\.id)) }
            }
            .onChange(of: order) { _, _ in
                if quickLook.isOpen { quickLook.updateOrder(families.map(\.id)) }
            }
            .onChange(of: model.selectedItems) { startAtTop() }
            .onChange(of: model.shownSort) { startAtTop() }
            .onChange(of: model.sortsAscending) { startAtTop() }
            .onChange(of: model.scrollsToTop) { startAtTop() }
    }

    private func startAtTop() {
        guard model.jumpTargets == nil, lastJump.map({ Date.now.timeIntervalSince($0.date) >= 1 }) ?? true else { return }
        lastTop = .now
        proxy.scrollTo(ScrollTop.id, anchor: .topLeading)
    }

    private func stopTyping() {
        pendingQuickLook?.cancel()
        pendingQuickLook = nil
        typed = ""
    }

    private func scrollToTop(_ id: String) {
        if id == families.first?.id { proxy.scrollTo(ScrollTop.id, anchor: .topLeading) } else { proxy.scrollTo(model.itemID(of: id), anchor: .topLeading) }
    }

    private func stepTemporary(extending: Bool, to target: (Int) -> Int, from outside: Int) {
        let items = model.temporaryRows.map(\.itemID)
        guard !items.isEmpty else { return }
        var anchor = anchor
        func index(_ item: String?) -> Int? {
            item.flatMap { model.selectedIDs.contains(AppModel.familyID(ofItem: $0)) ? items.firstIndex(of: $0) : nil }
        }
        let start = index(anchor.item) ?? items.firstIndex { model.selectedIDs.contains(AppModel.familyID(ofItem: $0)) }
        let current = (extending ? index(anchor.headItem) : nil) ?? start
        let next = current.map { min(max(target($0), 0), items.count - 1) } ?? (outside < 0 ? 0 : items.count - 1)
        if extending, let start {
            if !anchor.base.isSubset(of: model.selectedIDs) { anchor.base = [] }
            model.selectedIDs = anchor.base.union(items[min(start, next)...max(start, next)].map(AppModel.familyID))
            anchor.item = items[start]
            anchor.id = AppModel.familyID(ofItem: items[start])
        } else {
            let id = AppModel.familyID(ofItem: items[next])
            model.selectedIDs = [id]
            anchor = SelectionAnchor(id: id, item: items[next])
        }
        anchor.headItem = items[next]
        self.anchor = anchor
        proxy.scrollTo(items[next])
    }

    private func open() -> KeyPress.Result {
        if model.quickLook.isOpen, let shown = model.quickLook.shown {
            let style = model.selectedStyleTargets.last { $0.family.id == shown.family.id }?.face.id
            model.openFamilyID = shown.family.id
            if let style { model.pageStyleID = style }
            return .handled
        }
        if model.selectedStyles.count > 1 { return .ignored }
        if let selected = model.selectedStyle {
            model.openFamilyID = selected.familyID
            model.pageStyleID = selected.faceID
            return .handled
        }
        let shown = model.shownSelection
        guard shown.count == 1 else { return .ignored }
        model.openFamilyID = shown.first
        return .handled
    }

    private func arrow(_ press: KeyPress) -> KeyPress.Result {
        if press.key == .downArrow, press.modifiers.contains(.command), press.modifiers.isDisjoint(with: [.shift, .option, .control]) {
            return open()
        }
        guard press.modifiers.isDisjoint(with: [.command, .option, .control]) else { return .ignored }
        let vertical = press.key == .upArrow || press.key == .downArrow
        let forward = press.key == .downArrow || press.key == .rightArrow
        var step = 1
        var firstRowLimit = 1
        var target: ((Int) -> Int)?
        switch layout {
        case .grid(let columns, let groups):
            if vertical {
                step = columns
                firstRowLimit = groups.count > 1 ? min(columns, groups[1]) : columns
            }
            if vertical, !groups.isEmpty {
                let count = (model.showsTemporary ? model.temporaryRows.count : families.count) - (pinned != nil && families.first?.id == pinned ? 1 : 0)
                target = { FamilySelection.gridTarget(from: $0, forward: forward, columns: columns, groups: groups, count: count) }
            }
        case .list:
            if vertical {
                if onVerticalArrow?(forward ? 1 : -1, press.modifiers.contains(.shift)) == true {
                    return .handled
                }
            } else {
                if !model.quickLook.isOpen, !press.modifiers.contains(.shift), onHorizontalArrow?(forward) == true {
                    return .handled
                }
                guard model.quickLook.isOpen, !press.modifiers.contains(.shift) else { return .ignored }
                model.quickLook.updateOrder(families.map(\.id))
                return model.quickLook.step(forward ? 1 : -1) ? .handled : .ignored
            }
        }
        if model.showsTemporary {
            stepTemporary(extending: press.modifiers.contains(.shift), to: target ?? { $0 + (forward ? step : -step) }, from: forward ? -1 : .max)
            return .handled
        }
        let ids = families.map(\.id)
        if let pinned, ids.first == pinned {
            if step > 1 || target != nil {
                let gridStep: (Int) -> Int = target ?? { $0 + (forward ? step : -step) }
                let rowLimit = firstRowLimit
                target = { index in
                    if index == 0 { return forward ? (ids.count > 1 ? 1 : 0) : 0 }
                    if !forward, index - 1 < rowLimit { return 0 }
                    return 1 + min(max(gridStep(index - 1), 0), ids.count - 2)
                }
            }
        }
        guard let target = FamilySelection.step(forward ? step : -step, in: ids, selection: &model.selectedIDs,
                                                anchor: &anchor, extending: press.modifiers.contains(.shift), target: target) else {
            return .ignored
        }
        if target != pinned { proxy.scrollTo(model.itemID(of: target)) }
        return .handled
    }
}

struct PinnedBar<Bar: View>: ViewModifier {
    let isShown: Bool
    let infoShown: CGFloat
    let scale: CGFloat
    @ViewBuilder let bar: () -> Bar
    @State private var isScrolled = false

    func body(content: Content) -> some View {
        content
            .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.contentInsets.top >= 1 } action: { isScrolled = $1 }
            .topBar {
                if isShown {
                    bar()
                        // Never as wide as the bar asks: its width would hold the browser at least that wide and push the window's panes aside.
                        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, InfoPanelOverlay.top)
                        .padding(.leading, InfoPanelOverlay.top)
                        .padding(.trailing, FontGrid.cardsTrailing(infoShown: infoShown, scale: scale))
                        .background(Color.canvas)
                        .overlay(alignment: .bottom) {
                            if isScrolled { Divider() }
                        }
                }
            }
    }
}

struct FamilyOrder: Equatable {
    let families: [Family]

    init(_ families: [Family]) {
        self.families = families
    }

    // The same array only: SwiftUI compares a view's inputs whenever it updates, and comparing every family in every tile held up each new list.
    static func == (a: Self, b: Self) -> Bool {
        a.families.withUnsafeBufferPointer { x in
            b.families.withUnsafeBufferPointer { $0.baseAddress == x.baseAddress && $0.count == x.count }
        }
    }
}

struct FamilyItem: ViewModifier {
    let family: Family
    let order: FamilyOrder
    let model: AppModel
    @Binding var anchor: SelectionAnchor
    var itemID: String?
    let focus: () -> Void
    var hit: (CGPoint) -> Bool = { _ in false }

    func body(content: Content) -> some View {
        content
            .id(itemID ?? family.id)
            .contentShape(.rect)
            // One tap gesture, which the switch's own takes precedence over: a gesture for two taps would hold every click back until it knew there was no second.
            .onTapGesture { place in
                guard !hit(place) else { return }
                focus()
                model.click(family, itemID: itemID, in: order.families, anchor: &anchor)
                if let event = NSApp.currentEvent, event.clickCount == 2,
                   event.modifierFlags.isDisjoint(with: [.command, .shift, .control, .option]) {
                    model.openFamilyID = family.id
                }
            }
            .contextMenu {
                TargetsMenu(family: family, model: model)
            }
            .familyDrag(grabbing: family.id) { model.targets(for: family) }
    }
}

private struct TargetsMenu: View {
    @Environment(PreviewSettings.self) private var preview
    let family: Family
    let model: AppModel

    var body: some View {
        FamilyMenu(families: model.targets(for: family), model: model, article: SampleSources.shared.source(of: preview.sampleText))
    }
}

final class ReadAhead {
    private var last: (order: FamilyOrder, index: Int)?
    private var requested: Range<Int>?

    func around(_ family: Family, in families: [Family], before: Int = 20, after: Int = 80) {
        let order = FamilyOrder(families)
        if last?.order != order { last = nil }
        guard let index = Self.place(of: family.id, in: families, from: last?.index ?? 0) else { return }
        let previous = last == nil ? nil : requested
        last = (order, index)
        let range = max(0, index - before) ..< min(families.count, index + after)
        if requested == nil { DispatchQueue.main.async { self.requested = nil } }
        guard let previous, previous.overlaps(range) else {
            requested = range
            FontLoader.shared.prefetch(families[range].map(\.regular.face))
            return
        }
        requested = min(range.lowerBound, previous.lowerBound)..<max(range.upperBound, previous.upperBound)
        if range.lowerBound < previous.lowerBound {
            FontLoader.shared.prefetch(families[range.lowerBound..<previous.lowerBound].map(\.regular.face))
        }
        if range.upperBound > previous.upperBound {
            FontLoader.shared.prefetch(families[previous.upperBound..<range.upperBound].map(\.regular.face))
        }
    }

    private static func place(of id: String, in families: [Family], from start: Int) -> Int? {
        var step = 0
        while start - step >= 0 || start + step < families.count {
            if start + step < families.count, families[start + step].id == id { return start + step }
            if step > 0, start - step >= 0, families[start - step].id == id { return start - step }
            step += 1
        }
        return nil
    }
}
