import AppKit
import CiceroCore
import DiskArbitration

enum ApplicationsFolder {
    private static let dontAskKey = "applicationsFolder.dontAsk"
    private static let openAtLoginKey = "applicationsFolder.openAtLoginAfterMove"
    private static var hasCheckedAtLaunch = false
    private static var isMoving = false

    private static var openedBundle: URL? {
        let bundle = Bundle.main.bundleURL
        return bundle.pathExtension == "app" ? AppLocation.originalURL(of: bundle) : nil
    }

    static var isInApplicationsFolder: Bool {
        guard let bundle = openedBundle else { return true }
        return AppLocation.isInApplicationsFolder(bundle, home: .homeDirectory)
    }

    static func checkAtLaunch(model: AppModel) {
        guard !hasCheckedAtLaunch else { return }
        hasCheckedAtLaunch = true
        let defaults = UserDefaults.standard
        if isInApplicationsFolder {
            if defaults.bool(forKey: openAtLoginKey) {
                defaults.removeObject(forKey: openAtLoginKey)
                _ = LoginItem.set(true, model: model)
            }
        } else if !defaults.bool(forKey: dontAskKey) {
            Task { offerToMove(forOpenAtLogin: false) }
        }
    }

    static func offerToMove(forOpenAtLogin: Bool) {
        let alert = NSAlert()
        alert.messageText = String(localized: "Move Cicero to the Applications Folder?")
        alert.informativeText = String(localized: "App folders, opening at login and updates work only when Cicero is in the Applications folder.")
        alert.addButton(withTitle: String(localized: "Move to Applications Folder"))
        alert.addButton(withTitle: String(localized: "Don’t Move"))
        if !forOpenAtLogin {
            alert.showsSuppressionButton = true
            alert.suppressionButton?.title = String(localized: "Don’t ask again")
        }
        let response = alert.runModal()
        if !forOpenAtLogin, alert.suppressionButton?.state == .on {
            UserDefaults.standard.set(true, forKey: dontAskKey)
        }
        guard response == .alertFirstButtonReturn, !isMoving else { return }
        if let message = AppDelegate.launchModel?.quitWaitMessage {
            let wait = NSAlert()
            wait.messageText = String(localized: "Couldn’t Move Cicero to the Applications Folder")
            wait.informativeText = message.withFullStop
            wait.runModal()
            return
        }
        isMoving = true
        Task {
            defer { isMoving = false }
            do {
                try await move(forOpenAtLogin: forOpenAtLogin)
            } catch {
                let failure = NSAlert()
                failure.messageText = String(localized: "Couldn’t Move Cicero to the Applications Folder")
                failure.informativeText = error.localizedDescription
                failure.runModal()
            }
        }
    }

    private struct MoveError: LocalizedError {
        var errorDescription: String?
    }

    private static func move(forOpenAtLogin: Bool) async throws {
        if let message = AppDelegate.launchModel?.quitWaitMessage {
            throw MoveError(errorDescription: message.withFullStop)
        }
        let running = Bundle.main.bundleURL
        let original = AppLocation.originalURL(of: running)
        let volume = try? original.resourceValues(forKeys: [.volumeURLKey, .volumeIsReadOnlyKey])
        let move = AppLocation.move(
            from: original, volume: volume?.volume, volumeIsReadOnly: volume?.volumeIsReadOnly ?? true,
            volumeIsDiskImage: volume?.volume.map(isDiskImage) ?? false,
            home: .homeDirectory, canWriteToApplications: FileManager.default.isWritableFile(atPath: "/Applications"))

        // A Cicero running from there quits before its copy goes to the Trash, so the moved one opens instead of bringing it to the front.
        let replaced = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "")
            .filter { $0 != .current && $0.bundleURL?.standardizedFileURL.path == move.destination.standardizedFileURL.path }
        if !replaced.isEmpty {
            replaced.forEach { $0.terminate() }
            let deadline = ContinuousClock.now + .seconds(10)
            while !replaced.allSatisfy(\.isTerminated), ContinuousClock.now < deadline {
                try? await Task.sleep(for: .milliseconds(100))
            }
            guard replaced.allSatisfy(\.isTerminated) else {
                throw MoveError(errorDescription: String(localized: "Another copy of Cicero is still running in the Applications folder. Quit it and try again."))
            }
        }
        if let message = AppDelegate.launchModel?.quitWaitMessage {
            throw MoveError(errorDescription: message.withFullStop)
        }

        let previousOpenAtLogin = UserDefaults.standard.object(forKey: openAtLoginKey)
        try AppLocation.install(running, at: move.destination)
        if let original = move.originalToTrash {
            _ = try? Trash.move(original)
        }
        if forOpenAtLogin { UserDefaults.standard.set(true, forKey: openAtLoginKey) }
        let processes = [ProcessInfo.processInfo.processIdentifier] + replaced.map(\.processIdentifier)
        let relaunching = try relaunch(move.destination, detaching: move.diskImageToDetach, after: processes)
        NSApp.terminateFromRunLoop(ifCancelled: {
            relaunching.terminate()
            if forOpenAtLogin {
                if let previousOpenAtLogin {
                    UserDefaults.standard.set(previousOpenAtLogin, forKey: openAtLoginKey)
                } else {
                    UserDefaults.standard.removeObject(forKey: openAtLoginKey)
                }
            }
        })
    }

    private static func relaunch(_ app: URL, detaching diskImage: URL?, after processes: [pid_t]) throws -> Process {
        let script = """
            app=$1 image=$2
            shift 2
            for pid in "$@"; do
                for _ in $(seq 600); do kill -0 "$pid" 2>/dev/null || break; sleep 0.1; done
            done
            for pid in "$@"; do kill -0 "$pid" 2>/dev/null && exit 0; done
            [ -z "$image" ] || /usr/bin/hdiutil detach "$image" -quiet
            /usr/bin/open "$app"
            """
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", script, "sh", app.path, diskImage?.path ?? ""] + processes.map(String.init)
        try process.run()
        return process
    }

    private static func isDiskImage(_ volume: URL) -> Bool {
        guard let session = DASessionCreate(kCFAllocatorDefault),
              let disk = DADiskCreateFromVolumePath(kCFAllocatorDefault, session, volume as CFURL),
              let description = DADiskCopyDescription(disk) as? [String: Any]
        else { return false }
        return description[kDADiskDescriptionDeviceModelKey as String] as? String == "Disk Image"
    }
}
