import AppKit

enum TextEditingKeys {
    private static var monitor: Any?
    static weak var mainWindow: NSWindow?
    static weak var rulesPanelView: NSView?
    static var clearSearchRules: (() -> Bool)?
    static var unfocusRuleField: (() -> Bool)?
    static var endSearch: (() -> Void)?
    private static var searchCancel: SearchCancel?

    private static var lastDownInRulesPanel = false
    private static var swallowsClick = false

    static func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .leftMouseDragged, .leftMouseUp]) { event in
            switch event.type {
            case .leftMouseDown:
                if let window = event.window, window === mainWindow { wrapSearchCancel(in: window) }
                let inPanel = isInRulesPanel(event)
                // AppKit counts a click on what slid under the pointer, after a rule's − shrank or closed the panel, as the second click of a double click: it would open a font.
                swallowsClick = event.clickCount > 1 && lastDownInRulesPanel && !inPanel
                if swallowsClick { return nil }
                lastDownInRulesPanel = inPanel
                unfocusFieldIfClickedOutside(event)
                return event
            case .leftMouseDragged, .leftMouseUp:
                guard swallowsClick else { return event }
                if event.type == .leftMouseUp { swallowsClick = false }
                return nil
            case .keyDown:
                return handle(event, in: NSApp.keyWindow)
            default:
                return event
            }
        }
    }

    private static func isInRulesPanel(_ event: NSEvent) -> Bool {
        guard let panel = rulesPanelView, let window = event.window, panel.window === window else { return false }
        return panel.bounds.contains(panel.convert(event.locationInWindow, from: nil))
    }

    static func isInRulesPanel(_ view: NSView) -> Bool {
        guard let panel = rulesPanelView, panel.window === view.window else { return false }
        return panel.bounds.intersects(panel.convert(view.bounds, from: view))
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
        if isInRulesPanel(event) { return }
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
            if !PopoverPanel.passTyping(event, from: window) { window.sendEvent(event) }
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
