import CiceroCore
import SwiftUI

private func listedStyles(_ styles: [String]) -> String {
    let shown = styles.count > 6 ? Array(styles.prefix(5)) + [String(localized: "\((styles.count - 5).plain) more")] : styles
    return shown.listed()
}

struct MainWindow: View {
    @Environment(AppModel.self) private var model
    @Environment(Updates.self) private var updates
    @State private var promptText = ""
    @FocusState private var isSearchFocused: Bool
    @State private var startFocus = StartFocus()
    @State private var autoHide = SidebarAutoHide()

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            SidebarView()
                .navigationSplitViewColumnWidth(min: SidebarWidth.minimum, ideal: SidebarWidth.ideal, max: SidebarWidth.maximum)
                .background { SidebarItemReader() }
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: {
                    SidebarRoom.shared.sidebar = $0
                    if !SidebarRoom.shared.isCollapsed, $0.maxX >= SidebarWidth.minimum { autoHide.sidebarEdge = $0.maxX }
                }
        } detail: {
            DetailColumn()
                .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minX } action: { SidebarRoom.shared.detailStart = $0 }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { fitSidebar(width: $0) }
        // From the window too: SwiftUI measures late in a fast resize, and not at all when the window is back at the width it had measured last.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResizeNotification)) {
            if let window = $0.object as? NSWindow, window === TextEditingKeys.mainWindow { fitSidebar(width: window.frame.width) }
        }
        .onChange(of: model.isInfoPresented) { fitSidebar(width: autoHide.windowWidth) }
        .onChange(of: SidebarRoom.shared.isCollapsed) { if SidebarRoom.shared.changedByHand { growWindow(sidebarCollapsed: $1) } }
        .searchable(text: searchText, tokens: searchTokens, placement: .toolbar, prompt: "Search", token: tokenLabel)
        .searchSuggestions { SearchSuggestions() }
        .searchFocused($isSearchFocused)
        .onSubmit(of: .search) {
            if !model.isAddingSearchToken { isSearchFocused = false }
        }
        .environment(\.startFocus, startFocus)
        .environment(\.isSearchFocused, isSearchFocused)
        .focusedSceneValue(\.focusSearch, FocusSearchAction(id: ObjectIdentifier(startFocus)) { isSearchFocused = true })
        .toolbarGlassFollowsAppearance()
        .modifier(InfoPanelOverlay())
        .background { QuickLookHost() }
        .background { WindowReader { TextEditingKeys.mainWindow = $0 } }
        .onAppear {
            model.releaseFocus = { [startFocus] in startFocus.release(onlyText: $0) }
            TextEditingKeys.clearSearchRules = { [model] in
                guard !model.searchRules.isEmpty, model.openFamilyID == nil else { return false }
                model.searchRules = []
                return true
            }
            TextEditingKeys.endSearch = { [model] in
                model.clearSearch()
                DispatchQueue.main.async { TextEditingKeys.mainWindow?.makeFirstResponder(nil) }
            }
        }
        .sheet(item: Binding(get: { model.documentFonts == nil ? model.installPrompt : nil }, set: { model.installPrompt = $0 })) {
            InstallSheet(prompt: $0)
        }
        .confirmsManyActivations(when: model.documentFonts == nil)
        .sheet(item: $model.documentFonts) { DocumentFontsSheet(report: $0) }
        .sheet(item: $model.importing) { ImportSheet(prompt: $0).id($0.id) }
        .sheet(item: $model.duplicatePrompt) { DuplicatesSheet(prompt: $0) }
        .modifier(ReplaceAlerts())
        .modifier(LocationSwitchAlert())
        .fontCacheSheet(isPresented: $model.isClearingCaches, showsToasts: true)
        .sheet(item: $model.editingSmartSet) { SmartSetEditor(original: $0) }
        .sheet(item: $model.editingCharacterSet) { CharacterSetEditor(original: $0) }
        .confirmsCoverageSetDeletion($model.deletingCharacterSets)
        .sheet(item: $model.newTagRequest) { NewTagSheet(request: $0) }
        .sheet(isPresented: Binding(get: { model.editingApps != nil }, set: { if !$0 { model.editingApps = nil } })) {
            if let id = model.editingApps { AppSetEditor(id: id) }
        }
        .sheet(isPresented: $model.showsBackupSheet) { BackupSheet() }
        .sheet(item: $model.restorePrompt) { RestoreSheet(contents: $0) }
        .alert(
            "Deactivate Other Styles Too?",
            isPresented: Binding(get: { model.copySwitchPrompt != nil }, set: { if !$0 { model.copySwitchPrompt = nil } }),
            presenting: model.copySwitchPrompt
        ) { request in
            Button("Use Copies from \(request.source)") { model.confirmCopySwitch(request) }
            Button("Cancel", role: .cancel) {}
        } message: { request in
            let styles = request.plan.alsoTurnsOff
            let named = listedStyles(styles)
            if styles.count == 1 {
                Text("The file being deactivated also contains \(named). It will be deactivated too.")
            } else {
                Text("The file being deactivated also contains \(named). They will be deactivated too.")
            }
        }
        .alert(
            model.trashPlan.map { String(localized: "Move \($0.title) to the Trash?") } ?? "",
            isPresented: Binding(get: { model.trashPlan != nil }, set: { if !$0 { model.trashPlan = nil } }),
            presenting: model.trashPlan
        ) { plan in
            Button("Move to Trash", role: .destructive) { model.moveToTrash(plan) }
            Button("Cancel", role: .cancel) {}
        } message: { plan in
            Text(Self.trashMessage(plan, library: model.library, shared: model.trashSharedRoot, syncing: model.syncOn))
        }
        .alert("Classify Your Fonts Automatically?", isPresented: Binding(get: { model.showsGuessingQuestion }, set: { _ in })) {
            // Side by side only with short titles: a longer one, like Don't Classify, makes the alert stack the buttons.
            Button("Classify") { model.answerGuessing(true) }
                .keyboardShortcut(.defaultAction)
            Button("Not Now", role: .cancel) { model.answerGuessing(false) }
        } message: {
            Text(ClassificationGuesser.readsNames
                 ? "Many fonts don’t say whether they’re serif, sans serif, script or ornamental. Cicero tries to tell from the shapes of their letters and, with Apple Intelligence, from their names, on this Mac. Otherwise they stay Unclassified until you choose a classification. You can change this in Preferences → General."
                 : "Many fonts don’t say whether they’re serif, sans serif, script or ornamental. Cicero tries to tell from the shapes of their letters, on this Mac. Otherwise they stay Unclassified until you choose a classification. You can change this in Preferences → General.")
        }
        .alert(
            model.textPrompt?.title ?? "",
            isPresented: Binding(get: { model.textPrompt != nil }, set: { if !$0 { model.textPrompt = nil } }),
            presenting: model.textPrompt
        ) { prompt in
            TextField("Name", text: $promptText)
                .noAutoFill()
            Button(prompt.confirmTitle) { prompt.action(promptText) }
            Button("Cancel", role: .cancel) {}
        }
        .onChange(of: model.textPrompt?.id) { promptText = model.textPrompt?.initialText ?? "" }
        .overlay(alignment: .bottom) { ToastOverlay() }
        .overlay(alignment: .bottomLeading) {
            // In-window card rather than NSPopover so hovering doesn't steal focus or reset the button's pointer cursor.
            ZStack {
                if updates.showsReadyNotes, let version = updates.offeredVersion {
                    UpdateNotesCard(version: version, notes: updates.offeredNotes, downloaded: updates.offeredIsDownloaded,
                                    busy: model.job != nil)
                        .onPointer { updates.hoverReadyNotes(card: $0) }
                        .environment(\.openURL, OpenURLAction { _ in
                            updates.hideReadyNotes()
                            return .systemAction
                        })
                        .padding(.leading, 24)
                        .padding(.bottom, 56)
                        .transition(.opacity)
                }
            }
            .animation(.easeOut(duration: 0.15), value: updates.showsReadyNotes)
            .onChange(of: updates.offeredVersion) {
                if updates.offeredVersion == nil { updates.hideReadyNotes() }
            }
        }
    }

    private var searchText: Binding<String> {
        Binding {
            model.searchText
        } set: { text in
            // The search field empties itself as it takes a suggestion in as a token.
            guard text != model.searchText, !(text.isEmpty && model.isOpeningSuggestion) else { return }
            model.searchText = text
        }
    }

    private var searchTokens: Binding<[SearchItem]> {
        Binding {
            []
        } set: { items in
            switch items.last {
            case .family(let id, let name)?: model.openSuggestedFamily(id: id, name: name)
            case .place(let item, let isExcluded, let title)?: model.addSuggestedPlace(item, isExcluded: isExcluded, title: title)
            case nil: break
            }
        }
    }

    private func tokenLabel(_ item: SearchItem) -> Text {
        Text(item.title)
    }

    static func trashMessage(_ plan: TrashPlan, library: Library, shared: String? = nil, syncing: Bool = true) -> String {
        let count = plan.paths.count.plain, special = plan.drives?.changesTrash == true
        var parts = [special
            ? plan.paths.count == 1
                ? String(localized: "1 font file will be deactivated in every app.")
                : plan.includesCopies
                    ? String(localized: "\(count) font files, including copies in other folders, will be deactivated in every app.")
                    : String(localized: "\(count) font files will be deactivated in every app.")
            : plan.paths.count == 1
            ? String(localized: "1 font file will be moved to the Trash and deactivated in every app.")
            : plan.includesCopies
                ? String(localized: "\(count) font files, including copies in other folders, will be moved to the Trash and deactivated in every app.")
                : String(localized: "\(count) font files will be moved to the Trash and deactivated in every app.")]
        if let shared, syncing || plan.paths.contains(where: { $0.hasPrefix(shared + "/") }) {
            let everywhere = plan.paths.count { $0.hasPrefix(shared + "/") }
            let local = plan.paths.count - everywhere
            parts = []
            if !syncing, special {
                parts.append(everywhere == 1 ? String(localized: "1 font file will be removed from Cicero’s Library.") : String(localized: "\(everywhere.plain) font files will be removed from Cicero’s Library."))
            } else if !syncing {
                parts.append(everywhere == 1 ? String(localized: "1 font file moves to the Trash from Cicero’s Library.") : String(localized: "\(everywhere.plain) font files move to the Trash from Cicero’s Library."))
            } else if everywhere > 0 {
                parts.append(everywhere == 1 ? String(localized: "1 font file will be removed from Cicero’s Library on all your Macs.") : String(localized: "\(everywhere.plain) font files will be removed from Cicero’s Library on all your Macs."))
            }
            if local > 0, special {
                parts.append(local == 1 ? String(localized: "1 font file will be removed on this Mac.") : String(localized: "\(local.plain) font files will be removed on this Mac."))
            } else if local > 0 {
                parts.append(local == 1 ? String(localized: "1 font file moves to the Trash on this Mac.") : String(localized: "\(local.plain) font files move to the Trash on this Mac."))
            }
            if plan.includesCopies { parts.append(String(localized: "This includes copies in other folders.")) }
            let removed = plan.sharedRemovals(in: library, root: shared)
            if !syncing {
                if everywhere > 0 { parts.append(String(localized: "Sync is off on this Mac, but removing files from this folder affects every Mac that uses it.")) }
            } else if removed.isEmpty {
                parts.append(everywhere == 0 ? String(localized: "Tags, notes, ratings and places in folders stay on your other Macs.") : String(localized: "You’ll keep the tags, notes, ratings and places in folders."))
            } else if local == 0 && removed.count == 1 && plan.otherFamilies.isEmpty {
                parts.append(String(localized: "The family’s tags, notes, ratings and places in folders go with it."))
            } else {
                parts.append(String(localized: "Tags, notes, ratings and places in folders go with \(FontNames.trashList(removed.sorted()))."))
            }
        }
        if !plan.otherFamilies.isEmpty {
            let names = FontNames.trashList(plan.otherFamilies)
            let oneFile = plan.paths.count == 1, oneFamily = plan.otherFamilies.count == 1
            let others = switch (plan.spareCopiesOf != nil, oneFile, oneFamily) {
            case (true, true, true): String(localized: "The file also contains \(names), which keeps its other copies.")
            case (true, true, false): String(localized: "The file also contains \(names), which keep their other copies.")
            case (true, false, true): String(localized: "Some files also contain \(names), which keeps its other copies.")
            case (true, false, false): String(localized: "Some files also contain \(names), which keep their other copies.")
            case (false, true, _): String(localized: "The file also contains \(names), which will be removed too.")
            case (false, false, _): String(localized: "Some files also contain \(names), which will be removed too.")
            }
            parts.append(others)
        }
        if plan.leavesOnlyAdobeFonts { parts.append(String(localized: "Only the copy from Adobe Fonts will be left. Creative Cloud can remove it at any time.")) }
        if plan.protectedCount > 0 { parts.append(String(localized: "Files that come with macOS or an app stay where they are.")) }
        if let drives = plan.drives, drives.changesTrash {
            parts += drives.notes(for: plan.paths.count)
        } else {
            parts.append(plan.paths.count == 1 ? String(localized: "You can put it back from the Trash.") : String(localized: "You can put them back from the Trash."))
        }
        return parts.joined(separator: " ")
    }
}

extension TrashDrives {
    func notes(for total: Int) -> [String] {
        let none = none.count, unknown = unknown.count, silent = silent.count, others = total - none - unknown - silent
        var parts: [String] = []
        if Set(self.none.values).count > 1 {
            parts.append(String(localized: "\(none.plain) files are on drives that have no Trash. They will be deleted from the drives for everyone who uses them, and copies go to this Mac’s Trash."))
        } else if none > 0 {
            let text = switch (none == total, none == 1) {
            case (true, true): String(localized: "This drive has no Trash. The file will be deleted from the drive for everyone who uses it, and a copy goes to this Mac’s Trash.")
            case (true, false): String(localized: "This drive has no Trash. The files will be deleted from the drive for everyone who uses it, and copies go to this Mac’s Trash.")
            case (false, true): String(localized: "1 file is on a drive that has no Trash. It will be deleted from the drive for everyone who uses it, and a copy goes to this Mac’s Trash.")
            case (false, false): String(localized: "\(none.plain) files are on a drive that has no Trash. They will be deleted from the drive for everyone who uses it, and copies go to this Mac’s Trash.")
            }
            parts.append(text)
        }
        if unknown > 0 {
            parts.append(unknown == 1
                ? String(localized: "1 file is on a network drive. If the drive has no Trash, the file will be deleted from it for everyone who uses it, and a copy goes to this Mac’s Trash.")
                : String(localized: "\(unknown.plain) files are on network drives. If a drive has no Trash, its files will be deleted from it for everyone who uses it, and copies go to this Mac’s Trash."))
        }
        if silent > 0 {
            parts.append(silent == 1 ? String(localized: "1 file is on a network drive that didn’t answer in time. If the drive has no Trash, the file stays where it is.")
                : String(localized: "\(silent.plain) files are on network drives that didn’t answer in time. If a drive has no Trash, its files stay where they are."))
        }
        if others > 0 {
            parts.append(others == 1 ? String(localized: "The other file moves to the Trash. You can put it back from there.")
                : String(localized: "The other \(others.plain) files move to the Trash. You can put them back from there."))
        }
        return parts
    }
}

struct FocusSearchAction: Equatable {
    let id: ObjectIdentifier
    private let run: () -> Void

    init(id: ObjectIdentifier, run: @escaping () -> Void) {
        self.id = id
        self.run = run
    }

    func callAsFunction() { run() }

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
}

extension FocusedValues {
    @Entry var focusSearch: FocusSearchAction?
}

@Observable
final class StartFocus {
    var isPending = true
    @ObservationIgnored var owner: UUID?
    @ObservationIgnored var ownerIsEmpty = false
    @ObservationIgnored var shown: Set<UUID> = []

    // Before the focused view is torn down, or AppKit hands the cursor to the toolbar's search field.
    func release(onlyText: Bool = false) {
        guard let window = TextEditingKeys.mainWindow, let view = window.firstResponder as? NSView else { return }
        if onlyText, !(view is NSText) || TextEditingKeys.isInRulesPanel(view) { return }
        if (view as? NSText)?.delegate is NSSearchField { return }
        // Not a rename in the sidebar: ending it can change the selection, in the middle of a change of it.
        guard !sequence(first: view, next: \.superview).contains(where: { $0 is NSOutlineView }), window.makeFirstResponder(nil) else { return }
        isPending = true
    }
}

extension EnvironmentValues {
    @Entry var startFocus: StartFocus?
    @Entry var isSearchFocused = false
    @Entry var ignoresStartFocus = false
}

struct TakesStartFocus: ViewModifier {
    let focused: FocusState<Bool>.Binding
    var isEmptyState = false
    @Environment(\.startFocus) private var startFocus
    @Environment(\.isSearchFocused) private var isSearchFocused
    @Environment(\.isCovered) private var isCovered
    @Environment(\.ignoresStartFocus) private var ignoresStartFocus
    @State private var id = UUID()
    @State private var restoresWhenKey = false

    func body(content: Content) -> some View {
        content
            .onChange(of: LibraryFocus.shared.isKey, initial: true) { _, isKey in
                take()
                handOff()
                if isKey, restoresWhenKey {
                    restoresWhenKey = false
                    restore(afterPage: true)
                }
            }
            .onChange(of: startFocus?.isPending) { take() }
            .onChange(of: ignoresStartFocus) { _, ignored in
                if ignored {
                    startFocus?.shown.remove(id)
                } else {
                    startFocus?.shown.insert(id)
                    take()
                    handOff()
                    restore()
                }
            }
            .onChange(of: isSearchFocused) { _, isFocused in
                take(onlyIfNothingFocused: true)
                if !isFocused { restore() }
            }
            .onChange(of: isCovered) { _, covered in
                restoresWhenKey = false
                guard !covered else { return }
                if LibraryFocus.shared.isKey { restore(afterPage: true) } else { restoresWhenKey = true }
            }
            .onChange(of: focused.wrappedValue) { _, isFocused in
                if isFocused {
                    startFocus?.isPending = false
                    startFocus?.owner = id
                    startFocus?.ownerIsEmpty = isEmptyState
                } else {
                    DispatchQueue.main.async {
                        if startFocus?.owner == id {
                            startFocus?.owner = nil
                            startFocus?.ownerIsEmpty = false
                        }
                    }
                }
            }
            .onAppear {
                guard !ignoresStartFocus else { return }
                startFocus?.shown.insert(id)
                if focused.wrappedValue {
                    startFocus?.owner = id
                    startFocus?.ownerIsEmpty = isEmptyState
                }
                take()
                handOff()
                restore()
            }
            // SwiftUI makes the browser twice as the window opens and removes the first, which hands the cursor to the sidebar.
            .onDisappear {
                guard let startFocus else { return }
                startFocus.shown.remove(id)
                guard startFocus.owner == id else { return }
                startFocus.owner = nil
                startFocus.ownerIsEmpty = false
                if !isEmptyState { startFocus.isPending = true }
            }
    }

    private func claim(_ startFocus: StartFocus?) {
        startFocus?.isPending = false
        startFocus?.owner = id
        startFocus?.ownerIsEmpty = isEmptyState
        focused.wrappedValue = true
    }

    private func take(onlyIfNothingFocused: Bool = false) {
        guard LibraryFocus.shared.isKey, !isSearchFocused, !isCovered, !ignoresStartFocus, let startFocus, startFocus.isPending else { return }
        // A turn later: as the window becomes key, the sidebar's outline takes the cursor.
        DispatchQueue.main.async {
            guard startFocus.isPending, startFocus.shown.contains(id) else { return }
            let window = TextEditingKeys.mainWindow, responder = window?.firstResponder
            if responder is NSText {
                startFocus.isPending = false
                return
            }
            guard !onlyIfNothingFocused || responder === window else { return }
            claim(startFocus)
        }
    }

    private func handOff() {
        guard canHandOff, let fromOwner = startFocus?.owner else { return }
        // A newly mounted or newly focusable view can ignore a focus write in the same commit.
        DispatchQueue.main.async {
            guard LibraryFocus.shared.isKey, !isSearchFocused, !isCovered, !ignoresStartFocus,
                  let startFocus, startFocus.shown.contains(id),
                  startFocus.owner == nil || startFocus.owner == fromOwner,
                  let window = TextEditingKeys.mainWindow, window.isKeyWindow else { return }
            let responder = window.firstResponder
            guard !(responder is NSText), !(responder is NSOutlineView) else { return }
            claim(startFocus)
        }
    }

    private var canHandOff: Bool {
        guard LibraryFocus.shared.isKey, !isSearchFocused, !isCovered, !ignoresStartFocus,
              let startFocus, startFocus.shown.contains(id),
              let owner = startFocus.owner, owner != id, startFocus.ownerIsEmpty != isEmptyState,
              let window = TextEditingKeys.mainWindow, window.isKeyWindow else { return false }
        let responder = window.firstResponder
        return !(responder is NSText) && !(responder is NSOutlineView)
    }

    private func restore(afterPage: Bool = false) {
        guard LibraryFocus.shared.isKey, !isSearchFocused, !isCovered, !ignoresStartFocus else { return }
        DispatchQueue.main.async {
            guard startFocus?.shown.contains(id) == true else { return }
            let window = TextEditingKeys.mainWindow, responder = window?.firstResponder
            guard window?.isKeyWindow == true, !(responder is NSText) else { return }
            // SwiftUI leaves the window's hosting view first responder when the focused font page goes away.
            guard responder === window || afterPage && responder === window?.contentView else { return }
            claim(startFocus)
        }
    }
}

private struct LocationSwitchAlert: ViewModifier {
    @Environment(AppModel.self) private var model

    func body(content: Content) -> some View {
        content
            .alert(
                model.locationSwitchPrompt.map(Self.title) ?? "",
                isPresented: Binding(get: { model.locationSwitchPrompt != nil }, set: { if !$0 { model.locationSwitchPrompt = nil } }),
                presenting: model.locationSwitchPrompt
            ) { request in
                Button("Activate") { model.confirmLocationSwitch(request) }
                    .keyboardShortcut(.defaultAction)
                Button("Cancel", role: .cancel) {}
            } message: { request in
                Text(message(request))
            }
    }

    private static func title(_ request: LocationSwitchRequest) -> String {
        let one = Set(request.plan.switches.compactMap { $0.others.isEmpty ? nil : $0.target?.face.familyName }).count <= 1
        return one ? String(localized: "Activate Copy in \(request.source) Instead?") : String(localized: "Activate Copies in \(request.source) Instead?")
    }

    private func message(_ request: LocationSwitchRequest) -> String {
        let swapping = request.plan.switches.compactMap { $0.others.isEmpty ? nil : $0.target }
        let families = model.familyNames(of: swapping)
        let otherCopies = request.plan.others.map(FaceCopy.init)
        let others = model.activeCopyPlaces(otherCopies)
        let oneOther = Set(otherCopies.map(model.activeCopyPlace)).count <= 1 && request.plan.switches.allSatisfy { $0.others.count <= 1 }
        let source = request.source
        let first = switch (families.count == 1 ? families.first : nil, oneOther) {
        case (let family?, true): String(localized: "Activating the copy of \(family) in \(source) will deactivate the active copy \(others).")
        case (let family?, false): String(localized: "Activating the copy of \(family) in \(source) will deactivate the active copies \(others).")
        case (nil, _): String(localized: "Activating the copies of \(families.listed()) in \(source) will deactivate the active copies \(others).")
        }
        var parts = [first]
        if !request.plan.alsoTurnsOff.isEmpty {
            let styles = request.plan.alsoTurnsOff
            let shown = listedStyles(styles)
            let shared = request.plan.others.filter { request.plan.sharedFiles.contains($0.face.path) }
            let files = Set(shared.map(\.face.path)).count
            let places = model.activeCopyPlaces(shared.map(FaceCopy.init))
            let shares = switch (files <= 1, styles.count == 1) {
            case (true, true): String(localized: "The file \(places) also contains \(shown). It will be deactivated too.")
            case (true, false): String(localized: "The file \(places) also contains \(shown). They will be deactivated too.")
            case (false, true): String(localized: "The files \(places) also contain \(shown). It will be deactivated too.")
            case (false, false): String(localized: "The files \(places) also contain \(shown). They will be deactivated too.")
            }
            parts.append(shares)
        }
        if !request.plan.locked.isEmpty {
            let locked = model.familyNames(of: request.plan.locked.map(\.face))
            let places = model.activeCopyPlaces(request.plan.locked.flatMap(\.copies))
            parts.append(locked.count == 1
                ? String(localized: "\(locked[0]) is active \(places) and will not change.")
                : String(localized: "\(locked.listed()) are active \(places) and will not change."))
        }
        return parts.joined(separator: " ")
    }
}

private struct ReplaceAlerts: ViewModifier {
    @Environment(AppModel.self) private var model

    func body(content: Content) -> some View {
        content
            .alert(
                "Couldn’t replace all the fonts",
                isPresented: Binding(get: { model.replacementFailure != nil }, set: { if !$0 { model.replacementFailure = nil } }),
                presenting: model.replacementFailure
            ) { _ in
                Button("OK") {}
            } message: { detail in
                Text(detail)
            }
            .alert(
                model.replacePrompt.map(replaceTitle) ?? "",
                isPresented: Binding(get: { model.replacePrompt != nil }, set: { if !$0 { model.replacePrompt = nil } }),
                presenting: model.replacePrompt
            ) { prompt in
                Button("Replace") { model.replaceEverywhere(prompt) }
                    .keyboardShortcut(.defaultAction)
                Button("Choose for Each") { model.ask(next: true) { $0.duplicatePrompt = prompt } }
                Button("Cancel", role: .cancel) {}
            } message: { prompt in
                Text(replaceMessage(prompt))
            }
            .alert(
                model.openAppsReplacePrompt.map(Self.openAppsTitle) ?? "",
                isPresented: Binding(get: { model.openAppsReplacePrompt != nil }, set: { if !$0 { model.openAppsReplacePrompt = nil } }),
                presenting: model.openAppsReplacePrompt
            ) { prompt in
                Button("Replace") { prompt.replace(model) }
                    .keyboardShortcut(.defaultAction)
                Button("Cancel", role: .cancel) {}
            } message: { prompt in
                Text(Self.openAppsMessage(prompt))
            }
    }

    static func openAppsTitle(_ prompt: OpenAppsReplacePrompt) -> String {
        prompt.apps.count == 1
            ? String(localized: "Replace Fonts While \(prompt.apps.listed()) Is Open?")
            : String(localized: "Replace Fonts While \(prompt.apps.listed()) Are Open?")
    }

    static func openAppsMessage(_ prompt: OpenAppsReplacePrompt) -> String {
        prompt.apps.count == 1
            ? String(localized: "\(prompt.apps[0]) will keep using the old version until it restarts, and open documents may show the wrong characters. Quit it first, or restart it afterward.")
            : String(localized: "\(prompt.apps.listed()) will keep using the old version until they restart, and open documents may show the wrong characters. Quit them first, or restart them afterward.")
    }

    private func replaceTitle(_ prompt: DuplicatePrompt) -> String {
        let warned = prompt.duplicates.filter { model.warnsBeforeReplacing($0, in: prompt) }
        guard warned.count == 1 else {
            return warned.allSatisfy(\.replacesSeveralCopies) ? String(localized: "Replace Fonts in More Than One Place?") : String(localized: "Replace These Fonts?")
        }
        let one = warned[0]
        return one.replacesSeveralCopies ? String(localized: "Replace \(one.family) in \(one.replacements.count.plain) Places?")
            : String(localized: "Replace \(one.family) \(model.replacedPlaces(one))?")
    }

    private func replaceMessage(_ prompt: DuplicatePrompt) -> String {
        let several = prompt.duplicates.filter { model.warnsBeforeReplacing($0, in: prompt) }
        var lines = several.prefix(3).map { String(localized: "\($0.family) is \(model.replacedPlaces($0)).") }
        if several.count > 3 { lines.append(String(localized: "And \((several.count - 3).plain) more.")) }
        if several.contains(where: model.replacesSharedFile) {
            lines.append(String(localized: "Replacing files in Cicero’s Library affects every Mac using this folder."))
        }
        let replaced = prompt.replaced(Dictionary(prompt.duplicates.map { ($0.id, $0.choice(for: .replace) ?? $0.suggestion) }, uniquingKeysWith: { first, _ in first }))
        let drives = prompt.drives.limited(to: replaced)
        if drives.changesTrash {
            lines += drives.notes(for: replaced.count)
            if Set(prompt.duplicates.flatMap(\.replacements).filter { replaced.contains($0.old) }.map(\.added)).count > 1 {
                lines.append(String(localized: "The added files take their place."))
            } else if replaced.count == 1 {
                lines.append(String(localized: "The added file takes its place."))
            }
            return lines.joined(separator: " ")
        }
        let goes = several.reduce(0) { $0 + $1.replacements.count } == 1
            ? String(localized: "The file goes to the Trash, and the added one takes its place.")
            : String(localized: "Each of these files goes to the Trash, and the added one takes its place.")
        return (lines + [goes]).joined(separator: " ")
    }
}

private struct SidebarAutoHide {
    static let narrowestPage: CGFloat = 800
    static let gap: CGFloat = 8
    var sidebarEdge = SidebarWidth.ideal
    var windowWidth: CGFloat = 0
    var fits: Bool?
    var hidSidebar = false
    var grownFrom: NSRect?
    var grownTo: NSRect?
}

private struct ToastOverlay: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        // Animated in here only: on the window, everything that changed with a toast would slide into place too.
        ZStack {
            if let toast = model.toast {
                HStack(spacing: 12) {
                    Text(toast)
                    if let undo = model.toastUndo {
                        Button("Undo") { model.undoToast(undo) }
                            .id(ObjectIdentifier(undo))
                            .buttonStyle(.plain)
                            .fontWeight(.semibold)
                            .foregroundStyle(.tint)
                    }
                }
                .font(.callout)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .glass(in: .capsule)
                .padding(.bottom, model.fileDownloads.isEmpty && model.currentFileStage == nil ? 24 : 64)
                .animation(nil, value: toast)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        // Only as a toast comes or goes: while one animated into the next, a redraw of the window could wait for the animation to end.
        .animation(.snappy, value: model.toast != nil)
        .frame(maxWidth: .infinity)
        .padding(.trailing, model.isInfoShown ? InfoPanelOverlay.room(shown: 1, scale: 1) : 0)
        .animation(InfoPanelOverlay.slide, value: model.isInfoShown)
        .padding(.leading, SidebarRoom.shared.detailStart ?? 0)
    }
}

private extension MainWindow {
    func fitSidebar(width measured: CGFloat) {
        let width = TextEditingKeys.mainWindow?.contentView?.bounds.width ?? measured
        autoHide.windowWidth = width
        let fits = sidebarFits(width: width)
        guard width > 0, fits != autoHide.fits else { return }
        autoHide.fits = fits
        guard fits ? autoHide.hidSidebar : !SidebarRoom.shared.isCollapsed else { return }
        DispatchQueue.main.async {
            let room = SidebarRoom.shared
            if autoHide.fits == false, !room.isCollapsed {
                room.setCollapsed(true)
                autoHide.hidSidebar = true
                autoHide.grownFrom = nil
                autoHide.grownTo = nil
            } else if autoHide.fits == true, autoHide.hidSidebar {
                room.setCollapsed(false)
                autoHide.hidSidebar = false
            }
        }
    }

    func sidebarFits(width: CGFloat) -> Bool {
        let info = model.isInfoPresented ? InfoPanelOverlay.room(shown: 1, scale: 1) : 0
        return width - autoHide.sidebarEdge - SidebarAutoHide.gap - info >= SidebarAutoHide.narrowestPage
    }

    func growWindow(sidebarCollapsed collapsed: Bool) {
        autoHide.hidSidebar = false
        guard let window = TextEditingKeys.mainWindow, !window.styleMask.contains(.fullScreen) else { return }
        if collapsed {
            if let from = autoHide.grownFrom, window.frame == autoHide.grownTo { window.animator().setFrame(from, display: true) }
            autoHide.grownFrom = nil
            autoHide.grownTo = nil
            return
        }
        guard let screen = window.screen?.visibleFrame, let width = window.contentView?.bounds.width, !sidebarFits(width: width) else { return }
        var frame = window.frame
        frame.size.width = min(frame.width + autoHide.sidebarEdge, screen.width)
        frame.origin.x = max(screen.minX, min(frame.minX, screen.maxX - frame.width))
        guard frame != window.frame else { return }
        autoHide.grownFrom = window.frame
        autoHide.grownTo = frame
        window.animator().setFrame(frame, display: true)
    }
}

private struct DetailColumn: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let isPageOpen = model.openFamilyID != nil
        ZStack {
            BrowserView()
                .modifier(DetailPage(isCovered: isPageOpen))
                .opacity(isPageOpen ? 0 : 1)
                .allowsHitTesting(!isPageOpen)
                .disabled(isPageOpen)
            if let familyID = model.openFamilyID {
                FontPage(familyID: familyID)
                    .id(familyID)
                    .modifier(DetailPage())
            }
        }
        .transaction(value: model.openFamilyID) { transaction in
            transaction.animation = nil
            transaction.disablesAnimations = true
        }
        .modifier(DetailTitle())
        // Here rather than in BrowserView, so switching its view doesn't make the toolbar again.
        .toolbar { DetailToolbar(isPageOpen: isPageOpen) }
    }
}

private struct DetailTitle: ViewModifier {
    @Environment(AppModel.self) private var model

    func body(content: Content) -> some View {
        content
            .navigationTitle(title)
            .navigationSubtitle(subtitle)
    }

    private var title: String {
        if model.openFamilyID != nil { return model.openFamily?.name ?? "" }
        if model.selection == .problems { return String(localized: "Conflicts") }
        return model.selectionTitle
    }

    private var subtitle: String {
        if model.openFamilyID != nil { return "" }
        if model.selection == .problems { return ProblemsView.subtitle(for: model.problems, extra: model.versionConflictCount) }
        return BrowserView.subtitle(for: model)
    }
}

private struct DetailToolbar: ToolbarContent {
    let isPageOpen: Bool

    var body: some ToolbarContent {
        if isPageOpen {
            ToolbarItem(placement: .navigation) { BackButton() }
        } else {
            BrowserToolbar()
        }
        ToolbarItem { InfoButton() }
        ToolbarGap()
    }
}

private struct BackButton: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Button("Back", systemImage: "chevron.backward") { model.openFamilyID = nil }
            .help("Back")
    }
}

private struct DetailPage: ViewModifier {
    var isCovered = false

    func body(content: Content) -> some View {
        content
            .modifier(CoveredSize(isCovered: isCovered))
            .safeAreaInset(edge: .bottom, spacing: 0) { DownloadBar() }
            .environment(\.isCovered, isCovered)
            .modifier(InfoPanelInset(isCovered: isCovered))
            .modifier(FileDrop(isCovered: isCovered))
    }
}

private struct CoveredSize: ViewModifier {
    let isCovered: Bool
    @State private var size: CGSize?

    func body(content: Content) -> some View {
        content
            .frame(width: isCovered ? size?.width : nil, height: isCovered ? size?.height : nil, alignment: .topLeading)
            .onGeometryChange(for: CGSize.self) { $0.size } action: { [isCovered] in if !isCovered { size = $0 } }
            // Not clipped: the browser scrolls under the toolbar's glass, and while it's covered nothing of it shows.
            .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .topLeading)
    }
}

extension EnvironmentValues {
    @Entry var isCovered = false
}

var fileDropFrame: some View {
    RoundedRectangle(cornerRadius: 12)
        .strokeBorder(Color.accentColor, lineWidth: 3)
        .padding(4)
        .allowsHitTesting(false)
}

private struct FileDrop: ViewModifier {
    var isCovered: Bool
    @Environment(AppModel.self) private var model
    @AppStorage(PreviewPaneSettings.isShownKey) private var showsPreviewPane = false
    @State private var isTargeted = false
    @State private var frame: CGRect = .zero

    func body(content: Content) -> some View {
        let zone = PaneDropZone.shared
        let takesPaneDrops = model.openFamilyID == nil && zone.rect != nil
        content
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame = $0 }
            .overlay {
                if !isCovered {
                    FontDropTarget(isOver: { zone.isOver = $0 }, files: .init(isOver: { isTargeted = $0 }) { urls in
                        isTargeted = false
                        // A glyph dragged off a font page and let go over it again: macOS 15 doesn't say the drag is Cicero's own, so its file is left out.
                        let urls = urls.filter { !GlyphVectors.isDragFile($0) }
                        guard !urls.isEmpty else { return }
                        model.open(urls, into: model.targetForAddedFiles)
                    }, accepts: { point, _ in
                        takesPaneDrops && zone.rect?.contains(CGPoint(x: frame.minX + point.x, y: frame.minY + point.y)) == true
                    }) { drags in
                        zone.isOver = false
                        if model.select(drags) { showsPreviewPane = true }
                    }
                }
            }
            .onPasteCommand(of: [.fileURL]) { _ in model.pasteFiles() }
            .overlay {
                if isTargeted, !isCovered {
                    fileDropFrame
                }
            }
    }
}


extension DownloadProgress {
    @ViewBuilder var bar: some View {
        if totalBytes > 0 {
            ProgressView(value: Double(bytes), total: Double(totalBytes))
        } else {
            ProgressView(value: Double(files), total: Double(max(totalFiles, 1)))
        }
    }
}

private struct DownloadBar: View {
    @Environment(AppModel.self) private var model

    @State private var showFileStage = false
    @State private var fileStageChanges = 0

    var body: some View {
        let downloads = model.fileDownloads.filter { $0.key != model.quietDownload }.values
        VStack(spacing: 0) {
            if let stage = model.currentFileStage, showFileStage {
                VStack(spacing: 0) {
                    Divider()
                    HStack(spacing: 10) {
                        switch stage {
                        case .preparing: Text("Preparing fonts…")
                        case .copying(let done, let total) where total > 1: Text("Copying \(done.plain) of \(total.plain) files…")
                        case .copying: Text("Copying fonts…")
                        case .removing(let done, let total) where total > 1: Text("Removing \(done.plain) of \(total.plain) copies…")
                        case .removing: Text("Removing copies…")
                        case .activating: Text("Activating fonts…")
                        case .replacing: Text("Replacing fonts…")
                        case .finishing: Text("Finishing…")
                        case .trashing: Text("Moving fonts to the Trash…")
                        case .puttingBack: Text("Putting fonts back…")
                        }
                        Spacer()
                        switch stage {
                        case .copying(let done, let total) where total > 1, .removing(let done, let total) where total > 1:
                            ProgressView(value: Double(done), total: Double(total)).frame(width: 120)
                        default: ProgressView().controlSize(.small)
                        }
                        switch stage {
                        case .preparing, .copying:
                            if let copy = model.locationCopy { Button("Cancel") { copy.cancel() }.controlSize(.small) }
                        default: EmptyView()
                        }
                    }
                    .font(.callout)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                }
                .background(.bar)
            }
        }
        .onChange(of: model.currentFileStage != nil, initial: true) { _, working in
            fileStageChanges += 1
            showFileStage = false
            guard working else { return }
            let change = fileStageChanges
            // Not Task.sleep, which wakes on a worker thread: a silent network drive can block all of them, and the line with Cancel would never show.
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(350)) {
                if fileStageChanges == change { showFileStage = true }
            }
        }
        if !downloads.isEmpty {
            let done = downloads.reduce(0) { $0 + $1.files }, total = downloads.reduce(0) { $0 + $1.totalFiles }
            let bytes = downloads.reduce(0) { $0 + $1.bytes }, totalBytes = downloads.reduce(0) { $0 + $1.totalBytes }
            VStack(spacing: 0) {
                Divider()
                HStack(spacing: 10) {
                    Image(systemName: "icloud.and.arrow.down")
                        .foregroundStyle(.secondary)
                    Text(total == 1 ? "Downloading 1 file…" : "Downloading \(done.plain) of \(total.plain) files…")
                    Spacer()
                    Group {
                        DownloadProgress(files: done, totalFiles: total, bytes: bytes, totalBytes: totalBytes).bar
                    }
                    .frame(width: 120)
                    Button("Stop") { model.stopFileDownloads() }
                        .controlSize(.small)
                }
                .font(.callout)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
            }
            .background(.bar)
        }
    }
}
