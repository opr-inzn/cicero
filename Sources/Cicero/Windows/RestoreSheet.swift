import CiceroCore
import SwiftUI

struct RestoreSheet: View {
    let contents: BackupContents
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var settings = true
    @State private var setup = AppModel.SetupRestore.replace
    @State private var turnsOffSync = false
    @State private var fonts = true
    @State private var isRestoring = false
    @State private var isStopping = false
    @State private var canStop = true
    @State private var progress: (done: Int, total: Int)?
    @State private var task: Task<Void, Never>?

    private var includesFonts: Bool { contents.manifest.includesFonts && contents.fontCount > 0 }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Restore the Backup from \(contents.manifest.created.formatted(date: .long, time: .omitted))?").font(.title2.bold())
                Text("Made with Cicero \(contents.manifest.appVersion) at \(contents.manifest.created.formatted(date: .omitted, time: .shortened)).")
                    .foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 10) {
                DetailToggle(String(localized: "Folders, locations and settings"), detail: settingsDetail, isOn: $settings)
                VStack(alignment: .leading, spacing: 6) {
                    Picker("Folders, locations and settings", selection: $setup) {
                        Text("Merge with this Mac’s setup").tag(AppModel.SetupRestore.merge)
                        Text("Replace this Mac’s setup").tag(AppModel.SetupRestore.replace)
                    }
                    .pickerStyle(.radioGroup)
                    .labelsHidden()
                    Text(setupDetail).font(.callout).foregroundStyle(.secondary)
                }
                .padding(.leading, 20)
                .disabled(!settings)
                if includesFonts {
                    DetailToggle(String(localized: "Font files"), detail: fontsDetail, isOn: $fonts)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .disabled(isRestoring)
            if isRestoring {
                VStack(alignment: .leading, spacing: 4) {
                    if isStopping {
                        ProgressView()
                        Text("Stopping…")
                    } else if let progress {
                        ProgressView(value: Double(progress.done), total: Double(max(progress.total, 1)))
                        Text("Restoring fonts, \(progress.done.plain) of \(progress.total.plain)…")
                    } else {
                        ProgressView()
                        Text("Restoring…")
                    }
                }
                .progressViewStyle(.linear)
                .font(.callout)
                .foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                // While restoring, the task closes the sheet once it has stopped: closing it discards the unzipped folder, which a copy may still be reading.
                Button("Cancel", role: .cancel) {
                    if let task {
                        guard canStop else { return }
                        isStopping = true
                        task.cancel()
                    } else {
                        dismiss()
                    }
                }
                .disabled(isStopping || !canStop)
                Button(settings && setup == .merge ? "Merge" : "Restore") { restore() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(isRestoring || (!settings && !(fonts && includesFonts)))
            }
        }
        .padding(20)
        .frame(width: 520)
        .interactiveDismissDisabled(isRestoring)
        .onChange(of: model.syncOn, initial: true) { if !isRestoring { turnsOffSync = model.syncOn } }
        .onDisappear { if !isRestoring { contents.discard() } }
    }

    private var settingsDetail: String {
        let data = contents.userData
        var parts = AppModel.settingsCounts(sets: data.sets.count, smartSets: data.smartSets.count, tags: data.tags.count, locations: data.folders.count)
        if case let n = data.fontFiles.count, n > 0 { parts.append(n == 1 ? String(localized: "1 added font") : String(localized: "\(n.plain) added fonts")) }
        if case let n = data.customCharacterSets.count, n > 0 { parts.append(n == 1 ? String(localized: "1 coverage set") : String(localized: "\(n.plain) coverage sets")) }
        return parts.isEmpty ? String(localized: "No folders or locations, just settings.") : parts.listed() + "."
    }

    private var setupDetail: String {
        let effect = switch setup {
        case .merge: String(localized: "Adds what this Mac doesn’t have, also things you deleted here. Where both differ, this Mac’s version stays, and so do its settings.")
        case .replace: String(localized: "This Mac gets the backup’s folders, locations and settings instead of its own.")
                + (turnsOffSync ? " " + String(localized: "Sync is turned off on this Mac first.") : "")
        }
        return effect + " " + String(localized: "Your current setup is saved first, in ~/Library/Application Support/Cicero/Backups.")
    }

    private var fontsDetail: String {
        contents.fontCount == 1 ? String(localized: "1 file. Restores each file to its original location unless a file is already there.")
            : String(localized: "\(contents.fontCount.plain) files. Restores each file to its original location unless a file is already there.")
    }

    private func restore() {
        let includeFonts = fonts && includesFonts, setup = setup
        isRestoring = true
        progress = includeFonts ? (0, contents.fontCount) : nil
        task = Task {
            await model.restore(contents, setup: settings ? setup : nil, fonts: includeFonts, progress: { done, total in
                Task { @MainActor in progress = (done, total) }
            }, commit: {
                guard !isStopping else { return false }
                canStop = false
                return true
            })
            contents.discard()
            dismiss()
        }
    }
}
