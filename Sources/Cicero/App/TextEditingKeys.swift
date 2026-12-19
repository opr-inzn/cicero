import AppKit

enum TextEditingKeys {
    private static var monitor: Any?
    static weak var mainWindow: NSWindow?
    static weak var rulesPanelView: NSView?
    static var clearSearchRules: (() -> Bool)?
    static var unfocusRuleField: (() -> Bool)?
    static var endSearch: (() -> Void)?
    private static var searchCancel: SearchCancel?

    static func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown]) { event in
            if event.type == .leftMouseDown {
                if let window = event.window, window === mainWindow { wrapSearchCancel(in: window) }
                unfocusFieldIfClickedOutside(event)
                return event
            }
            return event.type == .keyDown ? handle(event, in: NSApp.keyWindow) : event
        }
    }

    private static func unfocusFieldIfClickedOutside(_ event: NSEvent) {
        if let window = event.window, window === mainWindow, window.firstResponder is SampleTextView {
            leaveSample(ifClickedOutside: event, in: window)
            return
        }
        guard let window = event.window, window === mainWindow,
              let text = window.firstResponder as? NSTextView,
              let field = text.delegate as? NSTextField,
              !(field is NSSearchField)
        else { return }
        if let panel = rulesPanelView, panel.window === window,
           panel.bounds.contains(panel.convert(event.locationInWindow, from: nil)) {
            return
        }
        if field.bounds.contains(field.convert(event.locationInWindow, from: nil)) { return }
        _ = unfocusRuleField?()
    }

    private static func wrapSearchCancel(in window: NSWindow) {
        guard let field = window.toolbar?.items.lazy.compactMap({ ($0 as? NSSearchToolbarItem)?.searchField }).first,
              let button = (field.cell as? NSSearchFieldCell)?.cancelButtonCell,
              !(button.target is SearchCancel)
        else { return }
        let wrapper = SearchCancel(target: button.target, action: button.action)
        searchCancel = wrapper
        button.target = wrapper
        button.action = #selector(SearchCancel.cancel(_:))
    }

    private static func leaveSample(ifClickedOutside event: NSEvent, in window: NSWindow) {
        guard let frame = window.contentView?.superview, let hit = frame.hitTest(event.locationInWindow) else { return }
        var view: NSView? = hit
        while let current = view {
            if current is NSControl || current is SampleTextView { return }
            view = current.superview
        }
        NotificationCenter.default.post(name: .leaveSampleText, object: window)
    }

    static func handle(_ event: NSEvent, in window: NSWindow?) -> NSEvent? {
        if isTextShortcut(event), let text = window?.firstResponder as? NSTextView, text.isEditable {
            text.keyDown(with: event)
            return nil
        }
        if event.keyCode == 53, event.modifierFlags.intersection([.command, .shift, .option, .control]).isEmpty,
           let window, window === mainWindow, let text = window.firstResponder as? NSTextView, let field = text.delegate as? NSTextField {
            if let search = field as? NSSearchField,
               search.stringValue.isEmpty, window.toolbar?.items.contains(where: { ($0 as? NSSearchToolbarItem)?.searchField === search }) == true {
                if clearSearchRules?() != true { window.makeFirstResponder(nil) }
                return nil
            }
            if !(field is NSSearchField), unfocusRuleField?() == true {
                return nil
            }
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

private final class SearchCancel: NSObject {
    private weak var target: AnyObject?
    private let action: Selector?

    init(target: AnyObject?, action: Selector?) {
        self.target = target
        self.action = action
    }

    @objc func cancel(_ sender: Any?) {
        if let action { NSApp.sendAction(action, to: target, from: sender) }
        // Only for a click: Esc in the field can send the cancel button's action too.
        guard let type = NSApp.currentEvent?.type, type == .leftMouseDown || type == .leftMouseUp else { return }
        TextEditingKeys.endSearch?()
    }
}
