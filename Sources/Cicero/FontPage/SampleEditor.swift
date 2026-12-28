import AppKit
import CiceroCore
import SwiftUI

private extension Dictionary where Key == NSAttributedString.Key, Value == Any {
    var withoutGlyphs: Self { filter { $0.key != .sampleGlyph && $0.key != .glyphInfo } }
}

struct CasePreview {
    let text: String
    let glyphs: [SampleGlyphRun]
}

struct SampleEditor<MenuContent: View>: NSViewRepresentable {
    @Binding var text: String
    @Binding var glyphs: [SampleGlyphRun]
    let defaultText: String
    let family: String
    let face: FontFace
    let font: CTFont
    let kerning: Double
    let lineHeight: Double
    let alignment: NSTextAlignment
    let margin: CGFloat
    let roomAbove: CGFloat
    let roomBelow: CGFloat
    var caseChange: CaseChange?
    var isPreview = false
    var hoveredCase: CaseConversion?
    var showCase: (CasePreview?) -> Void = { _ in }
    var former: CTFont?
    let place: SampleSources.Place
    let showMessage: (String) -> Void
    @ViewBuilder let menu: () -> MenuContent

    func makeCoordinator() -> Coordinator { Coordinator(text: $text, glyphs: $glyphs, defaultText: defaultText) }

    func makeNSView(context: Context) -> NSTextView {
        let content = NSTextContentStorage()
        let manager = SampleLayoutManager()
        // Lines exactly the Leading apart: TextKit otherwise adds the font's own line gap below each line on top of it.
        manager.usesFontLeading = false
        content.addTextLayoutManager(manager)
        manager.textContainer = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        let view = SampleTextView(frame: .zero, textContainer: manager.textContainer)
        view.content = content
        content.delegate = context.coordinator
        manager.delegate = context.coordinator
        view.delegate = context.coordinator
        view.textStorage?.delegate = context.coordinator
        view.drawsBackground = false
        view.isEditable = !isPreview
        view.isSelectable = !isPreview
        view.isRichText = false
        view.importsGraphics = false
        view.allowsUndo = true
        view.isVerticallyResizable = false
        view.isHorizontallyResizable = false
        view.textContainer?.widthTracksTextView = true
        view.string = text
        context.coordinator.caseChange = caseChange
        update(view, context: context)
        return view
    }

    func updateNSView(_ view: NSTextView, context: Context) {
        let coordinator = context.coordinator
        coordinator.text = $text
        coordinator.glyphs = $glyphs
        coordinator.defaultText = defaultText
        if view.string != text, !view.hasMarkedText() {
            coordinator.isSettingText = true
            view.string = text
            coordinator.isSettingText = false
            coordinator.markedGlyphs = nil
            coordinator.undoManager.removeAllActions()
            coordinator.stopForwardingUndo()
        }
        update(view, context: context)
        if caseChange != coordinator.caseChange {
            coordinator.caseChange = caseChange
            let focused = view.window?.firstResponder
            if let caseChange, focused === view || !(focused is SampleTextView) {
                let conversion = caseChange.conversion
                let font = font
                let isTyping = focused === view
                DispatchQueue.main.async { [weak view, weak coordinator] in
                    guard let view = view as? SampleTextView, let coordinator else { return }
                    coordinator.isChangingCase = true
                    let changed = view.convert(conversion, in: font, inSelection: isTyping)
                    coordinator.isChangingCase = false
                    if changed, let windowUndo = view.window?.undoManager { coordinator.forwardUndo(to: windowUndo) }
                }
            }
        }
        if hoveredCase != coordinator.hoveredCase {
            coordinator.hoveredCase = hoveredCase
            let font = font, showCase = showCase
            // After the case change above, so a click never shows the old text for a moment.
            DispatchQueue.main.async { [weak view, weak coordinator] in
                guard let view = view as? SampleTextView, let coordinator, coordinator.hoveredCase == hoveredCase else { return }
                let focused = view.window?.firstResponder
                guard let hoveredCase, focused === view || !(focused is SampleTextView) else { return showCase(nil) }
                showCase(view.preview(of: hoveredCase, in: font, inSelection: focused === view))
            }
        }
    }

    static func dismantleNSView(_ view: NSTextView, coordinator: Coordinator) {
        coordinator.stopForwardingUndo()
        (view as? SampleTextView)?.tearDown()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView view: NSTextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0, let manager = view.textLayoutManager, let container = view.textContainer
        else { return nil }
        let lineWidth = max(1, width - 2 * margin)
        if container.size.width != lineWidth { container.size = NSSize(width: lineWidth, height: .greatestFiniteMagnitude) }
        var bottom: CGFloat = 0
        manager.enumerateTextLayoutFragments(from: manager.documentRange.location, options: [.ensuresLayout, .ensuresExtraLineFragment]) {
            bottom = max(bottom, $0.layoutFragmentFrame.maxY)
            return true
        }
        // SwiftUI keeps the answer for each width it asked about and may not ask again for the width it gives the view, so the lines must not keep the width of the last question.
        let shownWidth = max(1, view.frame.width - 2 * margin)
        if view.frame.width > 0, container.size.width != shownWidth {
            container.size = NSSize(width: shownWidth, height: .greatestFiniteMagnitude)
        }
        return CGSize(width: width, height: bottom.rounded(.up) + roomAbove + roomBelow)
    }

    private func setMenu(of view: NSTextView) {
        (view as? SampleTextView)?.makeMenu = { [weak view, menu, place, showMessage] in
            view.map { NSHostingMenu(rootView: SampleMenu(view: $0, place: place, showMessage: showMessage, content: menu())) }
        }
    }

    private func update(_ view: NSTextView, context: Context) {
        setMenu(of: view)
        view.textContainerInset = NSSize(width: margin, height: 0)
        (view as? SampleTextView)?.roomAbove = roomAbove
        let coordinator = context.coordinator
        let style = Style(font: font, kerning: kerning, lineHeight: lineHeight, alignment: alignment)
        let glyphStyle = GlyphStyle(family: family, face: face, font: font)
        guard let storage = view.textStorage else { return }
        let restyles = style != coordinator.style || storage.length != coordinator.styledLength
        // Only on a change, not on every keystroke, which would upset typing with an input method.
        guard restyles || glyphStyle != coordinator.glyphStyle || glyphs != coordinator.markedGlyphs else { return mark(view, context: context) }
        guard !view.hasMarkedText() else { return }
        coordinator.style = style
        coordinator.glyphStyle = glyphStyle
        coordinator.markedGlyphs = glyphs
        if let manager = view.textLayoutManager as? SampleLayoutManager {
            manager.font = font
            manager.raise = style.raise
        }
        let attributes = style.attributes
        view.typingAttributes = attributes
        view.defaultParagraphStyle = attributes[.paragraphStyle] as? NSParagraphStyle
        // In one edit with the pasted glyphs, which setting the attributes takes off.
        coordinator.isSettingText = true
        storage.beginEditing()
        storage.setAttributes(attributes, range: NSRange(location: 0, length: storage.length))
        storage.addSampleGlyphs(glyphs)
        storage.endEditing()
        coordinator.isSettingText = false
        coordinator.styledLength = storage.length
        coordinator.marks = nil
        mark(view, context: context)
    }

    private func mark(_ view: NSTextView, context: Context) {
        let coordinator = context.coordinator
        guard let manager = view.textLayoutManager, let content = (view as? SampleTextView)?.content, let storage = view.textStorage
        else { return }
        guard let former, !CFEqual(former, font) else {
            coordinator.marks = nil
            if coordinator.hasMarks { coordinator.clearMarks(in: manager, view: view) }
            return
        }
        guard !view.hasMarkedText() else { return }
        let marks = Marks(font: font, former: former, text: storage.string)
        guard marks != coordinator.marks else { return }
        coordinator.marks = marks
        let hadMarks = coordinator.hasMarks
        if hadMarks { coordinator.clearMarks(in: manager, view: view, redrawing: false) }
        let start = content.documentRange.location
        for range in coordinator.ranges(changedFrom: former, to: font, in: storage) {
            guard let from = content.location(start, offsetBy: range.location), let to = content.location(from, offsetBy: range.length),
                  let textRange = NSTextRange(location: from, end: to) else { continue }
            manager.addRenderingAttribute(.foregroundColor, value: NSColor.controlAccentColor, for: textRange)
            coordinator.hasMarks = true
        }
        if hadMarks || coordinator.hasMarks { Coordinator.redraw(manager, view: view) }
    }

    struct Marks: Equatable {
        let font: CTFont
        let former: CTFont
        let text: String
    }

    struct GlyphStyle: Equatable {
        let family: String
        let face: FontFace
        let font: CTFont

        static func == (a: GlyphStyle, b: GlyphStyle) -> Bool {
            a.family == b.family && a.face.id == b.face.id && CFEqual(a.font, b.font)
        }
    }

    struct Style: Equatable {
        let font: CTFont
        let kerning: Double
        let lineHeight: Double
        let alignment: NSTextAlignment

        var attributes: [NSAttributedString.Key: Any] {
            let paragraph = NSMutableParagraphStyle()
            paragraph.minimumLineHeight = lineHeight
            paragraph.maximumLineHeight = lineHeight
            paragraph.alignment = alignment
            var attributes: [NSAttributedString.Key: Any] = [.font: font as NSFont, .paragraphStyle: paragraph, .foregroundColor: NSColor.textColor]
            // A kern of 0 means no kerning at all, so pairs like Va stood apart, and not tracking, which breaks ligatures apart once it isn't 0.
            if kerning != 0 { attributes[.kern] = kerning }
            return attributes
        }

        var raise: CGFloat {
            (lineHeight - CTFontGetAscent(font).rounded() - CTFontGetDescent(font).rounded()) / 2
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate, NSTextStorageDelegate, NSTextLayoutManagerDelegate,
                             NSTextContentStorageDelegate {
        var text: Binding<String>
        var glyphs: Binding<[SampleGlyphRun]>
        var defaultText: String
        var style: Style?
        var styledLength = 0
        var glyphStyle: GlyphStyle? {
            didSet { if glyphStyle != oldValue { shownGlyphs.removeAll() } }
        }
        private var shownGlyphs: [SampleGlyph: CGGlyph?] = [:]
        var markedGlyphs: [SampleGlyphRun]?
        var marks: Marks?
        var hasMarks = false
        var isSettingText = false
        var caseChange: CaseChange?
        var hoveredCase: CaseConversion?
        var isChangingCase = false
        let undoManager = UndoManager()
        private weak var forwardedUndo: UndoManager?

        init(text: Binding<String>, glyphs: Binding<[SampleGlyphRun]>, defaultText: String) {
            self.text = text
            self.glyphs = glyphs
            self.defaultText = defaultText
        }

        func undoManager(for view: NSTextView) -> UndoManager? { undoManager }

        func forwardUndo(to windowUndo: UndoManager) {
            forwardedUndo = windowUndo
            windowUndo.registerUndo(withTarget: self) { $0.forward(undoing: true) }
        }

        private func forward(undoing: Bool) {
            guard let windowUndo = forwardedUndo else { return }
            isChangingCase = true
            if undoing { undoManager.undo() } else { undoManager.redo() }
            isChangingCase = false
            windowUndo.registerUndo(withTarget: self) { $0.forward(undoing: !undoing) }
        }

        func stopForwardingUndo() {
            forwardedUndo?.removeAllActions(withTarget: self)
            forwardedUndo = nil
        }

        func textDidChange(_ notification: Notification) {
            guard let view = notification.object as? NSTextView else { return }
            styledLength = view.textStorage?.length ?? 0
        }

        // Here, as the text view doesn't tell its delegate about a change that's undone.
        func textStorage(_ storage: NSTextStorage, didProcessEditing editedMask: NSTextStorageEditActions, range: NSRange,
                         changeInLength: Int) {
            guard editedMask.contains(.editedCharacters), !isSettingText else { return }
            // Any other change to the text must end the forwarding, or the window's Undo would undo that change instead of the case change.
            if !isChangingCase { stopForwardingUndo() }
            styledLength = storage.length
            marks = nil
            if storage.string != text.wrappedValue { text.wrappedValue = storage.string }
            let pasted = storage.sampleGlyphs()
            markedGlyphs = pasted
            if pasted != glyphs.wrappedValue { glyphs.wrappedValue = pasted }
        }

        func textView(_ view: NSTextView, shouldChangeTypingAttributes oldAttributes: [String: Any],
                      toAttributes newAttributes: [NSAttributedString.Key: Any]) -> [NSAttributedString.Key: Any] {
            newAttributes.withoutGlyphs
        }

        func textContentStorage(_ content: NSTextContentStorage, textParagraphWith range: NSRange) -> NSTextParagraph? {
            guard let storage = content.textStorage, let glyphStyle else { return nil }
            return NSTextParagraph(attributedString: paragraph(range, in: storage, font: glyphStyle.font))
        }

        private func paragraph(_ range: NSRange, in storage: NSTextStorage, font: CTFont) -> NSAttributedString {
            let paragraph = NSMutableAttributedString(attributedString: storage.attributedSubstring(from: range))
            guard let glyphStyle else { return paragraph }
            if !CFEqual(font, glyphStyle.font) {
                paragraph.enumerateAttribute(.font, in: NSRange(location: 0, length: paragraph.length)) { value, run, _ in
                    if let shown = value as? NSFont, CFEqual(shown as CTFont, glyphStyle.font) { paragraph.addAttribute(.font, value: font as NSFont, range: run) }
                }
            }
            for run in storage.sampleGlyphs(in: range) where run.glyph.family == glyphStyle.family {
                guard let glyph = shownGlyph(run.glyph, in: glyphStyle),
                      let info = NSGlyphInfo(cgGlyph: glyph, for: font as NSFont, baseString: run.glyph.characters)
                else { continue }
                paragraph.addAttribute(.glyphInfo, value: info, range: run.range)
            }
            paragraph.showMissingAsNotdef(in: font)
            return paragraph
        }

        func ranges(changedFrom former: CTFont, to font: CTFont, in storage: NSTextStorage) -> [NSRange] {
            let text = storage.string as NSString
            var ranges: [NSRange] = []
            text.enumerateSubstrings(in: NSRange(location: 0, length: text.length), options: [.byParagraphs, .substringNotRequired]) { _, range, _, _ in
                guard range.length > 0 else { return }
                let now = Self.clusters(of: self.paragraph(range, in: storage, font: font))
                let then = Self.clusters(of: self.paragraph(range, in: storage, font: former))
                let bounds = Set(now.map(\.index)).intersection(then.map(\.index)).union([0, range.length]).sorted()
                var inNow = 0, inThen = 0
                for (from, to) in zip(bounds, bounds.dropFirst()) {
                    func glyphs(_ clusters: [(index: Int, glyphs: [CGGlyph])], from start: inout Int) -> [CGGlyph] {
                        var glyphs: [CGGlyph] = []
                        while start < clusters.count, clusters[start].index < to {
                            glyphs += clusters[start].glyphs
                            start += 1
                        }
                        return glyphs
                    }
                    guard glyphs(now, from: &inNow) != glyphs(then, from: &inThen) else { continue }
                    let changed = text.rangeOfComposedCharacterSequences(for: NSRange(location: range.location + from, length: to - from))
                    if let last = ranges.last, NSMaxRange(last) >= changed.location {
                        ranges[ranges.count - 1] = NSUnionRange(last, changed)
                    } else {
                        ranges.append(changed)
                    }
                }
            }
            return ranges
        }

        private static func clusters(of string: NSAttributedString) -> [(index: Int, glyphs: [CGGlyph])] {
            var clusters: [Int: [CGGlyph]] = [:]
            for run in CTLineGetGlyphRuns(CTLineCreateWithAttributedString(string as CFAttributedString)) as? [CTRun] ?? [] {
                let count = CTRunGetGlyphCount(run)
                var glyphs = [CGGlyph](repeating: 0, count: count), indices = [CFIndex](repeating: 0, count: count)
                CTRunGetGlyphs(run, CFRange(location: 0, length: count), &glyphs)
                CTRunGetStringIndices(run, CFRange(location: 0, length: count), &indices)
                for (glyph, index) in zip(glyphs, indices) { clusters[index, default: []].append(glyph) }
            }
            return clusters.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
        }

        func clearMarks(in manager: NSTextLayoutManager, view: NSTextView, redrawing: Bool = true) {
            manager.removeRenderingAttribute(.foregroundColor, for: manager.documentRange)
            hasMarks = false
            guard redrawing else { return }
            if let storage = view.textStorage, storage.length > 0 {
                storage.beginEditing()
                storage.edited(.editedAttributes, range: NSRange(location: 0, length: storage.length), changeInLength: 0)
                storage.endEditing()
            }
            Self.redraw(manager, view: view)
        }

        static func redraw(_ manager: NSTextLayoutManager, view: NSTextView) {
            manager.invalidateLayout(for: manager.documentRange)
            manager.textViewportLayoutController.layoutViewport()
            view.needsDisplay = true
        }

        private func shownGlyph(_ glyph: SampleGlyph, in style: GlyphStyle) -> CGGlyph? {
            if let shown = shownGlyphs[glyph] { return shown }
            let shown = glyph.glyph(in: style.font, face: style.face)
            shownGlyphs[glyph] = shown
            return shown
        }

        func textDidEndEditing(_ notification: Notification) {
            guard let view = notification.object as? NSTextView, let storage = view.textStorage,
                  view.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            let all = NSRange(location: 0, length: storage.length)
            view.breakUndoCoalescing()
            guard view.shouldChangeText(in: all, replacementString: defaultText) else { return }
            storage.replaceCharacters(in: all, with: NSAttributedString(string: defaultText, attributes: view.typingAttributes))
            view.didChangeText()
        }

        func textLayoutManager(_ manager: NSTextLayoutManager, textLayoutFragmentFor location: any NSTextLocation,
                               in element: NSTextElement) -> NSTextLayoutFragment {
            UnclippedFragment(textElement: element, range: element.elementRange)
        }
    }
}

extension Notification.Name {
    static let leaveSampleText = Notification.Name("leaveSampleText")
}

final class SampleTextView: NSTextView {
    var content: NSTextContentStorage?
    var makeMenu: (() -> NSMenu?)?
    var roomAbove: CGFloat = 0 {
        didSet {
            guard roomAbove != oldValue else { return }
            invalidateTextContainerOrigin()
            needsDisplay = true
        }
    }
    private var shownMenu: NSMenu?

    func tearDown() {
        makeMenu = nil
        shownMenu = nil
    }

    override var textContainerOrigin: NSPoint { NSPoint(x: textContainerInset.width, y: roomAbove) }

    override func cancelOperation(_ sender: Any?) {
        NotificationCenter.default.post(name: .leaveSampleText, object: window)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let makeMenu else { return super.menu(for: event) }
        shownMenu = makeMenu()
        return shownMenu
    }

    override var readablePasteboardTypes: [NSPasteboard.PasteboardType] {
        [.sampleClip] + super.readablePasteboardTypes
    }

    // NSTextView puts a dropped file's path or URL in the text: a glyph dragged off the page and let go here would leave its temporary file's path in the sample.
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        carriesFile(sender) ? [] : super.draggingEntered(sender)
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        carriesFile(sender) ? [] : super.draggingUpdated(sender)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        carriesFile(sender) ? false : super.performDragOperation(sender)
    }

    private func carriesFile(_ drag: NSDraggingInfo) -> Bool {
        drag.draggingPasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
    }

    override func preferredPasteboardType(from availableTypes: [NSPasteboard.PasteboardType],
                                          restrictedToTypesFrom allowedTypes: [NSPasteboard.PasteboardType]?) -> NSPasteboard.PasteboardType? {
        if availableTypes.contains(.sampleClip), allowedTypes?.contains(.sampleClip) ?? true { return .sampleClip }
        return super.preferredPasteboardType(from: availableTypes, restrictedToTypesFrom: allowedTypes)
    }

    func replaceText(with string: String) {
        guard let window, let storage = textStorage else { return }
        if hasMarkedText() {
            inputContext?.discardMarkedText()
            unmarkText()
        }
        if !(window.firstResponder is NSText) { window.makeFirstResponder(self) }
        let all = NSRange(location: 0, length: storage.length)
        breakUndoCoalescing()
        guard shouldChangeText(in: all, replacementString: string) else { return }
        let attributes = typingAttributes.withoutGlyphs
        storage.replaceCharacters(in: all, with: NSAttributedString(string: string, attributes: attributes))
        didChangeText()
        breakUndoCoalescing()
        setSelectedRange(NSRange(location: storage.length, length: 0))
    }

    @discardableResult
    func convert(_ conversion: CaseConversion, in font: CTFont, inSelection: Bool) -> Bool {
        guard let storage = textStorage else { return false }
        if hasMarkedText() {
            inputContext?.discardMarkedText()
            unmarkText()
        }
        guard let (range, new) = converted(conversion, in: font, inSelection: inSelection) else { return false }
        let selected = inSelection ? selectedRange() : NSRange(location: selectedRange().location, length: 0)
        breakUndoCoalescing()
        guard shouldChangeText(in: range, replacementString: new.string) else { return false }
        storage.replaceCharacters(in: range, with: new)
        didChangeText()
        breakUndoCoalescing()
        setSelectedRange(selected.length > 0 ? NSRange(location: range.location, length: new.length)
                                              : NSRange(location: min(selected.location, storage.length), length: 0))
        return true
    }

    func preview(of conversion: CaseConversion, in font: CTFont, inSelection: Bool) -> CasePreview? {
        guard let storage = textStorage, !hasMarkedText(),
              let (range, new) = converted(conversion, in: font, inSelection: inSelection) else { return nil }
        let whole = NSMutableAttributedString(attributedString: storage)
        whole.replaceCharacters(in: range, with: new)
        return CasePreview(text: whole.string, glyphs: whole.sampleGlyphs())
    }

    private func converted(_ conversion: CaseConversion, in font: CTFont, inSelection: Bool) -> (range: NSRange, text: NSAttributedString)? {
        guard let storage = textStorage else { return nil }
        let selected = selectedRange()
        let range = inSelection && selected.length > 0 ? selected : NSRange(location: 0, length: storage.length)
        let old = storage.attributedSubstring(from: range)
        var capitalSharpS: UniChar = 0x1E9E, glyph: CGGlyph = 0
        let converted = conversion.apply(to: old.string, capitalSharpS: CTFontGetGlyphsForCharacters(font, &capitalSharpS, &glyph, 1))
        guard converted != old.string else { return nil }
        let new = NSMutableAttributedString(string: converted, attributes: typingAttributes.withoutGlyphs)
        // Letter for letter, unless one became two, like ß as SS.
        if (converted as NSString).length == old.length {
            let oldString = old.string as NSString, newString = converted as NSString
            old.enumerateAttributes(in: NSRange(location: 0, length: old.length)) { attributes, run, _ in
                let same = oldString.substring(with: run) == newString.substring(with: run)
                new.setAttributes(same ? attributes : attributes.withoutGlyphs, range: run)
            }
        }
        return (range, new)
    }

    override func readSelection(from pasteboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        guard type == .sampleClip, let clip = SampleClip.read(from: pasteboard) else {
            return super.readSelection(from: pasteboard, type: type)
        }
        let range = rangeForUserTextChange
        guard range.location != NSNotFound, let storage = textStorage else { return false }
        breakUndoCoalescing()
        guard shouldChangeText(in: range, replacementString: clip.text) else { return false }
        let attributes = typingAttributes.withoutGlyphs
        let pasted = NSMutableAttributedString(string: clip.text, attributes: attributes)
        pasted.addSampleGlyphs(clip.glyphs)
        storage.replaceCharacters(in: range, with: pasted)
        didChangeText()
        setSelectedRange(NSRange(location: range.location + pasted.length, length: 0))
        breakUndoCoalescing()
        return true
    }

    override func writeSelection(to pasteboard: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool {
        guard super.writeSelection(to: pasteboard, types: types) else { return false }
        let ranges = selectedRanges.map(\.rangeValue)
        if ranges.count == 1, let range = ranges.first, let storage = textStorage {
            let glyphs = storage.sampleGlyphs(in: range)
            if !glyphs.isEmpty {
                SampleClip(text: (storage.string as NSString).substring(with: range), glyphs: glyphs).add(to: pasteboard)
            }
        }
        return true
    }
}

private struct SampleMenu<Content: View>: View {
    weak var view: NSTextView?
    let place: SampleSources.Place
    let showMessage: (String) -> Void
    let content: Content

    var body: some View {
        let hasSelection = (view?.selectedRange().length ?? 0) > 0
        Button("Cut", systemImage: "scissors") { view?.cut(nil) }
            .disabled(!hasSelection)
        Button("Copy", systemImage: "doc.on.doc") { view?.copy(nil) }
            .disabled(!hasSelection)
        Button("Paste", systemImage: "doc.on.clipboard") { view?.paste(nil) }
        Divider()
        RandomTextMenu(place: place, current: { view?.window == nil ? nil : view?.string }, wholeParagraph: true,
                       apply: { (view as? SampleTextView)?.replaceText(with: $0) }, showMessage: showMessage)
        if let article = SampleSources.shared.source(of: view?.string ?? "") {
            Button("Open “\(article.title)” on Wikipedia", systemImage: "safari") { NSWorkspace.shared.open(article.url) }
        }
        Divider()
        content
    }
}

nonisolated private final class SampleLayoutManager: NSTextLayoutManager {
    var font: CTFont?
    var raise: CGFloat = 0

    override func enumerateTextSegments(in textRange: NSTextRange, type: SegmentType, options: SegmentOptions = [],
                                        using block: (NSTextRange?, CGRect, CGFloat, NSTextContainer) -> Bool) {
        guard textRange.isEmpty, let font else { return super.enumerateTextSegments(in: textRange, type: type, options: options, using: block) }
        let ascent = CTFontGetAscent(font).rounded(), descent = CTFontGetDescent(font).rounded()
        super.enumerateTextSegments(in: textRange, type: type, options: options) { range, frame, baseline, container in
            let caret = CGRect(x: frame.minX, y: frame.minY + baseline - raise - ascent, width: frame.width, height: ascent + descent)
            return block(range, caret, ascent, container)
        }
    }
}

nonisolated private final class UnclippedFragment: NSTextLayoutFragment {
    private var raise: CGFloat { (textLayoutManager as? SampleLayoutManager)?.raise ?? 0 }
    private var cachedSurface: (raise: CGFloat, lines: Int, base: CGRect, bounds: CGRect)?

    override func invalidateLayout() {
        cachedSurface = nil
        super.invalidateLayout()
    }

    override func draw(at point: CGPoint, in context: CGContext) {
        super.draw(at: CGPoint(x: point.x, y: point.y - raise), in: context)
        // AppKit keeps only the area it thinks was drawn, which it guesses for text from the font's bounding box, too small in some variable fonts, so a clear fill claims the whole surface.
        context.saveGState()
        context.setFillColor(CGColor(gray: 0, alpha: 0))
        context.fill(renderingSurfaceBounds.offsetBy(dx: point.x, dy: point.y))
        context.restoreGState()
    }

    override var renderingSurfaceBounds: CGRect {
        let raise = raise
        let base = super.renderingSurfaceBounds
        let lines = textLineFragments
        if let cached = cachedSurface, cached.raise == raise, cached.lines == lines.count, cached.base == base {
            return cached.bounds
        }
        let bounds = lines.reduce(base.offsetBy(dx: 0, dy: -raise)) { bounds, line in
            let string = line.attributedString.attributedSubstring(from: line.characterRange)
            let ink = CTLineGetBoundsWithOptions(CTLineCreateWithAttributedString(string), .useGlyphPathBounds)
            guard !ink.isNull, !ink.isEmpty else { return bounds }
            let x = line.typographicBounds.minX + line.glyphOrigin.x
            let baseline = line.typographicBounds.minY + line.glyphOrigin.y - raise
            let glyphs = CGRect(x: x + ink.minX, y: baseline - ink.maxY, width: ink.width, height: ink.height)
            return bounds.union(glyphs.insetBy(dx: -2, dy: -2))
        }
        cachedSurface = (raise, lines.count, base, bounds)
        return bounds
    }
}
