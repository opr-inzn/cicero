import CiceroCore
import ServiceManagement
import SwiftUI

struct GeneralSettings: View {
    @Environment(AppModel.self) private var model
    @Environment(Updates.self) private var updates
    @AppStorage(Appearance.defaultsKey) private var appearance: Appearance = .system
    @AppStorage(UsageStatistics.defaultsKey) private var sharesUsageStatistics = true
    @AppStorage(DockIcon.showsKey) private var showsDockIcon = true
    @AppStorage(DockIcon.showsMenuBarKey) private var showsMenuBarIcon = false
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
                    Text("Instead of putting the installed fonts into your Fonts folder, Cicero keeps them in a folder of its own, and macOS uses them from there.")
                }
                .disabled(model.syncOptions.working != nil || model.sync.question != nil || model.waitingForLibrary != nil || model.job != nil || (model.syncOn && model.data.installsIntoFontLibrary) || model.syncBusy || !model.librarySettingsAvailable)
                if !model.syncOn { LibrarySettingsRow() }
                if !model.syncOn, case let count = model.onlineOnlyCount(inFolder: WatchedFolder.fontLibraryID), count > 0 {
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
                }
                .formRowCentered()
                LabeledContent {
                    PopUpPicker(options: DuplicateHandling.allCases.map { (title: $0.title, value: $0) }, selection: $model.data.duplicateHandling)
                } label: {
                    Text("When an added font is already in your library")
                }
                .formRowCentered()
            }
            if FileManager.default.fileExists(atPath: model.engine.recoveredFonts.path) {
                Button(String(localized: "Show Recovered Fonts in Finder")) { NSWorkspace.shared.open(model.engine.recoveredFonts) }
            }
            Section(String(localized: "Microsoft Office")) {
                Toggle(isOn: Binding(get: { model.officeEnabled }, set: model.setOffice)) {
                    Text(String(localized: "Use active fonts in Microsoft Office"))
                    Text(model.data.installsIntoFontLibrary
                        ? String(localized: "Office only finds fonts in this Mac’s Fonts folder, so Cicero keeps a copy of each active font there. Office shows a new font the second time you open it.")
                        : String(localized: "Fonts you add go into your Fonts folder, where Office finds them."))
                }
                .disabled(!model.data.installsIntoFontLibrary || !model.officeAvailable || model.job != nil || model.syncBusy)
                if !model.officeEnabled && UserDefaults.standard.bool(forKey: "office.paused") {
                    Text(String(localized: "Cicero turned this off because keeping \(500.plain) or more fonts in your Fonts folder can slow down macOS. Turn it on to continue."))
                }
                if let progress = model.officeProgress {
                    HStack {
                        ProgressView(value: Double(progress.done), total: Double(max(1, progress.total)))
                        Button(String(localized: "Cancel")) { model.cancelOffice() }.disabled(model.officeCancelled)
                    }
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
                LabeledContent {
                    PopUpPicker(options: [(title: String(localized: "Hide Menu Bar Icon"), value: "dock"), (title: String(localized: "Hide Dock Icon"), value: "menuBar"), (title: String(localized: "Show Both"), value: "both")], selection: Binding(
                        get: { !showsDockIcon ? "menuBar" : showsMenuBarIcon ? "both" : "dock" },
                        set: { showsDockIcon = $0 != "menuBar"; showsMenuBarIcon = $0 == "both" }
                    ))
                } label: {
                    Text("Dock and menu bar")
                }
                .formRowCentered()
                LabeledContent {
                    PopUpPicker(options: [(title: String(localized: "Permanent"), value: false), (title: String(localized: "Temporary Activation", defaultValue: "Temporary"), value: true)],
                                selection: $model.data.activatesTemporarily)
                } label: {
                    Text("Default activation")
                }
                .formRowCentered()
                Toggle(isOn: $model.data.asksBeforeActivatingMany) {
                    Text("Ask before activating more than \(UserData.manyFamilies.plain) families at once")
                    Text("Apps load every active font as they open, so activating many at once can slow them down.")
                }
                Toggle(isOn: $model.data.activatesDocumentFonts) {
                    Text("Auto-activate fonts in Adobe apps")
                    Text("Activates fonts for InDesign, Illustrator and Photoshop. The missing fonts dialog may still appear.")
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
                    Text("Lists the fonts in folders that Adobe apps load automatically for font testing.\n[Learn how to test fonts in Adobe apps](https://glyphsapp.com/learn/testing-your-fonts-in-adobe-apps)")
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
                #if !CICERO_TRIAL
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
                    if updates.isNightly {
                        Text("Version \(updates.version)")
                    } else {
                        Text("Version \(updates.version) (\(updates.build))")
                    }
                    if let updateStatus { Text(updateStatus) }
                }
                .formRowCentered(updateStatus == nil)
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
                #endif
                Toggle(isOn: $sharesUsageStatistics) {
                    Text("Share usage statistics")
                    Text("[Privacy Policy](https://cicero.maximilianinzinger.com/privacy)")
                }
            }
        }
        .formStyle(.grouped)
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

    private var updateStatus: String? {
        if let switching = updates.switching { return switching.full }
        if let newer = updates.newer { return String(localized: "Cicero \(newer.version) is available.") }
        if let version = updates.readyVersion { return String(localized: "Cicero \(version) is ready to install.") }
        switch updates.status {
        case .idle: return nil
        case .checking: return String(localized: "Checking for updates…")
        case .available(let version): return String(localized: "Cicero \(version) is available.")
        case .failed(let message): return String(localized: "Couldn’t check for updates: \(message)")
        case .upToDate:
            guard updates.runsOtherTrack else { return String(localized: "Up to date.") }
            let stable = updates.track == .stable
            guard updates.latest[updates.track] != nil else { return stable ? String(localized: "No stable version is available.") : String(localized: "No nightly is available.") }
            guard let latest = updates.olderOnTrack else { return String(localized: "Up to date.") }
            return stable ? String(localized: "Cicero \(latest.version) is the latest stable version.") : String(localized: "Cicero \(latest.version) is the latest nightly.")
        }
    }

    private var guessingExplanation: String {
        let what = String(localized: "If a font doesn’t state its classification, Cicero tries to recognize it from its letter shapes and, with Apple Intelligence, from its name. Everything stays on this Mac.")
        return switch ClassificationGuesser.availability {
        case .available: what
        case .notEnabled: what + " " + String(localized: "Turn on Apple Intelligence in System Settings to use names too.")
        case .notReady: what + " " + String(localized: "Apple Intelligence is getting ready.")
        case .unavailable: String(localized: "If a font doesn’t state its classification, Cicero tries to recognize it from its letter shapes. Everything stays on this Mac.")
        }
    }

    private var opensAtLogin: Bool { loginItem == .enabled || loginItem == .requiresApproval }
}

private extension DuplicateHandling {
    var title: String {
        switch self {
        case .ask: String(localized: "Ask Each Time")
        case .addCopy: String(localized: "Add as a Copy")
        case .skip: String(localized: "Skip")
        case .replace: String(localized: "Replace Existing Copy")
        }
    }
}

private extension InstallMethod {
    func title(intoFontLibrary: Bool) -> String {
        switch self {
        case .ask: String(localized: "Ask Each Time")
        case .copy: intoFontLibrary ? String(localized: "Copy to Cicero’s Library") : String(localized: "Copy to ~/Library/Fonts")
        case .move: intoFontLibrary ? String(localized: "Move to Cicero’s Library") : String(localized: "Move to ~/Library/Fonts")
        case .inPlace: String(localized: "Leave Files in Place")
        }
    }
}

struct LibrarySettingsRow: View {
    @Environment(AppModel.self) private var model
    @State private var changingLibrary = false

    var body: some View {
        LabeledContent {
            if model.syncOn, let url = model.data.fontLibrary?.url {
                Button(String(localized: "Show in Finder")) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            }
            Button(String(localized: "Change")) {
                if model.syncOn { changingLibrary = true } else { model.changeFontLibrary() }
            }
            .disabled(model.syncOptions.working != nil || model.sync.question != nil || model.waitingForLibrary != nil || model.job != nil || model.syncBusy || !model.librarySettingsAvailable)
            .alert(String(localized: "Change Cicero’s Library?"), isPresented: $changingLibrary) {
                Button(String(localized: "Move for All Macs")) { model.changeFontLibrary(sharedMove: true) }
                Button(String(localized: "Leave Sync on This Mac")) { model.changeFontLibrary(copy: true) }
                Button(String(localized: "Cancel"), role: .cancel) {}
            } message: {
                Text(String(localized: "Move for All Macs moves Cicero’s Library. Choose its new folder on your other Macs.\n\nLeave Sync on This Mac copies the fonts here and stops syncing. Your other Macs stay as they are."))
            }
        } label: {
            Text(String(localized: "Cicero’s Library"))
            Text(SyncPlace.displayPath(model.data.fontLibraryPath))
        }
    }
}
