import AppKit

private final class CenteredCheckboxCell: NSButtonCell {
    // Not imageRect(forBounds:), which AppKit never asks for here.
    override func drawImage(_ image: NSImage, withFrame frame: NSRect, in view: NSView) {
        var frame = frame
        frame.origin.y = view.bounds.midY - frame.height / 2
        super.drawImage(image, withFrame: frame, in: view)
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
