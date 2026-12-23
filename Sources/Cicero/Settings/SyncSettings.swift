import CiceroCore
import SwiftUI

struct SyncSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Toggle(isOn: Binding(get: { model.syncOn }, set: { on in
            Task {
                if on { await model.startSync() } else { await model.stopSync() }
            }
        })) {
            Text("Sync across Macs")
            Text("Keep Cicero’s Library in a shared folder to sync fonts, tags, ratings, notes, folders, coverage sets and names. Active fonts, locations and settings stay on this Mac.")
        }
        .disabled(!model.syncReady || model.syncBusy || model.job != nil || model.isWorking || model.data.fontLibrary == nil)
        .sheet(item: $model.syncQuestion) { question in
            VStack(alignment: .leading, spacing: 16) {
                if let count = question.removed {
                    Text("Remove \(count.plain) items on all Macs?").font(.headline)
                    Text("Keep the synced version to bring them back on this Mac.")
                } else {
                    Text(question.replacingLibrary ? "Join the other library in this folder?" : "Which version do you want to keep?").font(.headline)
                    Text("Only items that differ need a choice. Cicero keeps everything else and saves this Mac’s setup in Backups first.")
                }
                HStack {
                    Button("Cancel") { model.syncQuestion = nil }.keyboardShortcut(.cancelAction)
                    Spacer()
                    Button("Keep Synced Version") { model.answerSync(question, own: false) }
                    if question.removed == nil {
                        Button("Keep This Mac’s Version") { model.answerSync(question, own: true) }
                    } else {
                        Button("Remove on All Macs", role: .destructive) { model.answerSync(question, own: true) }
                    }
                }
            }
            .padding(24)
            .frame(width: 520)
        }
        if let message = model.syncMessage, case .problem(let problem) = model.syncStatus {
            LabeledContent {
                switch problem {
                case .folderMissing, .otherLibrary:
                    Button("Choose Folder…") { model.changeFontLibrary(reconnect: model.syncOn) }
                    if problem == .otherLibrary {
                        Button("Join Other Library…") { Task { await model.startSync(replacingLibrary: true) } }
                    }
                case .needsJoin:
                    Button("Join Again…") { model.retrySync() }
                case .newerVersion, .largeDeletion:
                    EmptyView()
                default:
                    Button("Try Again") { model.retrySync() }
                }
            } label: {
                Text(message).fixedSize(horizontal: false, vertical: true)
            }
            .disabled(model.syncBusy || model.job != nil || model.isWorking)
        } else if model.syncOn {
            Text(model.syncBusy ? "Syncing…" : model.lastExchange == nil ? "Waiting to sync" : "Up to date")
        } else if model.data.fontLibrary == nil {
            Text("Turn on Cicero’s Library to sync.")
        }
        if model.syncOn {
            if case .problem(.largeDeletion(let count)) = model.syncStatus {
                LabeledContent("Sync paused") {
                    Button("Review Deletions…") { model.syncQuestion = SyncQuestion(revision: model.syncCheckedRevision, removed: count) }
                }
                .disabled(model.syncBusy || model.syncCheckedRevision != model.syncRevision)
            }
            if let date = model.lastExchange {
                LabeledContent("Last sync", value: date.formatted(date: .abbreviated, time: .standard))
            }
            if !model.syncMacs.isEmpty {
                LabeledContent("Other Macs", value: model.syncMacs.listed())
            }
        }
    }
}
