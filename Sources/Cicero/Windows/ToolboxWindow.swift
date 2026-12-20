import CiceroCore
import SwiftUI

enum ToolboxTab: String, CaseIterable {
    case text, languages

    var title: String {
        switch self {
        case .text: String(localized: "Text")
        case .languages: String(localized: "Languages")
        }
    }
}

@MainActor
final class ToolboxWindow: NSObject, NSToolbarDelegate, NSWindowDelegate, NSWindowRestoration {
    static let shared = ToolboxWindow()
    private var model: AppModel?
    private var watcher: PromptWatcher?
    private var window: NSWindow?
    private var releaseTask: Task<Void, Never>?
    private var pages: [Int: Page] = [:]
    private let itemID = NSToolbarItem.Identifier("toolbox.pages")
    private lazy var picker = NSSegmentedControl(labels: ToolboxTab.allCases.map(\.title), trackingMode: .selectOne, target: self, action: #selector(selectTab))

    func connect(model: AppModel, watcher: PromptWatcher) {
        self.model = model
        self.watcher = watcher
    }

    func prepare() async {
        guard window == nil, let model, UserDefaults.standard.string(forKey: "toolbox.tab") != nil || !SavedSoon.toolboxText.value.isEmpty else { return }
        await model.languages.load()
        let orders = await LanguageOrders.sorted(model.languages.languages)
        for _ in 0..<12 {
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            guard !Task.isCancelled, window == nil else { return }
            guard model.hasScanned, model.coverageProgress == nil, NSApp.isActive, NSApp.modalWindow == nil,
                  ProcessInfo.processInfo.systemUptime - (NSApp.currentEvent?.timestamp ?? 0) > 0.8 else { continue }
            build(orders: orders)
            releaseWhenUnused(after: .seconds(120))
            return
        }
    }

    func show() {
        releaseTask?.cancel()
        if window == nil { build() }
        guard let window else { return }
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.orderFront(nil)
        CATransaction.flush()
        window.makeKey()
    }

    static func restoreWindow(withIdentifier identifier: NSUserInterfaceItemIdentifier, state: NSCoder,
                              completionHandler: @escaping (NSWindow?, Error?) -> Void) {
        if shared.window == nil { shared.build() }
        completionHandler(shared.window, nil)
    }

    private func build(orders: LanguageOrders? = nil) {
        let window = Window(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 608),
                            styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        self.window = window
        window.delegate = self
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        // The other page comes after the window shows, and AppKit would keep the key view loop it made before.
        window.autorecalculatesKeyViewLoop = true
        window.title = String(localized: "Character Toolbox")
        window.identifier = NSUserInterfaceItemIdentifier(WindowID.toolbox)
        window.restorationClass = Self.self
        window.isRestorable = true
        window.toolbarStyle = .unified
        let tab = UserDefaults.standard.string(forKey: "toolbox.tab")
        picker.selectedSegment = tab == ToolboxTab.languages.rawValue ? 1 : 0
        let bar = NSToolbar(identifier: "toolbox")
        bar.displayMode = .iconOnly
        bar.delegate = self
        bar.centeredItemIdentifiers = [itemID]
        window.toolbar = bar
        window.setContentSize(NSSize(width: 1000, height: 608))
        window.minSize = NSSize(width: 760, height: 480)
        window.center()
        window.setFrameUsingName(WindowID.toolbox)
        window.setFrameAutosaveName(WindowID.toolbox)
        addPage(picker.selectedSegment, orders: orders)
        if orders != nil { window.display() }
        Task { [weak window] in
            try? await Task.sleep(for: .milliseconds(300))
            guard let window, self.window === window, window.isVisible || orders != nil else { return }
            self.addPage(1 - self.picker.selectedSegment, orders: orders)
            if !window.isVisible { window.displayIfNeeded() }
        }
    }

    private func addPage(_ index: Int, orders: LanguageOrders? = nil) {
        guard pages[index] == nil, let model, let watcher, let content = window?.contentView else { return }
        let container = Page(frame: content.bounds)
        container.autoresizingMask = [.width, .height]
        container.wantsLayer = true
        container.alphaValue = index == picker.selectedSegment ? 1 : 0
        @ViewBuilder func page() -> some View {
            if index == 0 { TextTab() }
            else { LanguagePage(prepared: orders) }
        }
        let host = NSHostingView(rootView: page().background(Color.canvas).dragWindow().environment(model).environment(\.toolboxWatcher, watcher))
        host.sizingOptions = []
        host.frame = container.bounds
        host.autoresizingMask = [.width, .height]
        container.addSubview(host)
        content.addSubview(container)
        pages[index] = container
    }

    private final class Page: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? {
            alphaValue == 0 ? nil : super.hitTest(point)
        }

        override func accessibilityChildren() -> [Any]? {
            alphaValue == 0 ? [] : super.accessibilityChildren()
        }
    }

    private final class Window: NSWindow {
        private var pagesNotShown: [NSView] {
            contentView?.subviews.filter { $0 is Page && $0.alphaValue == 0 } ?? []
        }

        // AppKit gives the first focus to a text field in a page with alpha 0 when the window opens.
        override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
            if let view = responder as? NSView, pagesNotShown.contains(where: { view.isDescendant(of: $0) }) { return false }
            return super.makeFirstResponder(responder)
        }

        override func selectNextKeyView(_ sender: Any?) { skippingPagesNotShown { super.selectNextKeyView(sender) } }
        override func selectPreviousKeyView(_ sender: Any?) { skippingPagesNotShown { super.selectPreviousKeyView(sender) } }
        override func selectKeyView(following view: NSView) { skippingPagesNotShown { super.selectKeyView(following: view) } }
        override func selectKeyView(preceding view: NSView) { skippingPagesNotShown { super.selectKeyView(preceding: view) } }

        // Hidden only while AppKit picks the next key view: a page with alpha 0 is still a key view, and a hidden page draws nothing in the background.
        private func skippingPagesNotShown(_ select: () -> Void) {
            let pages = pagesNotShown.filter { !$0.isHidden }
            pages.forEach { $0.isHidden = true }
            select()
            pages.forEach { $0.isHidden = false }
        }
    }

    @objc private func selectTab() {
        window?.makeFirstResponder(nil)
        addPage(picker.selectedSegment)
        for (index, page) in pages {
            page.alphaValue = index == picker.selectedSegment ? 1 : 0
        }
    }

    func windowWillClose(_ notification: Notification) {
        saveTab()
        releaseWhenUnused(after: .seconds(30))
    }

    private func releaseWhenUnused(after delay: Duration) {
        releaseTask?.cancel()
        releaseTask = Task { [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            guard let self, self.window?.isVisible == false else { return }
            self.window?.toolbar = nil
            self.pages.removeAll()
            self.window = nil
        }
    }

    func saveTab() {
        guard window != nil, ToolboxTab.allCases.indices.contains(picker.selectedSegment) else { return }
        let tab = ToolboxTab.allCases[picker.selectedSegment].rawValue
        if UserDefaults.standard.string(forKey: "toolbox.tab") != tab {
            UserDefaults.standard.set(tab, forKey: "toolbox.tab")
        }
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { [.flexibleSpace, itemID, .flexibleSpace] }
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { toolbarDefaultItemIdentifiers(toolbar) }
    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        guard id == itemID else { return nil }
        let item = NSToolbarItem(itemIdentifier: id)
        item.label = String(localized: "View")
        item.view = picker
        return item
    }
}

extension EnvironmentValues {
    @Entry var toolboxWatcher: PromptWatcher?
}

private struct LanguagePage: View {
    let prepared: LanguageOrders?
    @Environment(AppModel.self) private var model
    @State private var loaded: LanguageOrders?

    var body: some View {
        let orders = prepared ?? loaded
        LanguagesTab(catalog: orders == nil ? nil : model.languages, orders: orders ?? LanguageOrders())
            .task {
                guard orders == nil else { return }
                await model.languages.load()
                loaded = await LanguageOrders.sorted(model.languages.languages)
            }
    }
}

extension LanguageCatalog {
    var preferredLanguageID: String {
        let code = Locale.current.language.languageCode?.identifier(.alpha3) ?? "eng"
        return language(code) != nil ? code : "eng"
    }
}

// MARK: - Text

private struct TextTab: View {
    @Environment(AppModel.self) private var model
    @Bindable private var savedText = SavedSoon.toolboxText
    private var text: String { savedText.value }
    @AppStorage("toolbox.maxMissing") private var maxMissing = 0
    @AppStorage("toolbox.activatedOnly") private var activatedOnly = false
    @State private var results = Results()
    @State private var lastText: String?
    @State private var selection: Set<String> = []

    private nonisolated struct Results: Sendable {
        var query: Query?
        var families = FamilyRows()
        var missing: [String: [UInt32]] = [:]
        var unindexed = 0
    }

    private nonisolated struct Query: Equatable, Sendable {
        var text: String
        var maxMissing: Int
        var activatedOnly: Bool
        var showSystem: Bool
        var showCreativeCloud: Bool
        var fingerprint: Int
        var coverageRevision: Int
    }

    private var query: Query {
        Query(text: text.trimmingCharacters(in: .whitespacesAndNewlines), maxMissing: maxMissing, activatedOnly: activatedOnly,
              showSystem: model.data.showSystemFonts, showCreativeCloud: model.data.showCreativeCloudFonts, fingerprint: model.library.fingerprint,
              coverageRevision: model.coverageRevision)
    }

    var body: some View {
        // The rows stay, empty, under the messages: the bar is rebuilt when the scroll view under it comes or goes, and the text field in it lost focus with the first letter typed.
        ZStack {
            table
            if query.text.isEmpty {
                EmptyState("Find Fonts for Text", systemImage: "character.cursor.ibeam",
                           description: Text("Type or paste text, and Cicero lists the fonts that have every character in it."))
            } else if results.families.rows.isEmpty && results.query == query {
                EmptyState(maxMissing == 0 ? "No Fonts Have Every Character" : "No Matching Fonts", systemImage: "character.textbox",
                           description: Text(results.unindexed > 0 ? "Some fonts are still being checked."
                               : maxMissing == 0 ? "Allow a few missing characters to see the closest fonts."
                               : maxMissing < 20 ? "Allow more missing characters to see closer matches."
                               : "No fonts in your library match this text."))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .topBar {
            VStack(spacing: 0) {
                controls
                if !query.text.isEmpty { columnTitles }
            }
            .topBarTint()
        }
        .hardTopScrollEdge()
        .task(id: query) { await search(query) }
    }

    private var controls: some View {
        HStack(spacing: 16) {
            TextField("Text", text: $savedText.value, prompt: Text("Type or paste text"))
                .textFieldStyle(.roundedBorder)
                .noAutoFill()
                .frame(minWidth: 160, maxWidth: 400)
            Stepper(value: $maxMissing, in: 0...20) {
                Text("Missing characters allowed: \(maxMissing.plain)")
            }
            .fixedSize()
            Toggle("Active only", isOn: $activatedOnly)
                .fixedSize()
            Text(summary).foregroundStyle(.secondary).lineLimit(1)
                .frame(minWidth: 96, maxWidth: .infinity, alignment: .trailing)
        }
        .padding([.horizontal, .top], 12)
        .padding(.bottom, 6)
    }

    private var summary: String {
        guard !query.text.isEmpty, results.query != nil else { return "" }
        let matches = results.families.rows
        let count = matches.count == 1 ? String(localized: "1 Family") : String(localized: "\(matches.count.plain) Families")
        if let progress = model.coverageProgress {
            return String(localized: "\(count) · checking characters, \(progress.done.plain) of \(progress.total.plain)…")
        }
        return count
    }

    private var table: some View {
        let model = self.model
        let sample = results.query?.text ?? ""
        let families = query.text.isEmpty ? FamilyRows() : results.families
        let missing = results.missing
        return FamilyRowList(sections: [FamilyRowSection(id: "matches", families: families)], ids: families.ids, selection: $selection) { family in
                HStack(spacing: 12) {
                    HStack(spacing: 6) {
                        Text(family.name).lineLimit(1).truncationMode(.middle)
                        StatusTag(family: family)
                    }
                    .frame(width: 220, alignment: .leading)
                    FontText(
                        text: sample, face: family.regular.face, size: 17,
                        variations: model.variations(for: family)
                    )
                    .foregroundStyle(Color.ink)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(height: 22)
                    Text(Self.characters(missing[family.id] ?? [])).foregroundStyle(.secondary).lineLimit(1)
                        .frame(width: 160, alignment: .leading)
                }
            }
    }

    private var columnTitles: some View {
        let divider = Rectangle().fill(.separator).frame(width: 1, height: 16).frame(width: 12)
        return HStack(spacing: 0) {
            Text("Name").frame(width: 220, alignment: .leading)
            divider
            Text("Preview").frame(maxWidth: .infinity, alignment: .leading)
            divider
            Text("Missing").frame(width: 160, alignment: .leading)
        }
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(.secondary)
        .padding(.horizontal, ListRowBackground.contentInset)
        .frame(height: 28)
        .overlay(alignment: .bottom) { Divider() }
    }

    private static func characters(_ scalars: [UInt32]) -> String {
        scalars.compactMap { Unicode.Scalar($0) }.map { String(Character($0)) }.joined(separator: " ")
    }

    private func search(_ query: Query) async {
        let typing = lastText != nil && lastText != query.text
        lastText = query.text
        guard !query.text.isEmpty else {
            results = Results()
            return
        }
        if typing { try? await Task.sleep(for: .milliseconds(200)) }
        guard !Task.isCancelled else { return }
        let data = model.data
        let library = model.library.families
        let index = model.coverage
        let work = Task.detached(priority: .userInitiated) {
            let families = library.filter { data.lists($0) && (!query.activatedOnly || $0.hasActive) }
            let found = CoverageSearch.families(having: query.text, in: families, maxMissing: query.maxMissing, index: index)
            var result = Results(query: query, families: FamilyRows(found.matches.map(\.family)), unindexed: found.unindexed)
            for match in found.matches where !match.missing.isEmpty {
                result.missing[match.id] = match.missing
            }
            return result
        }
        let result = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
        guard !Task.isCancelled else { return }
        results = result
    }
}

// MARK: - Languages

private nonisolated struct LanguageOrders: Sendable {
    var byName: [Language] = []
    var bySpeakers: [Language] = []

    @concurrent static func sorted(_ languages: [Language]) async -> Self {
        let names = languages.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        return Self(byName: names, bySpeakers: names.sorted { $0.speakers > $1.speakers })
    }
}

private struct LanguagesTab: View {
    let catalog: LanguageCatalog?
    let orders: LanguageOrders
    @Environment(AppModel.self) private var model
    @AppStorage("toolbox.languageSort") private var sortByName = false
    @AppStorage("toolbox.language") private var languageID = ""
    @State private var search = ""
    @State private var didRestoreSelection = false
    @State private var support = LanguageSupport()
    @State private var selection: Set<String> = []
    @State private var languageCache = LanguageListCache()

    private final class LanguageListCache {
        var key: (search: String, sortByName: Bool, count: Int)?
        var languages: [Language] = []
    }

    private nonisolated struct LanguageSupport: Sendable {
        var languageID = ""
        var full = FamilyRows()
        var base = FamilyRows()
        var ids: [String] = []
        var unindexed = 0
    }

    private nonisolated struct Query: Equatable, Sendable {
        var id: String
        var showSystem: Bool
        var showCreativeCloud: Bool
        var fingerprint: Int
        var coverageRevision: Int
    }

    var body: some View {
        HSplitView {
            list.frame(minWidth: 260, idealWidth: 300, maxWidth: 420, maxHeight: .infinity)
            detail.frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
        }
        .onChange(of: catalog != nil, initial: true) {
            guard let catalog else { return }
            if languageID.isEmpty { languageID = catalog.preferredLanguageID }
            didRestoreSelection = true
        }
    }

    // MARK: List

    private var languages: [Language] {
        let query = search.trimmingCharacters(in: .whitespaces)
        let all = sortByName ? orders.byName : orders.bySpeakers
        if let cached = languageCache.key, cached.search == query, cached.sortByName == sortByName, cached.count == all.count {
            return languageCache.languages
        }
        let found = query.isEmpty ? all : all.filter { language in
            language.name.localizedCaseInsensitiveContains(query)
                || (language.autonym?.localizedCaseInsensitiveContains(query) ?? false)
                || language.scripts.contains { $0.localizedCaseInsensitiveContains(query) }
        }
        languageCache.key = (query, sortByName, all.count)
        languageCache.languages = found
        return found
    }

    private var list: some View {
        List(languages, selection: Binding(get: { languageID.isEmpty ? nil : languageID }, set: { languageID = $0 ?? "" })) { language in
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text(language.name)
                    Text(Self.subtitle(language)).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Text(language.speakers, format: .number.notation(.compactName))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
        .topBar {
            HStack(spacing: 8) {
                TextField("Search", text: $search, prompt: Text("Language or script"))
                    .textFieldStyle(.roundedBorder)
                    .noAutoFill()
                Picker("Sort", selection: $sortByName) {
                    Text("Name").tag(true)
                    Text("Speakers").tag(false)
                }
                .labelsHidden()
                .fixedSize()
                .help("Sort by name or by speakers")
            }
            .padding(10)
            .overlay(alignment: .bottom) { Divider() }
            .topBarTint()
        }
        .hardTopScrollEdge()
    }

    private static func subtitle(_ language: Language) -> String {
        var parts: [String] = []
        if let autonym = language.autonym, autonym != language.name { parts.append(autonym) }
        parts.append(language.scripts.joined(separator: ", "))
        return parts.joined(separator: " · ")
    }

    // MARK: Detail

    @ViewBuilder
    private var detail: some View {
        if let language = catalog?.language(languageID) {
            let query = Query(id: language.id, showSystem: model.data.showSystemFonts, showCreativeCloud: model.data.showCreativeCloudFonts,
                              fingerprint: model.library.fingerprint, coverageRevision: model.coverageRevision)
            let ready = support.languageID == language.id
            let shown = support
            FamilyRowList(sections: ready ? [
                FamilyRowSection(id: "full", title: String(localized: "Fully Supported (\(shown.full.rows.count.plain))"), families: shown.full, emptyText: String(localized: "None")),
                FamilyRowSection(id: "base", title: String(localized: "Base Characters Only (\(shown.base.rows.count.plain))"), families: shown.base, emptyText: String(localized: "None")),
            ] : [], ids: ready ? shown.ids : [], selection: $selection) { family in
                HStack(spacing: 12) {
                    HStack(spacing: 6) {
                        Text(family.name).lineLimit(1).truncationMode(.middle)
                        StatusTag(family: family)
                    }
                    .frame(width: 220, alignment: .leading)
                    FontText(text: language.sampleCharacters, face: family.regular.face, size: 17)
                        .foregroundStyle(Color.ink)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .frame(height: 22)
                }
            }
            .topBar {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(language.name).font(.title2.bold())
                        if let autonym = language.autonym, autonym != language.name {
                            Text(autonym).font(.title3).foregroundStyle(.secondary)
                        }
                    }
                    Text(facts(language, shown: shown)).foregroundStyle(.secondary)
                    Text(language.sampleCharacters)
                        .font(.title3)
                        .textSelection(.enabled)
                        .lineLimit(4)
                        .padding(.top, 4)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.top, 14)
                .padding(.bottom, 10)
                .topBarTint()
            }
            .hardTopScrollEdge()
            .task(id: query) { await load(query) }
        } else if !didRestoreSelection {
            Color.clear
        } else {
            EmptyState("No Language Selected", systemImage: "globe",
                       description: Text("Choose a language to see which fonts support it."))
        }
    }

    private func facts(_ language: Language, shown: LanguageSupport) -> String {
        var parts = [String(localized: "\(language.scripts.joined(separator: ", ")) · \(language.speakers.formatted(.number.notation(.compactName))) speakers")]
        if let progress = model.coverageProgress, shown.languageID == language.id, shown.unindexed > 0 {
            parts.append(String(localized: "checking characters, \(progress.done.plain) of \(progress.total.plain)…"))
        }
        return parts.joined(separator: " · ")
    }

    private func load(_ query: Query) async {
        let data = model.data
        let library = model.library.families
        let index = model.coverage
        let id = query.id
        let work = Task.detached(priority: .userInitiated) {
            let found = CoverageSearch.families(supporting: id, in: library.filter { data.lists($0) }, index: index)
            let full = FamilyRows(found.full)
            let base = FamilyRows(found.base)
            return LanguageSupport(languageID: id, full: full, base: base, ids: full.ids + base.ids, unindexed: found.unindexed)
        }
        let result = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
        guard !Task.isCancelled else { return }
        support = result
    }
}
