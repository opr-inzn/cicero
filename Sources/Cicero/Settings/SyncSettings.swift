import CiceroCore
import SwiftUI

struct SyncSettings: View {
    @Environment(AppModel.self) private var model
    @AppStorage("sync.dismissed") private var dismissed = ""

    @State private var setup = false
    @State private var checking = false

    private var flow: SyncFlow { model.sync }
    private var waiting: Bool { checking || flow.busy || model.job != nil || model.isWorking || model.trashPlan != nil }

    var body: some View {
        if let path = model.waitingForLibrary {
            LabeledContent {
                Button(String(localized: "Stop Waiting")) { model.stopWaitingForLibrary() }
            } label: {
                Text(String(localized: "Waiting for Cicero’s Library to arrive in “\((SyncPlace.displayPath(path) as NSString).lastPathComponent)”."))
            }
        }
        Group {
            if flow.on || UserDefaults.standard.bool(forKey: "sync.hasRecord") && model.data.fontLibrary != nil {
                Toggle(isOn: Binding(get: { flow.on }, set: { run($0 ? .start : .stop) })) {
                    Text(String(localized: "Sync across Macs"))
                    if flow.on && flow.status == .problem(.folderMissing) {
                        Text(String(localized: "Can’t find Cicero’s Library. Your changes are kept and sync once it’s back."))
                    } else if flow.on && model.syncMessage == nil {
                        let state = flow.busy ? String(localized: "Syncing…") : flow.lastExchange == nil ? String(localized: "Waiting to sync") : String(localized: "Up to date")
                        let time = flow.lastExchange.map { $0.formatted(.relative(presentation: .named)) }
                        let macs = flow.macs.isEmpty ? nil : String(localized: "with \(flow.macs.listed())")
                        Text([state, time, macs].compactMap { $0 }.joined(separator: " · "))
                    }
                }
            } else {
                LabeledContent {
                    Button(String(localized: "Set Up Sync…")) { setup = true }
                } label: {
                    Text(String(localized: "Sync across Macs"))
                    Text(String(localized: "Same fonts, folders, tags, ratings and notes on all your Macs. Each Mac keeps its own active fonts."))
                }
            }
        }
        .disabled(model.waitingForLibrary != nil || !model.syncReady || waiting)
        .sheet(isPresented: $setup) { SyncSetup() }
        .onAppear { flow.questionsVisible = true }
        .onDisappear { flow.questionsVisible = false }
        .sheet(item: Binding(get: { setup ? nil : flow.question }, set: { if !setup { flow.question = $0 } })) { question in
            SyncChoice(question: question)
        }
        if let message = model.syncMessage, case .problem(let problem) = flow.status {
            LabeledContent {
                switch problem {
                case .folderMissing, .otherLibrary:
                    Button(String(localized: "Choose Folder…")) { model.changeFontLibrary(reconnect: flow.on) }
                    if problem == .folderMissing { Button(String(localized: "Start Fresh…")) { run(.fresh) } }
                case .damagedFile:
                    if let file = flow.damaged.keys.sorted().first, let root = model.data.fontLibrary?.url {
                        Button(String(localized: "Show in Finder")) { NSWorkspace.shared.activateFileViewerSelecting([root.appendingPathComponent("Cicero Sync").appendingPathComponent(file)]) }
                    }
                    Button(String(localized: "Start Fresh…")) { run(.fresh) }
                case .needsJoin:
                    Button(String(localized: "Join Again…")) { model.retrySync() }
                case .noAccess:
                    Button(String(localized: "Open System Settings")) { model.openFilesAndFoldersSettings() }
                case .largeDeletion:
                    Button(String(localized: "Review Deletions…")) { flow.review() }
                case .newerVersion:
                    EmptyView()
                default:
                    Button(String(localized: "Try Again")) { model.retrySync() }
                }
            } label: {
                if problem == .folderMissing && flow.on {
                    Text(String(localized: "Cicero’s Library"))
                    let path = SyncPlace.displayPath(model.data.fontLibraryPath)
                    Text(String(localized: "It was in \(path). If it moved, choose its new folder."))
                } else {
                    Text(message).fixedSize(horizontal: false, vertical: true)
                }
            }
            .disabled(waiting)
            if problem == .otherLibrary {
                ForEach(flow.groups.keys.sorted(by: { $0.uuidString < $1.uuidString }), id: \.self) { id in
                    LabeledContent(flow.groups[id, default: []].sorted().listed()) {
                        Button(String(localized: "Join This Library…")) { run(.other(id)) }.disabled(waiting)
                    }
                }
            }
        }
        if flow.blocked { Text(String(localized: "Finish editing or wait for the current task, then try again.")) }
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

    private func run(_ action: SyncFlow.Action) {
        guard !waiting else { return }
        checking = true
        Task {
            defer { checking = false }
            if action == .start, let root = model.data.fontLibrary?.url {
                let arrival = await Task.detached { ActivationEngine.libraryArrival(in: root) }.value
                guard !flow.busy, model.job == nil, model.data.fontLibrary?.url == root else { return }
                switch arrival {
                case .problem(let issue):
                    flow.status = .problem(issue)
                    return model.showToast(model.syncMessage(for: issue))
                case .ambiguous:
                    return model.showToast(String(localized: "Choose one of the libraries inside this folder."))
                case .waiting: return model.waitForLibrary(root, joining: true)
                case .ready(let child) where child.path != root.path: return await model.runSync(.join(child))
                case .possible:
                    guard model.confirmLibraryDestination(root, starting: true) else { return }
                default: break
                }
            }
            await model.runSync(action)
        }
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
        if let n = counts["other"], n > 0 { parts.append(n == 1 ? String(localized: "1 other item") : String(localized: "\(n.plain) other items")) }
        return parts.listed()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if question.fresh {
                Text(String(localized: "Start fresh with this Mac?")).font(.headline)
                Text(String(localized: "Your other Macs get this Mac’s fonts, folders and tags. They need to join again."))
            } else if !question.removed.isEmpty {
                Text(String(localized: "Remove \(amount(question.removed)) on all Macs?")).font(.headline)
                Text(String(localized: "Keep the synced version to bring them back on this Mac."))
            } else if question.differences.any {
                let d = question.differences
                let changes = amount(["rating": d.ratings, "note": d.notes, "other": d.others])
                Text(String(localized: "Some items differ between this Mac and the synced library")).font(.headline)
                if d.notes + d.ratings + d.others == 1 {
                    Text(String(localized: "Everything only one Mac has is kept. For \(changes) that differs, choose which version to keep. After this, the latest change always wins. Cicero saves a backup of this Mac’s setup first."))
                } else {
                    Text(String(localized: "Everything only one Mac has is kept. For \(changes) that differ, choose which version to keep. After this, the latest change always wins. Cicero saves a backup of this Mac’s setup first."))
                }
            } else {
                Text(String(localized: "Join the other library in this folder?")).font(.headline)
                Text(String(localized: "Everything only one Mac has is kept. Cicero saves a backup of this Mac’s setup first."))
            }
            if model.sync.blocked { Text(String(localized: "Finish editing or wait for the current task, then try again.")) }
            HStack {
                Button(String(localized: "Cancel")) { model.sync.question = nil }.keyboardShortcut(.cancelAction)
                Spacer()
                if question.fresh {
                    Button(String(localized: "Start Fresh")) { answer(true) }
                } else if question.removed.isEmpty && !question.differences.any {
                    Button(String(localized: "Join")) { answer(false) }
                } else {
                    Button(String(localized: "Keep Synced Version")) { answer(false) }
                    if question.removed.isEmpty {
                        Button(String(localized: "Keep This Mac’s Version")) { answer(true) }
                    } else {
                        Button(String(localized: "Remove on All Macs"), role: .destructive) { answer(true) }
                    }
                }
            }
            .disabled(model.sync.busy)
        }
        .padding(24)
        .frame(width: 520)
    }

    private func answer(_ own: Bool) {
        Task {
            guard model.sync.question?.id == question.id, !model.sync.busy else { return }
            await model.runSync(.answer(own))
        }
    }
}
