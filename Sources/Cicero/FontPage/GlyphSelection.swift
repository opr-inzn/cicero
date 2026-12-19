import CiceroCore
import Observation

enum GlyphItem: Hashable {
    case cell(GlyphCell)
    case ligature(tag: String, Ligature)

    var hasCharacters: Bool {
        if case .cell(.glyph) = self { false } else { true }
    }
}

@Observable
final class GlyphSelection {
    private(set) var items: Set<GlyphItem> = []
    private(set) var clicks = 0
    @ObservationIgnored var order: [GlyphItem] = []
    @ObservationIgnored private var anchor: GlyphItem?
    @ObservationIgnored private var base: Set<GlyphItem> = []

    var isEmpty: Bool { items.isEmpty }

    var ordered: [GlyphItem] { order.filter(items.contains) }

    func clear() {
        if !items.isEmpty { items = [] }
        anchor = nil
        base = []
    }

    func click(_ item: GlyphItem) {
        clicks += 1
        clear()
        anchor = item
    }

    func toggle(_ item: GlyphItem, withOpen isOpen: Bool) {
        clicks += 1
        var next = items
        if next.isEmpty, isOpen, let anchor, anchor != item { next.insert(anchor) }
        if next.remove(item) == nil { next.insert(item) }
        items = next
        anchor = item
        base = next
    }

    func extend(to item: GlyphItem, withOpen isOpen: Bool) {
        guard let anchor, let start = order.firstIndex(of: anchor), let end = order.firstIndex(of: item) else {
            return toggle(item, withOpen: isOpen)
        }
        clicks += 1
        if !base.isSubset(of: items) { base = [] }
        items = base.union(order[min(start, end)...max(start, end)])
    }

    func selectAll(_ shown: [GlyphItem]) {
        clicks += 1
        order = shown
        items = Set(shown)
        anchor = nil
        base = items
    }
}
