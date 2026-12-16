import AppKit
import CiceroCore
import UniformTypeIdentifiers

extension AppModel {
    func newApplicationSet(with families: [Family] = []) {
        prompt(String(localized: "New App Folder"), confirm: String(localized: "Create")) { name in
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            let set = FontSet(name: trimmed, families: families.map(\.id))
            self.data.sets.append(set)
            self.data.sidebar.hidden.remove(SidebarSection.sets.key)
            self.selection = .set(set.id)
            self.ask { $0.editingApps = set.id }
        }
    }

    func linkedApps(of id: UUID) -> [LinkedApp] {
        data.sets.first { $0.id == id }?.apps ?? data.folders.first { $0.id == id }?.apps ?? []
    }

    func appsOwnerName(_ id: UUID) -> String {
        data.sets.first { $0.id == id }?.name ?? data.folders.first { $0.id == id }.map { data.named($0).displayName } ?? ""
    }

    func appsOwnerNoun(_ id: UUID) -> String {
        data.folders.contains { $0.id == id } ? String(localized: "location") : String(localized: "folder")
    }

    func presentAppPicker(for id: UUID) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = true
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        panel.prompt = String(localized: "Add")
        panel.message = data.folders.contains { $0.id == id }
            ? String(localized: "Choose the apps that need this location’s fonts.")
            : String(localized: "Choose the apps that need this folder’s fonts.")
        guard panel.runModal() == .OK else { return }
        addApps(panel.urls, to: id)
    }

    func addApps(_ urls: [URL], to id: UUID) {
        if let set = data.sets.first(where: { $0.id == id }), set.apps.isEmpty, !data.canLinkApps(toSet: id) {
            return showToast(String(localized: "“\(set.name)” is inside a folder or holds folders, so it can’t have apps"))
        }
        var apps = linkedApps(of: id)
        let before = apps.count
        for url in urls {
            guard let bundleID = Bundle(url: url)?.bundleIdentifier, !apps.contains(where: { $0.bundleID == bundleID }) else { continue }
            let display = FileManager.default.displayName(atPath: url.path)
            let name = display.lowercased().hasSuffix(".app") ? String(display.dropLast(4)) : display
            apps.append(LinkedApp(bundleID: bundleID, name: name, path: url.path))
        }
        setLinkedApps(apps, of: id)
        guard apps.count > before else { return }
        let item: SidebarItem = data.sets.contains { $0.id == id } ? .set(id) : .folder(id)
        afterDownloadingMembers(of: [item], to: .useWithApps) {}
    }

    func removeApp(_ bundleID: String, from id: UUID) {
        setLinkedApps(linkedApps(of: id).filter { $0.bundleID != bundleID }, of: id)
    }

    private func setLinkedApps(_ apps: [LinkedApp], of id: UUID) {
        if let index = data.sets.firstIndex(where: { $0.id == id }) {
            data.sets[index].apps = apps
        } else if let index = data.folders.firstIndex(where: { $0.id == id }) {
            data.folders[index].apps = apps
        }
    }
}
