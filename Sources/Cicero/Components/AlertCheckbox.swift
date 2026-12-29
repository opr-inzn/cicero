import AppKit

private final class CenteredCheckboxCell: NSButtonCell {
    // Not imageRect(forBounds:), which AppKit never asks for here.
    override func drawImage(_ image: NSImage, withFrame frame: NSRect, in view: NSView) {
        var frame = frame
        frame.origin.y = view.bounds.midY - frame.height / 2
        super.drawImage(image, withFrame: frame, in: view)
    }

    override func focusRingMaskBounds(forFrame frame: NSRect, in view: NSView) -> NSRect {
        var ring = super.focusRingMaskBounds(forFrame: frame, in: view)
        ring.origin.y = view.bounds.midY - ring.height / 2
        return ring
    }

    override func drawFocusRingMask(withFrame frame: NSRect, in view: NSView) {
        let ring = focusRingMaskBounds(forFrame: frame, in: view)
        NSBezierPath(roundedRect: ring, xRadius: ring.height / 3, yRadius: ring.height / 3).fill()
    }

    // Without this, only the place beside the first line, where AppKit puts the box itself, takes clicks.
    override func hitTest(for event: NSEvent, in rect: NSRect, of view: NSView) -> NSCell.HitResult {
        rect.contains(view.convert(event.locationInWindow, from: nil)) ? [.contentArea, .trackableArea] : []
    }
}

extension NSAlert {
    func showCheckbox() {
        showsSuppressionButton = true
        guard let button = suppressionButton, let old = button.cell as? NSButtonCell else { return }
        let cell = CenteredCheckboxCell(textCell: old.title)
        cell.setButtonType(.switch)
        cell.font = old.font
        cell.wraps = old.wraps
        cell.lineBreakMode = old.lineBreakMode
        cell.controlSize = old.controlSize
        cell.imagePosition = old.imagePosition
        cell.allowsMixedState = false
        // A new cell drops the button’s title, state, target and action, so they are set after this.
        button.cell = cell
    }
}
