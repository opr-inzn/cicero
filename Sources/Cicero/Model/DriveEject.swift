import CiceroCore
import DiskArbitration
import Foundation

nonisolated final class DriveEject: Sendable {
    // macOS holds up the eject, whichever app asked for it, until it has this answer.
    private static let longest: Duration = .seconds(2.5)
    private let leave: @MainActor @Sendable (String) -> Bool
    private let queue = DispatchQueue(label: "Cicero drive eject", qos: .userInitiated)

    init(leave: @escaping @MainActor @Sendable (String) -> Bool) {
        self.leave = leave
    }

    func start() {
        guard let session = DASessionCreate(nil) else { return }
        DARegisterDiskUnmountApprovalCallback(session, nil, { disk, context in
            if let context, let description = DADiskCopyDescription(disk) as? [String: Any],
               let volume = description[kDADiskDescriptionVolumePathKey as String] as? URL {
                Unmanaged<DriveEject>.fromOpaque(context).takeUnretainedValue().letGo(of: volume.path)
            }
            return nil
        }, Unmanaged.passRetained(self).toOpaque())
        DASessionSetDispatchQueue(Unmanaged.passRetained(session).takeUnretainedValue(), queue)
    }

    private func letGo(of volume: String) {
        let deadline = ContinuousClock.now + Self.longest, done = DispatchSemaphore(value: 0)
        // A silent server holds up whatever asks it anything, but never the answer.
        Task.detached(priority: .userInitiated) { [leave] in
            defer { done.signal() }
            // A removed location is no longer known, but its files can still be mapped.
            guard MappedFonts.holdsFonts(on: volume) || MappedFonts.mapsFiles(on: volume) else { return }
            while !(await MainActor.run { ContinuousClock.now >= deadline || leave(volume) }) { try? await Task.sleep(for: .milliseconds(50)) }
            if ContinuousClock.now < deadline { MappedFonts.letGo(of: volume, until: deadline) }
        }
        _ = done.wait(timeout: .now() + Self.longest / .seconds(1))
    }
}
