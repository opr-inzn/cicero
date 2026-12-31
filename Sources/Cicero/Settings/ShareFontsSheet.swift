import CiceroCore
import SwiftUI

struct ShareFontsSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var choices: ShareChoices?
    @State private var failed = false
    @State private var empty = false
    @State private var saving = false
    @State private var unavailable = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Share fonts with your other Macs?").font(.title2.bold())
            let failures = model.syncOptions.shareFailures
            if !failures.isEmpty {
                VersionList {
                    ForEach(failures.indices, id: \.self) { index in
                        VStack(alignment: .leading) {
                            Text(failures[index].name)
                            Text(failures[index].reason).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                    }
                }
            }
            if let choices {
                Text("They move to the shared library. Fonts that are on stay on.")
                VersionList {
                    ForEach(choices.rows) { row in
                        if row.id != choices.rows.first?.id { Divider() }
                        line(row, checked: choices.selected.contains(row.id))
                    }
                }
                if choices.hasEarlier {
                    Text("Sharing fonts from your earlier library could bring back fonts deleted on your other Macs.")
                }
                if choices.selectedCount > 0 {
                    warnings(choices)
                }
                if unavailable {
                    Text("Fonts that can’t be read right now aren’t listed.").font(.callout).foregroundStyle(.secondary)
                }
                if choices.offer.hasDeleted {
                    Text("Fonts you deleted from the shared library aren’t listed.").font(.callout).foregroundStyle(.secondary)
                }
                Text("Fonts you leave out stay on this Mac, and Cicero won’t ask about them again.")
                    .font(.callout).foregroundStyle(.secondary)
            } else if !failed && !empty {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity)
            }
            if failed {
                Text(choices == nil ? "The files changed. Check the fonts before sharing again."
                     : "Couldn’t save your choices. Check the files and the free space on this Mac, then try again.")
                    .foregroundStyle(.orange)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                if let choices {
                    Button(actionName(choices.selectedCount)) {
                        guard !saving else { return }
                        saving = true
                        Task {
                            if await model.confirmSharing(choices) { dismiss() }
                            else { failed = true }
                            saving = false
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(24)
        .frame(width: 520)
        .fixedSize(horizontal: false, vertical: true)
        .disabled(saving)
        .interactiveDismissDisabled(saving)
        .task { await load() }
        .onDisappear {
            model.syncOptions.preparingShare = false
            if let offer = choices?.offer, model.data.pendingShare?.cacheID != offer.cacheID {
                let support = model.locations.support
                Task.detached { offer.forgetCache(in: support) }
            }
        }
    }

    private func actionName(_ count: Int) -> String {
        if count == 0 { return String(localized: "Done") }
        return count == 1 ? String(localized: "Share 1 Font") : String(localized: "Share \(count.plain) Fonts")
    }

    private func line(_ row: ShareChoices.Row, checked: Bool) -> some View {
        let names = row.names
        let title = names.count <= 2 ? names.listed() : String(localized: "\(names.prefix(2).joined(separator: ", ")) and \((names.count - 2).plain) more")
        let styles = row.styles == 1 ? String(localized: "1 style") : String(localized: "\(row.styles.plain) styles")
        let place = row.earlier ? String(localized: "earlier library") : String(localized: "Fonts folder")
        return Button {
            choices?.toggle(row)
        } label: {
            HStack {
                Toggle("", isOn: .constant(checked)).labelsHidden().toggleStyle(.checkbox).allowsHitTesting(false)
                Text(title).lineLimit(1).help(names.joined(separator: ", "))
                Spacer()
                Text(styles + " · " + place).foregroundStyle(.secondary).fixedSize()
            }
            .frame(height: 33)
            .padding(.horizontal, 10)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder private func warnings(_ choices: ShareChoices) -> some View {
        if choices.offer.waiting {
            Text("Waiting for fonts to download before sharing.")
        }
        if choices.keepsOriginals {
            Text(SyncOptions.keptOriginals)
        } else if choices.offer.waiting {
            if choices.maximumTrash == 1 {
                Text("Up to 1 identical inactive font may go to the Trash after downloads finish.")
            } else if choices.maximumTrash > 1 {
                Text("Up to \(choices.maximumTrash.plain) identical inactive fonts may go to the Trash after downloads finish.")
            }
        } else if choices.trashCount == 1 {
            Text("1 identical inactive font goes to the Trash.")
        } else if choices.trashCount > 1 {
            Text("\(choices.trashCount.plain) identical inactive fonts go to the Trash together.")
        }
    }

    private func noFonts() {
        model.syncOptions.countRevision &+= 1
        model.syncOptions.pendingFamilies = 0
        empty = true
        if model.syncOptions.shareFailures.isEmpty { dismiss() }
    }

    private func load() async {
        guard let root = model.data.fontLibrary?.url, model.syncOn else { failed = true; return }
        model.syncOptions.preparingShare = true
        let former = model.earlierLibrary
        let id = await JoinOffer.identity(in: root)
        let (offer, unreadable) = await model.shareOffer(root: root, old: former, id: id)
        guard !Task.isCancelled, model.syncOn, model.data.fontLibrary?.url == root, model.earlierLibrary == former else {
            let support = model.locations.support
            Task.detached { offer?.forgetCache(in: support) }
            failed = true
            return
        }
        guard let offer else {
            if unreadable { failed = true } else { noFonts() }
            return
        }
        let keepsOriginals = await model.keepsOriginals(of: offer)
        guard !Task.isCancelled, let id, await model.sync.service?.libraryID == id,
              var prepared = await model.shareChoices(offer),
              !Task.isCancelled, model.syncOn, model.data.fontLibrary?.url == root, model.earlierLibrary == former else {
            let support = model.locations.support
            Task.detached { offer.forgetCache(in: support) }
            failed = true
            return
        }
        guard !prepared.rows.isEmpty else {
            let support = model.locations.support
            Task.detached { offer.forgetCache(in: support) }
            noFonts()
            return
        }
        unavailable = unreadable || model.syncOptions.unreadable
        prepared.keepsOriginals = keepsOriginals
        choices = prepared
    }
}
