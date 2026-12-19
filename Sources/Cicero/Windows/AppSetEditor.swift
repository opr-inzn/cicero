import AppKit
import CiceroCore
import ServiceManagement
import SwiftUI

struct AppSetEditor: View {
    let id: UUID
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var loginItem = LoginItem.status
    @State private var selection: Set<String> = []

    var body: some View {
        let apps = model.linkedApps(of: id)
        let isLocation = model.data.folders.contains { $0.id == id }
        VStack(alignment: .leading, spacing: 14) {
            Text("Activate “\(model.appsOwnerName(id))” with Apps").font(.title2.bold())
            Text(isLocation
                ? "When one of these apps opens, Cicero activates this location’s inactive fonts and deactivates them when the app quits. Fonts you activated yourself stay active. This works while Cicero is open."
                : "When one of these apps opens, Cicero activates this folder’s inactive fonts and deactivates them when the app quits. Fonts you activated yourself stay active. This works while Cicero is open.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            List(selection: $selection) {
                ForEach(Array(apps.enumerated()), id: \.element.bundleID) { index, app in
                    HStack(spacing: 8) {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: app.path))
                            .resizable()
                            .frame(width: 20, height: 20)
                        Text(app.name)
                        Spacer()
                        if model.appSets.isRunning(app) {
                            Text("Open").foregroundStyle(.secondary)
                        }
                    }
                    .cardRow(index)
                }
            }
            .overlay {
                if apps.isEmpty {
                    Text("No apps yet").foregroundStyle(.secondary)
                }
            }
            .inCard(
                add: CardListButton(title: String(localized: "Add App"),
                                     help: isLocation ? String(localized: "Add the apps that need this location’s fonts") : String(localized: "Add the apps that need this folder’s fonts")) { model.presentAppPicker(for: id) },
                remove: CardListButton(title: String(localized: "Remove Apps"), help: String(localized: "Remove the selected apps")) {
                    for bundleID in selection { model.removeApp(bundleID, from: id) }
                    selection = []
                },
                canRemove: !selection.isEmpty
            )
            .frame(height: 170)
            HStack {
                loginToggle
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 460)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            loginItem = LoginItem.status
        }
    }

    @ViewBuilder
    private var loginToggle: some View {
        Toggle("Open Cicero at login", isOn: Binding(
            get: { loginItem == .enabled || loginItem == .requiresApproval },
            set: { loginItem = LoginItem.set($0, model: model) }
        ))
        .toggleStyle(.checkbox)
        if loginItem == .requiresApproval {
            Button("Allow in Login Items") { SMAppService.openSystemSettingsLoginItems() }
                .buttonStyle(.link)
        }
    }
}

enum LoginItem {
    static var status: SMAppService.Status { SMAppService.mainApp.status }

    static func set(_ enabled: Bool, model: AppModel) -> SMAppService.Status {
        if enabled, !ApplicationsFolder.isInApplicationsFolder {
            ApplicationsFolder.offerToMove(forOpenAtLogin: true)
            return status
        }
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            model.showToast(enabled ? String(localized: "Couldn’t add Cicero to Login Items") : String(localized: "Couldn’t remove Cicero from Login Items"))
        }
        DockIcon.update()
        return status
    }
}
