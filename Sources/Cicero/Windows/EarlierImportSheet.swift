import CiceroCore
import SwiftUI

struct EarlierImportSheet: View {
    let prompt: EarlierImportPrompt
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var stage: ImportStage?
    @State private var task: Task<Void, Never>?
    @State private var estimate = CopyTimeEstimate()
    private var copying: Int { prompt.copying }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Copy FontExplorer X’s Fonts Into Cicero?").font(.title2.bold())
                Text("When you imported from FontExplorer X, Cicero added its Font Library as the location “\(prompt.name)”. Imports copy fonts in now, so they keep working when FontExplorer X moves or deletes its files.")
                Text(detail).foregroundStyle(.secondary)
                if !prompt.smartSets.isEmpty {
                    Label(prompt.smartSets.count == 1
                          ? "The smart folder “\(prompt.smartSets[0])” lists the fonts in this location. Without the location, it will be empty."
                          : "The smart folders \(prompt.smartSets.map { String(localized: "“\($0)”") }.listed()) list the fonts in this location. Without the location, they will be empty.",
                          systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.secondary)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 12) {
                if let stage {
                    ImportProgress(stage: stage, starting: String(localized: "Activating fonts…"), estimate: estimate, stacked: true)
                } else {
                    Text("Your current setup is saved first, in ~/Library/Application Support/Cicero/Backups.").font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button(stage == nil ? "Not Now" : "Cancel", role: .cancel) {
                    if let task {
                        stage = .stopping
                        task.cancel()
                    } else {
                        model.declineEarlierImport(prompt)
                        dismiss()
                    }
                }
                .disabled(stage.map { !$0.canStop } ?? false)
                Button("Copy Fonts") { start() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(stage != nil)
            }
        }
        .padding(20)
        .frame(width: 520)
        .interactiveDismissDisabled(stage != nil)
    }

    private var detail: String {
        let total = prompt.files.count
        let files = switch copying {
        case total where total == 1:
            model.importsIntoLibrary ? String(localized: "Cicero copies its font file into Cicero’s Library.")
                : String(localized: "Cicero copies its font file into ~/Library/Fonts.")
        case total:
            model.importsIntoLibrary ? String(localized: "Cicero copies its \(total.plain) font files into Cicero’s Library.")
                : String(localized: "Cicero copies its \(total.plain) font files into ~/Library/Fonts.")
        case 0 where total == 1:
            model.importsIntoLibrary ? String(localized: "Its font file is in Cicero’s Library already.")
                : String(localized: "Its font file is in ~/Library/Fonts already.")
        case 0:
            model.importsIntoLibrary ? String(localized: "Its \(total.plain) font files are in Cicero’s Library already.")
                : String(localized: "Its \(total.plain) font files are in ~/Library/Fonts already.")
        case total - 1:
            model.importsIntoLibrary ? String(localized: "Cicero copies \(copying.plain) of its \(total.plain) font files into Cicero’s Library. The other one is there already.")
                : String(localized: "Cicero copies \(copying.plain) of its \(total.plain) font files into ~/Library/Fonts. The other one is there already.")
        default:
            model.importsIntoLibrary ? String(localized: "Cicero copies \(copying.plain) of its \(total.plain) font files into Cicero’s Library. The others are there already.")
                : String(localized: "Cicero copies \(copying.plain) of its \(total.plain) font files into ~/Library/Fonts. The others are there already.")
        }
        let state = switch prompt.onCount {
        case 0: total == 1 ? String(localized: "The copy is inactive, as the font is now.") : String(localized: "The copies are inactive, as the fonts are now.")
        case prompt.styleCount: total == 1 ? String(localized: "The font is active now, and its copy will be too.") : String(localized: "The fonts are active now, and their copies will be too.")
        case 1: String(localized: "The 1 style that’s active now stays active. The others are added as inactive.")
        default: String(localized: "The \(prompt.onCount.plain) styles that are active now stay active. The others are added as inactive.")
        }
        let tail = String(localized: "Your folders, tags, ratings and notes stay as they are. Then the location is removed. FontExplorer X’s own files stay where they are.")
        return "\(files) \(state) \(tail)"
    }

    private func start() {
        stage = .copying(done: 0, total: copying)
        estimate = CopyTimeEstimate()
        task = Task {
            let copied = await model.copyEarlierImport(prompt) { stage in
                let now = ProcessInfo.processInfo.systemUptime
                Task { @MainActor in
                    guard self.stage != .stopping else { return }
                    if case .copying(let done, _) = stage { self.estimate.note(done: done, at: now) }
                    self.stage = stage
                }
            }
            task = nil
            if let (copied, warnings) = copied {
                let message = switch copied {
                case 0:
                    model.importsIntoLibrary ? String(localized: "FontExplorer X’s fonts were in Cicero’s Library already")
                        : String(localized: "FontExplorer X’s fonts were in ~/Library/Fonts already")
                case 1:
                    model.importsIntoLibrary ? String(localized: "Copied 1 font file into Cicero’s Library")
                        : String(localized: "Copied 1 font file into ~/Library/Fonts")
                default:
                    model.importsIntoLibrary ? String(localized: "Copied \(copied.plain) font files into Cicero’s Library")
                        : String(localized: "Copied \(copied.plain) font files into ~/Library/Fonts")
                }
                model.showToast(([message] + warnings).map(\.withFullStop).joined(separator: " "))
            }
            dismiss()
        }
    }
}
