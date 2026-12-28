import AppKit
import CiceroCore
import SwiftUI

extension Color {
    static let canvas = Color(nsColor: .textBackgroundColor)
    static let ink = Color(nsColor: .textColor)
    static let sidebarSelection = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? .white.withAlphaComponent(0.067)
            : .black.withAlphaComponent(0.046)
    })
    static let selectionSeparator = Color(nsColor: NSColor(name: nil) { appearance in
        .black.withAlphaComponent(appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? 0.25 : 0.06)
    })
    static let appSet = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(srgbRed: 0.72, green: 0.77, blue: 0.85, alpha: 1)
            : NSColor(srgbRed: 0.27, green: 0.31, blue: 0.38, alpha: 1)
    })
    static let solar = Color(nsColor: NSColor(srgbRed: 1, green: 0.392, blue: 0.04, alpha: 1))
}

struct FontText: View {
    let text: String
    let face: FontFace
    let size: Double
    var weight: Double = 400
    var variations: [String: Double] = [:]
    var features: [FeatureSetting] = []
    var resolvesFigures = false
    var lineLimit: Int? = 1
    var lineHeight: Double?
    var scale: ((CTFont) -> CGFloat)?
    var cached = true
    var onCaps = false
    var showsPlaceholder = false
    var keepsDescenders = false
    @State private var readFace: FileFace?

    var body: some View {
        let file = FileFace(face)
        if readFace == file || !FontLoader.shared.wouldWait(for: face.path) {
            let features = resolvesFigures ? FontFeatureGroup.resolveFigures(features, for: face) : features
            let atSize = FontLoader.shared.font(face, size: size, weight: weight, variations: variations, features: features, cached: cached)
            let scale = scale?(atSize) ?? 1
            let font = scale == 1 ? atSize : FontLoader.shared.font(face, size: size * scale, weight: weight, variations: variations,
                                                                    features: features, cached: cached)
            Text(text.isEmpty ? " " : text, notdefIn: font)
                .font(Font(font))
                .lineLimit(lineLimit)
                .lineHeight(lineHeight, natural: font.naturalLineHeight)
                .padding(.bottom, keepsDescenders ? Self.overhang(lineHeight, natural: font.naturalLineHeight) : 0)
                .textRenderer(UnclippedText(font: font))
                .onCaps(onCaps ? font : nil)
        } else {
            Text(text.isEmpty ? " " : text)
                .font(.system(size: size))
                .lineLimit(lineLimit)
                .lineHeight(lineHeight, natural: (NSFont.systemFont(ofSize: size) as CTFont).naturalLineHeight)
                .padding(.bottom, keepsDescenders ? Self.overhang(lineHeight, natural: (NSFont.systemFont(ofSize: size) as CTFont).naturalLineHeight) : 0)
                .onCaps(onCaps ? NSFont.systemFont(ofSize: size) as CTFont : nil)
                .hidden()
                .overlay {
                    if showsPlaceholder { SamplePlaceholder(size: size) }
                }
                .task(id: file) {
                    await FontLoader.shared.read(face.path)
                    if !Task.isCancelled, FontLoader.shared.hasDescriptors(for: face.path) { readFace = file }
                }
        }
    }

    private static func overhang(_ lineHeight: Double?, natural: Double) -> CGFloat {
        // macOS 26 sets the first line at the top of an exact line height, so lines tighter than the font's own push the last line's descenders out at the bottom.
        if #available(macOS 26, *) { return max(0, natural - (lineHeight ?? natural)) }
        return 0
    }
}

private extension View {
    @ViewBuilder func onCaps(_ font: CTFont?) -> some View {
        if let font {
            let size = CTFontGetSize(font)
            let cap = CTFontGetCapHeight(font) > 0 ? CTFontGetCapHeight(font) : size * 0.7
            let baseline = (size * 0.1 + cap).rounded()
            alignmentGuide(.top) { $0[.firstTextBaseline] - baseline }
                .frame(height: baseline + (size * 0.15).rounded(), alignment: .topLeading)
        } else {
            self
        }
    }
}

struct FontLine: View {
    let text: String
    let face: FontFace
    let size: Double
    var weight: Double = 400
    var variations: [String: Double] = [:]
    var features: [FeatureSetting] = []
    var resolvesFigures = false
    let height: CGFloat
    var showsPlaceholder = false
    @State private var readFace: FileFace?
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let file = FileFace(face)
        if readFace == file || !FontLoader.shared.wouldWait(for: face.path) {
            let features = resolvesFigures ? FontFeatureGroup.resolveFigures(features, for: face) : features
            let font = FontLoader.shared.font(face, size: size, weight: weight, variations: variations, features: features)
            let text = text.isEmpty ? " " : text
            let scheme = colorScheme
            let scale = displayScale
            let line = Self.line(of: font, text: text, in: height, scale: scale)
            // A line can be much taller than the row (Zapfino's is 57.5 pt in a row of 22), and its swashes reach further.
            let room = UnclippedText(font: font).room
            let top = min(0, line.top - room.top), bottom = max(height, line.top + line.height + room.bottom)
            // At the sides too, where Text doesn't cut glyphs off either, as Zapfino's Z reaching left of the line's start.
            let box = CTFontGetBoundingBox(font)
            let left = max(0, -box.minX).rounded(.up), right = max(0, box.maxX).rounded(.up)
            Canvas { context, size in
                _ = scheme
                Self.draw(text, font: font, in: &context, size: size, left: left, right: right, baseline: line.baseline - top)
            }
            .frame(height: bottom - top)
            .padding(.top, top)
            .padding(.bottom, height - bottom)
            .padding(.leading, -left)
            .padding(.trailing, -right)
        } else {
            Color.clear
                .frame(height: height)
                .overlay(alignment: .leading) {
                    if showsPlaceholder {
                        Text(text.isEmpty ? " " : text)
                            .font(.system(size: size))
                            .lineLimit(1)
                            .hidden()
                            .overlay { SamplePlaceholder(size: size) }
                    }
                }
                .task(id: file) {
                    await FontLoader.shared.read(face.path)
                    if !Task.isCancelled, FontLoader.shared.hasDescriptors(for: face.path) { readFace = file }
                }
        }
    }

    private static func line(of font: CTFont, text: String, in height: CGFloat, scale: CGFloat) -> (top: CGFloat, height: CGFloat, baseline: CGFloat) {
        let pixel = { (value: CGFloat) in (value * scale).rounded(.down) / scale }
        var ascent = CTFontGetAscent(font).rounded(), descent = CTFontGetDescent(font)
        let ink = CTLineGetBoundsWithOptions(CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font])), .useGlyphPathBounds)
        // Some fonts draw far past their own ascent, as FH Asfalt, whose capitals are 1.6 times as tall.
        if ink.maxY > ascent + 0.5 || -ink.minY > descent + 0.5 {
            ascent = ink.maxY.rounded()
            descent = -ink.minY
        }
        let line = pixel(ascent + descent)
        let top = pixel((height - line) / 2)
        return (top, line, top + ascent)
    }

    static func draw(_ text: String, font: CTFont, in context: inout GraphicsContext, rect: CGRect, lineHeight: CGFloat, scale: CGFloat) {
        let baseline = (rect.height - lineHeight) / 2 + line(of: font, text: text, in: lineHeight, scale: scale).baseline
        context.translateBy(x: rect.minX, y: rect.minY)
        draw(text, font: font, in: &context, size: rect.size, left: 0, right: 0, baseline: baseline)
    }

    private static func draw(_ text: String, font: CTFont, in context: inout GraphicsContext, size: CGSize, left: CGFloat, right: CGFloat, baseline: CGFloat) {
        var x = left
        let width = size.width - left - right
        guard width > 0 else { return }
        let color = Color.ink.resolve(in: context.environment).cgColor
        let attributes: [NSAttributedString.Key: Any] = [.font: font, NSAttributedString.Key(kCTForegroundColorAttributeName as String): color]
        let shown = NSMutableAttributedString(string: text, attributes: attributes)
        shown.showMissingAsNotdef(in: font)
        let line = CTLineCreateWithAttributedString(shown)
        if CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil) - CTLineGetTrailingWhitespaceWidth(line)) > width {
            // A right-to-left line begins at its right end, so a long one keeps that end and loses its left.
            if line.isRightToLeft {
                context.clip(to: Path(CGRect(x: left, y: 0, width: size.width - left, height: size.height)))
                x = left + CGFloat(CTLineGetPenOffsetForFlush(line, 1, Double(width)))
            } else {
                context.clip(to: Path(CGRect(x: 0, y: 0, width: left + width, height: size.height)))
            }
        }
        context.withCGContext { cg in
            cg.textMatrix = .identity
            cg.translateBy(x: x, y: baseline)
            cg.scaleBy(x: 1, y: -1)
            cg.textPosition = .zero
            CTLineDraw(line, cg)
        }
    }
}

extension CTLine {
    var isRightToLeft: Bool {
        CTLineGetOffsetForStringIndex(self, 0, nil) > CTLineGetOffsetForStringIndex(self, CTLineGetStringRange(self).length, nil)
    }
}

struct SamplePlaceholder: View {
    let size: Double
    @State private var isShown = false

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.15)
            .fill(.quaternary)
            .frame(height: size * 0.6)
            .opacity(isShown ? 1 : 0)
            .animation(.easeIn(duration: 0.2), value: isShown)
            .task {
                try? await Task.sleep(for: .milliseconds(250))
                isShown = true
            }
    }
}

struct ReadingFonts<Content: View>: View {
    let paths: [String]
    @ViewBuilder let content: () -> Content
    @State private var read: [String: Int] = [:]

    var body: some View {
        let waiting = paths.reduce(into: [String: Int]()) { result, path in
            let version = FontLoader.shared.generation(of: path)
            if read[path] != version, FontLoader.shared.wouldWait(for: path) { result[path] = version }
        }
        if waiting.isEmpty {
            content()
        } else {
            Color.clear
                .task(id: waiting) {
                    await FontLoader.shared.read(Array(waiting.keys))
                    guard !Task.isCancelled else { return }
                    for (path, version) in waiting where FontLoader.shared.hasDescriptors(for: path) { read[path] = version }
                }
        }
    }
}

nonisolated struct UnclippedText: TextRenderer {
    let room: EdgeInsets

    init(font: CTFont) {
        let box = CTFontGetBoundingBox(font)
        let half = CTFontGetSize(font) / 2
        // None at the sides, where text isn't cut off: room there puts a "…" out of place.
        room = EdgeInsets(top: max(box.maxY - CTFontGetAscent(font), half), leading: 0,
                          bottom: max(-box.minY - CTFontGetDescent(font), half), trailing: 0)
    }

    var displayPadding: EdgeInsets { room }

    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        for line in layout { context.draw(line) }
    }
}

func styleSwitch(_ style: LibraryFace, in family: Family, model: AppModel) -> some View {
    MiniSwitch(position: model.position(of: style, anyCopy: model.shownPlaces.isEmpty),
               isEnabled: style.canActivate || style.canDeactivate) {
        model.toggle(style, in: family)
    }
}

extension View {
    func toolbarCover(_ solidTop: Bool) -> some View {
        overlay(alignment: .top) {
            if solidTop {
                Color.canvas.frame(height: 2).background(Color.canvas.ignoresSafeArea(edges: .top))
            }
        }
    }

    func closeButtonStyle() -> some View {
        self.labelStyle(.iconOnly)
            .imageScale(.small)
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
    }
}

struct MiniSwitch: View {
    let position: SwitchPosition
    let isEnabled: Bool
    let action: () -> Void

    var body: some View {
        Capsule()
            .fill(fill)
            .frame(width: 26, height: 15)
            .overlay(alignment: alignment) {
                Circle()
                    .fill(.white)
                    .shadow(color: .black.opacity(0.25), radius: 0.5, y: 0.5)
                    .padding(1.5)
            }
            .opacity(isEnabled ? 1 : 0.45)
            .contentShape(.rect)
            .onTapGesture { if isEnabled { action() } }
            .animation(.snappy(duration: 0.15), value: position)
    }

    private var fill: AnyShapeStyle {
        switch position {
        case .off: AnyShapeStyle(.quaternary)
        case .app: AnyShapeStyle(.tint.opacity(0.45))
        case .on: AnyShapeStyle(.tint)
        }
    }

    private var alignment: Alignment {
        switch position {
        case .off: .leading
        case .app: .center
        case .on: .trailing
        }
    }
}

struct ActivationSwitch: View {
    let family: Family
    let model: AppModel

    var body: some View {
        MiniSwitch(position: model.position(of: family, anyCopy: model.shownPlaces.isEmpty), isEnabled: model.canSwitch(family)) { model.toggle(family) }
            .help(help)
    }

    private var help: String {
        if family.state == .system { return String(localized: "Installed with macOS") }
        if family.isAdobeFonts { return String(localized: "From Adobe Fonts, managed in Creative Cloud") }
        guard let app = family.app.map(FaceState.appDescription) else {
            if family.hasActive { return String(localized: "Deactivate") }
            if let elsewhere = model.activeElsewherePlaces(of: family) {
                return elsewhere.isLocked || model.data.activatesTemporarily
                    ? String(localized: "Another copy is already active \(elsewhere.places).")
                    : String(localized: "Another copy is already active \(elsewhere.places). Click to switch to this copy.")
            }
            return String(localized: "Activate")
        }
        return switch model.position(of: family, anyCopy: model.shownPlaces.isEmpty) {
        case .app: String(localized: "Active in \(app) only. Click to activate in all apps.")
        case .on: String(localized: "Active in all apps. Click to deactivate everywhere, including \(app).")
        case .off: String(localized: "Inactive. Click to activate in \(app) only.")
        }
    }
}

struct Tag: View {
    let text: String
    let tint: Color
    var systemImage: String?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 2.5) {
            if let systemImage {
                Text(Image(systemName: systemImage))
            }
            Text(text)
        }
        .font(Self.font)
        .padding(.horizontal, 5)
        // A whole number of points tall: centred in a row, a fractional height drew the capsule half a pixel off its text, which snaps to pixels.
        .frame(height: 14)
        .background(tint.opacity(0.14), in: .capsule)
        .foregroundStyle(tint.opacity(0.9))
        .fixedSize()
    }

    private static let font = Font.system(size: 10, weight: .semibold)
}

struct VariableTag: View {
    let family: Family

    var body: some View {
        if family.isVariable {
            Text(Image(systemName: "slider.horizontal.3"))
                .help(help)
        }
    }

    private var help: String {
        var names: [String] = []
        for face in family.faces {
            for axis in face.face.axes where !names.contains(axis.localizedName) { names.append(axis.localizedName) }
        }
        return names.isEmpty ? String(localized: "Variable") : String(localized: "Variable: \(names.joined(separator: ", "))")
    }
}

struct StatusTag: View {
    let family: Family
    var style: LibraryFace?

    var isShown: Bool { content != nil }

    var body: some View {
        if let (text, tint, symbol) = content {
            Tag(text: text, tint: tint, systemImage: symbol).help(help)
        }
    }

    private var scope: TemporaryScope? { style.map(\.state.temporaryScope) ?? family.anyTemporaryScope }

    private var content: (String, Color, String?)? {
        if scope == .whileAppsRun { return (String(localized: "App Folder"), .appSet, "app.badge.checkmark") }
        if scope != nil { return (String(localized: "Temporary"), .blue, "clock") }
        guard style == nil else { return nil }
        if family.isAdobeFonts { return (String(localized: "Adobe Fonts"), .purple, nil) }
        switch family.state {
        case .system: return (String(localized: "System"), .secondary, nil)
        case .partial: return (String(localized: "Partly Active"), .orange, nil)
        case .appOnly(let app): return (app == "Adobe" ? String(localized: "Proofing") : app, .red, nil)
        case .active, .inactive: return nil
        }
    }

    private var help: String {
        if let style { return style.state.label }
        if let scope {
            let styles = family.faces.filter { $0.state.temporaryScope == scope }
            if styles.count < family.faces.count {
                return "\(styles[0].state.label): \(styles.map(\.face.styleName).joined(separator: ", "))"
            }
        }
        return switch (scope, family.state) {
        case (.untilQuit, _): String(localized: "Active until Cicero quits")
        case (.whileAppsRun, _): String(localized: "Active while its apps are open")
        case (nil, .appOnly) where family.isAdobeFonts: String(localized: "From Adobe Fonts, managed in Creative Cloud. Active in Adobe apps only.")
        case (nil, _) where family.isAdobeFonts: String(localized: "From Adobe Fonts, managed in Creative Cloud")
        case (nil, .appOnly("Adobe")): String(localized: "Active in Adobe apps only, from a folder they load automatically")
        case (nil, .appOnly(let app)): String(localized: "Active in \(app) only, from a folder it loads automatically")
        case (nil, _): ""
        }
    }
}

struct EmptyState<Actions: View>: View {
    let title: LocalizedStringKey
    let systemImage: String
    let description: Text?
    @ViewBuilder var actions: Actions

    init(_ title: LocalizedStringKey, systemImage: String, description: Text? = nil,
         @ViewBuilder actions: () -> Actions) {
        self.title = title
        self.systemImage = systemImage
        self.description = description
        self.actions = actions()
    }

    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: systemImage).labelStyle(EmptyStateLabelStyle())
        } description: {
            description?.padding(.top, -4)
        } actions: {
            actions.padding(.top, 6)
        }
    }
}

extension EmptyState where Actions == EmptyView {
    init(_ title: LocalizedStringKey, systemImage: String, description: Text? = nil) {
        self.init(title, systemImage: systemImage, description: description) {}
    }

    static func search(text: String) -> Self {
        EmptyState("No Results for “\(text)”", systemImage: "magnifyingglass",
                   description: Text("Check the spelling or try a new search."))
    }
}

private struct EmptyStateLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        VStack(spacing: 8) {
            configuration.icon.font(.system(size: 36)).foregroundStyle(.tertiary)
            configuration.title.bold()
        }
    }
}

struct ValueSlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    var step: Double = 1
    @Environment(\.isEnabled) private var isEnabled

    private let knob: CGFloat = 18

    var body: some View {
        if #available(macOS 27, *) {
            // Rounded here rather than given the step: a stepped system slider can show a tick for every step.
            Slider(value: Binding(get: { value }, set: { value = rounded($0) }), in: range)
        } else {
            drawn
        }
    }

    private var drawn: some View {
        GeometryReader { geometry in
            let travel = max(geometry.size.width - knob, 1)
            let span = range.upperBound - range.lowerBound
            let fraction = span > 0 ? (min(max(value, range.lowerBound), range.upperBound) - range.lowerBound) / span : 0
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary).frame(height: 4)
                Capsule().fill(isEnabled ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                    .frame(width: knob / 2 + travel * fraction, height: 4)
                Circle()
                    .fill(.white)
                    .shadow(color: .black.opacity(0.3), radius: 1.5, y: 0.5)
                    .frame(width: knob, height: knob)
                    .offset(x: travel * fraction)
            }
            .frame(maxHeight: .infinity)
            .contentShape(.rect)
            .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                let position = min(max((drag.location.x - knob / 2) / travel, 0), 1)
                value = rounded(range.lowerBound + position * (range.upperBound - range.lowerBound))
            })
            .allowsHitTesting(isEnabled)
        }
        .frame(height: knob + 4)
    }

    private func rounded(_ value: Double) -> Double {
        // Within a thousandth of a step: the end worked out from the slider's position can be a hair apart from it.
        if value <= range.lowerBound + step / 1000 { return range.lowerBound }
        if value >= range.upperBound - step / 1000 { return range.upperBound }
        return min(max((value / step).rounded() * step, range.lowerBound), range.upperBound)
    }
}

struct ValueField: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    var step: Double = 1
    var unit = ""
    var alignment = HorizontalAlignment.trailing
    var scope: AnyHashable? = nil
    @State private var text = ""
    @State private var edited = false
    @State private var owner: (binding: Binding<Double>, range: ClosedRange<Double>, step: Double)?
    @FocusState private var isFocused: Bool
    @State private var outsideClicks = FieldOutsideClicks()

    init(_ title: String, value: Binding<Double>, range: ClosedRange<Double>, step: Double = 1, unit: String = "",
         alignment: HorizontalAlignment = .trailing, scope: AnyHashable? = nil) {
        self.title = title
        _value = value
        self.range = range
        self.step = step
        self.unit = unit
        self.alignment = alignment
        self.scope = scope
        // The number from the start, not once it appears: a field measured before it's on screen, as `TesterControls` does, would measure as wide as its title, which it shows while empty.
        _text = State(initialValue: Self.formatted(value.wrappedValue, step: step))
    }

    var body: some View {
        let content = HStack(spacing: 0) {
            number
            // In the number's colour: forms grey a row's value text.
            Text(unit).foregroundStyle(.primary)
        }
        Group {
            if alignment == .leading {
                ZStack(alignment: .leading) {
                    Text(formatted(range.lowerBound) + unit).hidden()
                    Text(formatted(range.upperBound) + unit).hidden()
                    content
                }
            } else {
                content.frame(width: 52, alignment: .trailing)
            }
        }
        .monospacedDigit()
        .onAppear {
            edited = false
            text = formatted(value)
        }
        .onChange(of: scope) { _, _ in
            if edited { commit() }
            owner = isFocused ? ($value, range, step) : nil
            edited = false
            text = formatted(value)
        }
        .onChange(of: value) { _, new in
            edited = false
            text = formatted(new)
        }
        .onChange(of: isFocused) {
            if $1 {
                owner = ($value, range, step)
                outsideClicks.watch()
            } else {
                outsideClicks.stop()
                if edited { commit() }
                owner = nil
                edited = false
                text = formatted(value)
            }
        }
    }

    @ViewBuilder
    private var number: some View {
        let field = TextField(title, text: Binding(get: { text }, set: {
            if $0 != text { edited = true }
            text = $0
        }), prompt: Text(formatted(range.contains(0) ? 0 : range.lowerBound)))
            .noAutoFill()
            .labelsHidden()
            .textFieldStyle(.plain)
            .focused($isFocused)
            .onSubmit {
                commit(emptyToPrompt: true)
                leave()
            }
            .onKeyPress(.escape) {
                edited = false
                text = formatted(value)
                leave()
                return .handled
            }
            .onKeyPress(keys: [.upArrow, .downArrow]) { press in
                let steps = press.modifiers.contains(.shift) ? 10.0 : 1
                set((typed ?? value) + (press.key == .upArrow ? step : -step) * steps)
                return .handled
            }
        if alignment == .leading {
            field.fixedSize().padding(.trailing, -4)
        } else {
            field.multilineTextAlignment(.trailing)
        }
    }

    private func leave() {
        var window = (NSApp.currentEvent?.type == .keyDown ? NSApp.currentEvent?.window : nil) ?? NSApp.keyWindow
        // On Return the window a popover hangs from has the popover's window, not its text, as its first responder.
        if let popover = window?.firstResponder as? NSWindow { window = popover }
        guard let window else { return }
        if window.firstResponder is NSTextView { window.makeFirstResponder(nil) }
        // Again once Return is handled: the field takes the cursor back after its submit action.
        DispatchQueue.main.async { if window.firstResponder is NSTextView { window.makeFirstResponder(nil) } }
    }

    private var typed: Double? {
        let text = text.trimmingCharacters(in: .whitespaces)
        // A parse in the Mac's format stops at the other decimal mark, taking 12.5 for 12 in German.
        return Double(text.replacing(",", with: ".")) ?? (try? Double(text, format: .number.grouping(.never)))
    }

    private func commit(emptyToPrompt: Bool = false) {
        let target = owner ?? ($value, range, step)
        edited = false
        guard text != Self.formatted(target.binding.wrappedValue, step: target.step) else { return }
        if emptyToPrompt, text.trimmingCharacters(in: .whitespaces).isEmpty {
            let shown = target.range.contains(0) ? 0 : target.range.lowerBound
            if abs(shown - target.binding.wrappedValue) > target.step / 1000 { target.binding.wrappedValue = shown }
            text = formatted(value)
        } else if let typed {
            set(typed, on: target)
        } else {
            text = formatted(value)
        }
    }

    private func set(_ new: Double, on target: (binding: Binding<Double>, range: ClosedRange<Double>, step: Double)? = nil) {
        let target = target ?? owner ?? ($value, range, step)
        edited = false
        let clamped = min(max((new / target.step).rounded() * target.step, target.range.lowerBound), target.range.upperBound)
        if abs(clamped - target.binding.wrappedValue) > target.step / 1000 { target.binding.wrappedValue = clamped }
        text = formatted(value)
    }

    private func formatted(_ value: Double) -> String {
        Self.formatted(value, step: step)
    }

    private static func formatted(_ value: Double, step: Double) -> String {
        return value.formatted(.number.grouping(.never).precision(.fractionLength(0...(step < 0.1 ? 2 : 1))))
    }
}

private final class FieldOutsideClicks {
    nonisolated(unsafe) private var monitor: Any?

    deinit {
        if let monitor { NSEvent.removeMonitor(monitor) }
    }

    func watch() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { event in
            guard let window = event.window, Self.isActive(window),
                  let field = (window.firstResponder as? NSTextView)?.delegate as? NSTextField,
                  !field.bounds.contains(field.convert(event.locationInWindow, from: nil)) else { return event }
            window.makeFirstResponder(nil)
            // Again once the click is handled: a click on a SwiftUI form's background hands the focus to its first text field.
            if !Self.hitsText(event, in: window) {
                DispatchQueue.main.async { if window.firstResponder is NSTextView { window.makeFirstResponder(nil) } }
            }
            return event
        }
    }

    // The key window or a popover hanging from it: a popover's window edits text while the main window stays key.
    private static func isActive(_ window: NSWindow) -> Bool {
        guard let key = NSApp.keyWindow else { return false }
        let responder = key.firstResponder
        return window === key || responder === window || (responder as? NSView)?.window === window
    }

    private static func hitsText(_ event: NSEvent, in window: NSWindow) -> Bool {
        // The frame, not the content view, which leaves out the toolbar and its search field.
        guard let frame = window.contentView?.superview ?? window.contentView else { return false }
        var view = frame.hitTest(frame.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow)
        while let current = view {
            if let text = current as? NSText, text.isEditable { return true }
            if let field = current as? NSTextField, field.isEditable, field.isEnabled { return true }
            view = current.superview
        }
        return false
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}

struct DetailToggle: View {
    let title: String
    let detail: String
    @Binding var isOn: Bool

    init(_ title: String, detail: String, isOn: Binding<Bool>) {
        self.title = title
        self.detail = detail
        _isOn = isOn
    }

    var body: some View {
        Toggle(isOn: $isOn) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(detail).font(.callout).foregroundStyle(.secondary)
            }
        }
        .toggleStyle(.checkbox)
    }
}

struct StillButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.contentShape(.rect)
    }
}

struct StillPushButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        StillPushButton(label: configuration.label)
    }

    private struct StillPushButton: View {
        let label: Configuration.Label
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            label
                .foregroundStyle(isEnabled ? AnyShapeStyle(.primary) : AnyShapeStyle(.tertiary))
                .padding(.horizontal, 12)
                .frame(minHeight: 26)
                .background(isEnabled ? AnyShapeStyle(.fill.secondary) : AnyShapeStyle(.fill.tertiary), in: .rect(cornerRadius: 6))
                .contentShape(.rect(cornerRadius: 6))
        }
    }
}

struct ListEditButton: View {
    let title: String
    let systemImage: String
    let action: () -> Void

    init(_ title: String, systemImage: String, action: @escaping () -> Void) {
        self.title = title
        self.systemImage = systemImage
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .labelStyle(.iconOnly)
                .frame(width: 22, height: 22)
                .contentShape(.rect)
        }
        .buttonStyle(.borderless)
    }
}

struct CardListButton {
    let title: String
    let help: String
    let action: () -> Void
}

extension View {
    func inCard(add: CardListButton, remove: CardListButton, canRemove: Bool) -> some View {
        VStack(spacing: 0) {
            listStyle(.plain)
                .scrollContentBackground(.hidden)
            Divider()
            HStack(spacing: 0) {
                ListEditButton(add.title, systemImage: "plus", action: add.action)
                    .help(add.help)
                Divider()
                    .frame(height: 14)
                ListEditButton(remove.title, systemImage: "minus", action: remove.action)
                    .disabled(!canRemove)
                    .help(remove.help)
                Spacer()
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 3)
        }
        .background(.fill.quaternary, in: .rect(cornerRadius: 12, style: .continuous))
        .clipShape(.rect(cornerRadius: 12, style: .continuous))
    }

    func cardRow(_ index: Int) -> some View {
        listRowBackground(index.isMultiple(of: 2) ? Color.clear : Color.primary.opacity(0.04))
            .listRowSeparator(.hidden)
    }
}

private extension NSPopUpButton {
    func setTitles(_ titles: [String]) {
        guard itemTitles != titles else { return }
        removeAllItems()
        for title in titles {
            menu?.addItem(NSMenuItem(title: title, action: nil, keyEquivalent: ""))
        }
    }
}

struct PopUpPicker<Value: Hashable>: NSViewRepresentable {
    let options: [(title: String, value: Value)]
    @Binding var selection: Value

    func makeNSView(context: Context) -> NSPopUpButton {
        let button = NSPopUpButton(frame: .zero, pullsDown: false)
        button.bezelStyle = .flexiblePush
        button.target = context.coordinator
        button.action = #selector(PopUpTarget.choose(_:))
        return button
    }

    func updateNSView(_ button: NSPopUpButton, context: Context) {
        let titles = options.map(\.title)
        button.setTitles(titles)
        button.selectItem(at: options.firstIndex { $0.value == selection } ?? -1)
        button.isEnabled = context.environment.isEnabled
        context.coordinator.onChoose = { index in
            guard options.indices.contains(index) else { return }
            selection = options[index].value
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSPopUpButton, context: Context) -> CGSize? {
        nsView.intrinsicContentSize
    }

    func makeCoordinator() -> PopUpTarget { PopUpTarget() }
}

struct PullDownButton: NSViewRepresentable {
    struct Item: Equatable {
        let title: String
        var subtitle: String?
        var checked = false
        var enabled = true
        var separator = false

        static let divider = Item(title: "", separator: true)
    }

    let title: String
    let items: [Item]
    let action: (Int) -> Void

    init(title: String, options: [String], action: @escaping (Int) -> Void) {
        self.init(title: title, items: options.map { Item(title: $0) }, action: action)
    }

    init(title: String, items: [Item], action: @escaping (Int) -> Void) {
        self.title = title
        self.items = items
        self.action = action
    }

    func makeNSView(context: Context) -> NSPopUpButton {
        let button = NSPopUpButton(frame: .zero, pullsDown: true)
        button.cell = SteadyPopUpCell(textCell: "", pullsDown: true)
        button.bezelStyle = .flexiblePush
        button.target = context.coordinator
        button.action = #selector(Target.choose(_:))
        button.autoenablesItems = false
        button.menu?.delegate = context.coordinator
        return button
    }

    func updateNSView(_ button: NSPopUpButton, context: Context) {
        context.coordinator.update(button, value: self, enabled: context.environment.isEnabled)
    }

    @MainActor final class Target: NSObject, NSMenuDelegate {
        private var shown: PullDownButton?
        private var tracking = false
        private var pending: (() -> Void)?

        func update(_ button: NSPopUpButton, value: PullDownButton, enabled: Bool) {
            if tracking {
                pending = { [weak self, weak button] in
                    if let button { self?.update(button, value: value, enabled: enabled) }
                }
                return
            }
            if shown?.title != value.title || shown?.items != value.items {
                button.removeAllItems()
                button.addItem(withTitle: value.title)
                for item in value.items {
                    if item.separator {
                        button.menu?.addItem(.separator())
                    } else {
                        let entry = NSMenuItem(title: item.title, action: nil, keyEquivalent: "")
                        entry.subtitle = item.subtitle
                        entry.state = item.checked ? .on : .off
                        entry.isEnabled = item.enabled
                        button.menu?.addItem(entry)
                    }
                }
            }
            shown = value
            button.isEnabled = enabled
        }

        func menuWillOpen(_ menu: NSMenu) { tracking = true }

        func menuDidClose(_ menu: NSMenu) {
            // AppKit closes the menu before sending the selected item’s action.
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                tracking = false
                let apply = pending
                pending = nil
                apply?()
            }
        }

        @objc func choose(_ sender: NSPopUpButton) {
            let index = sender.indexOfSelectedItem - 1
            guard let shown, shown.items.indices.contains(index), shown.items[index].enabled else { return }
            shown.action(index)
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSPopUpButton, context: Context) -> CGSize? {
        nsView.intrinsicContentSize
    }

    func makeCoordinator() -> Target { Target() }
}

private final class SteadyPopUpCell: NSPopUpButtonCell {
    override func trackMouse(with event: NSEvent, in frame: NSRect, of view: NSView, untilMouseUp flag: Bool) -> Bool {
        super.trackMouse(with: event, in: frame.insetBy(dx: 0, dy: -10), of: view, untilMouseUp: flag)
    }

    override var isHighlighted: Bool {
        get { false }
        set {}
    }
}

final class PopUpTarget: NSObject {
    var onChoose: (Int) -> Void = { _ in }

    @objc func choose(_ sender: NSPopUpButton) {
        onChoose(sender.indexOfSelectedItem)
    }
}

struct IconSegments<Value: Hashable>: NSViewRepresentable {
    let options: [(systemImage: String, value: Value)]
    @Binding var selection: Value
    var onHover: (Value?) -> Void = { _ in }
    private let segmentWidth: CGFloat = 24

    func makeNSView(context: Context) -> NSSegmentedControl {
        let images = options.map { NSImage(systemSymbolName: $0.systemImage, accessibilityDescription: nil) ?? NSImage() }
        let control = HoverSegmentedControl(images: images, trackingMode: .selectOne, target: context.coordinator,
                                         action: #selector(SegmentTarget.choose(_:)))
        // A set width: segments that size themselves measure 77 pt before the control is in a window and 74 pt once it is.
        for index in options.indices {
            control.setWidth(segmentWidth, forSegment: index)
        }
        return control
    }

    func updateNSView(_ control: NSSegmentedControl, context: Context) {
        control.selectedSegment = options.firstIndex { $0.value == selection } ?? -1
        context.coordinator.onChoose = { index in
            guard options.indices.contains(index) else { return }
            selection = options[index].value
            onHover(nil)
        }
        (control as? HoverSegmentedControl)?.onHover = { index in
            onHover(index.flatMap { options.indices.contains($0) ? options[$0].value : nil })
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSSegmentedControl, context: Context) -> CGSize? {
        nsView.intrinsicContentSize
    }

    func makeCoordinator() -> SegmentTarget { SegmentTarget() }
}

enum CaseConversion: CaseIterable {
    case upper, title, lower

    var label: String {
        switch self {
        case .upper: "AA"
        case .title: "Aa"
        case .lower: "aa"
        }
    }

    var title: String {
        switch self {
        case .upper: String(localized: "Uppercase")
        case .title: String(localized: "Capitalize")
        case .lower: String(localized: "Lowercase")
        }
    }

    func apply(to text: String, capitalSharpS: Bool = false) -> String {
        switch self {
        // Not in the Mac's language, which would put a Turkish user's i in capitals as İ.
        case .upper: (capitalSharpS ? text.replacingOccurrences(of: "ß", with: "ẞ") : text).uppercased()
        case .title: text.capitalized
        case .lower: text.lowercased()
        }
    }
}

struct CaseChange: Equatable {
    let conversion: CaseConversion
    let number: Int

    static func next(_ conversion: CaseConversion, after last: CaseChange?) -> CaseChange {
        CaseChange(conversion: conversion, number: (last?.number ?? 0) + 1)
    }
}

struct CaseButtons: NSViewRepresentable {
    var onHover: (CaseConversion?) -> Void = { _ in }
    let convert: (CaseConversion) -> Void
    private let labelPadding: CGFloat = 14

    func makeNSView(context: Context) -> NSSegmentedControl {
        let control = HoverSegmentedControl(labels: CaseConversion.allCases.map(\.label), trackingMode: .momentary,
                                         target: context.coordinator, action: #selector(SegmentTarget.choose(_:)))
        let font = control.font ?? .systemFont(ofSize: NSFont.systemFontSize)
        let widest = CaseConversion.allCases.map { ($0.label as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
        let segmentWidth = (widest + labelPadding).rounded(.up)
        for (index, conversion) in CaseConversion.allCases.enumerated() {
            control.setWidth(segmentWidth, forSegment: index)
            control.setToolTip(conversion.title, forSegment: index)
        }
        return control
    }

    func updateNSView(_ control: NSSegmentedControl, context: Context) {
        context.coordinator.onChoose = { index in
            guard CaseConversion.allCases.indices.contains(index) else { return }
            convert(CaseConversion.allCases[index])
            onHover(nil)
        }
        (control as? HoverSegmentedControl)?.onHover = { index in
            onHover(index.map { CaseConversion.allCases[$0] })
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSSegmentedControl, context: Context) -> CGSize? {
        nsView.intrinsicContentSize
    }

    func makeCoordinator() -> SegmentTarget { SegmentTarget() }
}

private final class HoverSegmentedControl: NSSegmentedControl {
    var onHover: (Int?) -> Void = { _ in }
    private var hovered: Int?
    private var area: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard area == nil else { return }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeInActiveApp, .inVisibleRect], owner: self)
        addTrackingArea(area)
        self.area = area
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let center = NotificationCenter.default
        center.removeObserver(self, name: NSWindow.didResignMainNotification, object: nil)
        center.removeObserver(self, name: NSWindow.willBeginSheetNotification, object: nil)
        center.removeObserver(self, name: NSApplication.didResignActiveNotification, object: nil)
        guard let window else { return }
        center.addObserver(self, selector: #selector(endHover), name: NSWindow.didResignMainNotification, object: window)
        center.addObserver(self, selector: #selector(endHover), name: NSWindow.willBeginSheetNotification, object: window)
        center.addObserver(self, selector: #selector(endHover), name: NSApplication.didResignActiveNotification, object: nil)
    }

    @objc private func endHover() { setHovered(nil) }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        // Not while scrolling, which can bring the control under a pointer that stays still.
        guard event.trackingArea === area, CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .scrollWheel) > 0.3 else { return }
        hover(at: event)
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        hover(at: event)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        if event.trackingArea === area { setHovered(nil) }
    }

    private func hover(at event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard isEnabled, window?.isMainWindow == true, window?.attachedSheet == nil, segmentCount > 0, bounds.contains(point) else { return setHovered(nil) }
        setHovered(min(Int(point.x / bounds.width * CGFloat(segmentCount)), segmentCount - 1))
    }

    private func setHovered(_ index: Int?) {
        guard index != hovered else { return }
        hovered = index
        onHover(index)
    }
}

final class SegmentTarget: NSObject {
    var onChoose: (Int) -> Void = { _ in }

    @objc func choose(_ sender: NSSegmentedControl) {
        onChoose(sender.selectedSegment)
    }
}

extension View {
    func formFooter() -> some View {
        padding(.top, -4)
    }

    func formRowCentered(_ isOneLine: Bool = true) -> some View {
        offset(y: isOneLine ? 2 : 0)
    }
}

struct FlowLayout: Layout {
    var spacing: CGFloat
    var lineSpacing: CGFloat

    struct Child {
        var size: CGSize
        var baseline: CGFloat
    }

    func makeCache(subviews: Subviews) -> [Child] {
        subviews.map { subview in
            let dimensions = subview.dimensions(in: .unspecified)
            return Child(size: CGSize(width: dimensions.width, height: dimensions.height), baseline: dimensions[.firstTextBaseline])
        }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout [Child]) -> CGSize {
        let width = proposal.width ?? .infinity
        let fitted = fittedChildren(cache, subviews: subviews, width: width)
        let lines = lines(of: fitted, width: width)
        let widest = lines.map(\.width).max() ?? 0
        let height = lines.map(\.height).reduce(0, +) + lineSpacing * CGFloat(max(lines.count - 1, 0))
        return CGSize(width: min(widest, width), height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout [Child]) {
        let fitted = fittedChildren(cache, subviews: subviews, width: bounds.width)
        var y = bounds.minY
        for line in lines(of: fitted, width: bounds.width) {
            var x = bounds.minX
            for index in line.children {
                let child = fitted[index]
                subviews[index].place(at: CGPoint(x: x, y: y + line.baseline - child.baseline), proposal: ProposedViewSize(child.size))
                x += child.size.width + spacing
            }
            y += line.height + lineSpacing
        }
    }

    private func fittedChildren(_ cache: [Child], subviews: Subviews, width: CGFloat) -> [Child] {
        guard width.isFinite, width > 0 else { return cache }
        return cache.enumerated().map { index, child in
            guard child.size.width > width else { return child }
            let dimensions = subviews[index].dimensions(in: ProposedViewSize(width: width, height: nil))
            return Child(size: CGSize(width: min(dimensions.width, width), height: dimensions.height), baseline: dimensions[.firstTextBaseline])
        }
    }

    private struct Line {
        var children: [Int] = []
        var width: CGFloat = 0
        var baseline: CGFloat = 0
        var below: CGFloat = 0
        var height: CGFloat { baseline + below }
    }

    private func lines(of children: [Child], width: CGFloat) -> [Line] {
        var lines: [Line] = []
        for (index, child) in children.enumerated() {
            if lines.isEmpty || (lines[lines.count - 1].width > 0 && lines[lines.count - 1].width + spacing + child.size.width > width) {
                lines.append(Line())
            }
            var line = lines.removeLast()
            line.width += (line.children.isEmpty ? 0 : spacing) + child.size.width
            line.baseline = max(line.baseline, child.baseline)
            line.below = max(line.below, child.size.height - child.baseline)
            line.children.append(index)
            lines.append(line)
        }
        return lines
    }
}

struct OwnPreviewOptions {
    var text: Binding<String>
    var placeholder: String
    var size: Binding<Double>
    var sizeRange: ClosedRange<Double>
}

struct PreviewOptionsButton: View {
    var own: OwnPreviewOptions?
    @State private var isPresented = false

    var body: some View {
        Button {
            isPresented.toggle()
        } label: {
            Label("Preview Options", systemImage: "textformat.size")
        }
        .toolbarButtonStyle(isOn: isPresented)
        .help("Preview text and size")
        .popover(isPresented: $isPresented, arrowEdge: .bottom) { PreviewOptions(own: own) }
    }
}

private struct WholePointHeight: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let size = subviews.first?.sizeThatFits(proposal) ?? .zero
        return CGSize(width: size.width, height: size.height.rounded(.up))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let subview = subviews.first else { return }
        let size = subview.sizeThatFits(proposal)
        subview.place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(size))
    }
}

extension View {
    func wholePointHeight() -> some View {
        WholePointHeight { self }
    }
}

private struct PreviewOptions: View {
    @Environment(PreviewSettings.self) private var preview
    @Environment(AppModel.self) private var model
    let own: OwnPreviewOptions?
    @AppStorage("browser.mode") private var mode: BrowserMode = .grid
    @AppStorage(PreviewPaneSettings.isShownKey) private var showsPreviewPane = false
    @AppStorage(FontList.hiddenColumnsKey) private var hiddenColumns = FontList.defaultHiddenColumns
    @State private var field = PreviewFieldController()
    @State private var outsideClicks = FieldOutsideClicks()
    private var sources: SampleSources { .shared }

    var body: some View {
        @Bindable var preview = preview
        let text = own?.text ?? $preview.sampleText
        let waiting = own == nil && sources.loading == .presets
        Form {
            Section {
                PreviewTextField(
                    text: text,
                    prompt: waiting ? String(localized: "Getting a text from Wikipedia…") : own?.placeholder ?? String(localized: "Preview text"),
                    disabled: waiting,
                    controller: field
                )
                HStack {
                    Menu("Presets\u{200A}") {
                        if own == nil {
                            Section("Random") {
                                RandomTextMenu(place: .presets, current: { text.wrappedValue }, wholeParagraph: false,
                                               apply: { choose($0, in: text) }, showMessage: { [model] in model.showToast($0) })
                            }
                            Section("Variables") {
                                ForEach(PreviewVariable.inMenu, id: \.self) { variable in
                                    Button(variable.title, systemImage: "curlybraces") { insert(variable, in: text) }
                                        .badge(Text(verbatim: variable.token))
                                        .disabled(waiting)
                                }
                            }
                        }
                        if !preview.savedPresets.isEmpty {
                            Section("Saved") {
                                ForEach(preview.savedPresets, id: \.self) { sample in
                                    Button(Self.title(of: sample)) { choose(sample, in: text) }
                                }
                            }
                        }
                        Section {
                            ForEach(PreviewSettings.presets, id: \.self) { sample in
                                Button(sample) { choose(sample, in: text) }
                            }
                        }
                    }
                    .menuStyle(.button)
                    .buttonStyle(.borderless)
                    .fixedSize()
                    Spacer()
                    if preview.isSavedPreset(text.wrappedValue) {
                        Button("Remove Preset") { preview.savedPresets.removeAll { $0 == text.wrappedValue } }
                            .help("Remove the current preview text from Presets")
                    } else {
                        Button("Save as Preset") { preview.savedPresets.append(text.wrappedValue) }
                            .disabled(!preview.canSavePreset(text.wrappedValue))
                            .help("Save the current preview text as a preset")
                    }
                }
                // ß in capitals is SS, as the text is set in every font, not all of which have ẞ.
                LabeledContent("Case") {
                    CaseButtons { choose($0.apply(to: text.wrappedValue), in: text) }
                }
            }
            if let own {
                Section {
                    row(String(localized: "Size"), own.size, range: own.sizeRange, unit: " pt")
                }
            } else if mode == .list {
                if !hiddenColumns.split(separator: ",").contains("preview") {
                    Section("Preview Column") {
                        row(String(localized: "Size"), $preview.listSize, range: PreviewSettings.listSizes, unit: " pt")
                    }
                }
                if showsPreviewPane, model.selection != .problems {
                    Section("Preview Pane") {
                        Toggle("Single Line", isOn: $preview.paneSingleLine)
                            .help("Keep each sample on one line and cut it off at the right edge, or show long samples on more lines")
                        row(String(localized: "Size"), $preview.paneSize, range: PreviewSettings.sizes, unit: " pt")
                        if !preview.paneSingleLine {
                            row(String(localized: "Leading"), $preview.paneLineSpacing, range: PreviewSettings.lineSpacings, step: 5, unit: "%")
                                .help("Line spacing, as a percentage of the font size, when a sample takes more than one line")
                        }
                    }
                }
            } else {
                Section {
                    gridRows
                }
            }
        }
        .onChange(of: text.wrappedValue) { if own == nil { sources.stop(at: .presets) } }
        .onAppear {
            outsideClicks.watch()
            field.open()
        }
        .onDisappear {
            outsideClicks.stop()
            field.close()
        }
        .formStyle(.grouped)
        .popoverFormMargins()
        .frame(width: 340)
        .fixedSize(horizontal: false, vertical: true)
        .wholePointHeight()
    }

    private func choose(_ sample: String, in text: Binding<String>) {
        if own == nil { sources.stop(at: .presets) }
        guard sample != text.wrappedValue else { return }
        field.replace(text, with: sample)
    }

    private func insert(_ variable: PreviewVariable, in text: Binding<String>) {
        if own == nil { sources.stop(at: .presets) }
        field.insert(variable.token, into: text)
    }

    private static func title(of preset: String) -> String {
        preset.count > 48 ? String(preset.prefix(47)) + "…" : preset
    }

    @ViewBuilder private var gridRows: some View {
        @Bindable var preview = preview
        if let factor = GridScale.shared.factor {
            row(String(localized: "Size"), Binding {
                GridScale.drawn(preview.size, factor: factor)
            } set: {
                preview.size = min(max(GridScale.chosen(drawing: $0, factor: factor), PreviewSettings.sizes.lowerBound), PreviewSettings.sizes.upperBound)
            }, range: GridScale.drawn(PreviewSettings.sizes.lowerBound, factor: factor)...GridScale.drawn(PreviewSettings.sizes.upperBound, factor: factor), unit: " pt")
            .help("The size the grid shows now. With the sidebar shown and the Info panel closed, it’s \(Int(preview.size).plain) pt.")
        } else {
            row(String(localized: "Size"), $preview.size, range: PreviewSettings.sizes, unit: " pt")
        }
        row(String(localized: "Leading"), $preview.gridLineSpacing, range: PreviewSettings.lineSpacings, step: 5, unit: "%")
            .help("Line spacing, as a percentage of the font size, when a sample takes more than one line")
    }

    private func row(_ title: String, _ value: Binding<Double>, range: ClosedRange<Double>, step: Double = 1, unit: String) -> some View {
        LabeledContent(title) {
            HStack {
                ValueSlider(value: value, range: range, step: step)
                ValueField(title, value: value, range: range, step: step, unit: unit)
            }
        }
    }
}

private final class PreviewFieldController {
    weak var field: NSTextField?
    var lastSelection: NSRange?
    private weak var undoManager: UndoManager?
    var isUpdatingFromSwiftUI = false
    private var isOpen = false
    private var closeObserver: Any?

    // The undo manager doesn't keep its targets: an undo step left for a gone controller crashes the app on Cmd-Z.
    isolated deinit {
        close()
    }

    // SwiftUI runs onDisappear some events after the popover closes, too late to drop the undo steps it left on the parent window.
    func open() {
        isOpen = true
        guard closeObserver == nil else { return }
        closeObserver = NotificationCenter.default.addObserver(forName: NSPopover.willCloseNotification, object: nil, queue: .main) { [weak self] note in
            nonisolated(unsafe) let popover = note.object as? NSPopover
            MainActor.assumeIsolated {
                guard let self, let window = self.field?.window, popover?.contentViewController?.view.window === window else { return }
                self.close()
            }
        }
    }

    func close() {
        isOpen = false
        forgetUndo()
        if let closeObserver { NotificationCenter.default.removeObserver(closeObserver) }
        closeObserver = nil
    }

    func replace(_ text: Binding<String>, with sample: String) {
        if let field, field.currentEditor() != nil { field.window?.makeFirstResponder(nil) }
        let old = text.wrappedValue
        lastSelection = nil
        text.wrappedValue = sample
        // A popover window that lost its parent has an undo manager of its own, which would hide the steps left on the parent's.
        guard isOpen, let window = field?.window, window.parent != nil, let manager = window.undoManager else { return }
        if manager !== undoManager { forgetUndo() }
        undoManager = manager
        manager.registerUndo(withTarget: self) { $0.replace(text, with: old) }
    }

    func forgetUndo() {
        undoManager?.removeAllActions(withTarget: self)
    }

    func insert(_ token: String, into text: Binding<String>) {
        forgetUndo()
        if let field, let editor = field.currentEditor() as? NSTextView {
            if editor.hasMarkedText() { editor.unmarkText() }
            let range = editor.selectedRange()
            editor.breakUndoCoalescing()
            if editor.shouldChangeText(in: range, replacementString: token) {
                editor.replaceCharacters(in: range, with: token)
                editor.didChangeText()
                editor.scrollRangeToVisible(editor.selectedRange())
            }
            return
        }

        let current = text.wrappedValue as NSString
        func snapped(_ location: Int) -> Int {
            let clamped = min(max(location, 0), current.length)
            return clamped >= current.length ? current.length : current.rangeOfComposedCharacterSequence(at: clamped).location
        }
        let lower = snapped(lastSelection?.location ?? current.length)
        let upper = max(lower, snapped(lastSelection.map { $0.location + $0.length } ?? current.length))
        let filled = current.replacingCharacters(in: NSRange(location: lower, length: upper - lower), with: token)
        let end = lower + (token as NSString).length

        isUpdatingFromSwiftUI = true
        text.wrappedValue = filled
        field?.stringValue = filled
        isUpdatingFromSwiftUI = false

        if let field, field.window?.makeFirstResponder(field) == true,
           let editor = field.currentEditor() as? NSTextView {
            let caret = NSRange(location: end, length: 0)
            editor.selectedRange = caret
            editor.scrollRangeToVisible(caret)
        }
        lastSelection = NSRange(location: end, length: 0)
    }
}

private struct PreviewTextField: NSViewRepresentable {
    let text: Binding<String>
    let prompt: String
    let disabled: Bool
    let controller: PreviewFieldController

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField()
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: NSFont.systemFontSize)
        field.lineBreakMode = .byClipping
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.contentType = NSTextContentType(rawValue: "none")
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.delegate = context.coordinator
        context.coordinator.attach(to: field)
        controller.field = field
        apply(to: field)
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.parent = self
        controller.field = field
        apply(to: field)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSTextField, context: Context) -> CGSize? {
        let height = nsView.intrinsicContentSize.height
        guard let width = proposal.width, width.isFinite else { return nil }
        return CGSize(width: width, height: height)
    }

    private func apply(to field: NSTextField) {
        field.placeholderString = prompt
        field.isEnabled = !disabled
        let displayed = disabled ? "" : text.wrappedValue
        if disabled, field.currentEditor() != nil {
            field.window?.makeFirstResponder(nil)
        }
        if let editor = field.currentEditor() as? NSTextView, editor.hasMarkedText() { return }
        if field.stringValue != displayed {
            controller.isUpdatingFromSwiftUI = true
            field.stringValue = displayed
            if let editor = field.currentEditor() as? NSTextView {
                let end = (displayed as NSString).length
                editor.selectedRange = NSRange(location: end, length: 0)
            }
            controller.isUpdatingFromSwiftUI = false
        }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: PreviewTextField
        weak var field: NSTextField?
        nonisolated(unsafe) private var selectionObserver: Any?

        init(parent: PreviewTextField) { self.parent = parent }

        deinit {
            if let selectionObserver { NotificationCenter.default.removeObserver(selectionObserver) }
        }

        func attach(to field: NSTextField) {
            self.field = field
            selectionObserver = NotificationCenter.default.addObserver(
                forName: NSTextView.didChangeSelectionNotification,
                object: nil,
                queue: nil
            ) { [weak self] note in
                let sender = note.object.map { ObjectIdentifier($0 as AnyObject) }
                MainActor.assumeIsolated {
                    guard let self, let field = self.field,
                          !self.parent.controller.isUpdatingFromSwiftUI,
                          let editor = field.currentEditor() as? NSTextView,
                          sender == ObjectIdentifier(editor),
                          field.window?.firstResponder === editor else { return }
                    self.parent.controller.lastSelection = editor.selectedRange()
                }
            }
        }

        func controlTextDidChange(_ obj: Notification) {
            guard !parent.disabled, let field else { return }
            let value = field.stringValue
            if parent.text.wrappedValue != value {
                parent.text.wrappedValue = value
            }
            if let editor = field.currentEditor() as? NSTextView {
                parent.controller.lastSelection = editor.selectedRange()
                if editor.undoManager?.isUndoing != true, editor.undoManager?.isRedoing != true { parent.controller.forgetUndo() }
            }
        }
    }
}

extension View {
    // Unmarked, a field is one AppKit's AutoFill guesses could take a name or an address: on its first use after launch, AutoFill's empty suggestions window flashed over the rest of the field's popover.
    func noAutoFill() -> some View {
        textContentType(NSTextContentType(rawValue: "none"))
    }

    @ViewBuilder func popoverFormMargins() -> some View {
        if #available(macOS 26, *) {
            self
        } else {
            // Not contentMargins, which add to the 20 pt macOS 15 leaves around a popover's sections rather than replace them.
            padding(-10)
        }
    }
}

struct WindowTitleTint: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        if colorScheme == .dark {
            content.foregroundStyle(Color.ink.opacity(0.92))
        } else {
            content.foregroundStyle(.primary.opacity(0.83))
        }
    }
}

struct InfoButton: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Toggle(isOn: Binding(get: { model.isInfoShown }, set: { model.isInfoShown = $0 })) {
            Label("Info", systemImage: "info.circle")
        }
        .toggleStyle(.toolbar)
        .help(model.isInfoShown ? "Hide Info" : "Show Info")
    }
}
