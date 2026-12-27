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
        FontLoader.shared.copyFromDrives()
    }

    private func letGo(of volume: String) {
        guard volume != "/" else { return }
        let deadline = ContinuousClock.now + Self.longest, done = DispatchSemaphore(value: 0)
        // A silent server holds up whatever asks it anything, but never the answer.
        Task.detached(priority: .userInitiated) { [leave] in
            while ContinuousClock.now < deadline {
                if await leave(volume), MappedFonts.letGo(on: volume, until: deadline) { break }
                try? await Task.sleep(for: .milliseconds(50))
            }
            done.signal()
        }
        _ = done.wait(timeout: .now() + Self.longest / .seconds(1))
    }
}
