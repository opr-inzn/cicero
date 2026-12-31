import CiceroCore
import SwiftUI

struct SyncSettings: View {
    @Environment(AppModel.self) private var model
    @AppStorage("sync.dismissed") private var dismissed = ""
    @AppStorage("sync.lastFolderName") private var lastName = ""
    @AppStorage("sync.lastFolder") private var lastFolder = ""
    @AppStorage("sync.lastLibraryDetail") private var lastDetail: String?

    @State private var discovered: [String]?
    @State private var sharingDetails = false
    @State private var checkedFonts = false
    @State private var showProgress = false
    @State private var finishedOpening = false
    @State private var isNew = true

    private struct Count: Equatable {
        let fingerprint: Int
        let root: String?
        let sharing: Bool
        let on: Bool
        let ready: Bool
    }

    private struct Search: Equatable {
        let root: String
        let picks: Int
        let on: Bool
        let ready: Bool
    }

    private var flow: SyncFlow { model.sync }
    private var setup: SyncOptions { model.syncOptions }
    private var waiting: Bool { !model.syncControlsAvailable }
    private var problem: LibrarySync.Problem? {
        if case .problem(let issue) = flow.status { return issue }
        return nil
    }

    private var opening: Bool {
        !finishedOpening && (flow.on || !model.syncReady) && (!setup.loaded || !checkedFonts && model.data.pendingShare == nil) &&
            (model.syncReady || model.officeAvailable) && !flow.removing && !flow.removalNotice &&
            model.waitingForLibrary == nil && setup.working == nil && model.libraryCopy == nil && flow.question == nil
    }

    var body: some View {
        Form {
            if flow.removalNotice {
                Section {
                    LabeledContent(model.removalMessage) {
                        Button("Dismiss") { Task { await flow.dismissRemoval() } }
                    }
                }
            }
            if opening {
                if showProgress {
                    Section {
                        ProgressView().controlSize(.small).frame(maxWidth: .infinity)
                    }
                }
            } else if flow.removing {
                Section {
                    if problem == .cantWrite {
                        LabeledContent("Cicero couldn’t finish leaving sync. Check your Fonts folder and the free space on this Mac.") {
                            Button("Try Again") { model.scheduleRemoval(retry: true) }
                        }
                    } else { LabeledContent("Leaving sync…") { ProgressView().controlSize(.small) } }
                }
            } else if let path = model.waitingForLibrary {
                let name = SyncPlace.providerName(for: path) ?? (path as NSString).lastPathComponent
                Section {
                    LabeledContent {
                        Button("Stop Waiting") { model.stopWaitingForLibrary() }.disabled(flow.busy)
                    } label: {
                        Text("Sync across Macs")
                        Text("Waiting for your library to arrive in \(name). You can close this window and keep working.")
                    }
                }
            } else if let working = setup.working, waiting {
                Section {
                    LabeledContent {
                        if model.transferProgress != nil {
                            Button("Cancel") { model.cancelTransfer() }.disabled(model.transferCancelled || model.transferFinishing || model.puttingFontsBack)
                        } else if let cancel = setup.cancelCheck {
                            Button("Cancel", action: cancel)
                        } else { ProgressView().controlSize(.small) }
                    } label: {
                        if model.puttingFontsBack { Text("Putting fonts back…") } else if model.transferFinishing { Text("Finishing…") } else { Text(working) }
                        if let p = model.transferProgress, p.total > 0 { Text("\(p.done.plain) of \(p.total.plain)") }
                        else { Text("You can close this window and keep working.") }
                    }
                    if let p = model.transferProgress {
                        if p.total > 0 { ProgressView(value: Double(p.done), total: Double(p.total)) }
                        else { ProgressView().progressViewStyle(.linear) }
                    }
                }
            } else if model.libraryCopy != nil {
                Section {
                    LabeledContent {
                        Button("Cancel") { model.cancelLibraryCopy() }
                    } label: {
                        Text("Sync across Macs")
                        if let p = model.copyProgress {
                            if p.total > 0 {
                                if model.copyingFonts { Text("Copying fonts, \(p.done.plain) of \(p.total.plain)…") }
                                else { Text("Downloading fonts, \(p.done.plain) of \(p.total.plain)…") }
                                ProgressView(value: Double(p.done), total: Double(p.total))
                            } else { ProgressView().controlSize(.small) }
                        }
                    }
                }
            } else if flow.on {
                connected
            } else {
                destinations
            }
        }
        .formStyle(.grouped)
        .onChange(of: opening, initial: true) {
            if !opening { finishedOpening = true }
        }
        .task(id: opening) {
            guard opening else { return }
            do {
                try await Task.sleep(for: .seconds(1))
                showProgress = true
                try await Task.sleep(for: .seconds(7))
                finishedOpening = true
            } catch {}
        }
        .onChange(of: model.data.fontLibraryPath) { discovered = nil }
        .onChange(of: flow.on, initial: true) {
            discovered = nil
            setup.prepare(root: model.data.fontLibraryPath, on: flow.on)
        }
        .onChange(of: found, initial: true) {
            if let found { (lastName, lastFolder, lastDetail) = (found.name, found.path, found.detail) }
        }
        .task(id: setup.loaded) {
            guard isNew, setup.loaded else { return }
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            isNew = false
        }
        .onDisappear { setup.forgetSlow() }
        .onChange(of: alternatives.filter { !$0.macs.isEmpty }.map(\.id)) { _, ids in
            if flow.on && discovered?.isEmpty != false { discovered = ids }
        }
        .sheet(isPresented: $sharingDetails) { ShareFontsSheet() }
        .sheet(item: Binding(get: { flow.question }, set: { _ in })) { question in
            SyncChoice(question: question)
                .id(question.id)
                .interactiveDismissDisabled()
        }
        .task(id: Count(fingerprint: model.library.fingerprint, root: model.sharedRoot, sharing: model.data.pendingShare != nil, on: flow.on, ready: model.syncReady && model.hasScanned)) {
            if model.syncReady && model.hasScanned && model.data.pendingShare == nil {
                await setup.countFonts(model)
                if !Task.isCancelled { checkedFonts = true }
            }
        }
        .task(id: Search(root: model.data.fontLibraryPath, picks: setup.picks, on: flow.on, ready: model.syncReady && setup.working == nil && flow.question == nil && model.waitingForLibrary == nil)) {
            guard model.syncReady, setup.working == nil, flow.question == nil, model.waitingForLibrary == nil else { return }
            setup.prepare(root: model.data.fontLibraryPath, on: flow.on)
            while !Task.isCancelled {
                await setup.refresh(model)
                if !Task.isCancelled, flow.on, discovered == nil, !alternatives.isEmpty {
                    discovered = alternatives.filter { !$0.macs.isEmpty }.map(\.id)
                }
                await setup.waitForChanges()
            }
        }
    }

    @ViewBuilder private var destinations: some View {
        if !model.syncReady && !model.officeAvailable {
            Text("Sync needs a writable library. Close any other copy of Cicero and reopen this one.")
        } else {
            let blocked = waiting || setup.searching || !setup.loaded
            let detail = libraryDetail
            let hasLibrary = detail != nil
            Section {
                LabeledContent {
                    SyncSwitch(isOn: false) {
                        if let row = setup.selected { model.afterExchange { setup.begin(row, on: model) } }
                    }
                    .modifier(QuietlyDisabled(isDisabled: blocked || setup.selected?.unavailable != false || !hasLibrary && !setup.counted, isNew: isNew))
                } label: {
                    Text("Sync across Macs")
                    if let detail {
                        let found = detail.isEmpty ? String(localized: "Cicero found your library.") : String(localized: "Cicero found your library with \(detail).")
                        Text(found + " " + String(localized: "Nothing on this Mac gets lost, and no font turns on or off."))
                    }
                    if let message = setup.message { Text(message).foregroundStyle(.orange) }
                    if flow.blocked { Text("Something is still open or running in the main window. Finish it, then try again.").foregroundStyle(.orange) }
                }
                LabeledContent {
                    let rows = setup.rows
                    let paths = rows.map(\.id)
                    let accounts = self.accounts
                    let items = rows.map { row in
                        PullDownButton.Item(title: accounts && row.library ? SyncPlace.displayPath(row.id) : accounts ? row.place.name : title(row),
                                            subtitle: row.subtitle(among: paths), checked: row.id == setup.selected?.id)
                    }
                    let another = String(localized: "Another Folder")
                    let title = setup.selected.map(name) ?? (setup.loaded ? another : lastName)
                    HStack {
                        if setup.stillLooking || title.isEmpty { ProgressView().controlSize(.small) }
                        if !title.isEmpty {
                            PullDownButton(title: title, items: items + [.divider, .init(title: another)]) { index in
                                model.afterExchange {
                                    guard rows.indices.contains(index) else { return setup.choose() }
                                    if let row = setup.rows.first(where: { $0.id == rows[index].id }) { setup.select(row) }
                                }
                            }
                            .modifier(QuietlyDisabled(isDisabled: blocked, isNew: isNew))
                        }
                    }
                } label: {
                    Text("Cicero’s Library")
                    let path = setup.selected.map(path) ?? (setup.loaded ? "" : lastFolder)
                    if !path.isEmpty || !setup.loaded { Text(verbatim: path.isEmpty ? " " : path) }
                    ForEach(settled ? [] : Array(Set(setup.notReady)).sorted(), id: \.self) { name in
                        Text("\(name) isn’t ready yet. Open it in Finder, then try again.").foregroundStyle(.orange)
                    }
                }
                ForEach(settled ? [] : Array(Set(setup.denied)).sorted(), id: \.self) { name in
                    LabeledContent("No access to “\(name)”") {
                        Button("Open System Settings") { model.openFilesAndFoldersSettings() }
                    }
                }
            } footer: {
                if !setup.rows.contains(where: \.library), !hasLibrary {
                    Text("Already syncing on another Mac? Its library will appear here.")
                        .formFooter()
                }
            }
            if let problem { issue(problem) }
        }
    }

    private var settled: Bool {
        setup.rows.contains(where: \.library) && setup.selected?.unavailable != true
    }

    private var libraryDetail: String? {
        guard let row = setup.selected else { return setup.loaded ? nil : lastDetail }
        guard row.library else { return nil }
        if row.info == nil, path(row) == lastFolder, let lastDetail { return lastDetail }
        return row.detail
    }

    private struct Folder: Equatable {
        let name: String
        let path: String
        let detail: String?
    }

    private var found: Folder? {
        guard setup.loaded, !flow.on, setup.manual == nil, setup.selected?.id == setup.rows.first?.id, setup.selected?.unavailable != true else { return nil }
        return Folder(name: setup.selected.map(name) ?? "", path: setup.selected.map(path) ?? "", detail: libraryDetail)
    }

    private var accounts: Bool {
        let paths = setup.rows.map(\.id)
        return paths.contains { SyncPlace.account(for: $0, among: paths) != nil }
    }

    private func name(_ row: SyncOptions.Row) -> String { accounts ? row.place.name : title(row) }

    private func path(_ row: SyncOptions.Row) -> String { SyncPlace.displayPath((row.library ? row.place.url : row.folder).path) }

    private func title(_ row: SyncOptions.Row) -> String {
        if setup.rows.contains(where: { $0.id != row.id && $0.place.name == row.place.name }) {
            return SyncPlace.displayPath(row.id)
        }
        return row.place.name
    }

    @ViewBuilder private var personalFonts: some View {
        let count = setup.pendingFamilies
        let offer = model.data.pendingShare
        let failures = setup.shareFailures.count
        if offer != nil || count > 0 || setup.unreadable || failures > 0 {
            Section {
                LabeledContent {
                    if canDownload && waitingShare {
                        Button("Download") { model.continueSharing(download: true) }
                    }
                    if let offer {
                        if offer.paused {
                            HStack {
                                Button("Resume") { model.continueSharing() }
                                Button("Stop") { Task { _ = await model.finishShare(stopping: true) } }
                            }.disabled(setup.sharing != nil || model.transferProgress != nil || setup.finishingShare)
                        } else {
                            Button("Pause") { model.pauseSharingFonts() }.disabled(setup.finishingShare)
                        }
                    } else if count > 0 || failures > 0 {
                        Button("Details") {
                            model.afterExchange {
                                guard model.canStartSync, model.syncOn, model.data.pendingShare == nil else { return }
                                sharingDetails = true
                            }
                        }.disabled(waiting)
                    }
                } label: {
                    if failures > 0 && offer == nil {
                        Text(failures == 1 ? String(localized: "1 font couldn’t be shared.") : String(localized: "\(failures.plain) fonts couldn’t be shared."))
                            .foregroundStyle(.orange)
                    } else if count > 0 && offer == nil {
                        Text(count == 1 ? String(localized: "1 font is only on this Mac") : String(localized: "\(count.plain) fonts are only on this Mac"))
                    } else { Text("Fonts on this Mac") }
                    if let offer {
                        let done = min(offer.total, max(offer.done, setup.shareProgress))
                        if model.puttingFontsBack && setup.transferringShare {
                            Text("Putting fonts back…")
                            ProgressView().controlSize(.small)
                        } else if offer.paused { Text("Paused at \(offer.done.plain) of \(offer.total.plain)") }
                        else if offer.waiting { Text("Waiting for fonts to download before sharing.") }
                        else { Text("Sharing \(done.plain) of \(offer.total.plain)…") }
                    } else {
                        if setup.unreadable {
                            Text("Some fonts couldn’t be read. Check the files and try again.").foregroundStyle(.orange)
                        }
                    }
                }
            }
        }
    }

    private var waitingShare: Bool {
        model.data.pendingShare?.waiting == true && model.data.pendingShare?.ending != true
    }

    private var canDownload: Bool {
        problem == nil && model.sharedTask == nil && (model.data.pendingShare?.paused != true || setup.sharing == nil)
    }

    private var alternatives: [SyncOptions.Row] {
        setup.rows.filter { $0.library && $0.id != model.data.fontLibraryPath }
    }

    private func changeLibrary(move: Bool) {
        setup.changingLibrary = false
        model.afterExchange { await model.changeFontLibrary(sharedMove: move, copy: !move) }
    }

    private func join(_ row: SyncOptions.Row) {
        model.afterExchange { setup.begin(row, on: model) }
    }

    @ViewBuilder private var libraryMenu: some View {
        @Bindable var setup = setup
        if let library = model.data.fontLibrary {
            LabeledContent {
                let rows = alternatives
                let name = SyncPlace.libraryTitle(library.path)
                let paths = [library.path] + rows.map(\.id)
                let current = PullDownButton.Item(title: SyncPlace.displayPath(library.path), subtitle: SyncPlace.account(for: library.path, among: paths), checked: true)
                let others = rows.map { row in
                    return PullDownButton.Item(title: SyncPlace.displayPath(row.id), subtitle: row.subtitle(among: paths, namesOnly: true), enabled: !waiting && setup.loaded && !setup.searching)
                }
                let change = PullDownButton.Item(title: String(localized: "Another Folder"), enabled: !waiting && model.librarySettingsAvailable && problem != .folderMissing)
                let reveal = PullDownButton.Item(title: String(localized: "Show in Finder"))
                PullDownButton(title: name, items: [current] + others + [.divider, change, .divider, reveal]) { index in
                    guard model.data.fontLibrary == library else { return }
                    if rows.indices.contains(index - 1), !waiting {
                        let row = rows[index - 1]
                        if alternatives.contains(where: { $0.id == row.id }) { join(row) }
                    } else if index == rows.count + 2, !waiting, problem != .folderMissing {
                        model.afterExchange { setup.changingLibrary = true }
                    } else if index == rows.count + 4 {
                        NSWorkspace.shared.activateFileViewerSelecting([library.url])
                    }
                }
                .fixedSize()
                .alert("Change Cicero’s Library?", isPresented: $setup.changingLibrary) {
                    Button("Move for All Macs") { changeLibrary(move: true) }
                    Button("Leave Sync on This Mac") { changeLibrary(move: false) }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("Move for All Macs moves Cicero’s Library. Choose its new folder on your other Macs.\n\nLeave Sync on This Mac copies the fonts here and stops syncing. Your other Macs stay as they are.")
                }
            } label: {
                Text("Cicero’s Library")
                Text(SyncPlace.displayPath(library.path))
            }
        }
    }

    @ViewBuilder private var discovery: some View {
        if flow.macs.isEmpty, let discovered {
            let peers = alternatives.filter { discovered.contains($0.id) && !$0.macs.isEmpty }
            if peers.count == 1, let row = peers.first {
                Section {
                    LabeledContent {
                        Button("Join") { join(row) }.disabled(waiting || !setup.loaded || setup.searching)
                    } label: {
                        Text("Your other Mac uses a different library")
                        Text(row.macs.listed() + " · " + SyncPlace.displayPath(row.id))
                    }
                }
            } else if peers.count > 1 {
                Section { Text("Cicero found other libraries. Choose one under Cicero’s Library.") }
            }
        }
    }

    @ViewBuilder private var connected: some View {
        if let problem { issue(problem) }
        if let message = setup.message { Section { Text(message).foregroundStyle(.orange) } }
        if problem == nil {
            if !model.failedRegistrations.isEmpty {
                Section {
                    LabeledContent("Cicero couldn’t turn some synced fonts back on.") {
                        Button("Try Again") {
                            model.afterExchange {
                                for path in model.failedRegistrations { model.versionRetries[path] = nil }
                                model.failedRegistrations.removeAll()
                                model.rescanQuietly()
                            }
                        }.disabled(waiting)
                    }
                }
            }
            if let failure = model.sharedFailure { Section { Text(failure) } }
        }
        if flow.blocked, model.data.pendingShare?.paused != false {
            Section {
                Text(flow.automatic ? "Sync continues once you finish editing in the main window."
                    : "Something is still open or running in the main window. Finish it, then try again.")
            }
        }
        let prompt = model.activePrompt
        if !prompt.isEmpty {
            Section {
                LabeledContent {
                    Button("Turn On") { model.afterExchange { if model.activePrompt == prompt { model.followActive(approved: true) } } }
                    Button { model.afterExchange { if model.activePrompt == prompt { model.followActive(dismiss: true) } } } label: { Image(systemName: "xmark") }
                } label: {
                    Text("New active fonts")
                    let count = ActiveFont.families(model.activePrompt)
                    let sender = model.activeSender(model.activePrompt)
                    if count == 1 { Text("1 font was turned on using \(sender).") }
                    else { Text("\(count.plain) fonts were turned on using \(sender).") }
                }.disabled(waiting)
            }
        }
        if canDownload && !waitingShare && model.transferIndicator == .fonts {
            Section {
                LabeledContent("Fonts not downloaded") {
                    Button("Download") { model.downloadOnlineOnlyFonts(in: DownloadScope(folder: WatchedFolder.fontLibraryID)) }
                }
            }
        }
        if model.syncOn && !model.versionBlocks.isEmpty {
            Section {
                LabeledContent("New versions are waiting") {
                    Button("Show") {
                        model.selectSidebarItems([.problems])
                        model.showLibraryWindow()
                    }
                }
            }
        }
        damage
        personalFonts
        discovery
        Section {
            LabeledContent {
                SyncSwitch(isOn: true) { model.afterExchange { await model.turnOffSync() } }.disabled(waiting)
            } label: {
                Text("Sync across Macs")
                if problem == nil {
                    let state = model.syncIndicator ?? .waiting
                    Text(state == .synced ? model.syncDetail ?? state.title(in: model.data.fontLibraryPath) : state.title(in: model.data.fontLibraryPath))
                    if let detail = model.uploadDetail { Text(detail) }
                } else if let date = flow.lastExchange { Text("Last synced: \(AppModel.syncTime(date))") }
            }
            libraryMenu
            LabeledContent {
                SyncSwitch(isOn: model.activeSync) {
                    let enabled = !model.activeSync
                    model.afterExchange { await model.changeActiveSync(enabled) }
                }
            } label: {
                Text("Sync activation")
                Text("Turn fonts on and off on this Mac when you change them on another Mac.")
            }.disabled(waiting)
        } footer: {
            if model.data.smartSets.contains(where: { $0.leafRules.contains(where: { $0.field == .folder }) }) {
                Text("Smart Folder location rules may only work on the Mac that created them.")
                    .formFooter()
            }
        }
        Section("Macs") {
            LabeledContent {} label: {
                Text(AppModel.computer)
                Text("This Mac")
            }
            ForEach(flow.macs) { mac in
                LabeledContent {
                    Button("Remove") { model.afterExchange(removing: true) { await model.removeMac(mac) } }
                        .buttonStyle(SyncDestructiveButtonStyle())
                        .disabled(!model.controlsAvailable(removing: true) || flow.status != .on)
                } label: {
                    Text(mac.name)
                    if let date = mac.changed { Text("Last synced: \(AppModel.syncTime(date))") }
                }
            }
            if flow.macs.isEmpty && problem == nil {
                LabeledContent {} label: {
                    Text("Add your other Mac")
                    if SyncPlace.providerName(for: model.data.fontLibraryPath) != nil {
                        Text("Open Cicero there and go to Preferences → Sync. It finds this library by itself.")
                    } else {
                        Text("Open Cicero there, go to Preferences → Sync and choose this folder.")
                    }
                }
            }
        }
    }

    private var canStartFresh: Bool {
        guard let current = model.data.fontLibrary?.path else { return false }
        return flow.groupFolder == nil || flow.groupFolder?.path == current
    }

    @ViewBuilder private func retry(_ title: LocalizedStringKey) -> some View {
        if flow.on {
            Button(title) { model.afterExchange { await model.retrySync() } }
        } else if let row = setup.selected, !row.unavailable {
            Button(title) { join(row) }.disabled(setup.searching || !setup.loaded || !row.library && !setup.counted)
        }
    }

    @ViewBuilder private func issue(_ issue: LibrarySync.Problem) -> some View {
        Section {
            LabeledContent {
                switch issue {
                case .folderMissing, .otherLibrary:
                    if issue == .folderMissing, canStartFresh { Button("Start Fresh") { run(.fresh) } }
                    Button("Choose Folder") { model.afterExchange { await model.changeFontLibrary(reconnect: flow.on) } }
                case .damagedFile:
                    if canStartFresh { Button("Start Fresh") { run(.fresh) } }
                    if let file = flow.damaged.keys.sorted().first, let root = flow.groupFolder ?? model.data.fontLibrary?.url {
                        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([root.appendingPathComponent("Cicero Sync").appendingPathComponent(file)]) }
                    }
                case .needsJoin, .removed: retry("Join Again")
                case .noAccess: Button("Open System Settings") { model.openFilesAndFoldersSettings() }
                case .largeDeletion: Button("Review Deletions") { model.afterExchange { flow.review() } }
                case .newerVersion: EmptyView()
                default: retry("Try Again")
                }
            } label: {
                if issue == .folderMissing, let provider = SyncPlace.providerName(for: model.data.fontLibraryPath) {
                    let path = SyncPlace.displayPath(model.data.fontLibraryPath)
                    Label("Can’t find your library", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text(String(localized: "It was in \(path). Open \(provider), or choose the folder if it moved."))
                } else if case .largeDeletion = issue {
                    Text("Sync paused. Review the deletions before continuing.").foregroundStyle(.orange)
                } else {
                    Label(model.syncMessage(for: issue), systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                }
            }
            if issue == .otherLibrary {
                ForEach(flow.groups.keys.sorted(by: { $0.uuidString < $1.uuidString }), id: \.self) { id in
                    LabeledContent {
                        Button("Join") {
                            if let folder = flow.groupFolder, folder.path != model.data.fontLibrary?.path {
                                run(.join(folder, selected: id))
                            } else { run(.other(id)) }
                        }
                    } label: {
                        Text("Cicero found another library")
                        Text(flow.groups[id, default: []].sorted().listed())
                    }
                }
            }
        }.disabled(waiting)
    }

    private func run(_ action: SyncFlow.Action) {
        guard !waiting else { return }
        model.afterExchange { await model.runSync(action) }
    }

    @ViewBuilder private var damage: some View {
        if flow.on {
            ForEach(flow.status == .problem(.damagedFile) ? [] : flow.damaged.keys.sorted(), id: \.self) { file in
                if let id = flow.damageIDs[file], !dismissed.components(separatedBy: "\n").contains(id), let url = model.data.fontLibrary?.url {
                    Section {
                        LabeledContent {
                            Button(String(localized: "Show in Finder")) { NSWorkspace.shared.activateFileViewerSelecting([url.appendingPathComponent("Cicero Sync").appendingPathComponent(file)]) }
                            Button(String(localized: "Dismiss")) { dismissed += "\n" + id }
                        } label: {
                            let name = flow.damaged[file, default: ""]
                            Text(name.isEmpty ? String(localized: "A sync file is damaged. Open Cicero on your other Mac to repair it.") : String(localized: "The sync file for “\(name)” is damaged. Open Cicero on that Mac to repair it."))
                        }
                    }
                }
            }
        }
    }

}

private struct QuietlyDisabled: ViewModifier {
    let isDisabled: Bool
    let isNew: Bool

    func body(content: Content) -> some View {
        content.disabled(isDisabled && !isNew).allowsHitTesting(!isDisabled)
    }
}

private struct SyncSwitch: View {
    let isOn: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Toggle("", isOn: .constant(isOn))
                .labelsHidden().toggleStyle(.switch).allowsHitTesting(false).contentShape(.rect)
        }.buttonStyle(.plain)
    }
}

private struct SyncRadio: NSViewRepresentable {
    let selected: Bool

    func makeNSView(context: Context) -> NSButton {
        NSButton(radioButtonWithTitle: "", target: nil, action: nil)
    }

    func updateNSView(_ button: NSButton, context: Context) {
        button.state = selected ? .on : .off
    }
}

struct SyncDestructiveButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let button = Button {} label: { configuration.label }
            .buttonStyle(.bordered)
            .allowsHitTesting(false)
        let color = isEnabled ? Color(nsColor: .systemRed) : Color.secondary
        let opacity = isEnabled ? (configuration.isPressed ? 0.4 : 0.28) : 0.12
        button.hidden()
            .background { RoundedRectangle(cornerRadius: 6).fill(color.opacity(opacity)) }
            .overlay { configuration.label.foregroundStyle(color) }
            .contentShape(.rect)
    }
}

struct SyncChoice: View {
    @Environment(AppModel.self) private var model
    let question: SyncFlow.Question

    private func amount(_ counts: [String: Int]) -> String {
        var parts: [String] = []
        if let n = counts["setName"], n > 0 { parts.append(n == 1 ? String(localized: "1 folder") : String(localized: "\(n.plain) folders")) }
        if let n = counts["smartName"], n > 0 { parts.append(n == 1 ? String(localized: "1 smart folder") : String(localized: "\(n.plain) smart folders")) }
        if let n = counts["tag"], n > 0 { parts.append(n == 1 ? String(localized: "1 tag") : String(localized: "\(n.plain) tags")) }
        if let n = counts["rating"], n > 0 { parts.append(n == 1 ? String(localized: "1 rating") : String(localized: "\(n.plain) ratings")) }
        if let n = counts["note"], n > 0 { parts.append(n == 1 ? String(localized: "1 note") : String(localized: "\(n.plain) notes")) }
        if let n = counts["classification"], n > 0 { parts.append(n == 1 ? String(localized: "1 classification") : String(localized: "\(n.plain) classifications")) }
        if let n = counts["characterSet"], n > 0 { parts.append(n == 1 ? String(localized: "1 coverage set") : String(localized: "\(n.plain) coverage sets")) }
        if let n = counts["setFamily"], n > 0 { parts.append(n == 1 ? String(localized: "1 font in a folder") : String(localized: "\(n.plain) fonts in folders")) }
        if let n = counts["setStyle"], n > 0 { parts.append(n == 1 ? String(localized: "1 style in a folder") : String(localized: "\(n.plain) styles in folders")) }
        if let n = counts["familyTag"], n > 0 { parts.append(n == 1 ? String(localized: "1 tag on a font") : String(localized: "\(n.plain) tags on fonts")) }
        return parts.listed()
    }

    var body: some View {
        @Bindable var flow = model.sync
        let macs = question.macs
        let others = macs.count > 1 ? String(localized: "Other Macs") : String(localized: "Other Mac")
        let other = macs.count == 1 ? macs[0].name : others
        VStack(alignment: .leading, spacing: 14) {
            if question.fresh {
                Text("Start fresh with this Mac?").font(.headline)
                Text("Your other Macs get this Mac’s fonts, folders and tags. They need to join again.")
            } else if !question.removed.isEmpty {
                Text("Remove \(amount(question.removed)) on all Macs?").font(.headline)
                Text("Keep the synced version to bring them back on this Mac.")
                let removals = question.removed.keys.sorted().map { amount([$0: question.removed[$0, default: 0]]) }.filter { !$0.isEmpty }
                RemovalTable(removals: removals, other: other, own: $flow.keepOwn)
            } else if question.differences.any {
                let rows = question.differences.rows
                Text("Which version do you want to keep?").font(.headline)
                Text(rows.count == 1 ? String(localized: "One thing is different on this Mac. Everything else is kept from both. Cicero saves a backup first.")
                    : String(localized: "\(rows.count.plain) things are different on this Mac. Everything else is kept from both. Cicero saves a backup first."))
                    .fixedSize(horizontal: false, vertical: true)
                JoinRows(rows: rows, macs: macs, other: other, own: $flow.ownRows).disabled(flow.busy)
            } else {
                Text("Join the other library in this folder?").font(.headline)
                Text("Everything only one Mac has is kept. Cicero saves a backup of this Mac’s setup first.")
            }
            if model.sync.blocked { Text("Something is still open or running in the main window. Finish it, then try again.") }
            HStack {
                Button("Cancel") {
                    model.discardShareOffer()
                    model.sync.question = nil
                    model.scheduleSync()
                }.keyboardShortcut(.cancelAction)
                Spacer()
                if question.fresh {
                    Button("Start Fresh") { answer(true) }
                } else if question.removed.isEmpty {
                    Button("Join") { answer(false) }.keyboardShortcut(.defaultAction)
                } else if flow.keepOwn {
                    Button("Remove on All Macs", role: .destructive) { answer(true) }
                        .buttonStyle(SyncDestructiveButtonStyle())
                } else {
                    Button("Keep Synced Version") { answer(false) }
                }
            }.disabled(model.sync.busy)
        }
        .padding(24)
        .frame(width: question.differences.any || !question.removed.isEmpty ? 620 : 500)
    }

    private func answer(_ own: Bool) {
        Task {
            guard model.sync.question?.id == question.id, !model.sync.busy else { return }
            await model.runSync(.answer(own))
        }
    }
}

private extension SyncSession.Differences.Kind {
    var title: String {
        switch self {
        case .rating: String(localized: "Rating")
        case .note: String(localized: "Note")
        case .folder: String(localized: "Folder")
        case .smart: String(localized: "Smart Folder")
        case .tag: String(localized: "Tag")
        case .foundry: String(localized: "Foundry")
        case .classification: String(localized: "Classification")
        case .coverage: String(localized: "Coverage Set")
        }
    }
}

private struct ThisMacName: View {
    var body: some View {
        HStack(spacing: 4) {
            Text(AppModel.computer).lineLimit(1).truncationMode(.middle)
            Text("(this Mac)").foregroundStyle(.secondary).fixedSize()
        }
        .help(AppModel.computer)
    }
}

private struct RemovalTable: View {
    let removals: [String]
    let other: String
    @Binding var own: Bool
    @State private var contentWidth: CGFloat?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Color.clear.frame(width: 158, height: 1)
                column(true) { Label { ThisMacName() } icon: { SyncRadio(selected: own).frame(width: 16, height: 16).allowsHitTesting(false) } }
                column(false) { Label { Text(other).lineLimit(1).truncationMode(.middle).help(other) } icon: { SyncRadio(selected: !own).frame(width: 16, height: 16).allowsHitTesting(false) } }
            }
            .labelStyle(.titleAndIcon)
            .font(.subheadline.weight(.medium))
            .foregroundStyle(.secondary)
            .padding(.leading, 12)
            .frame(width: contentWidth)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.5))
            Divider()
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(removals.indices, id: \.self) { i in
                        HStack(spacing: 12) {
                            Text(removals[i]).frame(width: 158, alignment: .leading)
                            column(true) { Text("Remove") }
                            column(false) { Text("Keep") }
                        }
                        .padding(.leading, 12)
                        .frame(height: 46)
                        .overlay(alignment: .bottom) { if i < removals.count - 1 { Divider() } }
                    }
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { contentWidth = $0 }
            }
            .frame(height: CGFloat(min(removals.count, 6)) * 46)
            .scrollBounceBehavior(.basedOnSize)
        }
        .background(.background, in: RoundedRectangle(cornerRadius: 8))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
    }

    private func column(_ local: Bool, @ViewBuilder content: () -> some View) -> some View {
        Button { own = local } label: {
            content().padding(.horizontal, 8).frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
                .background(own == local ? Color.accentColor.opacity(0.16) : Color.clear)
                .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}

private struct JoinRows: View {
    typealias Row = SyncSession.Differences.Row

    @Environment(AppModel.self) private var model
    let rows: [Row]
    let macs: [LibrarySync.Mac]
    let other: String
    @Binding var own: Set<Row.ID>

    private func short(_ name: String) -> String { name.count > 28 ? name.prefix(13) + "…" + name.suffix(13) : name }

    private var useOwn: String {
        let name = short(AppModel.computer)
        return String(localized: "Use \(macs.contains { $0.name == AppModel.computer } ? String(localized: "\(name) (this Mac)") : name) for All")
    }

    private var useOther: String {
        if macs.count == 1 { return String(localized: "Use \(short(other)) for All") }
        return macs.isEmpty ? String(localized: "Use Other Mac for All") : String(localized: "Use Other Macs for All")
    }

    var body: some View {
        let all = rows.allSatisfy { own.contains($0.id) }
        VStack(spacing: 6) {
            if rows.count > 1 {
                Button { own = all ? [] : Set(rows.map(\.id)) } label: {
                    ZStack {
                        Text(useOwn).opacity(all ? 0 : 1)
                        Text(useOther).opacity(all ? 1 : 0)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
            VStack(spacing: 0) {
                columns(Text("From"), Text("Version"), EmptyView())
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(height: 28)
                Divider().padding(.horizontal, ListRowBackground.contentInset)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(rows) { row in
                            HStack(spacing: 6) {
                                Text(row.name).fontWeight(.semibold).truncationMode(.middle).help(row.name)
                                Text(row.kind.title).foregroundStyle(.secondary).fixedSize()
                            }
                            .lineLimit(1)
                            .padding(.horizontal, ListRowBackground.contentInset)
                            .padding(.bottom, 6)
                            .frame(height: 38, alignment: .bottomLeading)
                            line(row, local: true)
                            line(row, local: false)
                        }
                    }
                }
                .frame(height: min(CGFloat(rows.count) * 110, 480))
                .scrollBounceBehavior(.basedOnSize)
            }
        }
    }

    private func line(_ row: Row, local: Bool) -> some View {
        let used = own.contains(row.id) == local
        let name = macs.count > 1 ? macs.first { $0.device == row.source }?.name ?? other : other
        let source = Label {
            if local { ThisMacName() } else { Text(name).lineLimit(1).truncationMode(.middle).help(name) }
        } icon: { Image(systemName: "desktopcomputer") }
        let action = ZStack(alignment: .trailing) {
            Button("Use") { if local { own.insert(row.id) } else { own.remove(row.id) } }.opacity(used ? 0 : 1).disabled(used)
            Text("Used").font(.caption).foregroundStyle(.green).padding(.horizontal, 6).padding(.vertical, 1)
                .background(.green.opacity(0.12), in: Capsule()).opacity(used ? 1 : 0)
        }
        return columns(source, value(local ? row.local : row.synced, row.kind), action.fixedSize())
            .foregroundStyle(used ? .primary : .secondary)
            .frame(height: 36)
            .background { ListRowBackground(isSelected: false, isStriped: !local, joinsAbove: false, joinsBelow: false) }
    }

    private func columns(_ source: some View, _ version: some View, _ action: some View) -> some View {
        HStack(spacing: 12) {
            source.frame(width: 220, alignment: .leading)
            version.frame(maxWidth: .infinity, alignment: .leading)
            action
        }
        .padding(.horizontal, ListRowBackground.contentInset)
    }

    @ViewBuilder private func value(_ value: SyncSession.Differences.Value, _ kind: SyncSession.Differences.Kind) -> some View {
        if value.text.isEmpty {
            Text("–").foregroundStyle(.secondary)
        } else if kind == .rating, let n = Int(value.text), (1...5).contains(n) {
            HStack(spacing: 0) {
                Text(Rating.stars(n))
                Text(Rating.stars(5 - n)).foregroundStyle(.quaternary)
            }
        } else if kind == .tag, let color = TagColor(rawValue: value.text) {
            HStack(spacing: 6) {
                Circle().fill(color.color).frame(width: 9, height: 9)
                Text(color.title)
            }
        } else {
            let rules = summary(value.rules, all: value.matchAll)
            let text = rules.isEmpty ? value.text : value.text + " · " + rules
            Text(text).lineLimit(2).help(text)
        }
    }

    private func summary(_ rules: [SmartRule], all: Bool) -> String {
        rules.map { rule in
            if rule.field == .group { return "(" + summary(rule.rules, all: rule.matchAll) + ")" }
            var value = rule.value
            switch rule.field {
            case .folder: value = model.folderRuleOptions(including: value).first { $0.id == value }?.title ?? "–"
            case .characterSet: value = model.characterSetCatalog.builtIn.first { $0.id == value }?.name ?? value
            case .rating:
                if let n = Int(value), (0...5).contains(n) { value = n == 0 ? String(localized: "No Rating") : Rating.stars(n) }
            case .status: value = SmartRuleValue.statusTitle(value)
            case .kind: value = value.isEmpty ? String(localized: "Any Kind", defaultValue: "Any") : SmartRuleValue.kindTitle(value)
            case .weight: value = SearchToken.weightOption(for: value)?.title ?? value
            case .width: value = SearchToken.widthOption(for: value)?.title ?? value
            case .figures: value = SearchToken.figureOptions.first { $0.value == value }?.menuTitle ?? "–"
            case .classification: value = Classification.localizedName(value)
            case .hasNote: value = ""
            case .language: value = Locale.current.localizedString(forLanguageCode: value) ?? value
            case .feature: value = OpenTypeFeature(rawValue: value)?.title ?? "–"
            case .format: value = FontFormat(rawValue: value)?.title ?? "–"
            case .embedding: value = Embedding(rawValue: value)?.title ?? "–"
            default: break
            }
            return [rule.field.title, rule.comparison.title(for: rule.field), value].filter { !$0.isEmpty }.joined(separator: " ")
        }.joined(separator: " \(all ? String(localized: "and") : String(localized: "or")) ")
    }
}
