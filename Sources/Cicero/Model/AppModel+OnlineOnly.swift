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
        let id = UUID()
        downloadingPaths[id] = Set(paths)
        fileDownloads[id] = DownloadProgress(files: 0, totalFiles: paths.count, bytes: 0, totalBytes: 0)
        let wanted = Set(paths).filter { library.neverOnDisk.contains($0) || data.records.inPlace.contains($0) }
        let task = Task { [weak self] in
            await Reachability.download(paths) { [weak self] state in
                Task { @MainActor in
                    guard let self, let shown = self.fileDownloads[id], state.sequence > shown.sequence else { return }
                    self.fileDownloads[id] = state
                }
            }
        }
        fileDownloadTasks[id] = task
        Task { [weak self] in
            let failed = await task.value
            guard let self else { return }
            fileDownloadTasks[id] = nil
            FontLoader.shared.invalidate(paths: Set(paths).subtracting(failed))
            if failed.count < paths.count {
                fileDownloads[id] = nil
                downloadedToTurnOn.formUnion(wanted.subtracting(failed))
                turnOnDownloaded()
                let scan = rescan(), deadline = ContinuousClock.now + .seconds(60)
                while lastEndedScan < scan, ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(50)) }
            }
            endDownload(id, failed: failed, holding: false)
            fileDownloads[id] = nil
            if task.isCancelled {
                showToast("Download stopped")
            } else if failed.isEmpty {
                showToast(paths.count == 1 ? "Downloaded 1 font file" : "Downloaded \(paths.count.plain) font files")
            } else {
                showToast(paths.count == 1
                    ? "Couldn’t download the font file. Check your connection and try again"
                    : "Couldn’t download \(failed.count.plain) of \(paths.count.plain) font files. Check your connection and try again")
            }
        }
    }
}
