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

    func onlineOnlyNote(of family: Family) -> OnlineOnlyCardNote? {
        guard library.onlineOnlyFamilies[family.id] != nil, !family.faces.allSatisfy(\.isMissingFile) else { return nil }
        let places = shownPlaces, cache = onlineOnlyCache
        if cache.places != places {
            let inPlaces = places.isEmpty ? nil : onlineOnlyFiles(in: places)
            var notes: [String: OnlineOnlyCardNote] = [:]
            for (id, paths) in library.onlineOnlyFamilies {
                let shown = Set(inPlaces.map { inPlaces in paths.filter(inPlaces.contains) } ?? paths)
                guard !shown.isEmpty else { continue }
                notes[id] = OnlineOnlyCardNote(count: shown.count, service: .holding(shown, in: cache.services))
            }
            cache.places = places
            cache.notes = notes
        }
        return cache.notes[family.id]
    }

    func cloudService(holding paths: some Sequence<String>) -> ActivationEngine.CloudService? {
        .holding(paths, in: onlineOnlyCache.services)
    }

    private var onlineOnlyCache: OnlineOnlyNotes {
        if let cache = onlineOnlyNotes { return cache }
        var services: [String: ActivationEngine.CloudService] = [:]
        var parents: [String: ActivationEngine.CloudService?] = [:]
        let home = NSHomeDirectory()
        let syncedHome = ["Desktop", "Documents"].map { home + "/" + $0 }
            .filter { ActivationEngine.cloudService(syncing: URL(fileURLWithPath: $0, isDirectory: true)) == .iCloudDrive }
            .map { $0 + "/" }
        func inSyncedHome(_ path: String) -> Bool { syncedHome.contains { path.hasPrefix($0) } }
        for (id, paths) in library.onlineOnlyFiles where !paths.isEmpty {
            let watched = folder(id)
            let synced = watched.flatMap { ActivationEngine.cloudService(syncing: URL(fileURLWithPath: $0.path, isDirectory: true)) }
            for path in paths where services[path] == nil {
                var service = ActivationEngine.cloudService(ofPath: path) ?? synced
                if service == nil, inSyncedHome(path) { service = .iCloudDrive }
                if service == nil, watched == nil {
                    var real = path
                    var info = stat()
                    if lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFLNK {
                        real = URL(fileURLWithPath: path, isDirectory: false).resolvingSymlinksInPath().path
                        service = ActivationEngine.cloudService(ofPath: real) ?? (inSyncedHome(real) ? .iCloudDrive : nil)
                    }
                    if service == nil {
                        let parent = (real as NSString).deletingLastPathComponent
                        if parents[parent] == nil { parents[parent] = ActivationEngine.cloudService(syncing: URL(fileURLWithPath: parent, isDirectory: true)) }
                        service = parents[parent] ?? nil
                    }
                }
                if let service { services[path] = service }
            }
        }
        let cache = OnlineOnlyNotes(services: services)
        onlineOnlyNotes = cache
        return cache
    }

    func downloadUnlisted(_ paths: [String]) {
        let paths = Array(Set(paths)).sorted()
        guard !paths.isEmpty else { return }
        guard !isDownloading(any: paths) else { return showToast(String(localized: "Wait for the download to finish first")) }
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

struct OnlineOnlyCardNote {
    let count: Int
    let service: ActivationEngine.CloudService?

    var place: String {
        switch service {
        case .iCloudDrive: String(localized: "in iCloud")
        case .dropbox: String(localized: "in Dropbox")
        case .googleDrive: String(localized: "in Google Drive")
        case .other, nil: String(localized: "online only")
        }
    }
}

final class OnlineOnlyNotes {
    let services: [String: ActivationEngine.CloudService]
    var places: Set<SidebarItem>?
    var notes: [String: OnlineOnlyCardNote] = [:]

    init(services: [String: ActivationEngine.CloudService]) {
        self.services = services
    }
}

extension ActivationEngine.CloudService {
    static func holding(_ paths: some Sequence<String>, in services: [String: Self]) -> Self? {
        var found: Self?
        for path in paths {
            guard let service = services[path] ?? ActivationEngine.cloudService(ofPath: path), service != .other, found == nil || found == service else { return nil }
            found = service
        }
        return found
    }
}
