import AppKit
import CiceroCore
import SwiftUI

extension View {
    func backupSheet(isPresented: Binding<Bool>) -> some View {
        sheet(isPresented: isPresented) { BackupSheet() }
    }
}

struct BackupSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var includeFonts = true
    @State private var fonts: [BackupFont]?
    @State private var step: Step?
    @State private var task: Task<Void, Never>?
    @State private var runID = UUID()
    @State private var isStopping = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Back Up Library").font(.title2.bold())
                Text("The backup has everything set up in Cicero: folders, smart folders, tags, ratings and notes, coverage sets, locations and added fonts, foundry names, the sidebar, and the settings for activation, system fonts, Adobe Fonts and Proofing.")
                    .foregroundStyle(.secondary)
            }
            DetailToggle(String(localized: "Include font files"), detail: fontsDetail, isOn: $includeFonts)
                .disabled(fonts?.isEmpty == true || step != nil)
            if let step {
                VStack(alignment: .leading, spacing: 4) {
                    switch step {
                    case _ where isStopping:
                        ProgressView()
                        Text("Stopping…")
                    case .downloading(let download):
                        if download.totalBytes > 0 {
                            ProgressView(value: Double(download.bytes), total: Double(download.totalBytes))
                        } else {
                            ProgressView(value: Double(download.files), total: Double(max(download.totalFiles, 1)))
                        }
                        Text(download.totalFiles == 1 ? "Downloading 1 font file…" : "Downloading \(download.files.plain) of \(download.totalFiles.plain) font files…")
                    case .starting(.copying(let done, let total)), .backingUp(.copying(let done, let total)):
                        ProgressView(value: Double(done), total: Double(max(total, 1)))
                        Text("Copying fonts, \(done.plain) of \(total.plain)…")
                    case .starting(.compressing), .backingUp(.compressing):
                        ProgressView()
                        Text("Compressing…")
                    }
                }
                .progressViewStyle(.linear)
                .font(.callout)
                .foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) {
                    guard let task else { return dismiss() }
                    isStopping = true
                    task.cancel()
                }
                .disabled(isStopping)
                Button("Back Up") { backUp() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(step != nil || (includeFonts && fonts == nil))
            }
        }
        .padding(20)
        .frame(width: 520)
        .interactiveDismissDisabled(step != nil)
        .task { fonts = await model.backupInventory() }
    }

    private var fontsDetail: String {
        guard let fonts else { return String(localized: "Counting…") }
        if fonts.isEmpty { return String(localized: "There are no font files in your library.") }
        let size = fonts.reduce(Int64(0)) { $0 + $1.size }
        let count = fonts.count == 1 ? String(localized: "1 file") : String(localized: "\(fonts.count.plain) files")
        return "\(count), \(size.formatted(.byteCount(style: .file)))"
    }

    private func backUp() {
        let panel = NSSavePanel()
        panel.title = String(localized: "Back Up Library")
        panel.allowedContentTypes = [.ciceroBackup]
        panel.nameFieldStringValue = LibraryBackup.defaultName()
        panel.canCreateDirectories = true
        panel.prompt = String(localized: "Back Up")
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        let fonts = fonts ?? []
        let include = includeFonts && !fonts.isEmpty
        let run = UUID()
        runID = run
        step = .starting(include ? .copying(done: 0, total: fonts.count) : .compressing)
        task = Task {
            defer {
                task = nil
                if isStopping { dismiss() }
            }
            do {
                let done = try await model.backUp(to: destination, fonts: fonts, includeFonts: include) { download in
                    guard runID == run, task != nil else { return }
                    switch step {
                    case .starting, .downloading: step = .downloading(download)
                    case .backingUp, nil: break
                    }
                } progress: { progress in
                    Task { @MainActor in
                        if runID == run, task != nil { step = .backingUp(progress) }
                    }
                }
                guard let done else {
                    step = nil
                    return
                }
                guard !Task.isCancelled else {
                    dismiss()
                    return
                }
                NSWorkspace.shared.activateFileViewerSelecting([destination])
                if include, done < fonts.count {
                    model.showToast(String(localized: "Some files were missing. Backed up your library and \(done.plain) of \(fonts.count.plain) font files"))
                } else {
                    model.showToast(include ? done == 1 ? String(localized: "Backed up your library and 1 font file") : String(localized: "Backed up your library and \(done.plain) font files")
                        : String(localized: "Backed up your library"))
                }
                dismiss()
            } catch is CancellationError {
                dismiss()
            } catch let refusal as KeptItemError {
                step = nil
                model.showToast(refusal.message)
            } catch let failure as LibraryBackup.Failure {
                step = nil
                model.showToast(failure.message)
            } catch {
                step = nil
                model.showToast(String(localized: "Couldn’t write the backup"))
            }
        }
    }

    private enum Step: Equatable {
        case starting(BackupProgress)
        case downloading(DownloadProgress)
        case backingUp(BackupProgress)
    }
}
