import AppKit
import CiceroCore
import SwiftUI

struct BrowserView: View {
    @Environment(AppModel.self) private var model
    @AppStorage("browser.mode") private var mode: BrowserMode = .grid
    @AppStorage(PreviewPaneSettings.isShownKey) private var showsPreviewPane = false
    @AppStorage(PreviewPaneSettings.heightKey) private var previewPaneHeight = PreviewPaneSettings.defaultHeight
    @FocusState private var emptyFocused: Bool
    @State private var gridRoom = FontGrid.GridRoom(width: 0, infoShown: 0)
    @State private var gridHeight: CGFloat = 0
    @State private var listWidth: CGFloat = 900
    @State private var listHeight: CGFloat = 0
    @State private var browserHeight: CGFloat = 0
    @State private var paneDrag = PaneDrag()

    var body: some View {
        if model.selection == .problems {
            ProblemsView()
        } else {
            browser
        }
    }

    private var browser: some View {
        let families = model.visibleFamilies
        let isEmpty = families.isEmpty && model.hasScanned
        let paneHeight = (isEmpty ? paneDrag.height : nil) ?? PreviewPaneSettings.shownHeight(previewPaneHeight, total: browserHeight)
        let paneRoom = mode == .list && showsPreviewPane
            ? paneHeight + PreviewPaneSettings.dividerHeight + 4
            : 0
        // Kept mounted under EmptyBrowser in a ZStack so an empty list, or a mode change while empty, never tears down the focused view and hands the cursor to search.
        return ZStack {
            Group {
                switch mode {
                case .list: FontList(visibleWidth: $listWidth, visibleHeight: $listHeight)
                case .grid: FontGrid(families: model.sortedFamilies, gridRoom: $gridRoom, visibleHeight: $gridHeight)
                }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { browserHeight = $0 }
            .environment(paneDrag)
            .allowsHitTesting(!isEmpty || paneRoom > 0)
            .environment(\.ignoresStartFocus, isEmpty)
            .zIndex(isEmpty ? 0 : 1)
            if isEmpty || emptyFocused {
                // Focusable on the canvas instead of EmptyBrowser so switching empty-state branches never tears down the focused view and hands the cursor to search.
                Color.canvas
                    .focusable()
                    .focused($emptyFocused)
                    .focusEffectDisabled()
                    .modifier(TakesStartFocus(focused: $emptyFocused, isEmptyState: true))
                    .environment(\.ignoresStartFocus, !isEmpty)
                    .allowsHitTesting(isEmpty)
                    .padding(.bottom, paneRoom)
                    .zIndex(isEmpty ? 1 : 0)
            }
            if isEmpty {
                EmptyBrowser()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.bottom, paneRoom)
                    .zIndex(2)
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) { onlineOnlyBar(families) }
        .topBar {
            VStack(spacing: 0) {
                if let id = model.similarFamilyID {
                    SimilarBar(familyID: id)
                } else if let list = model.externalSimilar {
                    ListBar(symbol: "sparkle.magnifyingglass", message: String(localized: "Families most similar to \(list.name), closest first.")) {
                        model.endExternalSimilar()
                    }
                } else if let list = model.documentList {
                    ListBar(symbol: "doc.text.magnifyingglass", message: String(localized: "Fonts used in “\(list.name)” that are in your library.")) {
                        model.endDocumentList()
                    }
                } else if model.selectedItems == [.temporary] {
                    TemporaryBar()
                }
                RulesPanelBar()
            }
        }
        .overlay(alignment: .bottomTrailing) { ScanCapsule() }
        .background { PagePreloader() }
        .background { SampleWidthsAhead() }
    }

    @ViewBuilder
    private func onlineOnlyBar(_ families: [Family]) -> some View {
        switch model.selection {
        case .folder(let id)? where !families.isEmpty && model.onlineOnlyCount(inFolder: id) > 0:
            OnlineOnlyBar(folderID: id, relativePath: nil)
        case .subfolder(let id, let rel)? where !families.isEmpty && model.onlineOnlyCount(inSubfolder: rel, of: id) > 0:
            OnlineOnlyBar(folderID: id, relativePath: rel)
        case .all? where model.onlineOnlyCount(inFolder: WatchedFolder.fontLibraryID) > 0:
            OnlineOnlyBar(folderID: WatchedFolder.fontLibraryID, relativePath: nil, locationName: model.folderName(WatchedFolder.fontLibraryID))
        case .set(let id)? where !families.isEmpty:
            MembersOnlineOnlyBar(paths: model.onlineOnlyPaths(ofSet: id))
        case .tag(let name)? where !families.isEmpty:
            MembersOnlineOnlyBar(paths: model.onlineOnlyPaths(ofTag: name))
        default:
            EmptyView()
        }
    }

    static func subtitle(for model: AppModel) -> String {
        if !model.hasScanned && model.shownLibrary.families.isEmpty { return String(localized: "Reading fonts…") }
        let families = model.visibleFamilies
        let count = families.count == 1 ? String(localized: "1 Family") : String(localized: "\(families.count.plain) Families")
        if let progress = model.coverageProgress, model.listDependsOnCoverage {
            return String(localized: "\(count) · checking characters, \(progress.done.plain) of \(progress.total.plain)…")
        }
        if families.isEmpty { return count }
        let counts = model.visibleCounts
        var parts = [count, String(localized: "\(counts.active.plain) active")]
        let apps = counts.appOnly
        if !apps.isEmpty {
            let place = Set(apps).count == 1 ? FaceState.appDescription(apps[0]) : String(localized: "specific apps only")
            parts.append(String(localized: "\(apps.count.plain) in \(place)"))
        }
        return parts.joined(separator: " · ")
    }

}

private struct RulesPanelBar: View {
    @Environment(AppModel.self) private var model
    @Environment(\.isSearchFocused) private var isSearchFocused
    @FocusState private var focusedRule: RuleFocus?
    @State private var isRulesOpen = false

    private var shouldShowRules: Bool {
        isSearchFocused || focusedRule != nil || model.hasSearch
    }

    var body: some View {
        VStack(spacing: 0) {
            if shouldShowRules || isRulesOpen {
                RulesPanel(focusedRule: $focusedRule)
            }
        }
        .onChange(of: shouldShowRules || isRulesOpen, initial: true) { model.isRulesPanelShown = $1 }
        .onDisappear { model.isRulesPanelShown = false }
        .onChange(of: shouldShowRules, initial: true) { _, shown in
            if shown {
                isRulesOpen = true
            } else {
                // Wait a tick before hiding: clicking a rule's text field resigns search before the rule's focus state updates.
                DispatchQueue.main.async {
                    if !shouldShowRules { isRulesOpen = false }
                }
            }
        }
    }
}

private struct PagePreloader: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Color.clear
            .onChange(of: model.selectedIDs, initial: true) {
                guard model.selectedIDs.count == 1, let id = model.selectedIDs.first, let family = model.family(id) else { return }
                let face = model.previewStyle(of: family).face.face
                model.pageContents.prepare(face)
                model.pageFeatures.prepare(face)
            }
    }
}

private struct SampleWidthsAhead: View {
    @Environment(AppModel.self) private var model
    @Environment(PreviewSettings.self) private var preview
    @AppStorage("browser.mode") private var mode: BrowserMode = .grid

    var body: some View {
        let inputs = FontGrid.sampleInputs(model: model, preview: preview)
        Color.clear
            .task(id: mode == .grid ? nil : inputs, priority: .utility) {
                guard mode != .grid, SampleWidths.shared.ratio(for: inputs) == nil else { return }
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled else { return }
                let text = FontGrid.sampleText(preview)
                let samples = await FontGrid.samples(model: model, text: text, priority: .utility)
                guard !Task.isCancelled else { return }
                _ = await SampleWidths.shared.measure(inputs, text: text, samples: samples, scriptSamples: model.scriptSamples)
            }
    }
}

struct BrowserToolbar: ToolbarContent {
    var body: some ToolbarContent {
        ToolbarCapsule { BrowserModePicker() }
        ToolbarCapsule(spaced: true) { SortButton() }
        ToolbarCapsule(spaced: true) { PreviewOptionsButton() }
        ToolbarGap()
    }
}

private struct BrowserModePicker: View {
    @AppStorage("browser.mode") private var mode: BrowserMode = .grid
    @Environment(\.startFocus) private var startFocus

    var body: some View {
        let selection = Binding {
            mode
        } set: { next in
            if next != mode, let startFocus, startFocus.owner != nil, !startFocus.ownerIsEmpty { startFocus.release() }
            mode = next
        }
        ToolbarPicker(String(localized: "View"), values: BrowserMode.allCases, selection: selection, title: \.title, symbol: \.icon,
                      help: String(localized: "Show as a list or a grid"))
    }
}

private struct ScanCapsule: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let progress = model.scanProgress {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(text(for: progress)).font(.callout)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .glass(in: .capsule)
            .padding(16)
        }
    }

    private func text(for progress: ScanProgress) -> String {
        switch progress {
        case .finding: String(localized: "Finding fonts…")
        case .identifying(let done, let total): String(localized: "Identifying fonts, \(done.plain) of \(total.plain)…")
        case .updating(let done, let total): String(localized: "Updating font details, \(done.plain) of \(total.plain)…")
        }
    }
}

private struct OnlineOnlyBar: View {
    @Environment(AppModel.self) private var model
    let folderID: UUID
    let relativePath: String?
    var locationName: String?

    var body: some View {
        let scope = DownloadScope(folder: folderID, relativePath: relativePath)
        let paths = model.onlineOnlyFiles(in: scope)
        let progress = model.downloadProgress(in: scope)
        let shared = folderID == WatchedFolder.fontLibraryID && model.syncOn
        let pending = model.transferIndicator == .syncing && !model.unreadFonts.isDisjoint(with: paths)
        if !shared || (progress == nil && !pending) {
            OnlineOnlyBanner(paths: paths, service: model.cloudService(holding: paths), locationName: locationName,
                             progress: progress.map { String(localized: "Downloading \($0.done.plain) of \($0.total.plain)…") }) {
                model.downloadOnlineOnlyFonts(in: scope)
            }
        }
    }
}

struct MembersOnlineOnlyBar: View {
    @Environment(AppModel.self) private var model
    let paths: [String]

    var body: some View {
        if !paths.isEmpty {
            OnlineOnlyBanner(paths: paths, service: model.cloudService(holding: paths), progress: model.isDownloading(any: paths) ? String(localized: "Downloading…") : nil) {
                model.downloadUnlisted(paths)
            }
        }
    }
}

private struct OnlineOnlyBanner: View {
    let paths: [String]
    let service: ActivationEngine.CloudService?
    var locationName: String?
    let progress: String?
    let download: () -> Void

    var body: some View {
        let count = paths.count
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "icloud.and.arrow.down")
                    .foregroundStyle(.secondary)
                if let progress {
                    Text(progress)
                    Spacer()
                } else {
                    Text(message)
                    Spacer()
                    Button("Download", action: download)
                        .controlSize(.small)
                        .help(count == 1
                            ? "Download it from the cloud service so it’s listed. To keep it on this Mac, make the folder available offline in the Finder."
                            : "Download them from the cloud service so they’re listed. To keep them on this Mac, make the folder available offline in the Finder.")
                }
            }
            .font(.callout)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            Divider()
        }
        .background(.bar)
    }

    private var message: String {
        if paths.count == 1 {
            let file = (paths[0] as NSString).lastPathComponent
            return switch service {
            case .iCloudDrive: String(localized: "“\(file)” is in iCloud Drive, not on this Mac.")
            case .dropbox: String(localized: "“\(file)” is in Dropbox, not on this Mac.")
            case .googleDrive: String(localized: "“\(file)” is in Google Drive, not on this Mac.")
            case .other, nil: String(localized: "“\(file)” is in a cloud service, not on this Mac.")
            }
        }
        if let name = locationName {
            return switch service {
            case .iCloudDrive: String(localized: "\(paths.count.plain) fonts in \(name) aren’t downloaded from iCloud Drive yet.")
            case .dropbox: String(localized: "\(paths.count.plain) fonts in \(name) aren’t downloaded from Dropbox yet.")
            case .googleDrive: String(localized: "\(paths.count.plain) fonts in \(name) aren’t downloaded from Google Drive yet.")
            case .other, nil: String(localized: "\(paths.count.plain) fonts in \(name) aren’t downloaded from the cloud yet.")
            }
        }
        return switch service {
        case .iCloudDrive: String(localized: "\(paths.count.plain) fonts aren’t downloaded from iCloud Drive yet.")
        case .dropbox: String(localized: "\(paths.count.plain) fonts aren’t downloaded from Dropbox yet.")
        case .googleDrive: String(localized: "\(paths.count.plain) fonts aren’t downloaded from Google Drive yet.")
        case .other, nil: String(localized: "\(paths.count.plain) fonts aren’t downloaded from the cloud yet.")
        }
    }
}

private struct SimilarBar: View {
    @Environment(AppModel.self) private var model
    let familyID: String

    var body: some View {
        ListBar(symbol: "sparkle.magnifyingglass", message: message, isWorking: model.measurementProgress != nil) {
            model.endSimilar()
        }
    }

    private var message: String {
        let name = model.similarName ?? familyID
        if let family = model.family(familyID), model.canShowSimilar(family, style: model.similarStyle) {
            return String(localized: "Families most similar to \(name), closest first.")
        }
        if let progress = model.measurementProgress {
            return String(localized: "Measuring letters, \(progress.done.plain) of \(progress.total.plain)…")
        }
        return String(localized: "Cicero can’t compare \(name) with other fonts because it doesn’t have the Latin letters Cicero measures.")
    }
}

private struct RulesPanel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.startFocus) private var startFocus
    var focusedRule: FocusState<RuleFocus?>.Binding
    @State private var draftID = UUID()

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                header
                RuleList(rules: displayedRules, minimum: model.searchRules.isEmpty ? 1 : 0, focusedRule: focusedRule)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .controlSize(.small)
            .font(.callout)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            Divider()
        }
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .background {
            Color.clear
                .background(.bar)
                .contentShape(Rectangle())
                .onTapGesture {
                    focusedRule.wrappedValue = nil
                    TextEditingKeys.mainWindow?.makeFirstResponder(nil)
                }
        }
        .overlay { RulesPanelViewReader(isShown: model.openFamilyID == nil).allowsHitTesting(false) }
        .onAppear {
            TextEditingKeys.unfocusRuleField = {
                guard focusedRule.wrappedValue?.control == 2 else { return false }
                focusedRule.wrappedValue = nil
                TextEditingKeys.mainWindow?.makeFirstResponder(nil)
                return true
            }
        }
        .onDisappear {
            TextEditingKeys.unfocusRuleField = nil
            TextEditingKeys.rulesPanelView = nil
        }
    }

    private var displayedRules: Binding<[SmartRule]> {
        Binding {
            model.searchRules.isEmpty ? [SmartRule(id: draftID, field: .kind)] : model.searchRules
        } set: { new in
            if model.searchRules.isEmpty {
                if new.count > 1 || (new.count == 1 && (new[0].field != .kind || new[0].comparison != .is || !new[0].value.isEmpty)) {
                    model.searchRules = new
                }
            } else {
                model.searchRules = new
                if new.isEmpty { draftID = UUID() }
            }
        }
    }

    private var selectionTitle: Text {
        let titles = model.selectedItems.count > 1 ? model.orderedSelectionRows.map(\.title) : [model.selectionTitle]
        let names = titles.map { Text($0).fontWeight(.semibold) }
        guard let last = names.last, names.count > 1 else { return names.first ?? Text("") }
        let first = names.dropLast().dropFirst().reduce(names[0]) { Text("\($0), \($1)") }
        return Text("\(first) or \(last)")
    }

    private var header: some View {
        @Bindable var model = model
        let found = model.rulesToSave
        return HStack(spacing: 8) {
            if model.similarFamilyID == nil, model.externalSimilar == nil, model.documentList == nil {
                Text("In:").foregroundStyle(.secondary)
                selectionTitle
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            if model.searchRules.count > 1 {
                RulePopUp(label: String(localized: "Match"), selection: $model.searchMatchAll, items: [.option(true, title: String(localized: "All")), .option(false, title: String(localized: "Any"))])
                    .padding(.leading, 8)
                Text("of these rules").foregroundStyle(.secondary)
            }
            Spacer()
            Button("Save as Smart Folder") {
                guard let found else { return }
                let smartSet = SmartSet(name: model.searchSmartSetName, matchAll: found.matchAll, rules: found.rules)
                model.smartSetFromSearch = smartSet.id
                model.ask { $0.editingSmartSet = smartSet }
            }
            .disabled(found == nil)
            .help(found == nil ? (model.searchRules.isEmpty ? "Add a rule first" : "Smart Folders have no rule for some of these filters") : "Keep these rules as a Smart Folder")
            Button("Clear") {
                // Before the rules go, or AppKit hands the cursor from a focused rule's field to the toolbar's search field.
                TextEditingKeys.mainWindow?.makeFirstResponder(nil)
                model.clearSearch()
                startFocus?.isPending = true
            }
            .buttonStyle(.plain)
            .foregroundStyle(.tint)
            .help("Remove all rules and the search")
        }
    }
}

private struct RulesPanelViewReader: NSViewRepresentable {
    let isShown: Bool

    func makeNSView(context: Context) -> PassThroughView {
        let view = PassThroughView()
        TextEditingKeys.rulesPanelView = isShown ? view : nil
        return view
    }

    func updateNSView(_ view: PassThroughView, context: Context) {
        if isShown {
            TextEditingKeys.rulesPanelView = view
        } else if TextEditingKeys.rulesPanelView === view {
            TextEditingKeys.rulesPanelView = nil
        }
    }

    final class PassThroughView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

private struct TemporaryBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Picker("Temporary", selection: $model.temporaryView) {
                    Text("Active").tag(TemporaryView.active)
                    Text(String(localized: "temporary.previous", defaultValue: "Previous")).tag(TemporaryView.previous)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                Spacer()
                if model.temporaryView == .previous, !model.lastSessionFaces.isEmpty {
                    Button("Activate Last Session") { model.activateLastSession() }
                        .help("Turn on the fonts that were on when Cicero last quit")
                }
            }
            .controlSize(.small)
            .font(.callout)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            Divider()
        }
        .background(.bar)
    }
}

private struct ListBar: View {
    let symbol: String
    let message: String
    var isWorking = false
    let done: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: symbol)
                    .foregroundStyle(.secondary)
                Text(message)
                    .lineLimit(1)
                Spacer()
                if isWorking {
                    ProgressView().controlSize(.small)
                }
                Button("Done", action: done)
                    .buttonStyle(.plain)
                    .foregroundStyle(.tint)
                    .help("Return to the selected sidebar view")
            }
            .font(.callout)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            Divider()
        }
        .background(.bar)
    }
}

private struct FolderOutOfReach: View {
    @Environment(AppModel.self) private var model
    let folderID: UUID

    var body: some View {
        let folder = model.folder(folderID)
        let name = folder?.localizedDisplayName ?? String(localized: "This location")
        switch model.availability(ofFolder: folderID) {
        case .noAccess:
            EmptyState("Cicero Can’t Read “\(name)”", systemImage: "lock",
                       description: Text("macOS hasn’t granted Cicero access to this folder. Allow access in System Settings → Privacy & Security → Files & Folders, then try again.")) {
                Button("Open Privacy & Security") { model.openFilesAndFoldersSettings() }
                Button("Try Again") { model.rescan() }
            }
        case .disconnected(let volume):
            EmptyState("“\(volume)” Isn’t Connected", systemImage: "externaldrive.badge.questionmark",
                       description: Text("The fonts in “\(name)” will reappear as soon as you connect it. Their folders and tags will stay as they are.")) {
                Button("Try Again") { model.rescan() }
            }
        case .notFound:
            EmptyState("Can’t Find “\(name)”", systemImage: "questionmark.folder",
                       description: Text("Nothing is at \(((folder?.path ?? "") as NSString).abbreviatingWithTildeInPath) now. If it’s on a disk or a server, connect it. If it moved, remove it from the library and add it again.")) {
                Button("Try Again") { model.rescan() }
                Button("Remove Location from Library") { model.removeFolders([folderID]) }
            }
        case nil:
            FolderOnlineOnly(scope: DownloadScope(folder: folderID))
        }
    }
}

private struct FolderOnlineOnly: View {
    @Environment(AppModel.self) private var model
    let scope: DownloadScope

    var body: some View {
        let count = model.onlineOnlyFiles(in: scope).count
        EmptyState("Online Only", systemImage: "icloud.and.arrow.down",
                   description: Text(count == 1
                       ? "The font file here is online only: the cloud service keeps it off this Mac. Download it to see it. To keep it on this Mac, make the folder available offline in the Finder."
                       : "The \(count.plain) font files here are online only: the cloud service keeps them off this Mac. Download them to see them. To keep them on this Mac, make the folder available offline in the Finder.")) {
            if let progress = model.downloadProgress(in: scope) {
                Text("Downloading \(progress.done.plain) of \(progress.total.plain)…")
                    .foregroundStyle(.secondary)
            } else {
                Button("Download") { model.downloadOnlineOnlyFonts(in: scope) }
            }
        }
    }
}

private struct MembersOnlineOnly: View {
    @Environment(AppModel.self) private var model
    let paths: [String]

    var body: some View {
        EmptyState("Online Only", systemImage: "icloud.and.arrow.down",
                   description: Text(paths.count == 1
                       ? "The font file of the font here is online only: the cloud service keeps it off this Mac. Download it to see it."
                       : "The \(paths.count.plain) font files of the fonts here are online only: the cloud service keeps them off this Mac. Download them to see them.")) {
            if model.isDownloading(any: paths) {
                Text("Downloading…")
                    .foregroundStyle(.secondary)
            } else {
                Button("Download") { model.downloadUnlisted(paths) }
            }
        }
    }
}

private struct EmptyBrowser: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let query = model.appliedSearch.trimmingCharacters(in: .whitespaces)
        if !query.isEmpty {
            EmptyState.search(text: query)
        } else if !model.searchRules.isEmpty {
            EmptyState("No Results", systemImage: "magnifyingglass", description: Text("Change or remove a rule."))
        } else {
            content
        }
    }

    @ViewBuilder
    private var content: some View {
        if model.similarFamilyID != nil {
            EmptyState("Font Not Available", systemImage: "textformat",
                       description: Text("This font is no longer in your library."))
        } else if let list = model.externalSimilar {
            EmptyState("No Similar Fonts", systemImage: "sparkle.magnifyingglass",
                       description: Text("None of the families similar to \(list.name) are in your library."))
        } else if let list = model.documentList {
            EmptyState("No Fonts in Your Library", systemImage: "doc.text.magnifyingglass",
                       description: Text("None of the fonts used in “\(list.name)” are in your library."))
        } else {
            sidebarItemContent
        }
    }

    @ViewBuilder
    private var sidebarItemContent: some View {
        switch model.selection ?? .all {
        case .folder(let id) where model.availability(ofFolder: id) != nil || model.onlineOnlyCount(inFolder: id) > 0:
            FolderOutOfReach(folderID: id)
        case .subfolder(let id, let rel) where model.onlineOnlyCount(inSubfolder: rel, of: id) > 0:
            FolderOnlineOnly(scope: DownloadScope(folder: id, relativePath: rel))
        case .set(let id) where !model.onlineOnlyPaths(ofSet: id).isEmpty:
            MembersOnlineOnly(paths: model.onlineOnlyPaths(ofSet: id))
        case .tag(let name) where !model.onlineOnlyPaths(ofTag: name).isEmpty:
            MembersOnlineOnly(paths: model.onlineOnlyPaths(ofTag: name))
        case .inactive:
            EmptyState("Everything Is Active", systemImage: "checkmark.seal",
                       description: Text(model.data.activatesLocationFonts
                           ? "Every font in your library is active."
                           : "Every font in your library is active. Add a location\nto keep more fonts here without activating them.")) {
                Button("Add Location") { model.presentAddFolderPanel() }
            }
        case .active:
            EmptyState("Nothing Active", systemImage: "xmark.seal",
                       description: Text("Activate a font to see it here."))
        case .temporary where model.showsPreviousTemporary:
            EmptyState("No Previous Fonts", systemImage: "clock",
                       description: Text("Temporary fonts appear here for a week after they turn off."))
        case .temporary:
            EmptyState("No Temporary Fonts", systemImage: "clock",
                       description: Text("Fonts you activate temporarily appear here until Cicero quits."))
        case .recent:
            EmptyState("No Recent Fonts", systemImage: "tray.and.arrow.down",
                       description: Text("Fonts added to your Mac appear here for a week."))
        case .set:
            EmptyState("Empty Folder", systemImage: "folder",
                       description: Text("Drag fonts onto the folder in the sidebar,\nor right-click a font and choose Add to Folder."))
        case .smartSet(let id):
            EmptyState("No Matching Fonts", systemImage: "gearshape",
                       description: Text("No fonts in your library match this smart folder’s rules.")) {
                if let smartSet = model.data.smartSets.first(where: { $0.id == id }) {
                    Button("Edit Smart Folder") { model.ask { $0.editingSmartSet = smartSet } }
                }
            }
        case .characterSet(let id) where model.coverageProgress != nil:
            EmptyState("Checking Characters…", systemImage: "character.textbox",
                       description: Text(model.characterSet(id).map { String(localized: "Fonts that include every character in \($0.name) will appear here.") }
                           ?? String(localized: "Fonts that include every character in this coverage set will appear here.")))
        case .characterSet(let id):
            EmptyState("No Fonts with Every Character", systemImage: "character.textbox",
                       description: Text(model.characterSet(id).map { String(localized: "None of the fonts in your library include every character in \($0.name).") }
                           ?? String(localized: "None of the fonts in your library include every character in this coverage set.")))
        case .tag:
            EmptyState("No Tagged Fonts", systemImage: "tag",
                       description: Text(model.selectedItems.count > 1
                           ? "Drag fonts onto a tag in the sidebar,\nor right-click a font and choose Tags."
                           : "Drag fonts onto the tag in the sidebar,\nor right-click a font and choose Tags."))
        case .classification:
            EmptyState("No Fonts", systemImage: "textformat",
                       description: Text(model.selectedItems.count > 1
                           ? "Drag fonts onto a classification in the sidebar, or\nright-click a font and choose Classification."
                           : "Drag fonts onto the classification in the sidebar, or\nright-click a font and choose Classification."))
        default:
            EmptyState("No Fonts", systemImage: "textformat")
        }
    }
}
