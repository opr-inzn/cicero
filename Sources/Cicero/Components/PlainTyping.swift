import AppKit

func replace(_ type: AnyClass, _ selector: Selector, method: Method, with implementation: IMP) {
    if !class_addMethod(type, selector, implementation, method_getTypeEncoding(method)) {
        method_setImplementation(method, implementation)
    }
}

enum PlainTyping {
    private typealias Become = @convention(c) (NSResponder, Selector) -> Bool
    private typealias ContentType = @convention(c) (NSObject, Selector) -> NSString?
    private static var isInstalled = false
    private static let none = NSTextContentType(rawValue: "none")

    static func install() {
        guard !isInstalled else { return }
        isInstalled = true
        // In the getter, not set once on focus: AutoFill reads the type at other times too, and SwiftUI can put nil back on an update, which brings its suggestions window back.
        noneByDefault(NSTextField.self)
        noneByDefault(NSTextView.self)
        // Before AppKit's own becomeFirstResponder, which is where the field editor's setup looks at these.
        hook(NSTextView.self) { view in
            guard let textView = view as? NSTextView, textView.isEditable else { return }
            turnOff(in: textView)
        }
        hook(NSTextField.self) { view in
            guard let field = view as? NSTextField, field.isEditable else { return }
            field.isAutomaticTextCompletionEnabled = false
        }
    }

    private static func hook(_ type: AnyClass, before: @escaping (NSResponder) -> Void) {
        let selector = #selector(NSResponder.becomeFirstResponder)
        guard let method = class_getInstanceMethod(type, selector) else { return }
        let appKit = unsafeBitCast(method_getImplementation(method), to: Become.self)
        let become: @convention(block) (NSResponder) -> Bool = { responder in
            before(responder)
            return appKit(responder, selector)
        }
        let imp = imp_implementationWithBlock(become)
        // Added on the class itself, so the hook on NSTextView doesn't also run for NSResponder's other subclasses.
        replace(type, selector, method: method, with: imp)
    }

    private static func noneByDefault(_ type: AnyClass) {
        let selector = NSSelectorFromString("contentType")
        guard let method = class_getInstanceMethod(type, selector) else { return }
        let appKit = unsafeBitCast(method_getImplementation(method), to: ContentType.self)
        let contentType: @convention(block) (NSObject) -> NSString? = { object in
            appKit(object, selector) ?? none.rawValue as NSString
        }
        let imp = imp_implementationWithBlock(contentType)
        replace(type, selector, method: method, with: imp)
    }

    private static func turnOff(in textView: NSTextView) {
        textView.enabledTextCheckingTypes = 0
        textView.isContinuousSpellCheckingEnabled = false
        textView.isGrammarCheckingEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticLinkDetectionEnabled = false
        textView.isAutomaticDataDetectionEnabled = false
        textView.isAutomaticTextCompletionEnabled = false
        textView.smartInsertDeleteEnabled = false
        textView.inlinePredictionType = .no
        textView.writingToolsBehavior = .none
    }
}
