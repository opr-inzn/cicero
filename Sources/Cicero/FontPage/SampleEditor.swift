import AppKit
import CiceroCore
import SwiftUI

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
    var isVertical = false
    var isRightToLeft = false
    var shortestColumn: CGFloat = 0
    let margin: CGFloat
    let roomAbove: CGFloat
    let roomBelow: CGFloat
    var caseChange: CaseChange?
    var former: CTFont?
    let place: SampleSources.Place
    let showMessage: (String) -> Void
    @ViewBuilder let menu: () -> MenuContent

    func makeCoordinator() -> Coordinator { Coordinator(text: $text, glyphs: $glyphs, defaultText: defaultText) }

    func makeNSView(context: Context) -> NSTextView {
        guard !isVertical else { return makeVerticalView(context: context) }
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

    // TextKit 2 lays vertical text out as one sideways line, so vertical text needs a TextKit 1 view.
    private func makeVerticalView(context: Context) -> NSTextView {
        let view = SampleTextView(usingTextLayoutManager: false)
        view.textContainer?.replaceLayoutManager(NotdefLayoutManager())
        view.layoutManager?.usesFontLeading = false
        view.isVertical = true
        view.layoutManager?.delegate = context.coordinator
        view.delegate = context.coordinator
        view.textStorage?.delegate = context.coordinator
        context.coordinator.isVertical = true
        view.drawsBackground = false
        view.isRichText = false
        view.importsGraphics = false
        view.allowsUndo = true
        view.isVerticallyResizable = false
        view.isHorizontallyResizable = false
        view.textContainer?.widthTracksTextView = false
        view.textContainer?.heightTracksTextView = false
        view.textContainer?.lineFragmentPadding = 0
        view.setLayoutOrientation(.vertical)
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
    }

    static func dismantleNSView(_ view: NSTextView, coordinator: Coordinator) {
        coordinator.stopForwardingUndo()
        (view as? SampleTextView)?.tearDown()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView view: NSTextView, context: Context) -> CGSize? {
        if isVertical { return verticalSize(proposal, view: view, context: context) }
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

    private func verticalSize(_ proposal: ProposedViewSize, view: NSTextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0, let container = view.textContainer, let storage = view.textStorage
        else { return nil }
        let coordinator = context.coordinator
        let fit = Coordinator.ColumnFit(text: view.string, style: coordinator.style, glyphs: coordinator.markedGlyphs, shortest: shortestColumn)
        if let known = coordinator.columnFit, known.fit == fit { return CGSize(width: width, height: known.length) }
        // Measured in a text view of its own: the shown one, once in a window, keeps the old columns when its container changes size.
        let measure = coordinator.measuringView
        measure.textStorage?.setAttributedString(storage)
        guard let manager = measure.layoutManager, let measured = measure.textContainer else { return nil }
        manager.delegate = coordinator
        measured.size = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        manager.ensureLayout(for: measured)
        var longest: CGFloat = 0
        manager.enumerateLineFragments(forGlyphRange: manager.glyphRange(for: measured)) { _, used, _, _, _ in longest = max(longest, used.width) }
        let length = max(shortestColumn, CTFontGetSize(font), longest.rounded(.up) + 1)
        let shown = view.frame.height > 0 ? view.frame.height : length
        if container.size.width != shown { container.size = NSSize(width: shown, height: .greatestFiniteMagnitude) }
        coordinator.columnFit = (fit, length)
        return CGSize(width: width, height: length)
    }

    private func setMenu(of view: NSTextView) {
        (view as? SampleTextView)?.makeMenu = { [weak view, menu, place, showMessage] in
            view.map { NSHostingMenu(rootView: SampleMenu(view: $0, place: place, showMessage: showMessage, content: menu())) }
        }
    }

    private func update(_ view: NSTextView, context: Context) {
        setMenu(of: view)
        view.textContainerInset = isVertical ? NSSize(width: 0, height: margin) : NSSize(width: margin, height: 0)
        (view as? SampleTextView)?.roomAbove = roomAbove
        let coordinator = context.coordinator
        let style = Style(font: font, kerning: kerning, lineHeight: lineHeight, alignment: alignment, isRightToLeft: isRightToLeft)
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
        if (view as? SampleTextView)?.isVertical == true, let manager = view.layoutManager as? NotdefLayoutManager { manager.font = font }
        let attributes = style.attributes
        view.typingAttributes = attributes
        view.defaultParagraphStyle = attributes[.paragraphStyle] as? NSParagraphStyle
        // In one edit with the pasted glyphs, which setting the attributes takes off.
        coordinator.isSettingText = true
        storage.beginEditing()
        storage.setAttributes(attributes, range: NSRange(location: 0, length: storage.length))
        storage.addSampleGlyphs(glyphs)
        if isVertical { coordinator.showGlyphs(in: storage, range: NSRange(location: 0, length: storage.length)) }
        storage.endEditing()
        coordinator.isSettingText = false
        coordinator.styledLength = storage.length
        coordinator.marks = nil
        mark(view, context: context)
    }

    private func mark(_ view: NSTextView, context: Context) {
        let coordinator = context.coordinator
        guard !isVertical else { return markVertical(view, context: context) }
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

    private func markVertical(_ view: NSTextView, context: Context) {
        let coordinator = context.coordinator
        // Only a TextKit 1 view: asking a TextKit 2 view for its layout manager turns it into TextKit 1 for good.
        guard let manager = view.layoutManager, let storage = view.textStorage else { return }
        let all = NSRange(location: 0, length: storage.length)
        guard let former, !CFEqual(former, font) else {
            coordinator.marks = nil
            if coordinator.hasMarks {
                manager.removeTemporaryAttribute(.foregroundColor, forCharacterRange: all)
                coordinator.hasMarks = false
            }
            return
        }
        guard !view.hasMarkedText() else { return }
        let marks = Marks(font: font, former: former, text: storage.string)
        guard marks != coordinator.marks else { return }
        coordinator.marks = marks
        manager.removeTemporaryAttribute(.foregroundColor, forCharacterRange: all)
        coordinator.hasMarks = false
        for range in coordinator.ranges(changedFrom: former, to: font, in: storage) {
            manager.addTemporaryAttribute(.foregroundColor, value: NSColor.controlAccentColor, forCharacterRange: range)
            coordinator.hasMarks = true
        }
    }

    struct Marks: Equatable {
        let font: CTFont
        let former: CTFont
        let text: String

        static func == (a: Marks, b: Marks) -> Bool {
            CFEqual(a.font, b.font) && CFEqual(a.former, b.former) && a.text == b.text
        }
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
        var isRightToLeft = false

        var attributes: [NSAttributedString.Key: Any] {
            let paragraph = NSMutableParagraphStyle()
            paragraph.minimumLineHeight = lineHeight
            paragraph.maximumLineHeight = lineHeight
            paragraph.alignment = alignment
            paragraph.baseWritingDirection = isRightToLeft ? .rightToLeft : .leftToRight
            var attributes: [NSAttributedString.Key: Any] = [.font: font as NSFont, .paragraphStyle: paragraph, .foregroundColor: NSColor.textColor]
            // A kern of 0 means no kerning at all, so pairs like Va stood apart, and not tracking, which breaks ligatures apart once it isn't 0.
            if kerning != 0 { attributes[.kern] = kerning }
            return attributes
        }

        var raise: CGFloat {
            (lineHeight - CTFontGetAscent(font).rounded() - CTFontGetDescent(font).rounded()) / 2
        }

        static func == (a: Style, b: Style) -> Bool {
            CFEqual(a.font, b.font) && a.kerning == b.kerning && a.lineHeight == b.lineHeight && a.alignment == b.alignment && a.isRightToLeft == b.isRightToLeft
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate, NSTextStorageDelegate, NSTextLayoutManagerDelegate,
                             NSTextContentStorageDelegate, NSLayoutManagerDelegate {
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
        var isChangingCase = false
        var isVertical = false
        var columnFit: (fit: ColumnFit, length: CGFloat)?
        private var knownBaseline: (style: Style?, value: CGFloat?)?
        lazy var measuringView: NSTextView = {
            let view = NSTextView(usingTextLayoutManager: false)
            view.layoutManager?.usesFontLeading = false
            view.isVerticallyResizable = false
            view.isHorizontallyResizable = false
            view.textContainer?.widthTracksTextView = false
            view.textContainer?.heightTracksTextView = false
            view.textContainer?.lineFragmentPadding = 0
            view.setLayoutOrientation(.vertical)
            return view
        }()
        let undoManager = UndoManager()

        struct ColumnFit: Equatable {
            let text: String
            let style: Style?
            let glyphs: [SampleGlyphRun]?
            let shortest: CGFloat
        }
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
            if isVertical { showGlyphs(in: storage, range: (storage.string as NSString).paragraphRange(for: range)) }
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
            newAttributes.filter { $0.key != .sampleGlyph && $0.key != .glyphInfo }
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

        // A TextKit 1 view has no paragraphs made at drawing time, so the pasted glyphs go in the text itself.
        func showGlyphs(in storage: NSTextStorage, range: NSRange) {
            guard let glyphStyle, range.length > 0, NSMaxRange(range) <= storage.length else { return }
            storage.removeAttribute(.glyphInfo, range: range)
            let shown = paragraph(range, in: storage, font: glyphStyle.font)
            shown.enumerateAttribute(.glyphInfo, in: NSRange(location: 0, length: shown.length)) { value, run, _ in
                guard let value = value as? NSGlyphInfo, value.glyphID != 0 else { return }
                storage.addAttribute(.glyphInfo, value: value, range: NSRange(location: range.location + run.location, length: run.length))
            }
        }

        // TextKit 1 puts a fallback font on characters the font lacks before the glyph info is read, so they would show in another font instead of as the font's .notdef.
        func layoutManager(_ manager: NSLayoutManager, shouldGenerateGlyphs glyphs: UnsafePointer<CGGlyph>,
                           properties: UnsafePointer<NSLayoutManager.GlyphProperty>, characterIndexes: UnsafePointer<Int>, font: NSFont,
                           forGlyphRange range: NSRange) -> Int {
            guard let own = ownFont(instead: font) else { return 0 }
            // Glyph 0 would become a null glyph, with no advance, so the .notdef stands in as a control glyph that the layout manager draws.
            let notdef = [CGGlyph](repeating: 0, count: range.length)
            let text = (manager.textStorage?.string ?? "") as NSString
            var shown = Set<Int>()
            let control = (0..<range.length).map { index -> NSLayoutManager.GlyphProperty in
                let character = characterIndexes[index]
                guard character < text.length, shown.insert(character).inserted else { return .null }
                let starts = text.rangeOfComposedCharacterSequence(at: character).location == character
                return starts || missingFont(at: character - 1, in: manager) == nil ? .controlCharacter : .null
            }
            manager.setGlyphs(notdef, properties: control, characterIndexes: characterIndexes, font: own as NSFont, forGlyphRange: range)
            return range.length
        }

        func layoutManager(_ manager: NSLayoutManager, shouldUse action: NSLayoutManager.ControlCharacterAction,
                           forControlCharacterAt index: Int) -> NSLayoutManager.ControlCharacterAction {
            missingFont(at: index, in: manager) == nil ? action : .whitespace
        }

        func layoutManager(_ manager: NSLayoutManager, boundingBoxForControlGlyphAt glyphIndex: Int, for textContainer: NSTextContainer,
                           proposedLineFragment proposedRect: NSRect, glyphPosition: NSPoint, characterIndex: Int) -> NSRect {
            guard let own = missingFont(at: characterIndex, in: manager) else { return NSRect(origin: glyphPosition, size: .zero) }
            var glyph: CGGlyph = 0
            var advance = CGSize.zero
            CTFontGetAdvancesForGlyphs(own, .vertical, &glyph, &advance, 1)
            return NSRect(x: glyphPosition.x, y: 0, width: advance.width, height: proposedRect.height)
        }

        // A missing character's fallback font sets where the whole column sits, so that column gets the place of one in the font's own characters.
        func layoutManager(_ manager: NSLayoutManager, shouldSetLineFragmentRect lineFragmentRect: UnsafeMutablePointer<NSRect>,
                           lineFragmentUsedRect: UnsafeMutablePointer<NSRect>, baselineOffset: UnsafeMutablePointer<CGFloat>,
                           in textContainer: NSTextContainer, forGlyphRange range: NSRange) -> Bool {
            let missing = (range.location..<NSMaxRange(range)).contains {
                manager.propertyForGlyph(at: $0) == .controlCharacter && missingFont(at: manager.characterIndexForGlyph(at: $0), in: manager) != nil
            }
            guard missing, let storage = manager.textStorage, let baseline = ownBaseline(in: storage) else { return false }
            (manager as? NotdefLayoutManager)?.across = baseline
            baselineOffset.pointee = baseline
            return true
        }

        private func ownBaseline(in storage: NSTextStorage) -> CGFloat? {
            if let known = knownBaseline, known.style == style { return known.value }
            guard let style else { return nil }
            let characters = CTFontCopyCharacterSet(style.font) as CharacterSet
            let sample = ["あ", "国", "가", "A", "0"].first { $0.unicodeScalars.allSatisfy(characters.contains) } ?? ownCharacter(in: storage, font: style.font)
            var value: CGFloat?
            if let sample {
                let view = NSTextView(usingTextLayoutManager: false)
                view.layoutManager?.usesFontLeading = false
                view.textContainer?.lineFragmentPadding = 0
                view.setLayoutOrientation(.vertical)
                view.textStorage?.setAttributedString(NSAttributedString(string: sample, attributes: style.attributes))
                if let manager = view.layoutManager, let container = view.textContainer {
                    container.size = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
                    manager.ensureLayout(for: container)
                    if manager.numberOfGlyphs > 0 { value = manager.location(forGlyphAt: 0).y }
                }
            }
            knownBaseline = (style, value)
            return value
        }

        private func ownCharacter(in storage: NSTextStorage, font: CTFont) -> String? {
            let name = CTFontCopyPostScriptName(font) as String
            let text = storage.string as NSString
            var own: String?
            text.enumerateSubstrings(in: NSRange(location: 0, length: text.length), options: .byComposedCharacterSequences) { character, range, _, stop in
                guard let character, !character.allSatisfy(\.isWhitespace),
                      let shown = storage.attribute(.font, at: range.location, effectiveRange: nil) as? NSFont,
                      CTFontCopyPostScriptName(shown as CTFont) as String == name else { return }
                own = character
                stop.pointee = true
            }
            return own
        }

        func missingFont(at index: Int, in manager: NSLayoutManager) -> CTFont? {
            guard let storage = manager.textStorage, index >= 0, index < storage.length,
                  let font = storage.attribute(.font, at: index, effectiveRange: nil) as? NSFont else { return nil }
            return ownFont(instead: font)
        }

        private func ownFont(instead font: NSFont) -> CTFont? {
            guard let glyphStyle, CTFontCopyPostScriptName(font as CTFont) as String != CTFontCopyPostScriptName(glyphStyle.font) as String
            else { return nil }
            return CTFontCreateCopyWithAttributes(glyphStyle.font, font.pointSize, nil, nil)
        }

        func ranges(changedFrom former: CTFont, to font: CTFont, in storage: NSTextStorage) -> [NSRange] {
            let text = storage.string as NSString
            var ranges: [NSRange] = []
            text.enumerateSubstrings(in: NSRange(location: 0, length: text.length), options: [.byParagraphs, .substringNotRequired]) { _, range, _, _ in
                guard range.length > 0 else { return }
                let now = Self.clusters(of: self.shaped(self.paragraph(range, in: storage, font: font)))
                let then = Self.clusters(of: self.shaped(self.paragraph(range, in: storage, font: former)))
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

        private func shaped(_ paragraph: NSAttributedString) -> NSAttributedString {
            guard isVertical else { return paragraph }
            let vertical = NSMutableAttributedString(attributedString: paragraph)
            vertical.addAttribute(NSAttributedString.Key(kCTVerticalFormsAttributeName as String), value: true, range: NSRange(location: 0, length: vertical.length))
            return vertical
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
    var isVertical = false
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

    override var textContainerOrigin: NSPoint {
        isVertical ? NSPoint(x: 0, y: textContainerInset.height) : NSPoint(x: textContainerInset.width, y: roomAbove)
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        guard isVertical, newSize.height > 0, let container = textContainer, container.size.width != newSize.height else { return }
        container.size = NSSize(width: newSize.height, height: .greatestFiniteMagnitude)
    }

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
        let attributes = typingAttributes.filter { $0.key != .sampleGlyph && $0.key != .glyphInfo }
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
        let selected = inSelection ? selectedRange() : NSRange(location: selectedRange().location, length: 0)
        let range = selected.length > 0 ? selected : NSRange(location: 0, length: storage.length)
        let old = storage.attributedSubstring(from: range)
        var capitalSharpS: UniChar = 0x1E9E, glyph: CGGlyph = 0
        let converted = conversion.apply(to: old.string, capitalSharpS: CTFontGetGlyphsForCharacters(font, &capitalSharpS, &glyph, 1))
        guard converted != old.string else { return false }
        let new = NSMutableAttributedString(string: converted, attributes: typingAttributes.filter { $0.key != .sampleGlyph && $0.key != .glyphInfo })
        // Letter for letter, unless one became two, like ß as SS.
        if (converted as NSString).length == old.length {
            let oldString = old.string as NSString, newString = converted as NSString
            old.enumerateAttributes(in: NSRange(location: 0, length: old.length)) { attributes, run, _ in
                let same = oldString.substring(with: run) == newString.substring(with: run)
                new.setAttributes(same ? attributes : attributes.filter { $0.key != .sampleGlyph && $0.key != .glyphInfo }, range: run)
            }
        }
        breakUndoCoalescing()
        guard shouldChangeText(in: range, replacementString: converted) else { return false }
        storage.replaceCharacters(in: range, with: new)
        didChangeText()
        breakUndoCoalescing()
        setSelectedRange(selected.length > 0 ? NSRange(location: range.location, length: new.length)
                                              : NSRange(location: min(selected.location, storage.length), length: 0))
        return true
    }

    override func readSelection(from pasteboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        guard type == .sampleClip, let clip = SampleClip.read(from: pasteboard) else {
            return super.readSelection(from: pasteboard, type: type)
        }
        let range = rangeForUserTextChange
        guard range.location != NSNotFound, let storage = textStorage else { return false }
        breakUndoCoalescing()
        guard shouldChangeText(in: range, replacementString: clip.text) else { return false }
        let attributes = typingAttributes.filter { $0.key != .sampleGlyph && $0.key != .glyphInfo }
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

nonisolated private final class NotdefLayoutManager: NSLayoutManager {
    var font: CTFont?
    var across: CGFloat?

    override func drawGlyphs(forGlyphRange range: NSRange, at origin: NSPoint) {
        super.drawGlyphs(forGlyphRange: range, at: origin)
        guard let context = NSGraphicsContext.current?.cgContext, let ownFont = font, let storage = textStorage else { return }
        let name = CTFontCopyPostScriptName(ownFont) as String
        for index in range.location..<NSMaxRange(range) where propertyForGlyph(at: index) == .controlCharacter {
            let character = characterIndexForGlyph(at: index)
            guard character < storage.length, let shown = storage.attribute(.font, at: character, effectiveRange: nil) as? NSFont,
                  CTFontCopyPostScriptName(shown as CTFont) as String != name else { continue }
            let font = CTFontCreateCopyWithAttributes(ownFont, shown.pointSize, nil, nil)
            var glyph: CGGlyph = 0
            var turn = CGSize.zero
            CTFontGetVerticalTranslationsForGlyphs(font, &glyph, &turn, 1)
            var line = NSRange()
            let fragment = lineFragmentRect(forGlyphAt: index, effectiveRange: &line)
            let across = acrossPosition(in: line) ?? self.across ?? fragment.height / 2
            let along = location(forGlyphAt: index).x
            var position = CGPoint(x: origin.x + fragment.minX + along - turn.height, y: origin.y + fragment.minY + across - turn.width)
            let color = storage.attribute(.foregroundColor, at: character, effectiveRange: nil) ?? NSColor.textColor
            showCGGlyphs(&glyph, positions: &position, count: 1, font: font as NSFont,
                         textMatrix: CGAffineTransform(a: 0, b: -1, c: -1, d: 0, tx: 0, ty: 0), attributes: [.foregroundColor: color], in: context)
        }
    }

    private func acrossPosition(in line: NSRange) -> CGFloat? {
        let isUpright = { (index: Int) in self.propertyForGlyph(at: index) != .controlCharacter && self.propertyForGlyph(at: index) != .null }
        let found = (line.location..<NSMaxRange(line)).first(where: isUpright) ?? (0..<min(numberOfGlyphs, 1000)).first(where: isUpright)
        return found.map { location(forGlyphAt: $0).y }
    }
}
