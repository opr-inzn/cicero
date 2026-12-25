import CiceroCore
import SwiftUI

struct SyncSettings: View {
    @Environment(AppModel.self) private var model
    @State private var removing: LibrarySync.Mac?
    @AppStorage("sync.dismissed") private var dismissed = ""

    private struct Count: Equatable {
        let fingerprint: Int
        let root: String?
        let sharing: Bool
        let on: Bool
        let frozen: Bool
        let ready: Bool
    }

    private struct Search: Equatable {
        let picks: Int
        let on: Bool
        let frozen: Bool
        let ready: Bool
    }

    private var flow: SyncFlow { model.sync }
    private var setup: SyncOptions { model.syncOptions }
    private var waiting: Bool { setup.working != nil || !model.syncControlsAvailable }
    private var problem: LibrarySync.Problem? {
        if case .problem(let issue) = flow.status { return issue }
        return nil
    }

    var body: some View {
        Form {
            if let path = model.waitingForLibrary {
                let name = SyncPlace.providerName(for: path) ?? (path as NSString).lastPathComponent
                Section {
                    LabeledContent {
                        Button("Stop Waiting") { model.stopWaitingForLibrary() }.disabled(flow.busy)
                    } label: {
                        Text("Sync across Macs")
                        Text("Waiting for your library to arrive in \(name). You can close this window and keep working.")
                    }
                }
            } else if let working = setup.working {
                Section {
                    LabeledContent {
                        if model.transferProgress != nil {
                            Button("Cancel") { model.cancelTransfer() }.disabled(model.transferCancelled)
                        } else if let cancel = setup.cancelCheck {
                            Button("Cancel", action: cancel)
                        } else { ProgressView().controlSize(.small) }
                    } label: {
                        Text(working)
                        if let p = model.transferProgress { Text("\(p.done.plain) of \(p.total.plain)") }
                        else { Text("You can close this window and keep working.") }
                    }
                    if let p = model.transferProgress { ProgressView(value: Double(p.done), total: Double(max(1, p.total))) }
                }
            } else if model.libraryCopy != nil {
                Section {
                    LabeledContent {
                        Button("Cancel") { model.cancelLibraryCopy() }
                    } label: {
                        Text("Sync across Macs")
                        if let p = model.copyProgress {
                            if p.total > 0 {
                                if model.copyingFonts { Text("Copying fonts: \(p.done.plain) of \(p.total.plain)") }
                                else { Text("Downloading fonts: \(p.done.plain) of \(p.total.plain)") }
                                ProgressView(value: Double(p.done), total: Double(p.total))
                            } else { ProgressView().controlSize(.small) }
                        }
                    }
                }
            } else if flow.frozen {
                Section {
                    LabeledContent {
                        Button("Keep a Copy") { model.afterExchange { model.turnOffSync() } }
                        Button("Join Again") { model.afterExchange { model.retrySync() } }
                    } label: {
                        Text("This Mac was removed from sync.")
                        Text("Your fonts stay as they are. Join again, or keep a copy of the library on this Mac only.")
                    }
                    .disabled(waiting)
                    if problem != .removed, let message = model.syncMessage { Text(message) }
                }
            } else if flow.on {
                connected
            } else {
                destinations
            }
        }
        .formStyle(.grouped)
        .alert("Remove “\(removing?.name ?? "")” from sync?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { mac in
            Button("Remove", role: .destructive) {
                model.enqueue { model in
                    guard model.syncOn, let root = model.sharedRoot,
                          await model.sync.service?.removeMac(mac.id, root: root) == true else {
                        model.showToast(String(localized: "Couldn’t remove this Mac. Try again."))
                        model.scheduleSync()
                        return
                    }
                    model.sync.versionEdited()
                    model.scheduleSync()
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { mac in
            let provider = ActivationEngine.cloudService(ofPath: model.data.fontLibraryPath) == .iCloudDrive ? "iCloud" : SyncPlace.providerName(for: model.data.fontLibraryPath)
            let instruction = provider.map { String(localized: "To cut its access to the files, sign it out of \($0) too.") }
                ?? String(localized: "To cut its access to the files, stop sharing this folder with it.")
            Text("Your fonts, tags and notes stay. If \(mac.name) opens Cicero again, it has to join again. \(instruction)")
        }
        .sheet(item: Binding(get: { flow.question }, set: { _ in })) { question in
            SyncChoice(question: question)
                .id(question.id)
                .interactiveDismissDisabled()
        }
        .task(id: Count(fingerprint: model.library.fingerprint, root: model.sharedRoot, sharing: model.data.pendingShare != nil, on: flow.on, frozen: flow.frozen, ready: model.syncReady && model.hasScanned)) {
            if !flow.frozen && model.syncReady && model.hasScanned && model.data.pendingShare == nil { await setup.countFonts(model) }
        }
        .task(id: Search(picks: setup.picks, on: flow.on, frozen: flow.frozen, ready: model.syncReady && setup.working == nil && model.waitingForLibrary == nil)) {
            guard model.syncReady, setup.working == nil, model.waitingForLibrary == nil else { return }
            var quick = false
            while !Task.isCancelled {
                if !flow.frozen && model.syncReady && setup.working == nil && flow.question == nil && model.waitingForLibrary == nil {
                    await setup.refresh(model, quick: quick)
                    quick = true
                }
                do { try await Task.sleep(for: .seconds(60)) } catch { return }
            }
        }
    }

    @ViewBuilder private var destinations: some View {
        @Bindable var setup = setup
        if !model.syncReady && !model.officeAvailable {
            Text("Sync needs a writable library. Close any other copy of Cicero and reopen this one.")
        } else {
            Section {
                LabeledContent {
                    Button(setup.selected?.library == true ? String(localized: "Join") : String(localized: "Turn On")) {
                        if let row = setup.selected { model.afterExchange { setup.begin(row, on: model) } }
                    }
                    .disabled(waiting || !setup.loaded || setup.selected == nil || setup.selected?.library != true && !setup.counted)
                } label: {
                    Text("Sync across Macs")
                    if let row = setup.selected, row.library {
                        let found = row.detail.isEmpty ? String(localized: "Cicero found your library.") : String(localized: "Cicero found your library with \(row.detail).")
                        Text(found + " " + String(localized: "Nothing on this Mac gets lost, and no font turns on or off."))
                    } else {
                        Text("The same fonts, folders, tags, ratings and notes on all your Macs. Turn a font on or off on one Mac and the others follow.")
                    }
                    if let message = setup.message { Text(message).foregroundStyle(.orange) }
                    if flow.blocked { Text("Something is still open or running in the main window. Finish it, then try again.").foregroundStyle(.orange) }
                }
                if setup.loaded {
                    LabeledContent {
                        PopUpPicker(options: setup.rows.map { (title: title($0), value: Optional($0.id)) } + [(title: String(localized: "Another Folder"), value: nil)],
                                    selection: Binding(get: { setup.selected?.id }, set: { id in
                                        if let row = setup.rows.first(where: { $0.id == id }) { setup.select(row) } else { setup.choose() }
                                    }))
                            .id(setup.picks)
                    } label: {
                        Text("Cicero’s Library")
                        if let row = setup.selected { Text(SyncPlace.displayPath((row.library ? row.place.url : row.folder).path)) }
                    }
                    if setup.selected?.library != true, !setup.fonts.isEmpty, !resuming {
                        let count = setup.fonts.count
                        Toggle(isOn: $setup.share) {
                            Text(count == 1 ? String(localized: "Also sync the font in your Fonts folder") : String(localized: "Also sync the \(count.plain) fonts in your Fonts folder"))
                            Text(count == 1 ? "It moves to the library and stays active on this Mac." : "They move to the library and stay active on this Mac.")
                        }
                    }
                }
            } footer: {
                if setup.loaded, !setup.rows.contains(where: \.library) {
                    Text("Already syncing on another Mac? Its library shows up here once it has arrived.")
                }
            }
            .disabled(setup.pendingClick)
            if let problem { issue(problem) }
        }
    }

    private func title(_ row: SyncOptions.Row) -> String {
        let name = row.library ? String(localized: "Your library in \(row.place.name)") : row.place.name
        if setup.rows.contains(where: { $0.id != row.id && $0.place.name == row.place.name && $0.library == row.library }) {
            return name + " (\(SyncPlace.displayPath(row.id)))"
        }
        return name
    }

    private var resuming: Bool {
        setup.selected?.resuming == true
    }

    @ViewBuilder private var personalFonts: some View {
        let count = setup.fonts.count
        let offer = model.data.pendingShare
        if offer != nil || count > 0 || setup.unreadable || setup.shareSummary != nil {
            LabeledContent {
                if let offer {
                    if offer.paused {
                        HStack {
                            Button("Resume") { model.continueSharing() }
                            Button("Stop") { Task { _ = await model.finishShare(stopping: true) } }
                        }.disabled(setup.sharing != nil || model.transferProgress != nil || setup.finishingShare)
                    } else {
                        Button("Pause") { model.pauseSharingFonts() }.disabled(setup.finishingShare)
                    }
                } else if count > 0 {
                    Button("Share") {
                        model.afterExchange {
                            guard let root = model.data.fontLibrary?.url, model.canStartSync, model.syncOn else { return }
                            Task { _ = await model.prepareShare(in: root, joining: false) }
                        }
                    }.disabled(waiting)
                }
            } label: {
                Text("Fonts on this Mac")
                if let offer {
                    let done = min(offer.total, max(offer.done, setup.shareProgress))
                    if offer.paused { Text("Paused at \(offer.done.plain) of \(offer.total.plain)") }
                    else if offer.waiting { Text("Waiting for fonts to download before sharing.") }
                    else { Text("Sharing \(done.plain) of \(offer.total.plain)…") }
                } else {
                    if let summary = setup.shareSummary {
                        Text(summary).foregroundStyle(setup.shareWarning ? Color.orange : Color.secondary)
                    }
                    if count > 0, setup.formerCount == count {
                        Text(count == 1 ? String(localized: "1 font in your earlier Cicero Library isn’t synced yet.") : String(localized: "\(count.plain) fonts in your earlier Cicero Library aren’t synced yet."))
                    } else if setup.formerCount > 0 {
                        Text("\(count.plain) fonts on this Mac aren’t synced yet.")
                    } else if count > 0 {
                        Text(count == 1 ? String(localized: "1 font in your Fonts folder isn’t synced yet.") : String(localized: "\(count.plain) fonts in your Fonts folder aren’t synced yet."))
                    }
                    if setup.unreadable {
                        Text("Some fonts couldn’t be read. Check the files and try again.").foregroundStyle(.orange)
                    }
                }
            }
        }
    }

    @ViewBuilder private var connected: some View {
        Section {
            LabeledContent {
                Button("Turn Off") { model.afterExchange { model.turnOffSync() } }.disabled(waiting)
            } label: {
                Text("Sync across Macs")
                if problem == nil {
                    let state = model.syncIndicator ?? .waiting
                    Text(state == .synced ? model.syncDetail ?? state.title(in: model.data.fontLibraryPath) : state.title(in: model.data.fontLibraryPath))
                    if !model.failedRegistrations.isEmpty {
                        Text("Some synced fonts couldn’t be reactivated.")
                        Button("Try Again") {
                            for path in model.failedRegistrations { model.versionRetries[path] = nil }
                            model.failedRegistrations.removeAll()
                            model.rescanQuietly()
                        }
                    }
                    if let failure = model.sharedFailure { Text(failure) }
                } else if let date = flow.lastExchange { Text("Last synced: \(AppModel.syncTime(date))") }
                if model.data.smartSets.contains(where: { $0.leafRules.contains(where: { $0.field == .folder }) }) {
                    Text("Smart Folder location rules may only work on the Mac that created them.")
                }
                if flow.blocked, model.data.pendingShare?.paused != false {
                    Text(flow.automatic ? "Sync continues once you finish editing in the main window."
                        : "Something is still open or running in the main window. Finish it, then try again.")
                }
            }
            let waitingShare = model.data.pendingShare?.waiting == true && model.data.pendingShare?.ending != true
            if problem == nil, model.sharedTask == nil, model.data.pendingShare?.paused != true || setup.sharing == nil, model.syncIndicator == .fonts || waitingShare {
                LabeledContent("Fonts not downloaded") {
                    Button("Download") {
                        if waitingShare {
                            model.continueSharing(download: true)
                        } else { model.downloadOnlineOnlyFonts(in: DownloadScope(folder: WatchedFolder.fontLibraryID)) }
                    }
                }
            }
            if model.syncOn && !model.versionBlocks.isEmpty {
                Button("Waiting to Update") {
                    model.selectSidebarItems([.problems])
                    model.showLibraryWindow()
                }
            }
            if problem != .folderMissing { LibrarySettingsRow() }
            personalFonts
            Toggle(isOn: Binding(get: { model.activeSync }, set: { model.changeActiveSync($0) })) {
                Text("Sync active fonts")
                Text("Turn fonts on and off on this Mac when you change them on another Mac.")
            }.disabled(waiting)
            if !model.activePrompt.isEmpty {
                LabeledContent {
                    Button("Turn On") { model.followActive(approved: true) }
                    Button { model.followActive(dismiss: true) } label: { Image(systemName: "xmark") }
                } label: {
                    Text("New active fonts")
                    let count = ActiveFont.families(model.activePrompt)
                    let sender = model.activeSender(model.activePrompt)
                    if count == 1 { Text("1 font was turned on on \(sender).") }
                    else { Text("\(count.plain) fonts were turned on on \(sender).") }
                }.disabled(waiting)
            }
        }
        if let problem { issue(problem) }
        Section("Macs") {
            LabeledContent(AppModel.computer) { Text("This Mac") }
            ForEach(flow.macs) { mac in
                LabeledContent(mac.name) {
                    if let date = mac.changed { Text("Last synced: \(AppModel.syncTime(date))") }
                    Button("Remove") { removing = mac }.disabled(waiting || problem != nil || !model.versionsExchanged)
                }
            }
            if flow.macs.isEmpty && problem == nil {
                LabeledContent {} label: {
                    Text("Add your other Mac")
                    Text("Open Cicero there and go to Preferences → Sync. It finds this library by itself.")
                }
            }
        }
        ForEach(setup.rows.filter { $0.library && $0.id != model.data.fontLibraryPath }) { row in
            LabeledContent {
                Button("Join") { model.afterExchange { setup.begin(row, on: model) } }.disabled(waiting)
            } label: {
                Text("Cicero found another library")
                Text(row.macs.isEmpty ? SyncPlace.displayPath(row.id) : row.macs.listed() + " · " + SyncPlace.displayPath(row.id))
            }
        }
        damage
        if let message = setup.message { Text(message).foregroundStyle(.orange) }
    }

    private var canStartFresh: Bool {
        guard let current = model.data.fontLibrary?.path else { return false }
        return flow.groupFolder == nil || flow.groupFolder?.path == current
    }

    @ViewBuilder private func issue(_ issue: LibrarySync.Problem) -> some View {
        Section {
            LabeledContent {
                switch issue {
                case .folderMissing, .otherLibrary:
                    if issue == .folderMissing, canStartFresh { Button("Start Fresh") { run(.fresh) } }
                    Button("Choose Folder") { model.afterExchange { model.changeFontLibrary(reconnect: flow.on) } }
                case .damagedFile:
                    if canStartFresh { Button("Start Fresh") { run(.fresh) } }
                    if let file = flow.damaged.keys.sorted().first, let root = flow.groupFolder ?? model.data.fontLibrary?.url {
                        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([root.appendingPathComponent("Cicero Sync").appendingPathComponent(file)]) }
                    }
                case .needsJoin, .removed: Button("Join Again") { model.afterExchange { model.retrySync() } }
                case .noAccess: Button("Open System Settings") { model.openFilesAndFoldersSettings() }
                case .largeDeletion: Button("Review Deletions") { flow.review() }
                case .newerVersion: EmptyView()
                default: Button("Try Again") { model.afterExchange { model.retrySync() } }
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
        model.afterExchange { Task { await model.runSync(action) } }
    }

    @ViewBuilder private var damage: some View {
        if flow.on {
            ForEach(flow.status == .problem(.damagedFile) ? [] : flow.damaged.keys.sorted(), id: \.self) { file in
                if let id = flow.damageIDs[file], !dismissed.components(separatedBy: "\n").contains(id), let url = model.data.fontLibrary?.url {
                    LabeledContent {
                        Button(String(localized: "Show in Finder")) { NSWorkspace.shared.activateFileViewerSelecting([url.appendingPathComponent("Cicero Sync").appendingPathComponent(file)]) }
                        Button(String(localized: "Dismiss")) { dismissed += "\n" + id }
                    } label: {
                        let name = flow.damaged[file, default: ""]
                        Text(name.isEmpty ? String(localized: "A sync file is damaged. Open Cicero on your other Mac to repair it.") : String(localized: "The sync file of “\(name)” is damaged. Open Cicero on that Mac to repair it."))
                    }
                }
            }
        }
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
        if let n = counts["foundry"], n > 0 { parts.append(n == 1 ? String(localized: "1 foundry") : String(localized: "\(n.plain) foundries")) }
        if let n = counts["other"], n > 0 { parts.append(n == 1 ? String(localized: "1 other item") : String(localized: "\(n.plain) other items")) }
        return parts.listed()
    }

    var body: some View {
        @Bindable var flow = model.sync
        let other = flow.multiplePeers ? String(localized: "Other Macs") : String(localized: "Other Mac")
        VStack(alignment: .leading, spacing: 14) {
            if question.fresh {
                Text("Start fresh with this Mac?").font(.headline)
                Text("Your other Macs get this Mac’s fonts, folders and tags. They need to join again.")
            } else if !question.removed.isEmpty {
                Text("Remove \(amount(question.removed)) on all Macs?").font(.headline)
                Text("Keep the synced version to bring them back on this Mac.")
                let removals = question.removed.keys.sorted().map { amount([$0: question.removed[$0, default: 0]]) }.filter { !$0.isEmpty }
                JoinTable(rows: [], removals: removals, other: other, own: $flow.keepOwn)
            } else if question.differences.any {
                let rows = question.differences.rows
                Text("Which version do you want to keep?").font(.headline)
                Text(rows.count == 1 ? String(localized: "One thing is different on this Mac. Everything else is kept from both. Cicero saves a backup first.")
                    : String(localized: "\(rows.count.plain) things are different on this Mac. Everything else is kept from both. Cicero saves a backup first."))
                JoinTable(rows: rows, other: other, own: $flow.keepOwn)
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
                    Button("Join") { answer(flow.keepOwn) }.keyboardShortcut(.defaultAction)
                } else if flow.keepOwn {
                    Button("Remove on All Macs", role: .destructive) { answer(true) }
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

private struct JoinTable: View {
    @Environment(AppModel.self) private var model
    let rows: [SyncSession.Differences.Row]
    var removals = [String]()
    let other: String
    @Binding var own: Bool
    @State private var contentWidth: CGFloat?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Color.clear.frame(width: 158, height: 1)
                column(true) { Label { Text("This Mac") } icon: { SyncRadio(selected: own).frame(width: 16, height: 16).allowsHitTesting(false) } }
                column(false) { Label { Text(other) } icon: { SyncRadio(selected: !own).frame(width: 16, height: 16).allowsHitTesting(false) } }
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
                    ForEach(rows.indices, id: \.self) { i in
                        let row = rows[i]
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(row.name).lineLimit(1).help(row.name)
                                Text(row.kind.title).font(.caption).foregroundStyle(.secondary)
                            }
                            .frame(width: 158, alignment: .leading)
                            column(true) { value(row.local, row.kind) }
                            column(false) { value(row.synced, row.kind) }
                        }
                        .padding(.leading, 12)
                        .frame(height: 46)
                        .overlay(alignment: .bottom) { if i < rows.count - 1 { Divider() } }
                    }
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { contentWidth = $0 }
            }
            .frame(height: CGFloat(min(rows.count + removals.count, 6)) * 46)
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
        }.joined(separator: all ? String(localized: " and ") : String(localized: " or "))
    }
}
