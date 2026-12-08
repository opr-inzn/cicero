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
