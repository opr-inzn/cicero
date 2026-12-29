import AppKit

private final class CenteredCheckboxCell: NSButtonCell {
    private var shift: CGFloat = 0

    // Not imageRect(forBounds:), which AppKit never asks for here.
    override func drawImage(_ image: NSImage, withFrame frame: NSRect, in view: NSView) {
        shift = view.bounds.midY - frame.midY
        super.drawImage(image, withFrame: frame.offsetBy(dx: 0, dy: shift), in: view)
    }

    override func drawFocusRingMask(withFrame frame: NSRect, in view: NSView) {
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current?.cgContext.translateBy(x: 0, y: shift)
        super.drawFocusRingMask(withFrame: frame, in: view)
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
