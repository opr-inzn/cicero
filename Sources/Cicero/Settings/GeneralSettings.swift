import CiceroCore
import ServiceManagement
import SwiftUI

struct GeneralSettings: View {
    @Environment(AppModel.self) private var model
    @Environment(Updates.self) private var updates
    @AppStorage(Appearance.defaultsKey) private var appearance: Appearance = .system
    @AppStorage(UsageStatistics.defaultsKey) private var sharesUsageStatistics = true
    @AppStorage(DockIcon.showsKey) private var showsDockIcon = true
    @State private var isClearingCaches = false
    @State private var loginItem = LoginItem.status
    @State private var isBackingUp = false
    @AppStorage("settings.hidesStarBanner") private var hidesStarBanner = false

    var body: some View {
        @Bindable var model = model
        @Bindable var updates = updates
        Form {
            if !hidesStarBanner {
                Section {
                    HStack(spacing: 8) {
                        HStack(alignment: .firstTextBaseline, spacing: 4) {
                            Image(systemName: "star.fill")
                                .foregroundStyle(.yellow)
                                .offset(y: -1)
                            Text("Do you like Cicero? Give it a star on GitHub.")
                        }
                        Spacer()
                        Button("Star on GitHub") { NSWorkspace.shared.open(URL(string: "https://github.com/opr-inzn/cicero")!) }
                        Button("Hide", systemImage: "xmark") { hidesStarBanner = true }
                            .labelStyle(.iconOnly)
                            .imageScale(.small)
                            .buttonStyle(.borderless)
                            .foregroundStyle(.secondary)
                            .help("Hide")
                    }
                }
            }
            Section {
                Picker("Appearance", selection: $appearance) {
                    ForEach(Appearance.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .formRowCentered()
            }
            Section("Installation") {
                Toggle(isOn: Binding(get: { model.data.installsIntoFontLibrary }, set: { model.setInstallsIntoFontLibrary($0) })) {
                    Text("Install fonts into Cicero’s Library")
                    Text("Instead of putting the installed fonts into your Fonts folder, Cicero keeps them in a folder of its own, and macOS uses them from there. Microsoft Office can’t use these fonts.")
                }
                .disabled(model.job != nil)
                LabeledContent {
                    Button("Change") { model.changeFontLibrary() }
                        .disabled(model.job != nil)
                } label: {
                    Text("Cicero’s Library")
                    Text((model.data.fontLibraryPath as NSString).abbreviatingWithTildeInPath)
                }
                if case let count = model.onlineOnlyCount(inFolder: WatchedFolder.fontLibraryID), count > 0 {
                    let scope = DownloadScope(folder: WatchedFolder.fontLibraryID)
                    LabeledContent {
                        if let progress = model.downloadProgress(in: scope) {
                            Text("Downloading \(progress.done.plain) of \(progress.total.plain)…")
                        } else {
                            Button("Download") { model.downloadOnlineOnlyFonts(in: scope) }
                        }
                    } label: {
                        Text("Online only")
                        Text(count == 1 ? "1 font file in Cicero’s Library is online only, so it isn’t listed."
                            : "\(count.plain) font files in Cicero’s Library are online only, so they aren’t listed.")
                    }
                }
                LabeledContent {
                    PopUpPicker(options: InstallMethod.allCases.map { (title: $0.title(intoFontLibrary: model.data.installsIntoFontLibrary), value: $0) },
                                selection: $model.data.installMethod)
                } label: {
                    Text("When you add font files")
                    Text(addingExplanation)
                }
                LabeledContent {
                    PopUpPicker(options: DuplicateHandling.allCases.map { (title: $0.title, value: $0) }, selection: $model.data.duplicateHandling)
                } label: {
                    Text("When an added font is already in your library")
                    Text(duplicateExplanation)
                }
            }
            Section("Activation") {
                Toggle(isOn: Binding(
                    get: { opensAtLogin },
                    set: { loginItem = LoginItem.set($0, model: model) }
                )) {
                    Text("Open at login")
                    Text(loginItem == .requiresApproval
                        ? "Allow Cicero in System Settings → General → Login Items & Extensions."
                        : "App folders activate fonts only while Cicero is open.")
                }
                Toggle(isOn: Binding(get: { showsDockIcon || !opensAtLogin }, set: { showsDockIcon = $0 })) {
                    Text("Show Cicero in the Dock")
                    Text(opensAtLogin
                        ? "When this is off, Cicero is in the Dock only while one of its windows is open. Open Cicero from the Applications folder to see its window."
                        : "Cicero can leave the Dock only when it opens at login.")
                }
                .disabled(!opensAtLogin)
                Toggle(isOn: $model.data.asksBeforeActivatingMany) {
                    Text("Ask before activating more than \(UserData.manyFamilies.plain) families at once")
                    Text("Apps load every active font as they open, so activating many at once can slow them down.")
                }
                Toggle(isOn: $model.data.activatesDocumentFonts) {
                    Text("Auto-activate fonts in Adobe apps")
                    Text("Activates fonts for InDesign, Illustrator and Photoshop, though Adobe’s Missing Fonts dialog may still appear.")
                }
            }
            Section("Library") {
                Toggle("Show system fonts", isOn: $model.data.showSystemFonts)
                Toggle(isOn: $model.data.showCreativeCloudFonts) {
                    Text("Show fonts from Creative Cloud")
                    Text("Creative Cloud activates and deactivates Adobe Fonts. Cicero can’t manage them.")
                }
                Toggle(isOn: $model.data.showAdobeAppFolders) {
                    Text("Show fonts installed for proofing in Adobe apps")
                    Text("Lists the fonts in folders that Adobe apps load automatically for font testing.\n[Learn how to test fonts in Adobe apps](https://glyphsapp.com/learn/testing-your-fonts-in-adobe-apps).")
                }
                Toggle(isOn: $model.guessesClassifications) {
                    Text("Classify fonts automatically")
                    Text(guessingExplanation)
                }
            }
            Section("Maintenance") {
                LabeledContent("Library") {
                    HStack {
                        Button("Back Up") { isBackingUp = true }
                        Button("Restore") {
                            Task {
                                guard let contents = await model.chooseBackupToRestore() else { return }
                                model.ask { $0.restorePrompt = contents }
                            }
                        }
                    }
                    .disabled(model.job != nil)
                }
                .formRowCentered()
                LabeledContent("macOS, Adobe and Office font caches") {
                    Button("Clear") { isClearingCaches = true }
                        .foregroundStyle(.red)
                        .disabled(model.job != nil)
                }
                .formRowCentered()
            }
            Section("Updates") {
                LabeledContent {
                    if updates.restartsToUpdate {
                        Button("Restart to Update") { updates.restartToUpdate() }
                            .disabled(model.job != nil || updates.switching != nil)
                    } else if case .available = updates.status {
                        Button("Update") { updates.checkForUpdates() }
                            .disabled(!updates.canCheckForUpdates || updates.switching != nil)
                    } else {
                        Button("Check Now") { updates.checkForUpdates() }
                            .disabled(!updates.canCheckForUpdates || updates.switching != nil)
                    }
                } label: {
                    Text("Version \(updates.version) (\(updates.build))")
                    Text(updateStatus)
                }
                LabeledContent {
                    PopUpPicker(options: Updates.Track.allCases.map { (title: $0.title, value: $0) }, selection: $updates.track)
                        .disabled(updates.locksTrack)
                } label: {
                    Text("Update track")
                    if updates.showsTrackLockedReason { Text(Updates.trackLockedReason) }
                }
                .formRowCentered(!updates.showsTrackLockedReason)
                Toggle("Check for updates automatically", isOn: $updates.checksAutomatically)
                Toggle("Install updates automatically", isOn: $updates.installsAutomatically)
                    .disabled(!updates.checksAutomatically)
                Toggle("Share usage statistics", isOn: $sharesUsageStatistics)
            }
        }
        .formStyle(.grouped)
        .confirmationDialog(
            updates.switchOffer.map(switchTitle) ?? "",
            isPresented: Binding(get: { updates.switchOffer != nil }, set: { if !$0 { updates.switchOffer = nil } }),
            presenting: updates.switchOffer
        ) { release in
            Button(release.isNightly ? "Switch to \(release.version)" : "Go Back to \(release.version)") { switchTo(release) }
                .disabled(model.job != nil || updates.switching != nil)
            // Cancel is the default so Return never replaces the app by accident.
            Button("Cancel", role: .cancel) {}
                .keyboardShortcut(.defaultAction)
        } message: { release in
            Text(switchMessage(release))
        }
        .alert(
            "Couldn’t switch to Cicero \(updates.switchFailure?.release.version ?? "")",
            isPresented: Binding(get: { updates.switchFailure != nil }, set: { if !$0 { updates.switchFailure = nil } }),
            presenting: updates.switchFailure
        ) { failure in
            Button("Download \(failure.release.version)") { NSWorkspace.shared.open(failure.release.url) }
            Button("OK", role: .cancel) {}
        } message: { failure in
            Text("\(failure.message) This version stays. You can download Cicero \(failure.release.version) and put it in place of this one yourself.")
        }
        .onChange(of: appearance) { appearance.apply() }
        .onChange(of: sharesUsageStatistics) {
            guard !sharesUsageStatistics else { return }
            UsageStatistics.forgetID()
        }
        .fontCacheSheet(isPresented: $isClearingCaches)
        .backupSheet(isPresented: $isBackingUp)
        .onAppear { loginItem = LoginItem.status }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            loginItem = LoginItem.status
        }
    }

    private var updateStatus: String {
        if let switching = updates.switching { return switching.full }
        if let newer = updates.newer { return "Cicero \(newer.version) is available." }
        if let version = updates.readyVersion { return "Cicero \(version) is ready to install." }
        switch updates.status {
        case .idle: return updates.isNightly ? "Nightly version." : "Stable version."
        case .checking: return "Checking for updates"
        case .available(let version): return "Cicero \(version) is available."
        case .failed(let message): return "Couldn’t check for updates: \(message)"
        case .upToDate:
            if updates.isNightly, updates.track == .stable { return "Up to date. The next stable version replaces this nightly." }
            if !updates.isNightly, updates.track == .nightly { return "Up to date. The next nightly replaces this version." }
            return "Up to date."
        }
    }

    private func switchTo(_ release: Updates.Release) {
        if let message = model.quitWaitMessage {
            model.showToast(message)
            return
        }
        Task {
            guard await model.saveSetupSnapshot(named: "Before Switching to \(release.version)", nothingWas: "changed") else { return }
            if let message = model.quitWaitMessage {
                model.showToast(message)
                return
            }
            await updates.switchTo(release)
        }
    }

    private func switchTitle(_ release: Updates.Release) -> String {
        release.isNightly ? "Switch to Cicero \(release.version)?" : "Go back to Cicero \(release.version)?"
    }

    private func switchMessage(_ release: Updates.Release) -> String {
        let steps = "Cicero saves your setup to its Backups folder, replaces this version with Cicero \(release.version), and opens it again."
        return release.isNightly
            ? "No nightly is newer than this version. The latest nightly has new features, but may not have every fix this version has. \(steps)"
            : "No stable version is newer than this nightly. \(steps) Anything this nightly added to your setup that \(release.version) doesn’t know may be lost; the saved setup keeps it."
    }

    private var guessingExplanation: String {
        let what = "If a font doesn’t state its classification, Cicero recognizes it from its letter shapes and, with Apple Intelligence, from its name. Everything stays on this Mac."
        return switch ClassificationGuesser.availability {
        case .available: what
        case .notEnabled: what + " Turn on Apple Intelligence in System Settings to use names too."
        case .notReady: what + " Apple Intelligence is getting ready."
        case .unavailable: "If a font doesn’t state its classification, Cicero recognizes it from its letter shapes. Everything stays on this Mac."
        }
    }

    private var duplicateExplanation: String {
        switch model.data.duplicateHandling {
        case .ask: "Cicero shows each family you already have, and which version is newer, so you can skip the added file, add it as a copy or replace your copy with it."
        case .addCopy: "Both stay in your library, and your copy stays in use."
        case .skip: "The added file is left out, and your copy stays in use."
        case .replace: "Your copy goes to the Trash, and the added file takes its place, under its name and in its folder. If your library has it more than once, or in files that don’t match, Cicero asks first."
        }
    }

    private var opensAtLogin: Bool { loginItem == .enabled || loginItem == .requiresApproval }

    private var addingExplanation: String {
        let place = model.data.installsIntoFontLibrary ? "Cicero’s Library" : "your Fonts folder"
        return switch model.data.installMethod {
        case .ask: "Cicero asks whether to copy them into \(place), move them there or leave them where they are. Microsoft Office can’t use fonts left where they are."
        case .copy: "They’re copied into \(place) and activated. Originals stay where they are."
        case .move: "They’re moved into \(place) and activated. Fonts in your locations stay where they are."
        case .inPlace: "They’re listed under Added Fonts where they are, without being activated. Microsoft Office can’t use them."
        }
    }
}

private extension DuplicateHandling {
    var title: String {
        switch self {
        case .ask: "Ask Each Time"
        case .addCopy: "Add as a Copy"
        case .skip: "Skip"
        case .replace: "Replace Existing Copy"
        }
    }
}

private extension InstallMethod {
    func title(intoFontLibrary: Bool) -> String {
        switch self {
        case .ask: "Ask Each Time"
        case .copy: intoFontLibrary ? "Copy to Cicero’s Library" : "Copy to ~/Library/Fonts"
        case .move: intoFontLibrary ? "Move to Cicero’s Library" : "Move to ~/Library/Fonts"
        case .inPlace: "Leave Files in Place"
        }
    }
}
