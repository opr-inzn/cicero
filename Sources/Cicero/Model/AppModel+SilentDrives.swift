import CiceroCore
import Foundation

extension AppModel {
    func silentDrive(ofFolder id: UUID) -> String? {
        availability(ofFolder: id) == nil ? silentLocations[id] : nil
    }

    func askDrives(of ids: Set<UUID>? = nil) {
        drivesToAsk.formUnion(ids ?? Set(data.folders.map(\.id)))
        guard !drivesToAsk.isEmpty, driveLookup == nil else { return }
        driveLookup = Task { [weak self] in
            while let self, !drivesToAsk.isEmpty {
                let places = data.folders.reduce(into: [:]) { $0[$1.id] = $1.path }, mounts = FolderPath.mounts
                let drives = await Reachability.networkDrives(of: places)
                guard places == data.folders.reduce(into: [:], { $0[$1.id] = $1.path }), mounts == FolderPath.mounts else { continue }
                locationDrives = drives
                showSilentLocations()
                let asked = Set(drives.filter { drivesToAsk.contains($0.key) }.values)
                drivesToAsk = []
                asked.forEach(ask)
            }
            self?.driveLookup = nil
        }
    }

    private func ask(_ drive: String) {
        guard let question = DriveQuestion.ask(drive) else { return }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(10), clock: .suspending)
            guard question.isOpen, let self else { return }
            silentDrives.insert(drive)
            showSilentLocations()
            let shown = SuspendingClock.now
            await question.closed()
            try? await Task.sleep(until: shown + .seconds(2), clock: .suspending)
            silentDrives.remove(drive)
            showSilentLocations()
        }
    }

    private func showSilentLocations() {
        let silent = locationDrives.filter { silentDrives.contains($0.value) }.mapValues { ($0 as NSString).lastPathComponent }
        if silent != silentLocations { silentLocations = silent }
    }
}
