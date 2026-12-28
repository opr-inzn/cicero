import CiceroCore
import SwiftUI

struct FoldersSettings: View {
    @Environment(AppModel.self) private var model
    @State private var selection: Set<UUID> = []

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 14) {
            locations
            HStack(spacing: 12) {
                Text("When you add a location")
                Spacer()
                PopUpPicker(options: [(title: String(localized: "Leave Fonts Inactive"), value: false), (title: String(localized: "Activate Fonts"), value: true)],
                            selection: $model.data.activatesLocationFonts)
                    .fixedSize()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(.fill.quaternary, in: .rect(cornerRadius: 12, style: .continuous))
        }
        .padding(20)
    }

    private var locations: some View {
        List(selection: $selection) {
            ForEach(Array(model.data.folders.enumerated()), id: \.element.id) { index, folder in
                FolderRow(folder: folder, model: model)
                    .cardRow(index)
            }
        }
        .overlay {
            if model.data.folders.isEmpty {
                Text(model.data.activatesLocationFonts ? "Add a folder of fonts to list and activate them." : "Add a folder of fonts to browse them without activating them.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
            }
        }
        .inCard(
            add: CardListButton(title: String(localized: "Add Location"), help: String(localized: "Add a folder of fonts")) { model.presentAddFolderPanel() },
            remove: CardListButton(title: String(localized: "Remove Locations"), help: String(localized: "Remove the selected locations from the library; their files stay where they are")) {
                model.removeFolders(selection)
                selection = []
            },
            canRemove: !selection.isEmpty
        )
        .onChange(of: model.data.folders.map(\.id)) { _, ids in
            selection.formIntersection(ids)
        }
    }
}

private struct FolderRow: View {
    let folder: WatchedFolder
    let model: AppModel
    @State private var takesOffice = false

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: model.availability(ofFolder: folder.id) != nil ? "questionmark.folder" : folder.apps.isEmpty ? "folder" : "app.badge.checkmark")
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(model.data.named(folder).localizedDisplayName)
                Text((folder.path as NSString).abbreviatingWithTildeInPath)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .opacity(work == nil ? 1 : 0)
                    .overlay(alignment: .leading) { progress }
                status
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if takesOffice || folder.inOffice == true {
                let isDisabled = model.job != nil || model.syncBusy || model.isWorking || !model.officeAvailable
                    || folder.inOffice != true && model.availability(ofFolder: folder.id) != nil
                HStack(spacing: 8) {
                    Text("Use in Office")
                        .foregroundStyle(isDisabled ? HierarchicalShapeStyle.tertiary : .primary)
                    Toggle("Use in Office", isOn: Binding(get: { isInOffice }, set: { model.setOffice($0, in: folder) }))
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.mini)
                        .disabled(isDisabled)
                }
                .fixedSize()
            }
        }
        .tag(folder.id)
        .task(id: "\(folder.path) \(String(describing: model.availability(ofFolder: folder.id)))") {
            let engine = model.engine
            takesOffice = AppModel.officeInstalled ? await engine.takesOffice(folder) : false
        }
    }

    private var isInOffice: Bool {
        guard let work = model.officeWork, work.folder == folder.id else { return folder.inOffice == true }
        return !work.removing && !model.officeCancelled
    }

    private var work: WorkProgress? { model.officeWork.flatMap { $0.folder == folder.id ? $0.progress : nil }.flatMap { $0.total > 0 ? $0 : nil } }

    @ViewBuilder
    private var progress: some View {
        if let work {
            HStack(spacing: 6) {
                Text("\(work.done.plain) of \(work.total.plain)")
                    .foregroundStyle(.secondary)
                if model.officeWork?.removing == false {
                    Button("Cancel") { model.officeCancelled = true }
                        .buttonStyle(.link)
                        .disabled(model.officeCancelled)
                }
            }
            .font(.caption)
            .fixedSize()
        }
    }

    @ViewBuilder
    private var status: some View {
        let onlineOnly = model.onlineOnlyCount(inFolder: folder.id)
        switch model.availability(ofFolder: folder.id) {
        case .notFound:
            warning(String(localized: "Can’t be found"))
        case .disconnected(let volume):
            warning(String(localized: "“\(volume)” isn’t connected"))
        case .noAccess:
            HStack(spacing: 6) {
                warning(String(localized: "Cicero isn’t allowed to read it"))
                Button("Allow") { model.openFilesAndFoldersSettings() }
                    .buttonStyle(.link)
                    .font(.caption)
                    .help("Open Privacy & Security → Files & Folders in System Settings to grant Cicero access")
            }
        case nil:
            if let progress = model.downloadProgress(in: DownloadScope(folder: folder.id)) {
                Text("Downloading \(progress.done.plain) of \(progress.total.plain)…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if onlineOnly > 0 {
                HStack(spacing: 6) {
                    Label(onlineOnly == 1 ? "1 font file is online only" : "\(onlineOnly.plain) font files are online only", systemImage: "icloud.and.arrow.down")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button("Download") { model.downloadOnlineOnlyFonts(in: DownloadScope(folder: folder.id)) }
                        .buttonStyle(.link)
                        .font(.caption)
                        .help(onlineOnly == 1 ? "Download it from the cloud service so it’s listed" : "Download them from the cloud service so they’re listed")
                }
            }
        }
    }

    private func warning(_ text: String) -> some View {
        Label(text, systemImage: "exclamationmark.triangle.fill")
            .font(.caption)
            .foregroundStyle(.orange)
    }
}
