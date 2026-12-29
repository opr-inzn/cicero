import CiceroCore
import Foundation

extension AppModel {
    func silentDrive(ofFolder id: UUID) -> String? {
        availability(ofFolder: id) == nil ? silentLocations[id] : nil
    }

    func askDrives(of ids: Set<UUID>? = nil) {
        let drives = showSilentLocations()
        for drive in Set(drives.filter { ids?.contains($0.key) ?? true }.values) {
            guard let question = DriveQuestion.ask(drive) else { continue }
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
    }

    @discardableResult
    private func showSilentLocations() -> [UUID: String] {
        let drives = data.folders.reduce(into: [:]) { $0[$1.id] = Reachability.networkDrive(of: $1.path) }
        let silent = drives.filter { silentDrives.contains($0.value) }.mapValues { ($0 as NSString).lastPathComponent }
        if silent != silentLocations { silentLocations = silent }
        return drives
    }
}
