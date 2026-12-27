import AppKit
import CiceroCore
import SwiftUI

@main
struct CiceroApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    @State private var model: AppModel
    @State private var preview = PreviewSettings()
    @State private var updates: Updates
    @State private var promptWatcher: PromptWatcher

    init() {
        Reachability.stopDownloads()
        // AppKit reads NSAutoFillSystemInsertMenuEnabled only once and keeps the answer, so it must be off here, before any window or menu, or AutoFill is in every text context menu.
        // NSAutoFillHeuristicsEnabled too: without it, a text field can still start macOS's AutoFill helper process, even when its content type is "none".
        UserDefaults.standard.register(defaults: ["NSUseAnimatedFocusRing": false, "NSAutoFillSystemInsertMenuEnabled": false, "NSAutoFillHeuristicsEnabled": false])
        let model = AppModel()
        let updates = Updates()
        let promptWatcher = PromptWatcher(model: model)
        _model = State(initialValue: model)
        _updates = State(initialValue: updates)
        _promptWatcher = State(initialValue: promptWatcher)
        ToolboxWindow.shared.connect(model: model, watcher: promptWatcher)
        AppDelegate.launchModel = model
        AppDelegate.launchUpdates = updates
        NotificationCenter.default.addObserver(forName: NSApplication.didFinishLaunchingNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                model.start()
                LibraryFocus.shared.start()
                model.appSets.start(model)
                model.openDocumentFonts.start(model)
                promptWatcher.start()
                DockIcon.start { promptWatcher.openWindow?(id: WindowID.main) }
                // After the lock's message, SwiftUI doesn't open the Library window at launch by itself.
                if LaunchWait.showedMessage {
                    DispatchQueue.main.async { promptWatcher.openWindow?(id: WindowID.main) }
                }
            }
        }
    }

    var body: some Scene {
        Window("Library", id: WindowID.main) {
            MainWindow()
                .dragWindow()
                .environment(model)
                .environment(preview)
                .environment(updates)
                .frame(minWidth: 960, minHeight: 600)
                .task { await ToolboxWindow.shared.prepare() }
                .onAppear {
                    TextEditingKeys.install()
                    SearchFolding.install()
                    model.start()
                    ApplicationsFolder.checkAtLaunch(model: model)
                    delegate.model = model
                    #if CICERO_MEASURE
                    MeasureRun.startIfAsked(model: model, preview: preview)
                    #endif
                }
                // SwiftUI hands the first of the fonts opened from the Finder here and the others to the delegate.
                .onOpenURL { model.open([$0]) }
        }
        .defaultSize(width: 1440, height: 900)
        .handlesExternalEvents(matching: ["*"])
        .commands { CiceroCommands(model: model, preview: preview, updates: updates, promptWatcher: promptWatcher) }

        Window("Compare", id: WindowID.compare) {
            CompareWindow()
                .environment(model)
                .environment(preview)
        }
        .defaultSize(width: 960, height: 640)
        .restorationBehavior(.disabled)
        .handlesExternalEvents(matching: [])

        Window("What’s New in Cicero", id: WindowID.whatsNew) {
            WhatsNewWindow()
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
        .defaultWindowPlacement { _, _ in WindowPlacement(.center) }
        .restorationBehavior(.disabled)
        .handlesExternalEvents(matching: [])
        .commandsRemoved()

        Settings {
            SettingsWindow()
                .environment(model)
                .environment(preview)
                .environment(updates)
        }
    }
}

struct CiceroCommands: Commands {
    let model: AppModel
    let preview: PreviewSettings
    let updates: Updates
    let promptWatcher: PromptWatcher
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    @FocusedValue(\.compareSize) private var compareSize
    @FocusedValue(\.glyphTileSize) private var glyphTileSize
    @FocusedValue(\.deselectOnPage) private var deselectOnPage
    @FocusedValue(\.focusSearch) private var focusSearch
    @FocusedValue(\.fitColumnsToWindow) private var fitColumnsToWindow
    @FocusedValue(\.previewPane) private var previewPane
    @FocusedValue(\.expandFamilies) private var expandFamilies
    @AppStorage("browser.mode") private var browserMode: BrowserMode = .grid
    @AppStorage(FontList.hiddenColumnsKey) private var hiddenColumns = FontList.defaultHiddenColumns

    private var opensSelection: Bool { LibraryFocus.shared.isKey && model.openFamilyID == nil && (!model.shownSelection.isEmpty || model.selectedStyle != nil) }

    var body: some Commands {
        // The menu bar's commands are made at launch and have these even while no window is open.
        let _ = promptWatcher.connect(openWindow: openWindow)
        let _ = updates.connect { openSettings() }
        // The actions read these, not the focused values of this copy of the menu, because SwiftUI can keep an earlier closure when a menu item's title and disabled state do not change.
        let _ = MenuTargets.shared.keep(focusSearch: focusSearch, fitColumns: fitColumnsToWindow, expandFamilies: expandFamilies, previewPane: previewPane, compareSize: compareSize, glyphTileSize: glyphTileSize, deselectOnPage: deselectOnPage)
        CommandGroup(replacing: .appInfo) {
            Button("About Cicero", systemImage: "info.circle") {
                NSApp.orderFrontStandardAboutPanel(options: [.credits: Self.credits])
            }
            if updates.restartsToUpdate {
                Button("Restart to Update", systemImage: "arrow.down.circle") { updates.restartToUpdate() }
                    .disabled(model.job != nil || updates.switching != nil)
            } else {
                Button("Check for Updates", systemImage: "arrow.triangle.2.circlepath") { updates.checkForUpdates() }
                    .disabled(!updates.isAvailable || !updates.canCheckForUpdates || updates.switching != nil)
            }
        }
        CommandGroup(replacing: .systemServices) {}
        CommandGroup(after: .newItem) {
            Button("Add Fonts", systemImage: "doc.badge.plus") { model.presentAddFontsPanel(intoSelection: LibraryFocus.shared.isKey) }
                .keyboardShortcut(opensSelection ? nil : KeyboardShortcut("o"))
            Button("Add Location", systemImage: "folder.badge.plus") { model.presentAddFolderPanel() }
                .keyboardShortcut("o", modifiers: [.command, .shift])
            Button("Find Fonts in Document", systemImage: "doc.text.magnifyingglass") { model.presentFindFontsPanel() }
            let hasSelection = !model.selectedFamilies.isEmpty || !model.selectedStyleTargets.isEmpty
            Button(hasSelection ? "New Folder from Selection" : "New Folder", systemImage: "folder") {
                model.prompt(String(localized: "New Folder"), confirm: String(localized: "Create")) { name in
                    if case let styles = model.selectedStyleTargets, !styles.isEmpty {
                        model.addSet(named: name, styles: Dictionary(grouping: styles, by: \.family.id).mapValues { $0.map(\.face.face.postScriptName) })
                    } else {
                        model.addSet(named: name, with: model.selectedFamilies)
                    }
                }
            }
            .keyboardShortcut("n", modifiers: [.command, .shift])
            Button("New Smart Folder", systemImage: "gearshape") { model.ask { $0.editingSmartSet = SmartSet(name: "") } }
                .keyboardShortcut("n", modifiers: [.command, .option])
            Button(model.selectedFamilies.isEmpty ? "New App Folder" : "New App Folder from Selection", systemImage: "app.badge.checkmark") {
                model.newApplicationSet(with: model.selectedFamilies)
            }
            Divider()
            Group {
                Button("Import from FontExplorer X", systemImage: "square.and.arrow.down") { model.importFromFontExplorer() }
                Button("Import from Font Book", systemImage: "square.and.arrow.down") { model.importFromFontBook() }
                Button("Import from FontBase", systemImage: "square.and.arrow.down") { model.importFromFontBase() }
            }
            .disabled(model.job != nil || model.isShowingPrompt)
            Divider()
            Button("Export Fonts", systemImage: "square.and.arrow.up") { model.exportSelectionOrList() }
                .keyboardShortcut("e", modifiers: [.command, .shift])
            Divider()
            Button("Back Up Library", systemImage: "externaldrive") { model.ask { $0.showsBackupSheet = true } }
                .disabled(model.job != nil || model.isShowingPrompt)
            Button("Restore Library", systemImage: "clock.arrow.circlepath") {
                Task {
                    guard let contents = await model.chooseBackupToRestore() else { return }
                    model.ask { $0.restorePrompt = contents }
                }
            }
            .disabled(model.job != nil || model.isShowingPrompt)
        }
        CommandGroup(after: .pasteboard) {
            Button("Deselect All", systemImage: "circle.dashed") {
                guard LibraryFocus.shared.isKey else { return }
                if model.openFamilyID == nil { model.deselectAll() } else { MenuTargets.shared.deselectOnPage?() }
            }
                .keyboardShortcut("a", modifiers: [.command, .shift])
                .disabled(!opensSelection && (!LibraryFocus.shared.isKey || model.openFamilyID == nil || deselectOnPage == nil))
            Divider()
            let search = LibraryFocus.shared.isKey && !model.quickLook.isOpen ? focusSearch : nil
            Button("Find", systemImage: "magnifyingglass") {
                if LibraryFocus.shared.isKey, !model.quickLook.isOpen { MenuTargets.shared.focusSearch?() }
            }
                .keyboardShortcut("f")
                .disabled(search == nil)
        }
        SidebarCommands()
        // The menu bar matches ⌘+ to the keyboard's own keys: ⌘= (or ⇧⌘=) on a US keyboard, the + key on a German one.
        CommandGroup(after: .sidebar) {
            Divider()
            Menu("Sort By", systemImage: "arrow.up.arrow.down") { SortMenuItems(model: model) }
            Divider()
            Button("Back", systemImage: "chevron.backward") { model.openFamilyID = nil }
                .keyboardShortcut(.leftArrow, modifiers: .command)
                .disabled(model.openFamilyID == nil)
            Divider()
            // The actions read the size now, not tile: a second fast press comes before the menu is made again, while tile is still the size before the first.
            let tile = model.openFamilyID == nil || !LibraryFocus.shared.isKey || model.quickLook.isOpen ? nil : glyphTileSize?.wrappedValue
            let compare = LibraryFocus.shared.isCompareKey ? compareSize?.wrappedValue : nil
            let _ = (browserMode, hiddenColumns)
            let browser = BrowserZoom.target(model: model).map { (size: preview[keyPath: $0.size], steps: $0.steps) }
            Button("Zoom In", systemImage: "plus.magnifyingglass") {
                let targets = MenuTargets.shared
                if LibraryFocus.shared.isCompareKey, let size = targets.compareSize {
                    size.wrappedValue = CompareWindow.bigger(than: size.wrappedValue)
                } else if LibraryFocus.shared.isKey, !model.quickLook.isOpen, model.openFamilyID != nil, let tile = targets.glyphTileSize, let bigger = GlyphsSection.bigger(than: tile.wrappedValue) {
                    tile.wrappedValue = bigger
                } else if let target = BrowserZoom.target(model: model), let bigger = BrowserZoom.bigger(than: preview[keyPath: target.size], in: target.steps) {
                    preview[keyPath: target.size] = bigger
                }
            }
            .keyboardShortcut("+", modifiers: .command)
            .disabled(compare.map { $0 >= CompareWindow.sizes.upperBound } ?? tile.map { GlyphsSection.bigger(than: $0) == nil }
                      ?? browser.map { BrowserZoom.bigger(than: $0.size, in: $0.steps) == nil } ?? true)
            Button("Zoom Out", systemImage: "minus.magnifyingglass") {
                let targets = MenuTargets.shared
                if LibraryFocus.shared.isCompareKey, let size = targets.compareSize {
                    size.wrappedValue = CompareWindow.smaller(than: size.wrappedValue)
                } else if LibraryFocus.shared.isKey, !model.quickLook.isOpen, model.openFamilyID != nil, let tile = targets.glyphTileSize, let smaller = GlyphsSection.smaller(than: tile.wrappedValue) {
                    tile.wrappedValue = smaller
                } else if let target = BrowserZoom.target(model: model), let smaller = BrowserZoom.smaller(than: preview[keyPath: target.size], in: target.steps) {
                    preview[keyPath: target.size] = smaller
                }
            }
            .keyboardShortcut("-", modifiers: .command)
            .disabled(compare.map { $0 <= CompareWindow.sizes.lowerBound } ?? tile.map { GlyphsSection.smaller(than: $0) == nil }
                      ?? browser.map { BrowserZoom.smaller(than: $0.size, in: $0.steps) == nil } ?? true)
            Divider()
            let expand = LibraryFocus.shared.isKey && !model.quickLook.isOpen ? expandFamilies : nil
            Button("Expand All", systemImage: "chevron.down") {
                if LibraryFocus.shared.isKey, !model.quickLook.isOpen { MenuTargets.shared.expandFamilies?.expand() }
            }
                .keyboardShortcut(.rightArrow, modifiers: [.command, .option])
                .disabled(expand?.canExpand != true)
            Button("Collapse All", systemImage: "chevron.right") {
                if LibraryFocus.shared.isKey, !model.quickLook.isOpen { MenuTargets.shared.expandFamilies?.collapse() }
            }
                .keyboardShortcut(.leftArrow, modifiers: [.command, .option])
                .disabled(expand?.canCollapse != true)
            Divider()
            let fit = LibraryFocus.shared.isKey && !model.quickLook.isOpen ? fitColumnsToWindow : nil
            Button("Fit Columns to Window", systemImage: "arrow.left.and.right.square") {
                if LibraryFocus.shared.isKey, !model.quickLook.isOpen { MenuTargets.shared.fitColumns?() }
            }
            .keyboardShortcut("0", modifiers: .command)
            .disabled(fit == nil)
            let pane = LibraryFocus.shared.isKey && !model.quickLook.isOpen ? previewPane : nil
            Button(pane?.isShown == true ? "Hide Preview Pane" : "Show Preview Pane", systemImage: "rectangle.split.1x2") {
                if LibraryFocus.shared.isKey, !model.quickLook.isOpen { MenuTargets.shared.previewPane?() }
            }
            .keyboardShortcut("p", modifiers: [.command, .shift])
            .disabled(pane == nil)
        }
        CommandMenu("Fonts") {
            // Read the selection inside each action, not from the menu's body, because SwiftUI can keep an earlier closure when a menu item's title and disabled state do not change.
            let selection = LibraryFocus.shared.isKey ? model.selectedFamilies : []
            let styles = LibraryFocus.shared.isKey ? model.selectedStyleTargets : []
            let style = styles.count == 1 ? styles[0] : nil
            let faces = styles.isEmpty ? nil : styles.map(\.face)
            let online = model.hasOnlineOnlyStyles(selection)
            let temporarily = model.data.activatesTemporarily
            let canActivate = faces.map { $0.contains(where: \.canActivate) } ?? (selection.contains(where: \.hasActivatable) || online)
            let canActivateTemporarily = faces.map { $0.contains(where: \.canActivateTemporarily) } ?? (selection.contains(where: \.hasTemporarilyActivatable) || online)
            Button("Activate", systemImage: temporarily ? "clock" : "checkmark.seal") {
                if case let targets = model.selectedStyleTargets, !targets.isEmpty {
                    let title = targets.count == 1 ? "\(targets[0].family.name) \(targets[0].face.face.styleName)" : String(localized: "\(targets.count.plain) Styles")
                    model.activateByDefault(targets.map(\.face), title: title, inShownLocation: !model.shownPlaces.isEmpty)
                } else {
                    model.activateByDefault(model.selectedFamilies)
                }
            }
            .keyboardShortcut(.return, modifiers: .command)
            .disabled(temporarily ? !canActivateTemporarily : !canActivate)
            Button(temporarily ? "Activate Permanently" : "Activate Temporarily", systemImage: temporarily ? "checkmark.seal" : "clock") {
                if case let targets = model.selectedStyleTargets, !targets.isEmpty {
                    let title = targets.count == 1 ? "\(targets[0].family.name) \(targets[0].face.face.styleName)" : String(localized: "\(targets.count.plain) Styles")
                    model.activateOtherWay(targets.map(\.face), title: title, inShownLocation: !model.shownPlaces.isEmpty)
                } else {
                    model.activateOtherWay(model.selectedFamilies)
                }
            }
            .keyboardShortcut(.return, modifiers: [.command, .option])
            .disabled(temporarily ? !canActivate : !canActivateTemporarily)
            Button("Deactivate", systemImage: "xmark.seal") {
                if case let targets = model.selectedStyleTargets, !targets.isEmpty {
                    model.deactivate(targets.map(\.face).filter(\.canDeactivate), inShownLocation: !model.shownPlaces.isEmpty)
                } else {
                    model.deactivate(model.selectedFamilies)
                }
            }
            .keyboardShortcut(DevBuild.deleteKeyShortcut(modifiers: []))
            .disabled(faces.map { !$0.contains(where: \.canDeactivate) } ?? !selection.contains(where: \.hasDeactivatable))
            Divider()
            Button("Open", systemImage: "macwindow") {
                if let style = model.selectedStyleTarget {
                    model.openFamilyID = style.family.id
                    model.pageStyleID = style.face.id
                } else {
                    model.openFamilyID = model.selectedFamilies.first?.id
                }
            }
            .keyboardShortcut(opensSelection ? KeyboardShortcut("o") : KeyboardShortcut(.downArrow))
            .disabled(styles.count > 1 || (style == nil && selection.count != 1) || model.openFamilyID != nil)
            Button(model.isInfoShown ? "Hide Info" : "Show Info", systemImage: "info.circle") { model.toggleInfo() }
                .keyboardShortcut("i", modifiers: .command)
                .disabled(!LibraryFocus.shared.isKey)
            Button(model.quickLook.isOpen ? "Close Quick Look" : "Quick Look", systemImage: "eye") { model.quickLook.toggle() }
                .keyboardShortcut("y", modifiers: .command)
                .disabled(!LibraryFocus.shared.isKey || !model.quickLook.isOpen && (selection.isEmpty && styles.isEmpty || model.openFamilyID != nil))
            let hasFile = faces.map { $0.contains { !$0.isMissingFile } } ?? (online || selection.contains { $0.faces.contains { !$0.isMissingFile } })
            Button("Reveal in Finder", systemImage: "finder") {
                if case let targets = model.selectedStyleTargets, !targets.isEmpty {
                    model.reveal(paths: targets.map(\.face).filter { !$0.isMissingFile }.map(\.face.path))
                } else {
                    model.reveal(model.selectedFamilies)
                }
            }
            .keyboardShortcut("r", modifiers: [.command, .shift])
            .disabled(!hasFile)
            FontMoveCommands(model: model, faces: faces ?? selection.flatMap(\.faces))
            Button(String(localized: "Move to Trash"), systemImage: "trash") {
                if case let targets = model.selectedStyleTargets, !targets.isEmpty {
                    model.requestTrash(styles: targets)
                } else {
                    model.requestTrash(model.selectedFamilies)
                }
            }
            .keyboardShortcut(DevBuild.deleteKeyShortcut(modifiers: .command))
            .disabled(!hasFile)
            Divider()
            Button("Compare", systemImage: "rectangle.split.1x2") {
                if model.selectedStyleTargets.count == 1, let style = model.selectedStyleTarget {
                    model.addStyleToCompare(style.family, style: style.face.id)
                } else if case let targets = model.selectedStyleTargets, !targets.isEmpty {
                    model.compare(styles: targets)
                } else {
                    let selection = model.selectedFamilies
                    if selection.count > 1 {
                        model.compare(selection)
                    } else {
                        _ = model.addToCompare(selection.map(\.id))
                    }
                }
                openWindow(id: WindowID.compare)
            }
            .keyboardShortcut("c", modifiers: [.command, .option])
            .disabled(!LibraryFocus.shared.isKey)
            Button("Show Similar Fonts", systemImage: "sparkle.magnifyingglass") {
                if let style = model.selectedStyleTarget {
                    model.showSimilar(to: style.family, style: style.face)
                } else if let first = model.selectedFamilies.first {
                    model.showSimilar(to: first, style: model.shownStyle(of: first))
                }
            }
            .disabled(styles.count > 1 || style.map { !model.canShowSimilar($0.family, style: $0.face) } ?? (selection.count != 1 || !model.canShowSimilar(selection[0], style: model.shownStyle(of: selection[0]))))
            Button("Character Toolbox", systemImage: "character.textbox") { ToolboxWindow.shared.show() }
                .keyboardShortcut("t", modifiers: [.command, .option])
            Divider()
            Button("Rescan Library", systemImage: "arrow.clockwise") { model.rescan() }
                .keyboardShortcut("r", modifiers: .command)
            Button("Rebuild Library", systemImage: "list.bullet.rectangle") { model.rebuildFontList() }
            Button("Clear Font Caches", systemImage: "eraser") { model.ask { $0.isClearingCaches = true } }
        }
        CommandGroup(after: .windowArrangement) {
            Button("Character Toolbox") { ToolboxWindow.shared.show() }
        }
        CommandGroup(replacing: .help) {
            Button("Cicero Help", systemImage: "questionmark.circle") {
                NSWorkspace.shared.open(URL(string: "https://github.com/opr-inzn/cicero/blob/main/help/README.md")!)
            }
            .keyboardShortcut("?", modifiers: .command)
            Button("What’s New in Cicero", systemImage: "newspaper") {
                if WhatsNew.shared.showLatest() { openWindow(id: WindowID.whatsNew) }
            }
            Button("Version History", systemImage: "doc.text") {
                NSWorkspace.shared.open(URL(string: "https://github.com/opr-inzn/cicero/blob/main/help/version-history.md")!)
            }
            Button("Privacy Policy", systemImage: "hand.raised") { NSWorkspace.shared.open(URL(string: "https://cicero.maximilianinzinger.com/privacy")!) }
            Divider()
            Button("Report an Issue on GitHub", systemImage: "exclamationmark.bubble") { NSWorkspace.shared.open(ProblemReports.issueURL) }
            Button("Report an Issue by Email", systemImage: "envelope") { ProblemReports.reportByEmail() }
        }
    }

    private static var credits: NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        return NSAttributedString(string: "cicero.maximilianinzinger.com", attributes: [
            .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize),
            .foregroundColor: NSColor.secondaryLabelColor,
            .paragraphStyle: paragraph,
            .link: URL(string: "https://cicero.maximilianinzinger.com")!,
        ])
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    @MainActor static var launchModel: AppModel?
    @MainActor static var launchUpdates: Updates?
    var model: AppModel? {
        didSet { flush() }
    }
    private var waiting: [URL] = []
    private var addsFonts = false

    func applicationWillFinishLaunching(_ notification: Notification) {
        // Before SwiftUI opens any window, so macOS 26 builds glass and window chrome in the saved appearance.
        Appearance.applySaved()
        PlainTyping.install()
        ContextMenuServices.disable()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if model == nil { model = Self.launchModel }
        UsageStatistics.sendLaunch()
        ProblemReports.shared.start()
        PreferencesItem.keepNamed()
        WindowList.start()
        model?.warnAboutDamagedFile()
    }

    // A change half made when Cicero quits would leave fonts on or off that its records don't know about.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        ToolboxWindow.shared.saveTab()
        guard let model else { return .terminateNow }
        if let job = model.job {
            NSApp.bringForward()
            model.showToast(job.waitMessage)
            Self.launchUpdates?.quitCanceled()
            return .terminateCancel
        }
        guard model.isWorking else { return .terminateNow }
        Task {
            let finished = await model.finishWork(within: .seconds(30))
            if !finished, let message = model.quitWaitMessage {
                NSApp.bringForward()
                model.showToast(message)
            }
            if !finished { Self.launchUpdates?.quitCanceled() }
            sender.reply(toApplicationShouldTerminate: finished)
        }
        return .terminateLater
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        waiting += urls
        flush()
    }

    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let menu = NSMenu()
        let addFonts = NSMenuItem(title: String(localized: "Add Fonts"), action: #selector(addFonts), keyEquivalent: "")
        addFonts.target = self
        menu.addItem(addFonts)
        return menu
    }

    @objc private func addFonts() {
        NSApp.bringForward()
        addsFonts = true
        flush()
    }

    @objc func paste(_ sender: Any?) {
        if canPaste { model?.pasteFiles() }
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        menuItem.action == #selector(paste(_:)) ? canPaste : true
    }

    private var canPaste: Bool {
        model != nil && NSApp.keyWindow != nil && NSApp.keyWindow === TextEditingKeys.mainWindow && !AppModel.pastedFiles.isEmpty
    }

    private func flush() {
        guard let model else { return }
        if !waiting.isEmpty {
            model.open(waiting)
            waiting = []
        }
        if addsFonts {
            addsFonts = false
            // Not while the main window is still appearing: the panel runs a loop of its own.
            DispatchQueue.main.async { model.presentAddFontsPanel(intoSelection: false) }
        }
    }
}

@MainActor
enum BrowserZoom {
    static let listSteps: [Double] = [12, 14, 17, 20, 24, 28, 32, 40, 48, 56, 64, 72, 84, 96]
    static let gridSteps: [Double] = [24, 28, 32, 40, 48, 56, 64, 72, 84, 96, 120, 144, 168, 200]

    static func target(model: AppModel) -> (size: ReferenceWritableKeyPath<PreviewSettings, Double>, steps: [Double])? {
        guard LibraryFocus.shared.isKey, !model.quickLook.isOpen, model.openFamilyID == nil, model.selection != .problems else { return nil }
        let defaults = UserDefaults.standard
        switch defaults.string(forKey: "browser.mode").flatMap(BrowserMode.init) ?? .grid {
        case .grid:
            return (\.size, gridSteps)
        case .list:
            let hidden = defaults.string(forKey: FontList.hiddenColumnsKey) ?? FontList.defaultHiddenColumns
            return hidden.split(separator: ",").contains("preview") ? nil : (\.listSize, listSteps)
        }
    }

    static func bigger(than size: Double, in steps: [Double]) -> Double? { steps.first { $0 > size + 0.5 } }
    static func smaller(than size: Double, in steps: [Double]) -> Double? { steps.last { $0 < size - 0.5 } }
}

@MainActor
final class MenuTargets {
    static let shared = MenuTargets()
    private(set) var focusSearch: FocusSearchAction?
    private(set) var fitColumns: FitColumnsAction?
    private(set) var expandFamilies: ExpandFamiliesAction?
    private(set) var previewPane: PreviewPaneAction?
    private(set) var compareSize: Binding<Double>?
    private(set) var glyphTileSize: Binding<Double>?
    private(set) var deselectOnPage: DeselectAction?

    func keep(focusSearch: FocusSearchAction?, fitColumns: FitColumnsAction?, expandFamilies: ExpandFamiliesAction?, previewPane: PreviewPaneAction?, compareSize: Binding<Double>?, glyphTileSize: Binding<Double>?, deselectOnPage: DeselectAction?) {
        self.focusSearch = focusSearch
        self.fitColumns = fitColumns
        self.expandFamilies = expandFamilies
        self.previewPane = previewPane
        self.compareSize = compareSize
        self.glyphTileSize = glyphTileSize
        self.deselectOnPage = deselectOnPage
    }
}

@Observable
final class LibraryFocus {
    static let shared = LibraryFocus()
    private(set) var isKey = false
    private(set) var isCompareKey = false
    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    func start() {
        guard observers.isEmpty else { return }
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
                DispatchQueue.main.async { LibraryFocus.shared.update() }
            })
        }
        update()
    }

    private func update() {
        let isKey = NSApp.keyWindow.map { $0 === TextEditingKeys.mainWindow } ?? false
        if isKey != self.isKey { self.isKey = isKey }
        let isCompareKey = NSApp.keyWindow?.identifier?.rawValue == WindowID.compare
        if isCompareKey != self.isCompareKey { self.isCompareKey = isCompareKey }
    }
}

enum PreferencesItem {
    static let title = String(localized: "Preferences")
    private static var observers: [NSObjectProtocol] = []
    private static var mainMenu: NSKeyValueObservation?

    static func keepNamed() {
        guard observers.isEmpty else { return }
        // SwiftUI names the item Settings… again whenever it updates a menu, and gives that title to whatever holds ⌘, (a command group of Cicero's own too).
        for name in [NSMenu.didChangeItemNotification, NSMenu.didAddItemNotification, NSMenu.didBeginTrackingNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { _ in
                MainActor.assumeIsolated { update() }
            })
        }
        // A main menu SwiftUI makes anew is put in place whole, without telling about its items.
        mainMenu = NSApp.observe(\.mainMenu) { _, _ in
            MainActor.assumeIsolated { update() }
        }
        update()
    }

    private static var appMenu: NSMenu? { NSApp.mainMenu?.items.first?.submenu }

    private static func update() {
        var sawSeparator = false
        for item in appMenu?.items ?? [] {
            if item.keyEquivalent == ",", item.keyEquivalentModifierMask == .command, item.title != title {
                item.title = title
            }
            // Replacing .systemServices with an empty group leaves two separators next to each other in the app menu.
            if item.isSeparatorItem {
                if sawSeparator, !item.isHidden { item.isHidden = true }
                if !item.isHidden { sawSeparator = true }
            } else if !item.isHidden {
                sawSeparator = false
            }
        }
    }
}

enum ContextMenuServices {
    private static var observers: [NSObjectProtocol] = []

    static func disable() {
        guard observers.isEmpty else { return }
        // On adding an item, with queue: nil: AppKit adds Services while it opens a menu, before didBeginTrackingNotification arrives.
        observers.append(NotificationCenter.default.addObserver(forName: NSMenu.didAddItemNotification, object: nil, queue: nil) { note in
            guard Thread.isMainThread, let menu = note.object as? NSMenu else { return }
            if menu.allowsContextMenuPlugIns { menu.allowsContextMenuPlugIns = false }
        })
    }
}

enum WindowList {
    private static var observers: [NSObjectProtocol] = []

    static func start() {
        guard observers.isEmpty else { return }
        let changes = [NSWindow.didBecomeKeyNotification, NSWindow.didBecomeMainNotification, NSWindow.didChangeOcclusionStateNotification]
        for name in changes {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { update() }
            })
        }
        update()
    }

    private static func update() {
        for window in NSApp.windows where window.isVisible || window.isMiniaturized {
            guard let title = title(of: window) else { continue }
            if NSApp.windowsMenu?.items.contains(where: { $0.target === window }) ?? false {
                NSApp.changeWindowsItem(window, title: title, filename: false)
            } else {
                NSApp.addWindowsItem(window, title: title, filename: false)
            }
        }
    }

    private static func title(of window: NSWindow) -> String? {
        guard window.styleMask.contains(.titled), !(window is NSPanel), window.sheetParent == nil else { return nil }
        switch window.identifier?.rawValue {
        case WindowID.main: return String(localized: "Library")
        case WindowID.compare: return String(localized: "Compare")
        case WindowID.toolbox: return String(localized: "Character Toolbox")
        case let id? where id.contains("Settings"): return PreferencesItem.title
        default: return window.title.isEmpty ? nil : window.title
        }
    }
}

enum DevBuild {
    static func deleteKeyShortcut(modifiers: EventModifiers) -> KeyboardShortcut? {
        #if CICERO_DEV
        // A dev build runs on the developer's real library, where one stray Delete deactivates or trashes every selected font.
        nil
        #else
        KeyboardShortcut(.delete, modifiers: modifiers)
        #endif
    }
}
