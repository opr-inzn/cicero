import CoreText
import Foundation

extension ActivationEngine {
    @concurrent
    public func syncAppSets(_ wanted: [String: Set<String>], faces: [String: LibraryFace], records: ActivationRecords) async -> ActivationResult {
        var records = records
        var release: [String] = []
        for (path, record) in records.temporary where record.scope == .whileAppsRun {
            if let apps = wanted[path], !apps.isEmpty {
                records.temporary[path]?.apps = apps.sorted()
            } else {
                release.append(path)
            }
        }
        let requested = wanted.compactMap { $0.value.isEmpty ? nil : $0.key }
        let ready = await cancelTurningOff(requested, untilQuit: true)
        let candidates = requested.filter { path in
            guard records.temporary[path] == nil, let face = faces[path] else { return false }
            return !face.state.isActive
        }.sorted()
        // fontd downloads a file it's given that a cloud service took off the Mac, and nobody asked for that when an app opens.
        let online = candidates.filter(Reachability.isOnlineOnly)
        let register = candidates.filter { !online.contains($0) }

        if !release.isEmpty {
            let stuck = await endSessionRegistrations(release, records: records)
            for path in release where !stuck.contains(path) { records.temporary[path] = nil }
        }
        var failed: [String] = []
        var succeeded = 0
        if !register.isEmpty {
            let session = Self.currentSession()
            let stuck = ready ? await registerAndConfirm(register, scope: .session) : Set(register)
            for path in register {
                if stuck.contains(path) {
                    failed.append(path)
                } else {
                    records.temporary[path] = TemporaryRecord(scope: .whileAppsRun, session: session, apps: wanted[path]?.sorted())
                    succeeded += 1
                }
            }
        }
        verifyDisabledSessions(register, records: &records)
        failed += online
        let message = !online.isEmpty
            ? (online.count == 1 ? String(localized: "1 font file is online only, so it wasn’t activated. Download it first") : String(localized: "\(online.count.plain) font files are online only, so they weren’t activated. Download them first"))
            : failed.isEmpty
            ? (succeeded == 1 ? String(localized: "Activated 1 file") : String(localized: "Activated \(succeeded.plain) files"))
            : String(localized: "Couldn’t activate \(failed.count.plain) of \((failed.count + succeeded).plain) files")
        var result = ActivationResult(records: records, succeeded: succeeded, failed: failed, message: message)
        result.onlineOnly = online
        return result
    }
}
