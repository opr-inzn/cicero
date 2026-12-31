import SwiftUI

struct SettingsWindow: View {
    @Environment(AppModel.self) private var model
    @Environment(Updates.self) private var updates
    @State private var tab = SettingsTab.general
    @State private var window: NSWindow?
    @State private var focusChecked = false

    private enum SettingsTab { case general, locations, sync, sidebar, coverage, tools }

    var body: some View {
        TabView(selection: $tab) {
            Tab("General", systemImage: "gearshape", value: .general) { GeneralSettings() }
            Tab("Locations", systemImage: "folder", value: .locations) { FoldersSettings() }
            Tab("Sync", systemImage: "arrow.triangle.2.circlepath", value: .sync) { SyncSettings() }
            Tab("Sidebar", systemImage: "sidebar.leading", value: .sidebar) { SidebarSettings() }
            Tab("Coverage", systemImage: "character.textbox", value: .coverage) { CharacterSetsSettings() }
            Tab("CLI & MCP", systemImage: "terminal", value: .tools) { ToolsSettings() }
        }
        .frame(width: 600, height: 580)
        .background { WindowReader { window = $0 } }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { note in
            guard !focusChecked, let window = note.object as? NSWindow, window === self.window else { return }
            focusChecked = true
            DispatchQueue.main.async { releaseToolbarFocus(in: window) }
        }
        .onAppear {
            showGeneralIfAsked()
            showSyncIfAsked()
            CommandLineTool.State.shared.checkServer()
        }
        .task(id: model.syncSettingsBlocked) {
            if model.syncSettingsBlocked {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
            }
            guard !Task.isCancelled else { return }
            model.syncOptions.delayedBlock = model.syncSettingsBlocked
        }
        .onDisappear {
            focusChecked = false
            model.syncOptions.windowRevision &+= 1
            model.syncOptions.click.cancelWait()
            model.syncOptions.changingLibrary = false
            model.syncOptions.shareFailures = []
            model.syncOptions.delayedBlock = false
        }
        .onChange(of: model.showsSyncSettings, showSyncIfAsked)
        .onChange(of: updates.showsGeneralSettings, showGeneralIfAsked)
        .confirmationDialog(
            updates.switchOffer.map(switchTitle) ?? "",
            isPresented: Binding(get: { updates.switchOffer != nil }, set: { if !$0 { updates.switchOffer = nil } }),
            presenting: updates.switchOffer
        ) { release in
            Button(release.isNightly ? "Switch to \(release.version)" : "Go Back to \(release.version)") { switchTo(release) }
                .disabled(model.job != nil || updates.switching != nil)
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
    }

    // With keyboard navigation on, a toolbar tab that had the focus when the window closed still has it when it opens again, and macOS 27 draws the ring around its icon.
    private func releaseToolbarFocus(in window: NSWindow) {
        guard let focused = window.firstResponder as? NSView, let content = window.contentView,
              !focused.isDescendant(of: content) else { return }
        window.makeFirstResponder(nil)
    }

    private func showSyncIfAsked() {
        guard model.showsSyncSettings else { return }
        model.showsSyncSettings = false
        tab = .sync
    }

    private func showGeneralIfAsked() {
        guard updates.showsGeneralSettings else { return }
        updates.showsGeneralSettings = false
        tab = .general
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
        release.isNightly ? String(localized: "Switch to Cicero \(release.version)?") : String(localized: "Go back to Cicero \(release.version)?")
    }

    private func switchMessage(_ release: Updates.Release) -> String {
        let version = release.version
        return release.isNightly
            ? String(localized: "No nightly is newer than this version. The latest nightly has new features, but may not have every fix this version has. Cicero saves your setup to its Backups folder, replaces this version with Cicero \(version), and opens it again.")
            : String(localized: "No stable version is newer than this nightly. Cicero saves your setup to its Backups folder, replaces this version with Cicero \(version), and opens it again. Anything this nightly added to your setup that \(version) doesn’t know may be lost; the saved setup keeps it.")
    }
}
