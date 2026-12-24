import CiceroCore
import SwiftUI

struct SyncSetup: View {
    private enum Step { case start, destination, share, joined, join, missing, waiting, done }
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var step = Step.start
    @State private var joining = false
    @State private var working = false
    @State private var services: [SyncPlace] = []
    @State private var places: [SyncPlace] = []
    @State private var selected: SyncPlace?
    @State private var fonts = Set<String>()
    @State private var size = ""
    @State private var message = ""
    @State private var beforeJoining: Library?
    @State private var counts: [URL: Int] = [:]
    @State private var names: [URL: [String]] = [:]
    @State private var folders: [URL: URL] = [:]

    var body: some View {
        Group {
            if let question = model.sync.question {
                SyncChoice(question: question)
            } else {
                content
            }
        }
        .onChange(of: model.syncOn) {
            if model.syncOn { step = joining ? .joined : .done }
        }
        .onChange(of: model.sync.question?.id) {
            if model.sync.question == nil && !model.syncOn && step == .waiting && model.waitingForLibrary == nil { dismiss() }
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 16) {
            switch step {
            case .start:
                Text(String(localized: "Is another Mac syncing already?")).font(.headline)
                choice(false, String(localized: "No, start with this Mac"), String(localized: "Your other Macs get this Mac’s fonts, folders and tags."))
                choice(true, String(localized: "Yes, join my other Mac"), String(localized: "This Mac gets your other Mac’s fonts, folders and tags, and keeps its own."))
            case .destination, .join:
                Text(joining ? String(localized: "Join this library?") : String(localized: "Where should Cicero’s Library be?")).font(.headline)
                if !joining { Text(String(localized: "Choose a folder all your Macs can reach. Cicero’s Library moves there.")) }
                ForEach(places, id: \.self) { place in
                    row(place == selected, joining ? String(localized: "Cicero’s Library in \(place.name)") : place.name, detail(place)) { selected = place }
                }
                row(false, String(localized: "Another folder"), String(localized: "For example on a server")) { choose() }
                if joining { Text(String(localized: "Everything on this Mac is kept. Fonts from your other Mac are off at first.")) }
            case .share:
                Text(fonts.count == 1 ? String(localized: "Share the font in your Fonts folder too?") : String(localized: "Share the \(fonts.count.plain) fonts in your Fonts folder too?")).font(.headline)
                let active = !model.library.activePaths.isDisjoint(with: fonts)
                let line = OfficeCopy.transferMessage(single: fonts.count == 1, active: active, installed: AppModel.officeInstalled, enabled: model.setupOffice, synced: true)
                let move = fonts.count == 1 ? String(localized: "It moves to Cicero’s Library (\(size)).") : String(localized: "They move to Cicero’s Library (\(size)).")
                Text([move, line].filter { !$0.isEmpty }.joined(separator: " "))
            case .done:
                Text(String(localized: "Sync is on")).font(.headline)
                Text(String(localized: "On your other Mac:"))
                if selected?.url.path == NSHomeDirectory() + "/Library/Mobile Documents/com~apple~CloudDocs" {
                    instruction(1, String(localized: "Sign in to iCloud Drive with the same Apple Account."))
                } else if let selected {
                    instruction(1, String(localized: "Make sure you can open “\(selected.name)” there."))
                }
                instruction(2, String(localized: "In Cicero, open **Preferences → General** and click **Set Up Sync**."))
                instruction(3, String(localized: "Choose **Yes, join my other Mac**."))
            case .missing:
                Text(String(localized: "Can’t find Cicero’s Library")).font(.headline)
                Text(String(localized: "Set up sync on your other Mac first. If you already did, wait for the library to arrive or choose its folder."))
                if services.count > 1 {
                    Picker(String(localized: "Wait in"), selection: $selected) {
                        ForEach(services, id: \.self) { place in Text(place.name).tag(Optional(place)) }
                    }
                }
            case .waiting:
                Text(String(localized: "Waiting for Cicero’s Library")).font(.headline)
                let name = selected?.name ?? ""
                Text(String(localized: "Cicero joins by itself once it arrives in \(name). You can close this and keep working."))
            case .joined:
                if let beforeJoining, case let count = model.library.newInactiveFonts(in: model.data.fontLibraryPath, since: beforeJoining), count > 0 {
                    Text(count == 1 ? String(localized: "1 font added, off for now") : String(localized: "\(count.plain) fonts added, off for now")).font(.headline)
                } else {
                    Text(String(localized: "Sync is on")).font(.headline)
                }
                Text(String(localized: "Each Mac keeps its own active fonts. Activate the ones you need here."))
            }
            if !message.isEmpty { Text(message).foregroundStyle(.secondary) }
            if let progress = model.transferProgress {
                ProgressView(value: Double(progress.done), total: Double(progress.total))
                Button(String(localized: "Cancel")) { model.cancelTransfer() }.disabled(model.transferCancelled)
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
        .onChange(of: model.waitingForLibrary) {
            if step == .waiting && model.waitingForLibrary == nil && !model.syncOn && !model.syncBusy && model.sync.question == nil { dismiss() }
        }
    }

    private func instruction(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(number.plain + ".")
            Text(LocalizedStringKey(text))
        }
    }

    private func choice(_ join: Bool, _ title: String, _ detail: String) -> some View {
        row(joining == join, title, detail) { joining = join }
    }

    private func row(_ on: Bool, _ title: String, _ detail: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(alignment: .firstTextBaseline) {
                Image(systemName: on ? "circle.inset.filled" : "circle")
                    .foregroundStyle(on ? Color.accentColor : Color.secondary)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                    Text(detail).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(working)
    }

    private func detail(_ place: SyncPlace) -> String {
        guard joining else { return SyncPlace.displayPath((folders[place.url] ?? place.url).path) }
        let path = SyncPlace.displayPath(place.url.path)
        guard let n = counts[place.url] else { return path }
        let macs = names[place.url, default: []]
        let fonts = macs.isEmpty
            ? n == 1 ? String(localized: "1 font") : String(localized: "\(n.plain) fonts")
            : n == 1 ? String(localized: "1 font, shared with \(macs.listed())") : String(localized: "\(n.plain) fonts, shared with \(macs.listed())")
        return path + "\n" + fonts
    }

    private var library: URL {
        let path = model.data.fontLibraryPath
        return path.isEmpty ? model.locations.defaultFontLibrary : URL(fileURLWithPath: path, isDirectory: true)
    }

    private func findFolders() async {
        guard !joining else { return }
        let places = places, services = services, old = library
        folders = await Task.detached {
            Dictionary(uniqueKeysWithValues: places.map { place in
                (place.url, place.library(current: old, service: services.contains { $0.url.path == place.url.path }))
            })
        }.value
    }

    private var buttons: some View {
        HStack {
            if step == .done || step == .joined {
                Spacer()
                Button(String(localized: "Done")) { dismiss() }.keyboardShortcut(.defaultAction)
            } else if step == .waiting {
                Button(String(localized: "Stop Waiting")) { model.stopWaitingForLibrary(); dismiss() }
                Spacer()
                Button(String(localized: "Close")) { dismiss() }.keyboardShortcut(.defaultAction)
            } else {
                Button(String(localized: "Cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                if step == .destination || step == .join {
                    Button(String(localized: "Back")) { selected = nil; message = ""; step = .start }
                }
                switch step {
                case .missing:
                    Button(String(localized: "Choose Folder")) { choose() }
                    Button(String(localized: "Wait")) {
                        if let selected { wait(for: selected) } else { choose() }
                    }.keyboardShortcut(.defaultAction)
                case .share:
                    Button(String(localized: "Keep on This Mac")) { advance() }
                    Button(String(localized: "Share")) { advance(sharing: true) }.keyboardShortcut(.defaultAction)
                default:
                    Button(step == .join ? String(localized: "Join") : String(localized: "Continue")) { advance() }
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
        working = true
        message = ""
        Task {
            defer { working = false }
            let place = SyncPlace(name: url.lastPathComponent, url: url)
            let matches = joining ? await Task.detached { SyncPlace.libraries(in: [place]) }.value : []
            let choices = matches.isEmpty ? [place] : matches
            for choice in choices where !places.contains(where: { $0.url.path == choice.url.path }) { places.append(choice) }
            await findFolders()
            selected = places.first { $0.url.path == choices.first?.url.path }
            step = joining ? .join : .destination
        }
    }

    private func advance(sharing: Bool = false) {
        guard !working else { return }
        working = true
        message = ""
        Task {
            defer { working = false }
            if step == .start {
                beforeJoining = joining ? model.library : nil
                let services = await Task.detached { SyncPlace.services() }.value
                self.services = services
                places = joining ? await Task.detached { SyncPlace.libraries(in: services) }.value : services
                await findFolders()
                step = joining ? places.isEmpty ? .missing : .join : .destination
                selected = places.first ?? services.first
                return
            }
            guard let place = selected else { return }
            let scanned = model.data.scannedFolders(), locations = model.locations
            let old = library
            let service = services.contains { $0.url.path == place.url.path }
            let url = joining ? place.url : place.startFolder(current: old, service: service)
            let same = old.path == url.path
            if !same, let refusal = await Task.detached(operation: {
                ActivationEngine.refusal(forFontLibraryAt: url, current: old, folders: scanned, locations: locations)
            }).value {
                message = refusal
                return
            }
            let arrival = await SyncPlace.arriving(in: url, search: joining)
            if joining {
                switch arrival {
                case .ready(let shared):
                    await model.runSync(.join(shared))
                    if model.sync.question != nil { return }
                    else if model.syncOn { step = .joined }
                    else { message = model.syncMessage ?? String(localized: "Something is still open or running in the main window. Finish it, then try again.") }
                case .ordinary, .possible, .waiting, .problem(.notDownloaded): wait(for: place)
                case .ambiguous:
                    let matches = await Task.detached { SyncPlace.libraries(in: [place]) }.value
                    for match in matches where !places.contains(where: { $0.url.path == match.url.path }) { places.append(match) }
                    selected = places.first { $0.url.path == matches.first?.url.path }
                case .problem(let problem): message = model.syncMessage(for: problem)
                }
                return
            }
            switch arrival {
            case .ordinary, .possible: break
            case .problem(let problem): message = model.syncMessage(for: problem); return
            default: message = String(localized: "This folder already contains Cicero’s Library. Choose another one."); return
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
            let root = await Task.detached { place.library(current: old, service: service) }.value
            let files = await Task.detached { ActivationEngine.filesToMove(in: old, locations: locations) }.value
            guard await model.downloadFirst(files, to: .move) else { return }
            guard await model.transfer(sharing ? fonts : [], intoLibrary: true, destination: root) else {
                if model.transferCancelled { dismiss() }
                else { message = String(localized: "Couldn’t move the fonts. Check both folders and the free space, then try again.") }
                return
            }
            await model.runSync(.start)
            if model.syncOn { step = .done }
            else {
                step = .destination
                await findFolders()
                message = model.syncMessage ?? (model.sync.blocked
                    ? String(localized: "Something is still open or running in the main window. Finish it, then try again.")
                    : String(localized: "Couldn’t turn on sync. Try again."))
            }
        }
    }
}
