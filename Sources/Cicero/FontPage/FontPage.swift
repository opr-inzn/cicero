import AppKit
import CiceroCore
import SwiftUI

struct FontPage: View {
    @Environment(AppModel.self) private var model
    @Environment(\.isSearchFocused) private var isSearchFocused
    let familyID: String
    @State private var glyphColumns: Int?
    @State private var loaded: (face: FaceID, content: PageContent)?

    @FocusState private var focused: Bool
    @State private var scrollView = ScrollViewRef()
    @AppStorage(GlyphsSection.tileKey) private var tileSize = Double(GlyphsSection.cell)
    @State private var keeper = TopRowKeeper()
    @State private var title = GlyphsTitle()
    @State private var solidTop = false
    @State private var glyphQuery = ""
    @State private var openCell = OpenCell()
    @State private var glyphSelection = GlyphSelection()
    @State private var styleSelection = StyleSelection()

    var body: some View {
        if let family = model.family(familyID) {
            page(family)
        } else {
            EmptyState("Font Not Available", systemImage: "textformat",
                       description: Text("This font is no longer in your library."))
        }
    }

    private func page(_ family: Family) -> some View {
        let face = model.previewStyle(of: family).face.face
        let ready = model.pageContents.content(of: face) ?? loaded.flatMap { $0.face == face.id ? $0.content : nil }
        let shown = ready.map { (face: face, content: $0) } ?? loaded.flatMap { last in
            family.face(matching: last.face).map { (face: $0.face, content: last.content) }
        }
        return ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Header(family: family)
                    Divider()
                    TypeTester(family: family)
                    StyleRows(family: family, selection: styleSelection)
                    if let shown {
                        if let glyphs = glyphsSection(family, shown) {
                            glyphs
                        }
                    } else {
                        ProgressView().frame(maxWidth: .infinity).padding(.vertical, 56)
                    }
                }
                .background {
                    Color.clear
                        .contentShape(.rect)
                        .onTapGesture {
                            glyphSelection.clear()
                            styleSelection.clear()
                        }
                }
                .modifier(GlyphColumnsReader(columns: $glyphColumns, tile: GlyphsSection.tile(tileSize)) { [keeper] in
                    keeper.resizing { cell in
                        if let row = glyphsSection(family, shown)?.row(ofCell: cell) { proxy.scrollTo(row, anchor: .top) }
                    }
                })
                .findsScrollView(scrollView)
                .environment(\.topRowKeeper, keeper)
                .environment(\.glyphsTitle, title)
                .coordinateSpace(.named(TopRowKeeper.space))
            }
            .onScrollGeometryChange(for: Bool.self) { [titleY = title.y] geometry in titleY.map { geometry.contentOffset.y >= $0 - GlyphsSection.titleGap + 2 } ?? false } action: { solidTop = $1 }
            .hardTopScrollEdge(solidTop)
            .overlay(alignment: .top) {
                if solidTop {
                    Color.canvas.frame(height: 2).background(Color.canvas.ignoresSafeArea(edges: .top))
                }
            }
            // The scroll view itself, not .scrollPosition, whose scrollTo(y:) SwiftUI ignored while the rows changed size, so the page jumped as the info panel slid.
            .onAppear { [keeper, scrollView] in
                // From the scroll view itself, not onScrollGeometryChange, which missed the page's own scrolls during a zoom and kept an old place.
                keeper.visible = {
                    guard let clip = scrollView.view?.contentView else { return nil }
                    let inset = clip.contentInsets.top
                    return CGRect(x: 0, y: clip.bounds.minY + inset, width: clip.bounds.width, height: max(0, clip.bounds.height - inset))
                }
                keeper.scrollTo = { scrollView.scrollTo(y: $0 - (scrollView.view?.contentView.contentInsets.top ?? 0)) }
                keeper.isOwnScroll = { event in
                    guard let view = scrollView.view, let window = view.window, event.window != nil else { return false }
                    if event.type == .scrollWheel, event.scrollingDeltaY == 0 { return false }
                    guard event.window === window else { return false }
                    if event.type == .keyDown { return event.modifierFlags.isDisjoint(with: [.command, .control]) }
                    guard let content = window.contentView,
                          let hit = content.hitTest(content.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow)
                    else { return false }
                    if event.type == .scrollWheel {
                        return hit.isDescendant(of: view) || view.isDescendant(of: hit) && view.bounds.contains(view.convert(event.locationInWindow, from: nil))
                    }
                    guard let scroller = view.verticalScroller else { return false }
                    return hit.isDescendant(of: scroller)
                }
            }
            .focusedSceneValue(\.glyphTileSize, Binding { GlyphsSection.tile(tileSize) } set: { tileSize = $0 })
            .onDisappear { [keeper] in
                keeper.stop()
                keeper.scrollTo = nil
                keeper.isOwnScroll = nil
                keeper.visible = nil
            }
            // The font list under this page keeps the focus, and defaultFocus counts only when the window opens.
            .task { focused = true }
            .task(id: FileFace(family.regular.face)) {
                model.pageFeatures.prepare(family.regular.face)
            }
            // Here, not on a row of the lazy stack, which wouldn't see a change of style while scrolled out of view.
            .task(id: FileFace(face)) {
                let content = await model.pageContents.content(loading: face)
                guard !Task.isCancelled else { return }
                loaded = (face.id, content)
            }
            .onChange(of: GlyphScope(face: shown?.face.id, generation: shown?.content.generation, query: glyphQuery)) {
                glyphSelection.clear()
                openCell.cell = nil
            }
            .onChange(of: glyphSelection.items) { _, items in
                if items.count < 2 { CellPopover.shared.closeOverlay() }
                guard !items.isEmpty else { return }
                openCell.cell = nil
            }
            .onChange(of: familyID) { styleSelection.clear() }
            .onChange(of: family.faces.map(\.id)) { _, ids in styleSelection.keep(ids) }
            .onChange(of: styleSelection.clicks) {
                glyphSelection.clear()
                openCell.cell = nil
                CellPopover.shared.close(animated: false)
                focusPage()
            }
            .onChange(of: glyphSelection.clicks) {
                styleSelection.clear()
                focusPage()
            }
            // A focusable view behind the page, not the page itself, which hands the focus on to its first text field when the focus is set while it has it.
            .background {
                Color.canvas
                    .focusable()
                    .focused($focused)
                    .focusEffectDisabled()
            }
            .contextMenu { FamilyMenu(families: [family], model: model) }
            .defaultFocus($focused, true)
            .onKeyPress(phases: .down) { press in
                // SwiftUI hands keys to this page before the sample text's NSTextView, which is inside it, so typing there would jump too.
                guard !(NSApp.keyWindow?.firstResponder is NSTextView) else { return .ignored }
                // Here, as the onExitCommand below never gets the Esc on this page.
                if press.key == .escape, !glyphSelection.isEmpty || !styleSelection.isEmpty {
                    glyphSelection.clear()
                    styleSelection.clear()
                    return .handled
                }
                if press.modifiers.subtracting(.capsLock) == .command, press.characters.lowercased() == "a", !styleSelection.isEmpty {
                    styleSelection.selectAll(family.faces.map(\.id))
                    return .handled
                }
                if press.modifiers.subtracting(.capsLock) == .command, press.characters.lowercased() == "a" {
                    CellPopover.shared.close(animated: false)
                    glyphSelection.selectAll(glyphsSection(family, shown)?.shownItems() ?? [])
                    return .handled
                }
                guard press.modifiers.isDisjoint(with: [.command, .control]), let scalar = Self.typed(press.characters),
                      let glyphs = glyphsSection(family, shown), let row = glyphs.row(of: scalar)
                else { return .ignored }
                CellPopover.shared.close(animated: false)
                glyphSelection.click(.cell(.character(scalar)))
                openCell.cell = .character(scalar)
                proxy.scrollTo(row, anchor: .center)
                return .handled
            }
            .onExitCommand {
                glyphSelection.clear()
                styleSelection.clear()
            }
            .onChange(of: focused) { _, isFocused in if !isFocused { takeFocusBack() } }
            .onReceive(NotificationCenter.default.publisher(for: .leaveSampleText)) { note in
                guard (note.object as? NSWindow) === TextEditingKeys.mainWindow else { return }
                focusPage()
            }
            .onChange(of: isSearchFocused) { _, isFocused in
                guard !isFocused else { return }
                // Leaving the search field leaves the focus with the window, where the page never sees a key.
                DispatchQueue.main.async { if model.openFamilyID == familyID { takeFocusBack() } }
            }
        }
    }

    private func focusPage() {
        if let window = TextEditingKeys.mainWindow, window.firstResponder is NSTextView {
            window.makeFirstResponder(nil)
            focused = false
            DispatchQueue.main.async { focused = true }
        } else {
            focused = true
        }
    }

    private func takeFocusBack() {
        DispatchQueue.main.async {
            guard let window = TextEditingKeys.mainWindow, window.isKeyWindow, window.firstResponder === window else { return }
            focused = true
        }
    }

    private func glyphsSection(_ family: Family, _ shown: (face: FontFace, content: PageContent)?) -> GlyphsSection? {
        guard let shown, let glyphColumns else { return nil }
        let content = shown.content
        return GlyphsSection(family: family, face: shown.face, columns: glyphColumns, sections: content.glyphs,
                             glyphCount: content.glyphCount, alternateCount: content.alternateCount, ligatures: content.ligatures,
                             ligatureCharacters: content.ligatureCharacters, alternates: content.alternates,
                             generation: content.generation, query: $glyphQuery, open: openCell,
                             selection: glyphSelection)
    }

    private struct GlyphScope: Equatable {
        let face: FaceID?
        let generation: Int?
        let query: String
    }

    private static func typed(_ characters: String) -> UInt32? {
        guard let scalar = characters.unicodeScalars.first, characters.unicodeScalars.count == 1 else { return nil }
        // AppKit gives the arrow, function and other special keys characters of their own in private use, from U+F700.
        guard !(0xF700...0xF8FF).contains(scalar.value) else { return nil }
        switch scalar.properties.generalCategory {
        case .control, .format, .spaceSeparator, .lineSeparator, .paragraphSeparator: return nil
        default: return scalar.value
        }
    }
}

private struct Header: View {
    @Environment(AppModel.self) private var model
    let family: Family

    var body: some View {
        HStack(alignment: .center, spacing: 20) {
            VStack(alignment: .leading, spacing: 6) {
                FamilyName(name: family.name, face: family.regular.face)
                let online = Array(model.onlineOnlyStylePaths(of: [family]))
                HStack(spacing: 0) {
                    Text(summary)
                        .lineLimit(1)
                        .foregroundStyle(.secondary)
                    if !online.isEmpty {
                        Text(" · ")
                            .foregroundStyle(.secondary)
                            .fixedSize()
                        if model.isDownloading(any: online) {
                            Text("Downloading…")
                                .foregroundStyle(.secondary)
                                .fixedSize()
                        } else {
                            Button { model.downloadUnlisted(online) } label: {
                                Text("\(Image(systemName: "icloud.and.arrow.down")) Download \(online.count.plain) more")
                                    // Small, or the symbol makes the line taller than with "Downloading…".
                                    .imageScale(.small)
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(Color.accentColor)
                            .fixedSize()
                            .help(online.count == 1
                                ? "Download it from the cloud service so its styles are listed."
                                : "Download them from the cloud service so their styles are listed.")
                        }
                    }
                }
                .font(.callout)
            }
            .layoutPriority(1)
            Spacer(minLength: 0)
            let titles = ActivationTitles([family])
            HStack(spacing: 8) {
                if family.hasActivatable || model.hasOnlineOnlyStyles([family]) {
                    Button(titles.activate) { model.activate([family]) }
                        .buttonStyle(.borderedProminent)
                }
                if family.hasDeactivatable {
                    Button(titles.deactivate) { model.deactivate([family]) }
                } else if !family.hasActivatable && !hasAdobeFonts && !family.faces.allSatisfy(\.isMissingFile) {
                    Button("Deactivate") {}
                        .disabled(true)
                        .help(lockedReason)
                }
                if hasAdobeFonts {
                    if let page = CreativeCloud.page(for: family) {
                        Button("Manage in Adobe Fonts") { NSWorkspace.shared.open(page) }
                            .help("Open the family’s page on Adobe Fonts to activate or deactivate it")
                    } else {
                        Button("Manage in Creative Cloud") { CreativeCloud.open() }
                    }
                }
            }
            .fixedSize()
        }
        .padding(.horizontal, 24)
        .padding(.top, 8)
        .padding(.bottom, 16)
        .contentShape(.rect)
        .contextMenu { FamilyMenu(families: [family], model: model) }
    }

    private var summary: String {
        var parts: [String] = []
        if let foundry = model.foundryName(of: family) { parts.append(foundry) }
        if family.isVariable { parts.append("Variable") }
        parts.append("\(family.stylesLabel) · \(activation)")
        return parts.joined(separator: " · ")
    }

    private var activation: String {
        let partly = family.faces.count { if case .appOnly = $0.state { true } else { false } }
        let counts = [(family.activeCount, "active"), (partly, "partly active"), (family.faces.count - family.activeCount - partly, "inactive")]
        return counts.filter { $0.0 > 0 }.map { "\($0.0.plain) \($0.1)" }.joined(separator: " · ")
    }

    private var hasAdobeFonts: Bool { family.faces.contains(where: \.isAdobeFonts) }

    private var lockedReason: String {
        switch family.faces.first?.state.source {
        case .macOS: "Installed with macOS, so it can’t be deactivated"
        case .allUsers: "Installed for all users; only an administrator can deactivate or remove it"
        case .app: "Installed and managed by another app"
        default: "Managed outside Cicero"
        }
    }
}

private struct FamilyName: View {
    let name: String
    let face: FontFace
    static let size: CGFloat = 34
    static let line: CGFloat = 41
    static let above: CGFloat = 16
    static let below: CGFloat = 4
    static let lead: CGFloat = 12

    var body: some View {
        ReadingFonts(paths: [face.path]) {
            Canvas { context, area in
                let color = Color.ink.resolve(in: context.environment).cgColor
                context.withCGContext { Self.draw(name, face: face, in: area, color: color, into: $0) }
            }
        }
        .frame(height: Self.above + Self.line + Self.below)
        .padding(.top, -Self.above)
        .padding(.bottom, -Self.below)
        .padding(.leading, -Self.lead)
    }

    private static func draw(_ name: String, face: FontFace, in area: CGSize, color: CGColor, into context: CGContext) {
        func line(_ size: CGFloat) -> (font: CTFont, line: CTLine, ink: CGRect) {
            let font = FontLoader.shared.font(face, size: size, weight: 400)
            let line = TextLine(name, font: font, kerning: 0).line
            return (font, line, CTLineGetBoundsWithOptions(line, .useGlyphPathBounds))
        }
        var set = line(size)
        let ascent = CTFontGetAscent(set.font), descent = CTFontGetDescent(set.font)
        var baseline = above + (Self.line - ascent - descent) / 2 + ascent
        if !set.ink.isNull, baseline - set.ink.maxY < 0 || baseline - set.ink.minY > area.height {
            set = line(size * min(1, area.height / set.ink.height))
            baseline = (area.height - set.ink.height) / 2 + set.ink.maxY
        }
        let ellipsis = TextLine("…", font: set.font, kerning: 0, showsNotdef: false).line
        let shown = CTLineCreateTruncatedLine(set.line, max(1, area.width - lead), .middle, ellipsis) ?? set.line
        context.saveGState()
        context.setFillColor(color)
        context.textMatrix = .identity
        context.translateBy(x: lead, y: baseline)
        context.scaleBy(x: 1, y: -1)
        context.textPosition = .zero
        CTLineDraw(shown, context)
        context.restoreGState()
    }
}

private struct TypeTester: View {
    @Environment(AppModel.self) private var model
    @Environment(PreviewSettings.self) private var preview
    let family: Family
    @AppStorage("typeTester.size") private var size = 72.0
    @AppStorage("typeTester.alignment") private var alignment = Self.savedAlignment
    @AppStorage("typeTester.tracking") private var tracking = Self.savedTracking
    @State private var ownScript: OwnScriptText?
    @State private var ownScripts: [UUID: OwnScriptText] = [:]
    @State private var caseChange: CaseChange?
    @State private var pin: FaceID?
    @State private var featureGroups: Loaded<[FontFeatureGroup]>?
    @State private var dockHeight: CGFloat = 38
    @Bindable private var textStore = TesterTextStore.shared
    private var testerStore: StyleTesterStore { .shared }

    private struct Shown: Equatable {
        let family: String
        let pinned: FaceID?
        let faces: [FaceID]
        let whole: [FaceID]
    }

    var body: some View {
        let (face, weight) = model.previewStyle(of: family)
        let variations = model.variations(for: family, face: face.id)
        let testers = shownTesters()
        let shown = [face.id] + testers.dropFirst().compactMap { shownID(of: $0.style) }
        let canAdd = canAdd(besides: shown)
        let outside: Set<FaceID> = testers.isEmpty ? [] : Set(family.faces.filter { wholeID(of: $0.id) == nil }.map(\.id))
        VStack(alignment: .leading, spacing: 0) {
            if testers.isEmpty {
                ReadingFonts(paths: [face.face.path]) {
                    TesterText(family: family, face: face.face, font: font(face, weight: weight, variations: variations),
                               size: size, tracking: tracking, alignment: alignment, caseChange: caseChange, tester: nil,
                               savedText: $textStore.text, savedGlyphs: $textStore.glyphs, ownScript: $ownScript)
                }
                .frame(minHeight: 320)
            } else {
                ForEach(Array(testers.enumerated()), id: \.element.id) { index, tester in
                    let style = index == 0 ? face : family.face(matching: tester.style) ?? family.regular
                    VStack(alignment: .leading, spacing: 0) {
                        if index > 0 {
                            HStack(spacing: 6) {
                                stylePicker(isAdjusted: false, canAdd: canAdd,
                                            taken: Set(shown.indices.filter { $0 != index }.map { shown[$0] }).union(outside),
                                            selection: Binding { .style(style.id) } set: { choice in
                                                if choice == .addAnother { addTester(after: index) } else { choose(choice, at: index) }
                                            })
                                .fixedSize(horizontal: true, vertical: false)
                                Button("Remove", systemImage: "xmark") { removeTester(at: index) }
                                    .labelStyle(.iconOnly)
                                    .imageScale(.small)
                                    .buttonStyle(.borderless)
                                    .foregroundStyle(.secondary)
                                    .help("Remove this style")
                            }
                            .padding(.top, 16)
                        }
                        ReadingFonts(paths: [style.face.path]) {
                            TesterText(family: family, face: style.face,
                                       font: font(style, weight: index == 0 ? weight : style.face.styleWeight,
                                                  variations: index == 0 ? variations : [:]),
                                       size: size, tracking: tracking, alignment: alignment, caseChange: caseChange, tester: tester.id,
                                       savedText: testerText(tester.id), savedGlyphs: testerGlyphs(tester.id),
                                       ownScript: Binding { ownScripts[tester.id] } set: { ownScripts[tester.id] = $0 })
                        }
                    }
                }
            }
        }
        .padding(.top, 12)
        .padding(.bottom, dockHeight + 28)
        .overlay(alignment: .bottom) {
            DockLayout {
                stylePicker(isAdjusted: !variations.isEmpty, canAdd: canAdd,
                            taken: testers.isEmpty ? [] : Set(shown.dropFirst()).union(outside),
                            selection: choice(face: face, isAdjusted: !variations.isEmpty), inDock: true)
                if family.faces.count > 1 { DockDivider() }
                sizeControl
                ScrubValue(title: "Tracking", symbol: "arrow.left.and.right.text.vertical", value: $tracking, range: -10...40, unit: "%")
                    .help("Extra space between letters, as a percentage of the em, added to the font’s kerning. Drag left or right, or click to type.")
                ScrubValue(title: "Leading", symbol: "arrow.up.and.down.text.horizontal",
                           value: Binding { preview.lineSpacing } set: { preview.lineSpacing = $0 },
                           range: PreviewSettings.lineSpacings, step: 5, unit: "%")
                    .help("Line spacing, as a percentage of the font size. Drag left or right, or click to type.")
                DockDivider()
                IconSegments(options: SampleAlignment.allCases.map { ($0.icon, $0) }, selection: $alignment)
                    .help("Align left, center or right")
                CaseButtons { caseChange = .next($0, after: caseChange) }
                DockDivider()
                featureButtons(face: face.face)
            }
            .padding(6)
            .glass(in: .rect(cornerRadius: 19, style: .continuous))
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { dockHeight = $0 }
            .padding(.bottom, 14)
        }
        .onAppear { if tracking != tracking.rounded() { tracking = tracking.rounded() } }
        .padding(.horizontal, 24)
        .loading($featureGroups, for: FileFace(face.face), cached: { [model] in model.pageFeatures.features(of: face.face) }) { [model] in
            await model.pageFeatures.features(loading: face.face)
        }
        .onChange(of: Shown(family: family.id, pinned: model.pageStyleID, faces: family.faces.map(\.id), whole: whole.faces.map(\.id)),
                  initial: true) { old, new in
            guard model.openFamilyID == family.id else { return }
            if old.family != new.family { pin = nil }
            if old.family == new.family, old.pinned != new.pinned, old.faces == new.faces, old.whole == new.whole {
                follow()
            } else {
                tidy(opening: old == new || old.family != new.family)
            }
        }
    }

    private func font(_ style: LibraryFace, weight: Double, variations: [String: Double]) -> CTFont {
        FontLoader.shared.font(style.face, size: size, weight: weight, variations: variations, features: model.features(for: family))
    }

    private func testerText(_ id: UUID) -> Binding<String> {
        Binding { testerStore.testers(of: family).first { $0.id == id }?.text ?? "" } set: { text in
            testerStore.change(id, of: family) { $0.text = text }
        }
    }

    private func testerGlyphs(_ id: UUID) -> Binding<[SampleGlyphRun]> {
        Binding { testerStore.testers(of: family).first { $0.id == id }?.glyphs ?? [] } set: { glyphs in
            testerStore.change(id, of: family) { $0.glyphs = glyphs }
        }
    }

    private var whole: Family { model.library.family(family.id) ?? family }

    private var isLocationView: Bool { !model.shownPlaces.isEmpty }

    private func wholeID(of id: FaceID) -> FaceID? { whole.face(matching: id)?.id }

    private func shownID(of id: FaceID) -> FaceID? { family.face(matching: id)?.id }

    private func shownTesters() -> [StyleTester] {
        testerStore.shown(in: family, whole: whole)
    }

    private var keepsSaved: Bool { isLocationView && !testerStore.saved(of: family.id).isEmpty && shownTesters().isEmpty }

    private func canAdd(besides shown: [FaceID]) -> Bool {
        guard !keepsSaved else { return false }
        return shown.allSatisfy { wholeID(of: $0) != nil } && family.faces.contains { wholeID(of: $0.id) != nil && !shown.contains($0.id) }
    }

    private func showOnPage(_ id: FaceID) {
        let unchosen = model.unchosenStyle(of: family)
        model.pageStyleID = id == unchosen.face.id && unchosen.weight == unchosen.face.face.styleWeight ? nil : id
    }

    private func tidy(opening: Bool) {
        let saved = testerStore.saved(of: family.id)
        let testers = testerStore.testers(of: whole)
        // A location view shows only some of a family's styles: clean it only against the library's whole family, so testers and texts of styles still in the library are never deleted.
        if !saved.isEmpty, !isLocationView || model.library.family(family.id) != nil {
            if let first = testers.first {
                if testers.count < 2, isLocationView, pin == nil, !opening { return }
                if first.id != saved[0].id, model.familyAxes[family.id]?.face == saved[0].style { model.familyAxes[family.id] = nil }
                if testers.count < 2 {
                    textStore.text = first.text
                    textStore.glyphs = first.glyphs
                    ownScript = ownScripts[first.id]
                    ownScripts = [:]
                    testerStore.set([], of: family.id)
                    if let local = shownID(of: first.style) {
                        pin = nil
                        showOnPage(local)
                    } else {
                        unpin()
                    }
                    return
                }
                if testers.map(\.id) != saved.map(\.id) || testers.map(\.style) != saved.map(\.style) { testerStore.set(testers, of: family.id) }
            } else {
                testerStore.set([], of: family.id)
            }
        }
        if let first = shownTesters().first {
            pinPage(to: shownID(of: first.style) ?? first.style)
        } else {
            unpin()
        }
    }

    private func unpin() {
        guard let pinned = pin else { return }
        pin = nil
        guard model.pageStyleID == pinned else { return }
        if let local = shownID(of: pinned) { showOnPage(local) } else { model.pageStyleID = nil }
    }

    private func pinPage(to style: FaceID) {
        pin = style
        if model.pageStyleID != style { model.pageStyleID = style }
    }

    private func follow() {
        var testers = shownTesters()
        guard let first = testers.first else {
            let unchosen = model.unchosenStyle(of: family)
            if let id = model.pageStyleID, unchosen.face.hasID(id), unchosen.weight == unchosen.face.face.styleWeight { model.pageStyleID = nil }
            return
        }
        guard let page = model.pageStyleID, let canonical = wholeID(of: page),
              canonical != first.style, family.face(matching: canonical) != nil else {
            pinPage(to: shownID(of: first.style) ?? first.style)
            return
        }
        if let other = testers.indices.dropFirst().first(where: { testers[$0].style == canonical }) {
            testers[other].style = first.style
        }
        testers[0].style = canonical
        testerStore.set(testers, of: family.id)
        pin = page
    }

    private func choose(_ choice: StyleChoice, at index: Int) {
        guard case .style(let id) = choice else { return }
        var testers = shownTesters()
        guard !testers.isEmpty else {
            let page = model.previewStyle(of: family).face.id
            guard id != page || !model.variations(for: family, face: page).isEmpty else { return }
            showOnPage(id)
            model.familyAxes[family.id] = nil
            return
        }
        guard testers.indices.contains(index), let canonical = wholeID(of: id),
              !testers.indices.contains(where: { $0 != index && testers[$0].style == canonical }) else { return }
        if index == 0 {
            model.familyAxes[family.id] = nil
        } else if testers[index].style == canonical {
            return
        }
        testers[index].style = canonical
        testerStore.set(testers, of: family.id)
        pinPage(to: shownID(of: testers[0].style) ?? testers[0].style)
    }

    private func addTester(after index: Int) {
        guard !keepsSaved else { return }
        var testers = shownTesters()
        if testers.isEmpty {
            guard let first = wholeID(of: model.previewStyle(of: family).face.id) else { return }
            testers = [StyleTester(style: first, text: textStore.text, glyphs: textStore.glyphs)]
            ownScripts = [testers[0].id: ownScript].compactMapValues { $0 }
        }
        guard testers.indices.contains(index), testers.allSatisfy({ whole.face(matching: $0.style) != nil }),
              let next = family.faces.compactMap({ wholeID(of: $0.id) }).first(where: { id in !testers.contains { $0.style == id } }) else { return }
        let added = StyleTester(style: next, text: testers[index].text, glyphs: testers[index].glyphs)
        ownScripts[added.id] = ownScripts[testers[index].id]
        testers.insert(added, at: index + 1)
        testerStore.set(testers, of: family.id)
        pinPage(to: shownID(of: testers[0].style) ?? testers[0].style)
    }

    private func removeTester(at index: Int) {
        var testers = shownTesters()
        guard testers.indices.contains(index) else { return }
        let removed = testers.remove(at: index)
        ownScripts[removed.id] = nil
        if testers.count == 1, let last = testers.first {
            textStore.text = last.text
            textStore.glyphs = last.glyphs
            ownScript = ownScripts[last.id]
            ownScripts = [:]
            testerStore.set([], of: family.id)
            pin = nil
            showOnPage(shownID(of: last.style) ?? last.style)
        } else {
            testerStore.set(testers, of: family.id)
            pinPage(to: shownID(of: testers[0].style) ?? testers[0].style)
        }
    }

    @ViewBuilder
    private func stylePicker(isAdjusted: Bool, canAdd: Bool, taken: Set<FaceID>,
                             selection: Binding<StyleChoice>, inDock: Bool = false) -> some View {
        if family.faces.count > 1 {
            let menu = Menu {
                Picker("Style", selection: selection) {
                    ForEach(family.faces) {
                        Text($0.face.styleName).tag(StyleChoice.style($0.id))
                            .selectionDisabled(taken.contains($0.id))
                    }
                    if isAdjusted {
                        Divider()
                        Text("Custom").tag(StyleChoice.custom)
                    }
                    if canAdd {
                        Divider()
                        Label("Add Sample", systemImage: "plus").tag(StyleChoice.addAnother)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } label: {
                HStack(spacing: 8) {
                    ZStack(alignment: .leading) {
                        Text(longestStyleTitle).hidden()
                        Text(styleTitle(selection.wrappedValue))
                    }
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: 220, alignment: .leading)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
            }
            .menuStyle(.button)
            .menuIndicator(.hidden)
            Group {
                if inDock {
                    menu.buttonStyle(DockButtonStyle())
                } else {
                    menu.buttonStyle(StillPushButtonStyle())
                }
            }
            .fixedSize()
            .help("Choose which style to preview (defaults to Regular, or a style matched by your search)")
        }
    }

    private static var longestStyleCache: [String: (titles: [String], title: String)] = [:]

    private var longestStyleTitle: String {
        var titles = family.faces.map(\.face.styleName)
        if family.faces.contains(where: { !$0.face.axes.isEmpty }) { titles.append("Custom") }
        if let cached = Self.longestStyleCache[family.id], cached.titles == titles { return cached.title }
        let font = NSFont.systemFont(ofSize: NSFont.systemFontSize)
        let title = titles.max { ($0 as NSString).size(withAttributes: [.font: font]).width < ($1 as NSString).size(withAttributes: [.font: font]).width } ?? ""
        if Self.longestStyleCache.count >= 64 { Self.longestStyleCache.removeAll(keepingCapacity: true) }
        Self.longestStyleCache[family.id] = (titles, title)
        return title
    }

    private func styleTitle(_ choice: StyleChoice) -> String {
        switch choice {
        case .style(let id): family.face(matching: id)?.face.styleName ?? family.regular.face.styleName
        case .custom: "Custom"
        case .addAnother: ""
        }
    }

    private var sizeControl: some View {
        HStack(spacing: 8) {
            Image(systemName: "textformat.size")
                .foregroundStyle(.secondary)
            ValueSlider(value: $size, range: 12...240)
                .frame(minWidth: 70, idealWidth: 150, maxWidth: 150)
            ValueField("Size", value: $size, range: 12...240, unit: " pt", alignment: .leading)
        }
        .padding(.leading, 8)
        .padding(.trailing, 4)
        .help("Font size in points")
        .layoutValue(key: DockLayout.FlexibleKey.self, value: true)
    }

    @ViewBuilder
    private func featureButtons(face: FontFace) -> some View {
        let key = FileFace(face)
        let groups = model.pageFeatures.features(of: face) ?? (featureGroups?.id == AnyHashable(key) ? featureGroups?.value : nil)
        FeaturesButton(family: family, groups: groups ?? [], groupsID: groups == nil ? nil : AnyHashable(key))
        if !face.axes.isEmpty {
            AxesButton(family: family)
        }
    }

    private func choice(face: LibraryFace, isAdjusted: Bool) -> Binding<StyleChoice> {
        Binding {
            isAdjusted ? .custom : .style(face.id)
        } set: { choice in
            if choice == .addAnother {
                addTester(after: max(shownTesters().count - 1, 0))
            } else {
                self.choose(choice, at: 0)
            }
        }
    }
}

private enum StyleChoice: Hashable {
    case style(FaceID)
    case custom
    case addAnother
}

private struct AxesButton: View {
    @Environment(AppModel.self) private var model
    @Environment(PreviewSettings.self) private var preview
    let family: Family
    @StateObject private var panel = PopoverPanel()

    var body: some View {
        Button {
            panel.toggle(content)
        } label: {
            Label("Axes", systemImage: "slider.horizontal.3")
        }
        .buttonStyle(DockButtonStyle())
        .background(PanelAnchor(panel: panel))
        .help("Show the style’s variable axes")
        .onChange(of: family.id) { panel.close() }
        .onChange(of: model.previewStyle(of: family).0.id) { panel.update(content) }
        .onDisappear { panel.close() }
    }

    private var content: AnyView {
        AnyView(ScrollView { AxisControls(family: family).background(OverlayScrollers()) }
            .scrollIndicatorsFlash(onAppear: false)
            .frame(width: width)
            .frame(maxHeight: 460)
            .fixedSize(horizontal: false, vertical: true)
            .environment(model)
            .environment(preview))
    }

    private var width: CGFloat {
        let face = model.previewStyle(of: family).0.face
        let font = NSFont.systemFont(ofSize: NSFont.systemFontSize)
        let widest = FontLoader.shared.axes(of: face).map { ("\($0.name)  \($0.tag)" as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
        return min(max(300, (widest + 92).rounded(.up)), 560)
    }
}

private struct DockDivider: View {
    var body: some View {
        Rectangle()
            .fill(.separator)
            .frame(width: 1)
            .padding(.horizontal, 3)
            .layoutValue(key: DockLayout.DividerKey.self, value: true)
    }
}

struct DockButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        DockButton(label: configuration.label, isPressed: configuration.isPressed)
    }

    private struct DockButton: View {
        let label: Configuration.Label
        let isPressed: Bool
        @Environment(\.isEnabled) private var isEnabled
        @State private var isHovered = false

        var body: some View {
            label
                .foregroundStyle(isEnabled ? AnyShapeStyle(.primary) : AnyShapeStyle(.tertiary))
                .padding(.horizontal, 10)
                .frame(minHeight: 26)
                .background(isPressed ? AnyShapeStyle(.fill.secondary) : isHovered && isEnabled ? AnyShapeStyle(.fill.tertiary) : AnyShapeStyle(.clear),
                            in: .capsule)
                .contentShape(.capsule)
                .onHover { isHovered = $0 }
        }
    }
}

private struct ScrubValue: View {
    let title: String
    let symbol: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    var step: Double = 1
    let unit: String
    @State private var isEditing = false
    @State private var start: Double?
    @State private var isHovered = false

    private let pointsPerStep: CGFloat = 3

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: symbol)
                .foregroundStyle(.secondary)
            if isEditing {
                ValueField(title, value: $value, range: range, step: step, unit: unit, alignment: .leading, editing: $isEditing)
            } else {
                ZStack(alignment: .leading) {
                    Text(text(range.lowerBound)).hidden()
                    Text(text(range.upperBound)).hidden()
                    Text(text(value))
                }
                .monospacedDigit()
            }
        }
        .padding(.horizontal, 9)
        .frame(minHeight: 26)
        .background(isEditing || !(isHovered || start != nil) ? AnyShapeStyle(.clear) : AnyShapeStyle(.fill.tertiary), in: .capsule)
        .contentShape(.capsule)
        .onHover { isHovered = $0 }
        .pointerStyle(isEditing ? nil : .columnResize)
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { drag in
                let from = start ?? value
                if start == nil { start = from }
                let steps = (drag.translation.width / pointsPerStep).rounded()
                let new = min(max(((from + steps * step) / step).rounded() * step, range.lowerBound), range.upperBound)
                if abs(new - value) > step / 1000 { value = new }
            }
            .onEnded { drag in
                start = nil
                if abs(drag.translation.width) < 2, abs(drag.translation.height) < 2 { isEditing = true }
            },
            including: isEditing ? .subviews : .all)
    }

    private func text(_ number: Double) -> String {
        number.formatted(.number.grouping(.never).precision(.fractionLength(0...1))) + unit
    }
}

private struct DockLayout: Layout {
    struct DividerKey: LayoutValueKey {
        static let defaultValue = false
    }

    struct FlexibleKey: LayoutValueKey {
        static let defaultValue = false
    }

    struct Cache {
        var sizes: [CGSize]
        var least: [CGFloat]
        var dividers: [Bool]
    }

    private let spacing: CGFloat = 4
    private let lineSpacing: CGFloat = 6
    private let dividerHeight: CGFloat = 18

    func makeCache(subviews: Subviews) -> Cache {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let least = subviews.indices.map { index in
            subviews[index][FlexibleKey.self] ? min(sizes[index].width, subviews[index].sizeThatFits(ProposedViewSize(width: 0, height: nil)).width)
                                              : sizes[index].width
        }
        return Cache(sizes: sizes, least: least, dividers: subviews.map { $0[DividerKey.self] })
    }

    func updateCache(_ cache: inout Cache, subviews: Subviews) {
        cache = makeCache(subviews: subviews)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil }
        let lines = lines(width: width, cache)
        guard !lines.isEmpty else { return .zero }
        let widest = lines.map { shownWidth(of: $0, in: width, cache) }.max() ?? 0
        let height = lines.map { height(of: $0, cache) }.reduce(0, +) + lineSpacing * CGFloat(lines.count - 1)
        return CGSize(width: widest, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        let lines = lines(width: bounds.width, cache)
        var placed = Set<Int>()
        var y = bounds.minY
        for line in lines {
            let lineHeight = height(of: line, cache)
            let lineWidth = shownWidth(of: line, in: bounds.width, cache)
            let overflow = max(0, idealWidth(of: line, cache) - lineWidth)
            let shrinkable = line.map { cache.sizes[$0].width - cache.least[$0] }.reduce(0, +)
            var x = bounds.minX + max(0, (bounds.width - lineWidth) / 2)
            for (position, index) in line.enumerated() {
                if position > 0 { x += spacing }
                let room = cache.sizes[index].width - cache.least[index]
                let width = cache.sizes[index].width - (shrinkable > 0 ? overflow * room / shrinkable : 0)
                let height = cache.dividers[index] ? dividerHeight : cache.sizes[index].height
                subviews[index].place(at: CGPoint(x: x, y: y + lineHeight / 2), anchor: .leading,
                                      proposal: ProposedViewSize(width: width, height: height))
                placed.insert(index)
                x += width
            }
            y += lineHeight + lineSpacing
        }
        for index in subviews.indices where !placed.contains(index) {
            subviews[index].place(at: CGPoint(x: bounds.minX, y: bounds.minY), proposal: ProposedViewSize(width: 0, height: 0))
        }
    }

    private func lines(width: CGFloat?, _ cache: Cache) -> [[Int]] {
        var groups: [[Int]] = [[]]
        var dividerBefore: [Int?] = [nil]
        for index in cache.sizes.indices {
            if cache.dividers[index] {
                groups.append([])
                dividerBefore.append(index)
            } else {
                groups[groups.count - 1].append(index)
            }
        }
        func fits(_ line: [Int]) -> Bool {
            guard let width else { return true }
            return leastWidth(of: line, cache) <= width
        }
        var lines: [[Int]] = []
        var current: [Int] = []
        for (number, group) in groups.enumerated() where !group.isEmpty {
            let joined = current.isEmpty ? group : current + (dividerBefore[number].map { [$0] } ?? []) + group
            if fits(joined) {
                current = joined
                continue
            }
            if !current.isEmpty { lines.append(current) }
            current = []
            if fits(group) {
                current = group
                continue
            }
            for index in group {
                if current.isEmpty || fits(current + [index]) {
                    current.append(index)
                } else {
                    lines.append(current)
                    current = [index]
                }
            }
        }
        if !current.isEmpty { lines.append(current) }
        return lines
    }

    private func idealWidth(of line: [Int], _ cache: Cache) -> CGFloat {
        line.map { cache.sizes[$0].width }.reduce(0, +) + spacing * CGFloat(max(0, line.count - 1))
    }

    private func leastWidth(of line: [Int], _ cache: Cache) -> CGFloat {
        line.map { cache.least[$0] }.reduce(0, +) + spacing * CGFloat(max(0, line.count - 1))
    }

    private func shownWidth(of line: [Int], in width: CGFloat?, _ cache: Cache) -> CGFloat {
        let ideal = idealWidth(of: line, cache)
        guard let width else { return ideal }
        return min(ideal, max(width, leastWidth(of: line, cache)))
    }

    private func height(of line: [Int], _ cache: Cache) -> CGFloat {
        line.filter { !cache.dividers[$0] }.map { cache.sizes[$0].height }.max() ?? 0
    }
}

private struct TesterText: View {
    @Environment(AppModel.self) private var model
    @Environment(PreviewSettings.self) private var preview
    let family: Family
    let face: FontFace
    let font: CTFont
    let size: Double
    let tracking: Double
    let alignment: SampleAlignment
    let caseChange: CaseChange?
    let tester: UUID?
    @Binding var savedText: String
    @Binding var savedGlyphs: [SampleGlyphRun]
    @Binding var ownScript: OwnScriptText?
    @State private var decided: (face: FaceID, sample: String?)?
    @State private var typed: String?

    var body: some View {
        let (text, glyphs, defaultText) = shownText
        let kerning = size * tracking / 100
        let lineHeightPoints = size * preview.lineSpacing / 100
        let room = Self.room(for: text.wrappedValue, glyphs: shownGlyphs(glyphs.wrappedValue), in: font, kerning: kerning,
                             lineHeight: lineHeightPoints)
        let lowered = Self.lowered(in: font, room: room)
        let isLoading = SampleSources.shared.loading == .tester(tester)
        let article = isLoading ? nil : SampleSources.shared.source(of: text.wrappedValue)
        VStack(alignment: .leading, spacing: 0) {
            SampleEditor(text: text, glyphs: glyphs, defaultText: defaultText, family: family.id, face: face, font: font,
                         kerning: kerning, lineHeight: lineHeightPoints, alignment: alignment.paragraph, margin: 24,
                         roomAbove: room.above, roomBelow: room.below, caseChange: caseChange, isOnlySample: tester == nil,
                         place: .tester(tester), showMessage: { model.showToast($0) }) {
                FamilyMenu(families: [family], model: model)
            }
                .frame(minHeight: tester == nil ? 280 : nil)
                .padding(.top, Self.padding + lowered)
                .padding(.bottom, Self.padding - lowered)
                .padding(.horizontal, -24)
                .opacity(isLoading ? 0 : 1)
                .overlay {
                    if isLoading {
                        Text("Getting a text from Wikipedia…")
                            .font(.title3)
                            .foregroundStyle(.secondary)
                    }
                }
                .contentShape(.rect)
                .contextMenu { FamilyMenu(families: [family], model: model) }
                .onAppear {
                    if savedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        savedText = Self.defaultText
                        savedGlyphs = []
                    }
                }
                .onChange(of: face.id, initial: true) { decided = (face.id, freshSample) }
                .onChange(of: savedText) { _, new in if new != typed { decided = (face.id, freshSample) } }
                .onChange(of: text.wrappedValue) { SampleSources.shared.stop(at: .tester(tester)) }
                .onDisappear { SampleSources.shared.stop(at: .tester(tester)) }
            if let article {
                WikipediaCredit(article: article)
                    .padding(.bottom, 12)
            }
        }
    }

    private var freshSample: String? {
        let sample = model.scriptSamples.text(savedText, for: face, long: true)
        return sample == savedText ? nil : sample
    }

    private var shownText: (text: Binding<String>, glyphs: Binding<[SampleGlyphRun]>, defaultText: String) {
        let decided = decided.flatMap { $0.face == face.id ? $0 : nil }
        guard let sample = decided.map(\.sample) ?? freshSample else {
            let text = Binding { savedText } set: {
                typed = $0
                savedText = $0
            }
            return (text, $savedGlyphs, Self.defaultText)
        }
        let family = family.id
        func own() -> OwnScriptText? { ownScript.flatMap { $0.family == family ? $0 : nil } }
        let text = Binding { own()?.text ?? sample } set: {
            ownScript = OwnScriptText(family: family, text: $0, glyphs: own()?.glyphs ?? [])
        }
        let glyphs = Binding { own()?.glyphs ?? [] } set: {
            ownScript = OwnScriptText(family: family, text: own()?.text ?? sample, glyphs: $0)
        }
        return (text, glyphs, sample)
    }

    private func shownGlyphs(_ runs: [SampleGlyphRun]) -> [CGGlyph] {
        runs.compactMap { $0.glyph.family == family.id ? $0.glyph.glyph(in: font, face: face) : nil }
    }

    static func room(for text: String, glyphs: [CGGlyph], in font: CTFont, kerning: Double,
                     lineHeight: Double) -> (above: CGFloat, below: CGFloat) {
        let line = TextLine(text, font: font, kerning: kerning)
        var ascent = line.ascent, descent = line.descent
        if !glyphs.isEmpty {
            let ink = CTFontGetBoundingRectsForGlyphs(font, .horizontal, glyphs, nil, glyphs.count)
            ascent = max(ascent, ink.maxY.rounded(.up))
            descent = max(descent, -ink.minY.rounded(.down))
        }
        let fontAscent = CTFontGetAscent(font).rounded(), fontDescent = CTFontGetDescent(font).rounded()
        let raise = (lineHeight - fontAscent - fontDescent) / 2
        return (max(0, ascent - fontAscent - raise).rounded(.up), max(0, descent - fontDescent - raise).rounded(.up))
    }

    static let padding: CGFloat = 20
    static let titleBelow: CGFloat = 12 + 6 + 3

    static func lowered(in font: CTFont, room: (above: CGFloat, below: CGFloat)) -> CGFloat {
        let ascent = CTFontGetAscent(font).rounded(), descent = CTFontGetDescent(font).rounded()
        let capHeight = CTFontGetCapHeight(font)
        let aboveCapitals = capHeight > 0 && capHeight <= ascent ? ascent - capHeight : descent
        let lowered = (descent - aboveCapitals + room.below - room.above + titleBelow) / 2
        return min(padding, max(-padding, lowered))
    }

    static let defaultText = "Sphinx of black quartz, judge my vow."
}

struct OwnScriptText {
    let family: String
    let text: String
    let glyphs: [SampleGlyphRun]
}

struct StyleTester: Codable, Identifiable {
    var id = UUID()
    var style: FaceID
    var text: String
    var glyphs: [SampleGlyphRun]
}

@Observable
final class StyleTesterStore {
    static let shared = StyleTesterStore()
    private static let key = "typeTester.styles"
    private static let keptFamilies = 50

    private struct Saved: Codable {
        let family: String
        var testers: [StyleTester]
    }

    private var families: [Saved] {
        didSet { SavedSoon.set(families.isEmpty ? nil : try? JSONEncoder().encode(families), forKey: Self.key) }
    }

    private init() {
        families = UserDefaults.standard.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([Saved].self, from: $0) } ?? []
    }

    func saved(of family: String) -> [StyleTester] {
        families.first { $0.family == family }?.testers ?? []
    }

    func testers(of family: Family) -> [StyleTester] {
        var shown = Set<FaceID>()
        return saved(of: family.id).compactMap { tester in
            guard let match = family.face(matching: tester.style)?.id, shown.insert(match).inserted else { return nil }
            var tester = tester
            tester.style = match
            return tester
        }
    }

    func shown(in family: Family, whole: Family) -> [StyleTester] {
        let testers = testers(of: whole)
        guard testers.count > 1, testers.allSatisfy({ family.face(matching: $0.style) != nil }) else { return [] }
        return testers
    }

    func set(_ testers: [StyleTester], of family: String) {
        var rest = families.filter { $0.family != family }
        if testers.count > 1 { rest.insert(Saved(family: family, testers: testers), at: 0) }
        families = Array(rest.prefix(Self.keptFamilies))
    }

    func change(_ id: UUID, of family: Family, _ change: (inout StyleTester) -> Void) {
        guard let index = families.firstIndex(where: { $0.family == family.id }),
              let tester = families[index].testers.firstIndex(where: { $0.id == id }) else { return }
        change(&families[index].testers[tester])
    }
}

@Observable
private final class TesterTextStore {
    static let shared = TesterTextStore()
    private static let key = "typeTester.text"
    private static let glyphsKey = "typeTester.glyphs"

    var text: String {
        didSet { SavedSoon.set(text, forKey: Self.key) }
    }
    var glyphs: [SampleGlyphRun] {
        didSet { SavedSoon.set(glyphs.isEmpty ? nil : try? JSONEncoder().encode(glyphs), forKey: Self.glyphsKey) }
    }

    private init() {
        let text = (UserDefaults.standard.string(forKey: Self.key) ?? TesterText.defaultText) as NSString
        self.text = text as String
        let saved = UserDefaults.standard.data(forKey: Self.glyphsKey).flatMap { try? JSONDecoder().decode([SampleGlyphRun].self, from: $0) }
        glyphs = (saved ?? []).filter { $0.isIn(text) }
    }
}

private extension TypeTester {
    static var savedTracking: Double {
        UserDefaults.standard.object(forKey: "preview.tracking") as? Double ?? 0
    }

    static var savedAlignment: SampleAlignment {
        UserDefaults.standard.object(forKey: "typeTester.centered") as? Bool == false ? .leading : .center
    }
}

private struct GlyphColumnsReader: ViewModifier {
    @Binding var columns: Int?
    let tile: CGFloat
    let zooming: () -> Void
    @Environment(\.infoPanelShown) private var infoShown
    @Environment(\.displayScale) private var scale
    @State private var width: CGFloat?

    func body(content: Content) -> some View {
        let isSliding = (infoShown > 0 && infoShown < 1) || SidebarRoom.shared.isSliding
        content
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
                self.width = width
                // Not while a panel slides: the room it takes is measured a frame apart from the page's width, and in between the count would flicker.
                if !isSliding || columns == nil { columns = resting(width) }
            }
            .onChange(of: isSliding) { _, sliding in
                if !sliding, let width { columns = resting(width) }
            }
            .onChange(of: tile) {
                guard let width, resting(width) != columns else { return }
                zooming()
                columns = resting(width)
            }
    }

    private func resting(_ width: CGFloat) -> Int {
        GlyphsSection.columns(fitting: width + InfoPanelOverlay.room(shown: infoShown, scale: scale) - SidebarRoom.shared.hiddenWidth, tile: tile)
    }
}

@Observable
private final class StyleSelection {
    private(set) var ids: Set<FaceID> = []
    private(set) var clicks = 0
    @ObservationIgnored private var anchor: FaceID?
    @ObservationIgnored private var base: Set<FaceID> = []

    var isEmpty: Bool { ids.isEmpty }

    func clear() {
        if !ids.isEmpty { ids = [] }
        anchor = nil
        base = []
    }

    func keep(_ shown: [FaceID]) {
        let kept = ids.intersection(shown)
        if kept != ids { ids = kept }
        base.formIntersection(shown)
        if let anchor, !shown.contains(anchor) { self.anchor = nil }
    }

    func click(_ id: FaceID, in order: [FaceID]) {
        clicks += 1
        let modifiers = NSEvent.modifierFlags
        if modifiers.contains(.shift), !ids.isEmpty, let anchor, let start = order.firstIndex(of: anchor), let end = order.firstIndex(of: id) {
            if !base.isSubset(of: ids) { base = [] }
            ids = base.union(order[min(start, end)...max(start, end)])
        } else if modifiers.contains(.command) || modifiers.contains(.shift) {
            var next = ids
            if next.remove(id) == nil { next.insert(id) }
            ids = next
            anchor = next.isEmpty ? nil : id
            base = next
        } else if ids == [id] {
            clear()
        } else {
            ids = [id]
            anchor = id
            base = []
        }
    }

    func selectAll(_ order: [FaceID]) {
        clicks += 1
        ids = Set(order)
        anchor = nil
        base = ids
    }

    func faces(for face: LibraryFace, of family: Family) -> [LibraryFace] {
        ids.contains(face.id) ? family.faces.filter { ids.contains($0.id) } : [face]
    }
}

private struct StyleRows: View {
    @Environment(AppModel.self) private var model
    let family: Family
    let selection: StyleSelection
    @State private var tableWidth: CGFloat?
    @State private var metricsCache = MetricsCache()
    private static let gap: CGFloat = 24
    private static let narrowestPreview: CGFloat = 200
    private static let inset = ListRowBackground.contentInset

    private struct Metrics {
        let axes: [(tag: String, name: String, width: CGFloat)]
        let statusWidth: CGFloat
        let showsWeight: Bool
        let showsFormat: Bool
        let styleIdealWidth: CGFloat
        let others: CGFloat
        let gaps: CGFloat
    }

    private final class MetricsCache {
        var key: (id: String, faces: [FaceID], states: [FaceState])?
        var metrics: Metrics?
    }

    private func metrics() -> Metrics {
        let ids = family.faces.map(\.id)
        let states = family.faces.map(\.state)
        if let key = metricsCache.key, key.id == family.id, key.faces == ids, key.states == states, let cached = metricsCache.metrics {
            return cached
        }
        let headerFont = NSFont.systemFont(ofSize: NSFont.preferredFont(forTextStyle: .subheadline).pointSize, weight: .semibold)
        var axes = !family.isVariable ? [] : family.styleAxes.map { (tag: $0.tag, name: $0.name, width: Self.width(fitting: [$0.name], in: headerFont)) }
        let statuses = family.faces.flatMap { style in
            [style.state.label, "Active", "Inactive"] + (style.app.map { [FaceState.appOnly($0).label] } ?? [])
        }
        let statusWidth = 26 + 8 + Self.width(fitting: statuses, in: .preferredFont(forTextStyle: .body))
        var showsWeight = family.isVariable && family.stylesDifferInWeight
        if axes.count + (showsWeight ? 1 : 0) < 2 {
            axes = []
            showsWeight = false
        }
        let showsFormat = Set(family.faces.map { ($0.face.path as NSString).pathExtension.lowercased() }).count > 1
        let others = [statusWidth, showsWeight ? 56 : 0, showsFormat ? 56 : 0].reduce(0, +) + axes.map(\.width).reduce(0, +)
        let gaps = CGFloat(2 + (showsWeight ? 1 : 0) + (showsFormat ? 1 : 0) + axes.count) * Self.gap
        let styleIdealWidth = Self.width(fitting: family.faces.map(\.face.styleName), in: .preferredFont(forTextStyle: .body), minimum: 140, maximum: .greatestFiniteMagnitude)
        let result = Metrics(axes: axes, statusWidth: statusWidth, showsWeight: showsWeight, showsFormat: showsFormat,
                             styleIdealWidth: styleIdealWidth, others: others, gaps: gaps)
        metricsCache.key = (family.id, ids, states)
        metricsCache.metrics = result
        return result
    }

    var body: some View {
        let model = self.model
        let m = metrics()
        let axes = m.axes
        let statusWidth = m.statusWidth
        let showsWeight = m.showsWeight
        let showsFormat = m.showsFormat
        let styleRoom = tableWidth.map { $0 - 2 * Self.inset - Self.narrowestPreview - m.others - m.gaps } ?? 240
        let ids = family.faces.map(\.id)
        let isSelected = { (index: Int) in ids.indices.contains(index) && selection.ids.contains(ids[index]) }
        let styleWidth = min(m.styleIdealWidth, max(140, styleRoom))
        let rowHeight: CGFloat = 40
        VStack(spacing: 0) {
            row(styleWidth: styleWidth, statusWidth: statusWidth, showsWeight: showsWeight, showsFormat: showsFormat) {
                Text("Preview")
            } style: {
                Text("Style")
            } weight: {
                Text("Weight")
            } format: {
                Text("Format")
            } axes: {
                ForEach(axes, id: \.tag) { Text($0.name).frame(width: $0.width, alignment: .leading) }
            } status: {
                Text("Status")
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.vertical, 6)
            .padding(.horizontal, Self.inset)
            Divider().padding(.horizontal, ListRowBackground.inset)
            LazyVStack(spacing: 0) {
                ForEach(Array(family.faces.enumerated()), id: \.element.id) { index, style in
                    let selected = isSelected(index)
                    row(styleWidth: styleWidth, statusWidth: statusWidth, showsWeight: showsWeight, showsFormat: showsFormat) {
                        FontLine(text: model.scriptSamples.text(family.name, for: style.face), face: style.face, size: 20,
                                 weight: style.face.styleWeight, height: rowHeight - 16, showsPlaceholder: true)
                    } style: {
                        Text(style.face.styleName)
                    } weight: {
                        Text(Int(style.face.styleWeight.rounded()).formatted(.number.grouping(.never))).monospacedDigit().foregroundStyle(.secondary)
                    } format: {
                        Text((style.face.path as NSString).pathExtension.uppercased()).foregroundStyle(.secondary)
                    } axes: {
                        ForEach(axes, id: \.tag) { axis in
                            Text(style.face.styleValue(on: axis.tag)?.formatted(.number.grouping(.never).precision(.fractionLength(0...1))) ?? "")
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                                .frame(width: axis.width, alignment: .leading)
                        }
                    } status: {
                        HStack(spacing: 8) {
                            MiniSwitch(position: model.position(of: style, anyCopy: model.shownPlaces.isEmpty), isEnabled: style.canActivate || style.canDeactivate) {
                                model.toggle(style, in: family)
                            }
                            Text(style.state.label).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        }
                    }
                    .frame(height: rowHeight)
                    .padding(.horizontal, Self.inset)
                    .background {
                        ListRowBackground(isSelected: selected, isStriped: !index.isMultiple(of: 2),
                                          joinsAbove: selected && isSelected(index - 1), joinsBelow: selected && isSelected(index + 1))
                    }
                    .contentShape(.rect)
                    .onTapGesture { selection.click(style.id, in: ids) }
                    .contextMenu { StyleMenu(family: family, faces: selection.faces(for: style, of: family), model: model) }
                    .styleDrag(of: family, { selection.faces(for: style, of: family) }) { style in
                        FontText(text: "\(family.name) \(style.face.styleName)", face: style.face, size: 20, weight: style.face.styleWeight)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(.background, in: .rect(cornerRadius: 8))
                    }
                }
            }
            // SwiftUI’s height estimates can move the glyphs below the table as new rows appear.
            .frame(height: CGFloat(ids.count) * rowHeight, alignment: .top)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { tableWidth = $0 }
        .padding(.horizontal, 24 - Self.inset)
        .padding(.top, 20)
    }

    private static func width(fitting texts: [String], in font: NSFont, minimum: CGFloat = 56, maximum: CGFloat = .infinity) -> CGFloat {
        let widest = texts.map { ($0 as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
        return min(max(minimum, widest.rounded(.up)), maximum)
    }

    private func row(styleWidth: CGFloat, statusWidth: CGFloat, showsWeight: Bool, showsFormat: Bool,
                     @ViewBuilder preview: () -> some View, @ViewBuilder style: () -> some View,
                     @ViewBuilder weight: () -> some View, @ViewBuilder format: () -> some View, @ViewBuilder axes: () -> some View,
                     @ViewBuilder status: () -> some View) -> some View {
        HStack(spacing: Self.gap) {
            preview().frame(maxWidth: .infinity, alignment: .leading)
            style().lineLimit(1).truncationMode(.middle).frame(width: styleWidth, alignment: .leading)
            if showsWeight { weight().frame(width: 56, alignment: .leading) }
            if showsFormat { format().lineLimit(1).frame(width: 56, alignment: .leading) }
            axes().lineLimit(1)
            status().frame(width: statusWidth, alignment: .leading)
        }
    }
}
