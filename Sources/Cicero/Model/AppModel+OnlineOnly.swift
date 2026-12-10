import CiceroCore
import Foundation

extension AppModel {
    func isDownloading(any paths: some Collection<String>) -> Bool {
        guard !fileDownloads.isEmpty || !downloadingPaths.isEmpty, !paths.isEmpty else { return false }
        return downloadingPaths.values.contains { !$0.isDisjoint(with: paths) }
    }

    func onlineOnlyPaths(ofSet id: UUID) -> [String] {
        guard !library.onlineOnlyFamilies.isEmpty else { return [] }
        let members = data.members(ofSet: id)
        return Array(Set(library.onlineOnlyPaths(ofMembers: members.families, styles: members.styles).values.joined()))
    }

    func onlineOnlyPaths(ofTag name: String) -> [String] {
        guard !library.onlineOnlyFamilies.isEmpty else { return [] }
        return Array(Set(library.onlineOnlyPaths(ofMembers: data.families(tagged: name)).values.joined()))
    }

    func onlineOnlyNote(of family: Family) -> (count: Int, place: String)? {
        guard library.onlineOnlyFamilies[family.id] != nil, !family.faces.allSatisfy(\.isMissingFile) else { return nil }
        let paths = onlineOnlyStylePaths(of: [family])
        guard !paths.isEmpty else { return nil }
        let place = switch ActivationEngine.CloudService.holding(paths) {
        case .iCloudDrive: "in iCloud"
        case .dropbox: "in Dropbox"
        case .googleDrive: "in Google Drive"
        case .other, nil: "online only"
        }
        return (paths.count, place)
    }

    func downloadUnlisted(_ paths: [String]) {
        let paths = Array(Set(paths)).sorted()
        guard !paths.isEmpty else { return }
        guard !isDownloading(any: paths) else { return showToast("Wait for the download to finish first") }
        let wanted = Set(paths).filter { library.neverOnDisk.contains($0) || data.records.inPlace.contains($0) }
        Task { [weak self] in
            guard let self else { return }
            let (failed, stopped) = await trackedDownload(paths, holding: false, beforeEnd: { failed in
                guard failed.count < paths.count else { return }
                self.downloadedToTurnOn.formUnion(wanted.subtracting(failed))
                self.turnOnDownloaded()
                await self.waitForScan(self.rescan())
            })
            showDownloadToast(total: paths.count, failed: failed.count, stopped: stopped)
        }
    }
}

extension ActivationEngine.CloudService {
    static func holding(_ paths: some Sequence<String>) -> Self? {
        var found: Self?
        for path in paths {
            guard let service = ActivationEngine.cloudService(ofPath: path), service != .other, found == nil || found == service else { return nil }
            found = service
        }
        return found
    }
}
