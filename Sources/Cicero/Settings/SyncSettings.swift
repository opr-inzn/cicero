import CiceroCore
import SwiftUI

struct SyncSettings: View {
    @Environment(AppModel.self) private var model
    @AppStorage("sync.dismissed") private var dismissed = ""

    private var flow: SyncFlow { model.sync }
    private var waiting: Bool { flow.busy || model.job != nil || model.isWorking }

    var body: some View {
        @Bindable var flow = flow
        Toggle(isOn: Binding(get: { flow.on }, set: { run($0 ? .start : .stop) })) {
            Text("Sync across Macs")
            Text("Keep Cicero’s Library in a shared folder to sync fonts, tags, ratings, notes, folders, coverage sets and names. Active fonts, locations and settings stay on this Mac.")
        }
        .disabled(!flow.ready || waiting || (!flow.on && model.data.fontLibrary == nil))
        .sheet(item: $flow.question) { question in
            SyncChoice(question: question)
        }
        if model.data.fontLibrary == nil {
            Text("Turn on Cicero’s Library to sync.")
        } else if let message = model.syncMessage, case .problem(let problem) = flow.status {
            LabeledContent {
                switch problem {
                case .folderMissing, .otherLibrary:
                    Button("Choose Folder…") { model.changeFontLibrary(reconnect: flow.on) }
                    if problem == .folderMissing { Button("Start Fresh…") { run(.fresh) } }
                case .needsJoin:
                    Button("Join Again…") { model.retrySync() }
                case .noAccess:
                    Button("Files and Folders") { model.openFilesAndFoldersSettings() }
                case .largeDeletion:
                    Button("Review Deletions…") { flow.review() }
                case .newerVersion:
                    EmptyView()
                default:
                    Button("Try Again") { model.retrySync() }
                }
            } label: {
                Text(message).fixedSize(horizontal: false, vertical: true)
            }
            .disabled(waiting)
            if problem == .otherLibrary {
                ForEach(flow.groups.keys.sorted(by: { $0.uuidString < $1.uuidString }), id: \.self) { id in
                    LabeledContent(flow.groups[id, default: []].sorted().listed()) {
                        Button("Join This Library…") { run(.other(id)) }.disabled(waiting)
                    }
                }
            }
        } else if flow.on && !flow.damaged.keys.contains(where: { !dismissed.components(separatedBy: "\n").contains($0) }) {
            Text(flow.busy ? "Syncing…" : flow.lastExchange == nil ? "Waiting to sync" : "Up to date")
        }
        if flow.blocked { Text("Finish editing or wait for the current task, then try again.") }
        if flow.on {
            if let date = flow.lastExchange {
                LabeledContent("Last sync", value: date.formatted(date: .abbreviated, time: .standard))
            }
            if flow.status != .problem(.otherLibrary), !flow.macs.isEmpty { LabeledContent("Other Macs", value: flow.macs.listed()) }
            ForEach(flow.damaged.keys.sorted(), id: \.self) { file in
                if !dismissed.components(separatedBy: "\n").contains(file), let url = model.data.fontLibrary?.url {
                    LabeledContent {
                        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url.appendingPathComponent("Cicero Sync").appendingPathComponent(file)]) }
                        Button("Dismiss") { dismissed += "\n" + file }
                    } label: {
                        let name = flow.damaged[file, default: ""]
                        Text(name.isEmpty ? "A sync file is damaged. Open Cicero on the Mac that saved it." : "A sync file from “\(name)” is damaged. Open Cicero on that Mac.")
                    }
                }
            }
        }
    }

    private func run(_ action: SyncFlow.Action) { Task { await model.runSync(action) } }
}

private struct SyncChoice: View {
    @Environment(AppModel.self) private var model
    let question: SyncFlow.Question

    private func amount(_ counts: [String: Int]) -> String {
        let names = [("setName", "folder"), ("smartName", "smart folder"), ("tag", "tag"), ("rating", "rating"), ("note", "note"),
                     ("classification", "classification"), ("characterSet", "coverage set"), ("setFamily", "folder membership"),
                     ("setStyle", "style membership"), ("familyTag", "tag assignment"), ("other", "other item")]
        return names.compactMap { key, name -> String? in
            guard let count = counts[key], count > 0 else { return nil }
            return count == 1 ? "1 " + name : "\(count.plain) " + name + "s"
        }.listed()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if question.fresh {
                Text("Start a new synced library?").font(.headline)
                Text("This Mac’s setup becomes the new shared version. Other Macs must join it again.")
            } else if !question.removed.isEmpty {
                Text("Remove \(amount(question.removed)) on all Macs?").font(.headline)
                Text("Keep the synced version to bring them back on this Mac.")
            } else if question.differences.any {
                let d = question.differences
                let changes = amount(["rating": d.ratings, "note": d.notes, "other": d.others])
                Text("Some items differ between this Mac and the synced library").font(.headline)
                if d.notes + d.ratings + d.others == 1 {
                    Text("Everything only one Mac has is kept. For \(changes) that differs, choose which version to keep. After this, the latest change always wins. Cicero saves a backup of this Mac’s setup first.")
                } else {
                    Text("Everything only one Mac has is kept. For \(changes) that differ, choose which version to keep. After this, the latest change always wins. Cicero saves a backup of this Mac’s setup first.")
                }
            } else {
                Text("Join the other library in this folder?").font(.headline)
                Text("Everything only one Mac has is kept. Cicero saves a backup of this Mac’s setup first.")
            }
            if model.sync.blocked { Text("Finish editing or wait for the current task, then try again.") }
            HStack {
                Button("Cancel") { model.sync.question = nil }.keyboardShortcut(.cancelAction)
                Spacer()
                if question.fresh {
                    Button("Start Fresh") { answer(true) }
                } else if question.removed.isEmpty && !question.differences.any {
                    Button("Join") { answer(false) }
                } else {
                    Button("Keep Synced Version") { answer(false) }
                    if question.removed.isEmpty {
                        Button("Keep This Mac’s Version") { answer(true) }
                    } else {
                        Button("Remove on All Macs", role: .destructive) { answer(true) }
                    }
                }
            }
            .disabled(model.sync.busy)
        }
        .padding(24)
        .frame(width: 520)
    }

    private func answer(_ own: Bool) { Task { await model.runSync(.answer(own)) } }
}
