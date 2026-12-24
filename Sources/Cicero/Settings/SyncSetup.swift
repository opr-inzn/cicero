import CiceroCore
import SwiftUI

struct SyncSetup: View {
    private enum Step { case start, destination, share, joined, join, missing, waiting, done }
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var step = Step.start
    @State private var joining = false
    @State private var working = false
    @State private var places: [SyncPlace] = []
    @State private var selected: SyncPlace?
    @State private var fonts = Set<String>()
    @State private var size = ""
    @State private var message = ""
    @State private var counts: [URL: Int] = [:]
    @State private var names: [URL: [String]] = [:]

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            switch step {
            case .start:
                Text("Is another Mac syncing already?").font(.headline)
                Picker("", selection: $joining) {
                    Text("No, start with this Mac").tag(false)
                    Text("Yes, join my other Mac").tag(true)
                }.labelsHidden().pickerStyle(.radioGroup)
                Text(joining ? "This Mac gets your other Mac’s fonts, folders and tags, and keeps its own." : "Your other Macs get this Mac’s fonts, folders and tags.")
            case .destination, .join:
                Text(joining ? "Join this library?" : "Where should Cicero’s Library be?").font(.headline)
                if !joining { Text("Choose a folder all your Macs can reach. Cicero’s Library moves there.") }
                if !places.isEmpty {
                    Picker("", selection: $selected) {
                        ForEach(places, id: \.self) { place in
                            Text(joining ? "Cicero’s Library in \(place.name)" : "\(place.name)").tag(Optional(place))
                        }
                    }.labelsHidden().pickerStyle(.radioGroup)
                }
                if let selected {
                    Text((selected.url.path as NSString).abbreviatingWithTildeInPath).foregroundStyle(.secondary)
                    if let n = counts[selected.url] {
                        let macs = names[selected.url, default: []]
                        Text(macs.isEmpty ? "\(n.plain) fonts" : "\(n.plain) fonts, shared with \(macs.listed())")
                    }
                }
                HStack {
                    Button("Another folder…") { choose() }
                    if !joining { Text("For example on a server.").foregroundStyle(.secondary) }
                }
                if joining { Text("Everything on this Mac is kept. Fonts from your other Mac are off at first.") }
            case .share:
                Text(fonts.count == 1 ? "Share the font in your Fonts folder too?" : "Share the \(fonts.count.plain) fonts in your Fonts folder too?").font(.headline)
                let active = !model.library.activePaths.isDisjoint(with: fonts)
                let line = active ? model.officeLine(enabled: model.setupOffice, single: fonts.count == 1) : ""
                Text(fonts.count == 1 ? "It moves to Cicero’s Library (\(size)).\(line)" : "They move to Cicero’s Library (\(size)).\(line)")
            case .done:
                Text("Sync is on").font(.headline)
                Text("On your other Mac:")
                if selected?.name == "iCloud Drive" { Text("Sign in to iCloud Drive with the same Apple Account.") }
                else if let selected { Text("Make sure you can open “\(selected.name)” there.") }
                Text("In Cicero, open **Preferences → General** and click **Set Up Sync…**")
                Text("Choose **Yes, join my other Mac**.")
            case .missing:
                Text("Can’t find Cicero’s Library").font(.headline)
                Text("Set up sync on your other Mac first. If you already did, wait for the library to arrive or choose its folder.")
            case .waiting:
                Text("Waiting for Cicero’s Library").font(.headline)
                let name = selected?.name ?? ""
                Text("Cicero joins by itself once it arrives in \(name). You can close this and keep working.")
            case .joined:
                let count = selected.flatMap { counts[$0.url] } ?? 0
                Text(count == 1 ? "1 font added, off for now" : "\(count.plain) fonts added, off for now").font(.headline)
                Text("Each Mac keeps its own active fonts. Activate the ones you need here.")
            }
            if !message.isEmpty { Text(message).foregroundStyle(.secondary) }
            if let progress = model.transferProgress {
                ProgressView(value: Double(progress.done), total: Double(progress.total))
                Button("Cancel") { model.cancelTransfer() }.disabled(model.transferCancelled)
            } else if working {
                ProgressView().controlSize(.small)
            } else {
                buttons
            }
        }
        .padding(24)
        .frame(width: 480, alignment: .leading)
        .interactiveDismissDisabled(working)
        .task(id: selected) {
            guard joining, let selected, step == .join else { return }
            let details = await Task.detached { await selected.details() }.value
            if !Task.isCancelled { (counts[selected.url], names[selected.url]) = details }
        }
        .onChange(of: model.syncOn) {
            if model.syncOn { step = joining ? .joined : .done }
        }
        .onChange(of: model.waitingForLibrary) {
            if step == .waiting && model.waitingForLibrary == nil && !model.syncOn && !model.syncBusy { dismiss() }
        }
    }

    private var buttons: some View {
        HStack {
            if step == .done || step == .joined {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            } else if step == .waiting {
                Button("Stop Waiting") { model.stopWaitingForLibrary(); dismiss() }
                Spacer()
                Button("Close") { dismiss() }.keyboardShortcut(.defaultAction)
            } else {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                if step == .destination || step == .join {
                    Button("Back") { selected = nil; message = ""; step = .start }
                }
                switch step {
                case .missing:
                    Button("Choose Folder…") { choose() }
                    Button("Wait") {
                        if let selected { wait(for: selected) } else { choose() }
                    }.keyboardShortcut(.defaultAction)
                case .share:
                    Button("Keep on This Mac") { advance() }
                    Button("Share") { advance(sharing: true) }.keyboardShortcut(.defaultAction)
                default:
                    Button(step == .join ? "Join" : "Continue") { advance() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(step != .start && selected == nil)
                }
            }
        }
    }

    private func wait(for place: SyncPlace) {
        selected = place
        model.waitForLibrary(place.url, joining: true)
        step = .waiting
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = !joining
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let place = SyncPlace(name: url.lastPathComponent, url: url)
        selected = place
        places = [place]
        step = joining ? .join : .destination
        advance()
    }

    private func advance(sharing: Bool = false) {
        guard !working else { return }
        working = true
        message = ""
        Task {
            defer { working = false }
            if step == .start {
                let services = await Task.detached { SyncPlace.services() }.value
                places = joining ? await Task.detached { SyncPlace.libraries(in: services) }.value : services
                step = joining ? places.isEmpty ? .missing : .join : .destination
                selected = places.first ?? services.first
                return
            }
            guard let place = selected else { return }
            let url = place.url
            let current = model.data.fontLibraryPath
            let folders = model.data.scannedFolders(), locations = model.locations
            let old = current.isEmpty ? locations.defaultFontLibrary : URL(fileURLWithPath: current, isDirectory: true)
            let same = old.path == url.path
            if !same, let refusal = await Task.detached(operation: {
                ActivationEngine.refusal(forFontLibraryAt: url, current: old, folders: folders, locations: locations)
            }).value {
                message = refusal
                return
            }
            let arrival = await Task.detached { [joining] in ActivationEngine.libraryArrival(in: url, fetch: joining) }.value
            if joining {
                switch arrival {
                case .ready(let shared):
                    if counts[url] == nil { counts[url] = await Task.detached { await SyncPlace(name: place.name, url: shared).details().count }.value }
                    await model.runSync(.join(shared))
                    if model.sync.question != nil { dismiss() }
                    else if model.syncOn { step = .joined }
                    else { message = model.syncMessage ?? String(localized: "Finish editing or wait for the current task, then try again.") }
                case .ordinary, .possible, .waiting, .problem(.notDownloaded): wait(for: place)
                case .ambiguous:
                    places = await Task.detached { SyncPlace.libraries(in: [place]) }.value
                    selected = places.first
                case .problem(let problem): message = model.syncMessage(for: problem)
                }
                return
            }
            switch arrival {
            case .ordinary, .possible: break
            case .problem(let problem): message = model.syncMessage(for: problem); return
            default: message = String(localized: "This folder has a synced library already. Choose another one."); return
            }
            if step == .destination {
                let personal = model.personalFonts
                if !personal.isEmpty {
                    fonts = personal
                    let bytes = await Task.detached {
                        personal.reduce(Int64(0)) { $0 + ((try? FileManager.default.attributesOfItem(atPath: $1)[.size] as? NSNumber)?.int64Value ?? 0) }
                    }.value
                    size = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
                    step = .share
                    return
                }
            }
            let root = same ? url : await Task.detached {
                place.destination(service: SyncPlace.services().contains { $0.url.path == url.path })
            }.value
            let files = await Task.detached { ActivationEngine.filesToMove(in: old, locations: locations) }.value
            guard await model.downloadFirst(files, to: .move) else { return }
            guard await model.transfer(sharing ? fonts : [], intoLibrary: true, destination: root) else {
                if model.transferCancelled { dismiss() }
                else { message = String(localized: "Couldn’t move the fonts. Check both folders and the free space, then try again.") }
                return
            }
            await model.runSync(.start)
            if model.syncOn { step = .done }
            else { dismiss() }
        }
    }
}
