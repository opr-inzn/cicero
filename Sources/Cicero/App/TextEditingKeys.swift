import AppKit

enum TextEditingKeys {
    private static var monitor: Any?
    static weak var mainWindow: NSWindow?
    static var clearSearchRules: (() -> Bool)?

    static func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]) { event in
            return event.type == .keyDown ? handle(event, in: NSApp.keyWindow) : event
        }
    }

    static func handle(_ event: NSEvent, in window: NSWindow?) -> NSEvent? {
        if isTextShortcut(event), let text = window?.firstResponder as? NSTextView, text.isEditable {
            text.keyDown(with: event)
            return nil
        }
        if event.keyCode == 53, event.modifierFlags.intersection([.command, .shift, .option, .control]).isEmpty,
           let window, window === mainWindow, let field = (window.firstResponder as? NSTextView)?.delegate as? NSSearchField,
           field.stringValue.isEmpty, window.toolbar?.items.contains(where: { ($0 as? NSSearchToolbarItem)?.searchField === field }) == true {
            if clearSearchRules?() != true { window.makeFirstResponder(nil) }
            return nil
        }
        if isDelete(event), let window, window !== mainWindow {
            window.sendEvent(event)
            return nil
        }
        return event
    }

    private static func isTextShortcut(_ event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
        switch event.specialKey {
        case .delete: return isDelete(event)
        case .upArrow, .downArrow, .leftArrow, .rightArrow: return modifiers == .command || modifiers == [.command, .shift]
        default: return false
        }
    }

    private static func isDelete(_ event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
        return event.specialKey == .delete && (modifiers.isEmpty || modifiers == .command)
    }
}
