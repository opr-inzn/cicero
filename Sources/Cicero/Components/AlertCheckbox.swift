import AppKit

private final class CenteredCheckboxCell: NSButtonCell {
    override func imageRect(forBounds rect: NSRect) -> NSRect {
        var image = super.imageRect(forBounds: rect)
        image.origin.y = rect.midY - image.height / 2
        return image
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
