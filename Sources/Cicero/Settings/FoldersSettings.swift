import CiceroCore
import SwiftUI

struct FoldersSettings: View {
    @Environment(AppModel.self) private var model
    @State private var selection: Set<UUID> = []

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 0) {
            locations
            Divider()
                .padding(.vertical, 16)
            Text("Activation")
                .font(.headline)
            HStack(spacing: 8) {
                Text("Fonts in new locations:")
                PopUpPicker(options: [(title: "Inactive", value: false), (title: "Active", value: true)],
                            selection: $model.data.activatesLocationFonts, accessibilityLabel: "Fonts in new locations")
                    .fixedSize()
            }
            .padding(.top, 10)
            Text("For a location you add, and for fonts that come into a location later. Fonts already in a location keep their state.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 8)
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
            add: CardListButton(title: "Add Location", help: "Add a folder of fonts") { model.presentAddFolderPanel() },
            remove: CardListButton(title: "Remove Locations", help: "Remove the selected locations from the library; their files stay where they are") {
                model.removeFolders(selection)
                selection = []
            },
            canRemove: !selection.isEmpty
        )
    }
}

private struct FolderRow: View {
    let folder: WatchedFolder
    let model: AppModel

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: model.availability(ofFolder: folder.id) != nil ? "questionmark.folder" : "folder")
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(model.data.named(folder).displayName)
                Text((folder.path as NSString).abbreviatingWithTildeInPath)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .truncationMode(.middle)
                status
            }
            Spacer()
        }
        .tag(folder.id)
    }

    @ViewBuilder
    private var status: some View {
        let onlineOnly = model.onlineOnlyCount(inFolder: folder.id)
        switch model.availability(ofFolder: folder.id) {
        case .notFound:
            warning("Can’t be found")
        case .disconnected(let volume):
            warning("“\(volume)” isn’t connected")
        case .noAccess:
            HStack(spacing: 6) {
                warning("Cicero isn’t allowed to read it")
                Button("Allow") { model.openFilesAndFoldersSettings() }
                    .buttonStyle(.link)
                    .font(.caption)
                    .help("Open Privacy & Security → Files & Folders in System Settings to grant Cicero access")
            }
        case nil:
            if let progress = model.downloads[folder.id] {
                Text("Downloading \(progress.done.plain) of \(progress.total.plain)…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if onlineOnly > 0 {
                HStack(spacing: 6) {
                    Label(onlineOnly == 1 ? "1 font file is online only" : "\(onlineOnly.plain) font files are online only", systemImage: "icloud.and.arrow.down")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button("Download") { model.downloadOnlineOnlyFonts(inFolder: folder.id) }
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
