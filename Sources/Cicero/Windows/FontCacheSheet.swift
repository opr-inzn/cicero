import AppKit
import Combine
import CiceroCore
import SwiftUI

extension View {
    func fontCacheSheet(isPresented: Binding<Bool>, showsToasts: Bool = false) -> some View {
        modifier(FontCacheSheetModifier(isPresented: isPresented, showsToasts: showsToasts))
    }
}

private struct FontCacheSheetModifier: ViewModifier {
    @Environment(AppModel.self) private var model
    @Binding var isPresented: Bool
    let showsToasts: Bool
    @State private var cleared = AppModel.ClearedCaches()
    @State private var waitsForSheet = false
    @State private var isShowingResult = false

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $isPresented) {
                guard waitsForSheet else { return }
                waitsForSheet = false
                isShowingResult = true
            } content: {
                FontCacheSheet { show($0) }
            }
            .alert(title, isPresented: $isShowingResult) {
                if cleared.system {
                    Button("Restart Now") {
                        Task {
                            if await AppleScript.run("tell application \"loginwindow\" to «event aevtrrst»") != nil {
                                model.showToast(String(localized: "Couldn’t restart. Choose Apple menu\u{00A0}→\u{00A0}Restart"))
                            }
                        }
                    }
                    Button("Later", role: .cancel) {}
                } else {
                    Button("OK", role: .cancel) {}
                }
            } message: {
                Text(message)
            }
    }

    private func show(_ result: AppModel.ClearedCaches) {
        guard result.system || result.message != nil else { return }
        if showsToasts, !result.system, let message = result.message { return model.showToast(message) }
        cleared = result
        if isPresented { waitsForSheet = true } else { isShowingResult = true }
    }

    private var title: String {
        switch (cleared.any, cleared.leftSome) {
        case (true, false): String(localized: "Font Caches Cleared")
        case (true, true): String(localized: "Some Font Caches Weren’t Cleared")
        case (false, true): String(localized: "Font Caches Weren’t Cleared")
        case (false, false): String(localized: "No Font Caches Found")
        }
    }

    private var message: String {
        let restart = cleared.system ? String(localized: "Apps that are open keep using the old caches until you restart your Mac.") : nil
        return [cleared.message, restart].compactMap(\.self).joined(separator: "\n\n")
    }
}

struct FontCacheSheet: View {
    let onCleared: (AppModel.ClearedCaches) -> Void
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var currentUser = true
    @State private var allUsers = false
    @State private var apps: Set<AppFontCaches.App> = []
    @State private var adobeCaches: AppFontCaches.Found?
    @State private var runningApps: [AppFontCaches.App: String] = [:]
    @State private var isClearing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Clear Font Caches").font(.title2.bold())
                Text("macOS and some apps cache font lists that can become stale after fonts change. Clearing them forces the lists to rebuild. You may need to restart your Mac afterward.")
                    .foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 10) {
                DetailToggle(String(localized: "macOS (your account)"), detail: String(localized: "Removes your account’s font caches and restarts the font service."), isOn: $currentUser)
                DetailToggle(String(localized: "macOS (all users)"), detail: String(localized: "Needs an administrator password."), isOn: $allUsers)
                DetailToggle(String(localized: "Adobe apps"), detail: adobeDetail, isOn: includes(.adobe))
                    .disabled(runningApps[.adobe] != nil || adobeCaches?.isEmpty == true)
                DetailToggle(String(localized: "Microsoft Office"), detail: officeDetail, isOn: includes(.office))
                    .disabled(runningApps[.office] != nil)
            }
            .fixedSize(horizontal: false, vertical: true)
            .disabled(isClearing)
            HStack {
                if isClearing {
                    ProgressView().controlSize(.small)
                    Text("Clearing…").foregroundStyle(.secondary)
                }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .disabled(isClearing)
                Button("Clear") { clear() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(isClearing || (!currentUser && !allUsers && eligibleApps.isEmpty))
            }
        }
        .padding(20)
        .frame(width: 520)
        .interactiveDismissDisabled(isClearing)
        .task {
            adobeCaches = await Task.detached(priority: .utility) { AppFontCaches.find(.adobe) }.value
        }
        .onReceive(NSWorkspace.shared.publisher(for: \.runningApplications)) { running in
            var names: [AppFontCaches.App: String] = [:]
            for app in AppFontCaches.App.allCases {
                names[app] = running.first { $0.bundleIdentifier.map(app.bundleIDs.contains) ?? false }?.localizedName
            }
            runningApps = names
        }
    }

    private func includes(_ app: AppFontCaches.App) -> Binding<Bool> {
        Binding(get: { apps.contains(app) }, set: { if $0 { apps.insert(app) } else { apps.remove(app) } })
    }

    private var adobeDetail: String {
        if let name = runningApps[.adobe] { return String(localized: "Quit \(name) first.") }
        guard let found = adobeCaches else { return String(localized: "Looking for caches…") }
        if found.isEmpty { return String(localized: "No caches found.") }
        return String(localized: "Moves \(found.size.formatted(.byteCount(style: .file))) of cache files to the Trash.")
    }

    private var officeDetail: String {
        if let name = runningApps[.office] { return String(localized: "Quit \(name) first.") }
        if #available(macOS 27, *) {
            return String(localized: "macOS may not let Cicero into Office’s folders. You can manage access in System Settings → Privacy & Security.")
        }
        return String(localized: "macOS asks for permission before Cicero looks inside Office’s folders.")
    }

    private var eligibleApps: [AppFontCaches.App] {
        AppFontCaches.App.allCases.filter { app in
            apps.contains(app) && runningApps[app] == nil && (app != .adobe || adobeCaches?.isEmpty != true)
        }
    }

    private func clear() {
        isClearing = true
        var scopes: [SystemFontCaches.Scope] = []
        if currentUser { scopes.append(.currentUser) }
        if allUsers { scopes.append(.allUsers) }
        let chosen = eligibleApps
        Task {
            let cleared = await model.clearCaches(scopes: scopes, apps: chosen)
            onCleared(cleared)
            dismiss()
        }
    }
}
