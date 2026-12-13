import SwiftUI

@MainActor
final class TopRowKeeper {
    nonisolated static let space = "fontPageContent"
    var scrollTo: ((CGFloat) -> Void)?
    var visibleTop: CGFloat = 0
    private var rows: [UUID: Row] = [:]
    private var held: Held?
    private var settling: Task<Void, Never>?
    private var epoch = 0

    private struct Row {
        var frame: CGRect
        var cells: [GridCell]
        var epoch: Int
    }

    private struct Held {
        let cell: GridCell
        var fraction: CGFloat?
        var gap: CGFloat?
    }

    private var isResizing: Bool { settling != nil }

    func moved(_ id: UUID, cells: [GridCell], to frame: CGRect) {
        // A row as wide as it was not: the page is changing width, and rows say so before the page does.
        if let before = rows[id], abs(before.frame.width - frame.width) >= 0.5 { resizing() }
        rows[id] = Row(frame: frame, cells: cells, epoch: epoch)
        if let held, isResizing, cells.contains(held.cell) { keep(held, at: frame) }
    }

    func update(_ id: UUID, cells: [GridCell]) {
        rows[id]?.cells = cells
    }

    func gone(_ id: UUID) {
        rows[id] = nil
    }

    func resizing(reveal: ((GridCell) -> Void)? = nil) {
        if !isResizing { held = top() }
        if !isResizing || reveal != nil { epoch += 1 }
        settling?.cancel()
        settling = Task { [weak self] in
            if let reveal {
                try? await Task.sleep(for: .milliseconds(50))
                guard !Task.isCancelled, let self else { return }
                // A lazy stack makes no row far off screen, so the kept glyph's new row has to be brought into view first.
                if let held, !rows.values.contains(where: { $0.epoch == epoch && $0.cells.contains(held.cell) }) { reveal(held.cell) }
            }
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled, let self else { return }
            if let held, let row = rows.values.first(where: { $0.epoch == epoch && $0.cells.contains(held.cell) }) { keep(held, at: row.frame) }
            settling = nil
        }
    }

    private func keep(_ held: Held, at frame: CGRect) {
        scrollTo?(held.gap.map { frame.minY - $0 } ?? frame.minY + (held.fraction ?? 0) * frame.height)
    }

    private func top() -> Held? {
        guard visibleTop > 0.5,
              // A row the lazy stack keeps off screen isn't laid out again, and its frame is from before the last change of size.
              let row = rows.values.filter({ $0.epoch == epoch && $0.frame.maxY > visibleTop && !$0.cells.isEmpty }).min(by: { $0.frame.minY < $1.frame.minY }),
              let cell = row.cells.first
        else { return nil }
        return row.frame.minY <= visibleTop ? Held(cell: cell, fraction: (visibleTop - row.frame.minY) / max(row.frame.height, 1))
            : Held(cell: cell, gap: row.frame.minY - visibleTop)
    }
}

extension EnvironmentValues {
    @Entry var topRowKeeper: TopRowKeeper?
}
