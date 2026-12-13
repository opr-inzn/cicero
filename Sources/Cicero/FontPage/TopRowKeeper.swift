import AppKit
import SwiftUI

@MainActor
final class TopRowKeeper {
    nonisolated static let space = "fontPageContent"
    var scrollTo: ((CGFloat) -> Void)?
    var visible: (() -> CGRect?)?
    var isOwnScroll: ((NSEvent) -> Bool)?
    nonisolated(unsafe) private var monitor: Any?
    private var shownWhileResizing: [UUID: (cells: [GridCell], frame: CGRect)] = [:]
    private var rows: [UUID: Row] = [:]
    private var held: Held?
    private var settling: Task<Void, Never>?
    private var revealing: ((GridCell) -> Void)?
    private var epoch = 0
    private var keeping = false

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

    deinit {
        if let monitor { NSEvent.removeMonitor(monitor) }
    }

    func moved(_ id: UUID, cells: [GridCell], to frame: CGRect) {
        // A row as wide as it was not: the page is changing width, and rows say so before the page does.
        if let before = rows[id], abs(before.frame.width - frame.width) >= 0.5 { resizing() }
        rows[id] = Row(frame: frame, cells: cells, epoch: epoch)
        shownWhileResizing[id] = nil
        // The lazy stack can report a row far from its place for one pass while it lays out again after a jump.
        if let held, isResizing, cells.contains(held.cell), isNear(frame) { keepSoon() }
    }

    private func keepSoon() {
        guard !keeping else { return }
        keeping = true
        // Not in the row's onGeometryChange: a scroll while the lazy stack lays out makes it place its rows from 0 for one pass, and report those places.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            keeping = false
            if let held, isResizing, let row = row(holding: held), isNear(row.frame) { keep(held, at: row.frame) }
        }
    }

    func update(_ id: UUID, cells: [GridCell]) {
        rows[id]?.cells = cells
        shownWhileResizing[id]?.cells = cells
    }

    func gone(_ id: UUID) {
        rows[id] = nil
        shownWhileResizing[id] = nil
    }

    // A row the lazy stack kept off screen comes back at the frame it had, and then reports no change of frame.
    func shown(_ id: UUID, cells: [GridCell], at frame: CGRect?) {
        guard let frame else {
            shownWhileResizing[id] = nil
            return
        }
        if isResizing {
            guard rows[id]?.epoch != epoch else { return }
            shownWhileResizing[id] = (cells, frame)
        } else {
            rows[id] = Row(frame: frame, cells: cells, epoch: epoch)
        }
    }

    func stop() {
        settling?.cancel()
        held = nil
        backIfUnmoved()
        settled()
    }

    func resizing(reveal: ((GridCell) -> Void)? = nil) {
        if !isResizing { held = top() }
        if !isResizing || reveal != nil {
            epoch += 1
            shownWhileResizing = [:]
        }
        if let reveal { revealing = reveal }
        settling?.cancel()
        monitor = monitor ?? NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .leftMouseDown, .keyDown]) { [weak self] event in
            MainActor.assumeIsolated {
                guard let self, self.isOwnScroll?(event) == true else { return }
                self.stop()
            }
            return event
        }
        settling = Task { [weak self] in
            if let reveal = self?.revealing, self?.held != nil {
                try? await Task.sleep(for: .milliseconds(50))
                var tries = 0
                while self?.hasMoved == false, tries < 20, !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(16))
                    tries += 1
                }
                guard !Task.isCancelled, let self else { return }
                backIfUnmoved()
                stampShown()
                // A lazy stack makes no row far off screen, so the kept glyph's new row has to be brought into view first.
                if let held, row(holding: held).map({ !isNear($0.frame) }) ?? true { reveal(held.cell) }
            }
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled, let self else { return }
            backIfUnmoved()
            stampShown()
            if let held, revealing != nil {
                // A scroll can make the lazy stack revise both the row position and the scroll offset on the next layout pass.
                var aligned = 0
                for _ in 0..<20 {
                    if let row = row(holding: held), isNear(row.frame) {
                        aligned = keep(held, at: row.frame) ? aligned + 1 : 0
                        if aligned == 3 { break }
                    } else {
                        aligned = 0
                    }
                    try? await Task.sleep(for: .milliseconds(16))
                    guard !Task.isCancelled else { return }
                    stampShown()
                }
            } else if let held, let row = row(holding: held), isNear(row.frame) {
                keep(held, at: row.frame)
            }
            settled()
        }
    }

    // A Cmd+ and Cmd- before the page lays out again leave the columns, and every row, as they were.
    private func backIfUnmoved() {
        if !hasMoved, let last = rows.values.map(\.epoch).max() { epoch = last }
    }

    private func stampShown() {
        for (id, shown) in shownWhileResizing { rows[id] = Row(frame: shown.frame, cells: shown.cells, epoch: epoch) }
        shownWhileResizing = [:]
    }

    private func settled() {
        stampShown()
        settling = nil
        revealing = nil
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    private func isNear(_ frame: CGRect) -> Bool {
        guard let shown = visible?() else { return true }
        return frame.maxY > shown.minY - 2 * shown.height && frame.minY < shown.maxY + 2 * shown.height
    }

    private var hasMoved: Bool {
        rows.values.contains { $0.epoch == epoch }
    }

    private func row(holding held: Held) -> Row? {
        rows.values.first { $0.epoch == epoch && $0.cells.contains(held.cell) }
    }

    @discardableResult
    private func keep(_ held: Held, at frame: CGRect) -> Bool {
        let target = held.gap.map { frame.minY - $0 } ?? frame.minY + (held.fraction ?? 0) * frame.height
        if let shown = visible?(), abs(shown.minY - target) <= 0.5 { return true }
        scrollTo?(target)
        return false
    }

    private func top() -> Held? {
        guard let shown = visible?(), shown.minY > 0.5,
              // A row the lazy stack keeps off screen isn't laid out again, and its frame is from before the last change of size.
              let row = rows.values.filter({ $0.epoch == epoch && $0.frame.maxY > shown.minY && $0.frame.minY < shown.maxY && !$0.cells.isEmpty })
                  .min(by: { $0.frame.minY < $1.frame.minY }),
              let cell = row.cells.first(where: { $0 == held?.cell }) ?? row.cells.first
        else { return nil }
        return row.frame.minY <= shown.minY ? Held(cell: cell, fraction: (shown.minY - row.frame.minY) / max(row.frame.height, 1))
            : Held(cell: cell, gap: row.frame.minY - shown.minY)
    }
}

extension EnvironmentValues {
    @Entry var topRowKeeper: TopRowKeeper?
}

