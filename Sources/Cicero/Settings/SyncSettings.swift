import CiceroCore
import SwiftUI
import SystemConfiguration

struct SyncSettings: View {
    @Environment(AppModel.self) private var model
    @AppStorage("sync.dismissed") private var dismissed = ""

    private var flow: SyncFlow { model.sync }
    private var setup: SyncOptions { model.syncOptions }
    private var waiting: Bool { setup.working != nil || !model.canStartSync }
    private var problem: LibrarySync.Problem? {
        if case .problem(let issue) = flow.status { return issue }
        return nil
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                if !flow.on || setup.working != nil || model.waitingForLibrary != nil {
                    VStack(spacing: 8) {
                        Image(systemName: "arrow.triangle.2.circlepath")
                            .font(.system(size: 26, weight: .medium)).foregroundStyle(.white)
                            .frame(width: 52, height: 52).background(Color.accentColor, in: RoundedRectangle(cornerRadius: 13))
                        Text("Sync your Macs").font(.title2.bold())
                        Text("The same fonts, folders, tags, ratings and notes on all your Macs. Each Mac keeps its own active fonts.")
                            .foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 450)
                    }
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
                }
                if let path = model.waitingForLibrary {
                    let name = SyncPlace.providerName(for: path) ?? (path as NSString).lastPathComponent
                    Section {
                        LabeledContent {
                            Button("Stop Waiting") { model.stopWaitingForLibrary() }.disabled(flow.busy)
                        } label: { Text("Waiting for your library to arrive in \(name)") }
                    } footer: { Text("You can close this window and keep working.") }
                } else if let working = setup.working {
                    Section {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text(working)
                                Spacer()
                                if model.transferProgress != nil {
                                    Button("Cancel") { model.cancelTransfer() }.disabled(model.transferCancelled)
                                } else { ProgressView().controlSize(.small) }
                            }
                            if let p = model.transferProgress {
                                ProgressView(value: Double(p.done), total: Double(max(1, p.total)))
                                Text("\(p.done.plain) of \(p.total.plain)").foregroundStyle(.secondary)
                            }
                        }
                    } footer: { Text("You can close this window and keep working.") }
                } else {
                    if let problem { issue(problem) }
                    if flow.on { connected } else { destinations }
                    if let message = setup.message { Text(message).foregroundStyle(.secondary) }
                }
                if flow.blocked {
                    Text(flow.on && flow.question == nil
                        ? String(localized: "Sync continues once you finish editing in the main window.")
                        : String(localized: "Something is still open or running in the main window. Finish it, then try again."))
                }
            }
            .formStyle(.grouped)
            if setup.working == nil, model.waitingForLibrary == nil, flow.question == nil {
                HStack {
                    if problem != nil && flow.on { Button("Turn Off Sync") { run(.stop) } }
                    if problem == .folderMissing || problem == .damagedFile { Button("Start Fresh") { run(.fresh) } }
                    Spacer()
                    if !flow.on && setup.loaded {
                        Button(setup.selected?.library == true ? String(localized: "Join") : String(localized: "Turn On Sync")) {
                            if let row = setup.selected { setup.begin(row, on: model) }
                        }
                        .keyboardShortcut(.defaultAction)
                        .disabled(setup.selected == nil)
                    }
                }
                .disabled(waiting)
                .padding(.horizontal, 20).padding(.bottom, 16)
            }
        }
        .onDisappear { setup.pointing = false }
        .sheet(item: Binding(get: { flow.question }, set: { _ in })) { question in
            SyncChoice(question: question)
                .id(question.id)
                .interactiveDismissDisabled()
                .onAppear {
                    if setup.answerID != question.id {
                        setup.own = false
                        setup.answerID = question.id
                    }
                }
        }
        .task(id: [flow.on, model.syncReady, setup.working != nil, model.waitingForLibrary != nil]) {
            guard model.syncReady, setup.working == nil, model.waitingForLibrary == nil else { return }
            while !Task.isCancelled {
                if model.syncReady && setup.working == nil && flow.question == nil && model.waitingForLibrary == nil {
                    await setup.refresh(model)
                }
                do { try await Task.sleep(for: .seconds(8)) } catch { return }
            }
        }
    }

    @ViewBuilder private var destinations: some View {
        @Bindable var setup = setup
        if !model.syncReady && !model.officeAvailable {
            Text("Sync needs a writable library. Close any other copy of Cicero and reopen this one.")
        } else if !setup.loaded {
            ProgressView("Looking for your library").controlSize(.small)
        } else {
            let found = setup.rows.contains(where: \.library)
            Section {
                ForEach(setup.rows) { row in
                    Button { setup.select(row) } label: {
                        HStack(spacing: 10) {
                            Image(nsImage: NSWorkspace.shared.icon(forFile: row.id)).resizable().frame(width: 28, height: 28)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(row.library ? String(localized: "Your library in \(row.place.name)") : row.place.name)
                                if !row.service || row.library {
                                    Text(row.library && !row.detail.isEmpty && setup.manual == nil ? row.detail : SyncPlace.displayPath(row.id))
                                        .font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).help(row.id)
                                }
                            }
                            Spacer()
                            radio(row.id == setup.selected?.id)
                        }.frame(minHeight: 36).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .listRowBackground(row.id == setup.selected?.id ? Color.accentColor.opacity(0.10) : Color.clear)
                }
                Button { setup.choose(model) } label: {
                    HStack(spacing: 10) {
                        icon("folder", .gray)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Another folder")
                            Text(found ? "Start a new library, or choose one Cicero didn’t find." : "On a server, for example.")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                        Spacer()
                        radio(false)
                    }.frame(minHeight: 36).contentShape(Rectangle())
                }.buttonStyle(.plain)
            } header: {
                Text(found ? "Cicero found your library" : "Where should your library be?")
            } footer: {
                if setup.selected?.library == true { Text("Nothing on this Mac gets lost. The new fonts are off at first, so you turn on what you need.") }
                else if !found { Text("Already syncing on another Mac? Its library shows up here once it has arrived.") }
            }
            .onHover { setup.pointing = $0 }
            if setup.selected?.library != true, !setup.fonts.isEmpty, !resuming {
                let count = setup.fonts.count
                Toggle(isOn: $setup.share) {
                    Text(count == 1 ? String(localized: "Also sync the font in your Fonts folder") : String(localized: "Also sync the \(count.plain) fonts in your Fonts folder"))
                    Text(count == 1 ? "It moves to the library and stays active on this Mac." : "They move to the library and stay active on this Mac.")
                }.toggleStyle(.switch)
            }
        }
    }

    private var resuming: Bool {
        setup.selected?.id == model.data.fontLibrary?.path && UserDefaults.standard.bool(forKey: "sync.hasRecord")
    }

    private func radio(_ selected: Bool) -> some View {
        SyncRadio(selected: selected).frame(width: 16, height: 16).allowsHitTesting(false)
    }

    private func icon(_ symbol: String, _ color: Color) -> some View {
        Image(systemName: symbol).foregroundStyle(.white).frame(width: 28, height: 28)
            .background(color, in: RoundedRectangle(cornerRadius: 7))
    }

    @ViewBuilder private var connected: some View {
        if problem == nil {
            Section {
                HStack(spacing: 10) {
                    icon("checkmark", .green)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Sync is on").font(.headline)
                        let state = model.syncIndicator ?? .waiting
                        Text(state == .synced ? model.syncDetail ?? state.title(in: model.data.fontLibraryPath) : state.title(in: model.data.fontLibraryPath))
                            .foregroundStyle(.secondary)
                        if let failure = model.sharedFailure { Text(failure).foregroundStyle(.secondary) }
                    }
                    Spacer()
                    if model.syncIndicator == .fonts {
                        Button("Download") { model.downloadOnlineOnlyFonts(in: DownloadScope(folder: WatchedFolder.fontLibraryID)) }
                    }
                    Toggle("Sync", isOn: Binding(get: { flow.on }, set: { if !$0 { run(.stop) } }))
                        .labelsHidden().toggleStyle(.switch).disabled(waiting)
                }
            }
        }
        Section("Macs") {
            HStack(spacing: 10) {
                icon("laptopcomputer", .gray)
                VStack(alignment: .leading) {
                    HStack {
                        Text(SCDynamicStoreCopyComputerName(nil, nil) as String? ?? ProcessInfo.processInfo.hostName)
                        Text("This Mac").font(.caption).foregroundStyle(.secondary).padding(.horizontal, 6).background(.quaternary, in: Capsule())
                    }
                    if problem != nil, let date = flow.lastExchange { Text("Last synced: \(time(date))").foregroundStyle(.secondary) }
                }
            }
            ForEach(flow.macs) { mac in
                HStack(spacing: 10) {
                    icon("laptopcomputer", .gray)
                    VStack(alignment: .leading) {
                        Text(mac.name)
                        if let date = mac.changed { Text("Last change: \(time(date))").foregroundStyle(.secondary) }
                    }
                }
            }
            if flow.macs.isEmpty && problem == nil {
                HStack(spacing: 10) {
                    icon("plus", .blue)
                    VStack(alignment: .leading) {
                        Text("Add your other Mac")
                        Text("Open Cicero there and go to Preferences → Sync. It finds this library by itself.").foregroundStyle(.secondary)
                    }
                }
            }
        }
        if problem != .folderMissing {
            Section("Library") { LibrarySettingsRow() }
        }
        ForEach(setup.rows.filter { $0.library && $0.id != model.data.fontLibraryPath }) { row in
            LabeledContent {
                Button("Join") { setup.begin(row, on: model) }.disabled(waiting)
            } label: {
                Text("Cicero found another library")
                Text(row.macs.isEmpty ? SyncPlace.displayPath(row.id) : row.macs.listed() + " · " + SyncPlace.displayPath(row.id))
            }
        }
        damage
    }

    private func time(_ date: Date) -> String {
        date.formatted(date: Calendar.current.isDateInToday(date) ? .omitted : .abbreviated, time: .shortened)
    }

    @ViewBuilder private func issue(_ issue: LibrarySync.Problem) -> some View {
        Section {
            HStack(spacing: 10) {
                icon("exclamationmark.triangle", .orange)
                VStack(alignment: .leading, spacing: 3) {
                    if issue == .folderMissing {
                        Text("Can’t find your library").font(.headline).foregroundStyle(.orange)
                        let path = SyncPlace.displayPath(model.data.fontLibraryPath)
                        if let provider = SyncPlace.providerName(for: model.data.fontLibraryPath) {
                            Text("It was in \(path). Open \(provider), or choose the folder if it moved. Your active fonts keep working.")
                        } else { Text(model.syncMessage(for: issue)) }
                    } else { Text(model.syncMessage(for: issue)).foregroundStyle(.orange) }
                }.fixedSize(horizontal: false, vertical: true)
                Spacer()
                switch issue {
                case .folderMissing, .otherLibrary:
                    Button("Choose Folder") { model.changeFontLibrary(reconnect: flow.on) }
                case .damagedFile:
                    if let file = flow.damaged.keys.sorted().first, let root = model.data.fontLibrary?.url {
                        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([root.appendingPathComponent("Cicero Sync").appendingPathComponent(file)]) }
                    }
                case .needsJoin: Button("Join Again") { model.retrySync() }
                case .noAccess: Button("Open System Settings") { model.openFilesAndFoldersSettings() }
                case .largeDeletion: Button("Review Deletions") { flow.review() }
                case .newerVersion: EmptyView()
                default: Button("Try Again") { model.retrySync() }
                }
            }
            if issue == .otherLibrary {
                ForEach(flow.groups.keys.sorted(by: { $0.uuidString < $1.uuidString }), id: \.self) { id in
                    LabeledContent {
                        Button("Join") {
                            setup.questionMacs = flow.groups[id, default: []]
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
        Task { await model.runSync(action) }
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
        @Bindable var setup = model.syncOptions
        let other = setup.questionMacs.count > 1 || model.sync.macs.count > 1 ? String(localized: "Other Macs") : String(localized: "Other Mac")
        VStack(alignment: .leading, spacing: 14) {
            if question.fresh {
                Text("Start fresh with this Mac?").font(.headline)
                Text("Your other Macs get this Mac’s fonts, folders and tags. They need to join again.")
            } else if !question.removed.isEmpty {
                Text("Remove \(amount(question.removed)) on all Macs?").font(.headline)
                Text("Keep the synced version to bring them back on this Mac.")
                let removals = question.removed.keys.sorted().map { amount([$0: question.removed[$0, default: 0]]) }.filter { !$0.isEmpty }
                JoinTable(rows: [], removals: removals, other: other, own: $setup.own)
            } else if question.differences.any {
                let rows = question.differences.rows
                Text("Which version do you want to keep?").font(.headline)
                Text(rows.count == 1 ? String(localized: "One thing is different on this Mac. Everything else is kept from both. Cicero saves a backup first.")
                    : String(localized: "\(rows.count.plain) things are different on this Mac. Everything else is kept from both. Cicero saves a backup first."))
                JoinTable(rows: rows, other: other, own: $setup.own)
            } else {
                Text("Join the other library in this folder?").font(.headline)
                Text("Everything only one Mac has is kept. Cicero saves a backup of this Mac’s setup first.")
            }
            if model.sync.blocked { Text("Something is still open or running in the main window. Finish it, then try again.") }
            HStack {
                Button("Cancel") { model.sync.question = nil }.keyboardShortcut(.cancelAction)
                Spacer()
                if question.fresh {
                    Button("Start Fresh") { answer(true) }
                } else if question.removed.isEmpty {
                    Button("Join") { answer(setup.own) }.keyboardShortcut(.defaultAction)
                } else if setup.own {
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
            .padding(.horizontal, 12).padding(.vertical, 7)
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
                        .padding(.horizontal, 12)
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
                        .padding(.horizontal, 12)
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
            content().padding(.horizontal, 8).frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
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
