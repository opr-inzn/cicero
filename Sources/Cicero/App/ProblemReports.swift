import AppKit
import MetricKit

final class ProblemReports: NSObject, MXMetricManagerSubscriber, NSSharingServiceDelegate {
    static let shared = ProblemReports()
    static let address = "cicero@maximilianinzinger.com"
    private static let checkedKey = "problemReports.checkedThrough"
    private nonisolated static let shortestFreeze = 2.0
    private nonisolated static let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Cicero/Problem Reports", isDirectory: true)
    private var isWaitingToAsk = false

    func start() {
        guard Bundle.main.bundleURL.pathExtension == "app", !UsageStatistics.isTestBuild else { return }
        MXMetricManager.shared.add(self)
        let since = UserDefaults.standard.object(forKey: Self.checkedKey) as? Date
        let now = Date.now
        Task.detached(priority: .utility) {
            let notes = since.map { Self.saveCrashes(since: $0, until: now) } ?? []
            await MainActor.run {
                UserDefaults.standard.set(now, forKey: Self.checkedKey)
                UsageStatistics.sendProblems("Cicero.crash", notes: notes)
                self.askSoon()
            }
        }
    }

    nonisolated func didReceive(_ payloads: [MXDiagnosticPayload]) {
        var notes: [[String: String]] = []
        for payload in payloads {
            for hang in payload.hangDiagnostics ?? [] {
                let seconds = hang.hangDuration.converted(to: .seconds).value
                guard seconds >= Self.shortestFreeze else { continue }
                let json = hang.jsonRepresentation()
                let name = "Cicero-freeze-\(Self.stamp(payload.timeStampEnd))-\(UUID().uuidString.prefix(8)).json"
                if Self.save(String(decoding: json, as: UTF8.self), named: name) {
                    notes.append(Self.freezeNote(json, build: hang.metaData.applicationBuildVersion, seconds: seconds))
                }
            }
        }
        guard !notes.isEmpty else { return }
        Task { @MainActor in
            UsageStatistics.sendProblems("Cicero.freeze", notes: notes)
            self.askSoon()
        }
    }

    private static var version: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(version) (\(build))"
    }

    static var versionLine: String {
        "Cicero \(version), \(macOSVersion)"
    }

    nonisolated static var macOSVersion: String {
        let system = ProcessInfo.processInfo.operatingSystemVersion
        return "macOS \(system.majorVersion).\(system.minorVersion).\(system.patchVersion)"
    }

    static var issueURL: URL {
        return URL(string: "https://github.com/opr-inzn/cicero/issues/new?template=bug.yml&version=\(encoded(version))&macos=\(encoded(macOSVersion))")!
    }

    static func reportByEmail() {
        openMail(subject: String(localized: "Issue with Cicero"),
                 body: String(localized: "What happened, and what did you do before it?") + "\n\n\n" + versionLine)
    }

    private func askSoon() {
        guard !isWaitingToAsk, !Self.pending().isEmpty else { return }
        isWaitingToAsk = true
        Task {
            try? await Task.sleep(for: .seconds(3))
            while NSApp.modalWindow != nil || !NSApp.isActive { try? await Task.sleep(for: .seconds(2)) }
            // Not from this task: while the alert is open, no other main-actor task would run and requests from the CLI would fail.
            RunLoop.main.perform {
                MainActor.assumeIsolated {
                    self.isWaitingToAsk = false
                    self.ask()
                }
            }
        }
    }

    private func ask() {
        let reports = Self.pending()
        guard !reports.isEmpty else { return }
        let crashed = reports.contains { $0.pathExtension == "ips" }
        let froze = reports.contains { $0.pathExtension == "json" }
        let alert = NSAlert()
        alert.messageText = String(localized: "Send a Problem Report?")
        let what = crashed && froze ? String(localized: "Cicero quit unexpectedly and stopped responding.")
            : crashed ? String(localized: "Cicero quit unexpectedly.") : String(localized: "Cicero stopped responding for a while.")
        alert.informativeText = what + " " + String(localized: "A report by email helps fix the problem. Your mail app shows the email with the report attached, so you can read it before you send it.")
        alert.addButton(withTitle: String(localized: "Send by Email"))
        alert.addButton(withTitle: String(localized: "Don’t Send"))
        let sends = alert.runModal() == .alertFirstButtonReturn
        guard sends else {
            reports.forEach { try? FileManager.default.removeItem(at: $0) }
            return
        }
        compose(attaching: Self.takeOut(reports))
    }

    private func compose(attaching files: [URL]) {
        if let service = NSSharingService(named: .composeEmail) {
            service.recipients = [Self.address]
            service.subject = Self.reportSubject
            service.delegate = self
            let items: [Any] = [Self.reportBody] + files
            if service.canPerform(withItems: items) {
                service.perform(withItems: items)
                return
            }
        }
        Self.composeByHand(attaching: files)
    }

    func sharingService(_ sharingService: NSSharingService, didFailToShareItems items: [Any], error: any Error) {
        let error = error as NSError
        guard !(error.domain == NSCocoaErrorDomain && error.code == NSUserCancelledError) else { return }
        Self.composeByHand(attaching: items.compactMap { $0 as? URL })
    }

    private static var reportSubject: String { String(localized: "Cicero Problem Report") }

    private static var reportBody: String {
        String(localized: "What were you doing when the problem happened?") + "\n\n\n" + versionLine
    }

    private static func composeByHand(attaching files: [URL]) {
        openMail(subject: reportSubject, body: reportBody + "\n\n" + String(localized: "Please attach the report files that Cicero shows in the Finder."))
        NSWorkspace.shared.activateFileViewerSelecting(files)
    }

    private static func openMail(subject: String, body: String) {
        guard let url = URL(string: "mailto:\(address)?subject=\(encoded(subject))&body=\(encoded(body))") else { return }
        NSWorkspace.shared.open(url)
    }

    private static func encoded(_ text: String) -> String {
        text.addingPercentEncoding(withAllowedCharacters: CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")) ?? ""
    }

    private static func pending() -> [URL] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isRegularFileKey])) ?? []
        // Only files: a folder here would be deleted with everything in it when a report isn't sent.
        return files.filter { ["ips", "json"].contains($0.pathExtension) && (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    private static func takeOut(_ reports: [URL]) -> [URL] {
        let fm = FileManager.default
        let place = fm.temporaryDirectory.appendingPathComponent("Cicero Problem Reports/\(UUID().uuidString)", isDirectory: true)
        guard (try? fm.createDirectory(at: place, withIntermediateDirectories: true)) != nil else { return reports }
        return reports.map { report in
            let moved = place.appendingPathComponent(report.lastPathComponent)
            return (try? fm.moveItem(at: report, to: moved)) != nil ? moved : report
        }
    }

    private nonisolated static func saveCrashes(since: Date, until: Date) -> [[String: String]] {
        let logs = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/DiagnosticReports", isDirectory: true)
        let files = (try? FileManager.default.contentsOfDirectory(at: logs, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        var notes: [[String: String]] = []
        for file in files where file.pathExtension == "ips" && file.lastPathComponent.hasPrefix("Cicero-") {
            guard let date = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                  date > since, date <= until,
                  let text = try? String(contentsOf: file, encoding: .utf8),
                  let note = crashNote(text),
                  save(text, named: file.lastPathComponent) else { continue }
            notes.append(note)
        }
        return notes
    }

    private nonisolated static let developerIDCategory = 6

    // Only the exception's type and signal and offsets into Cicero's own binary: its subtype, the crash message and other images' frames can name a file or a font.
    private nonisolated static func crashNote(_ text: String) -> [String: String]? {
        guard let end = text.firstIndex(of: "\n"),
              let header = try? JSONSerialization.jsonObject(with: Data(text[..<end].utf8)) as? [String: Any],
              header["bug_type"] as? String == "309",
              let body = try? JSONSerialization.jsonObject(with: Data(text[text.index(after: end)...].utf8)) as? [String: Any],
              body["codeSigningID"] as? String == Bundle.main.bundleIdentifier,
              let team = body["codeSigningTeamID"] as? String, !team.isEmpty,
              body["codeSigningValidationCategory"] as? Int == developerIDCategory else { return nil }
        var note = ["Cicero.problemBuild": header["build_version"] as? String ?? ""]
        let exception = body["exception"] as? [String: Any] ?? [:]
        let kind = [exception["type"], exception["signal"]].compactMap { $0 as? String }.joined(separator: " ")
        if !kind.isEmpty { note["Cicero.problemKind"] = kind }
        let images = body["usedImages"] as? [[String: Any]] ?? []
        let threads = body["threads"] as? [[String: Any]] ?? []
        if let thread = threads.first(where: { $0["triggered"] as? Bool == true }) {
            note["Cicero.problemPlace"] = place((thread["frames"] as? [[String: Any]] ?? []).compactMap { frame in
                guard let index = frame["imageIndex"] as? Int, images.indices.contains(index), ownBinaries.contains(images[index]["name"] as? String ?? ""),
                      let uuid = images[index]["uuid"] as? String, let offset = frame["imageOffset"] as? Int else { return nil }
                return (uuid, offset)
            })
        }
        return note
    }

    private nonisolated static func freezeNote(_ json: Data, build: String, seconds: Double) -> [String: String] {
        var note = ["Cicero.problemBuild": build, "Cicero.problemKind": "freeze", "Cicero.problemSeconds": String(Int(seconds.rounded()))]
        guard let report = try? JSONSerialization.jsonObject(with: json) as? [String: Any],
              let stacks = (report["callStackTree"] as? [String: Any])?["callStacks"] as? [[String: Any]],
              let stack = stacks.first(where: { $0["threadAttributed"] as? Bool == true }) ?? stacks.first else { return note }
        let mostSampled = { (frames: Any?) in (frames as? [[String: Any]])?.max { ($0["sampleCount"] as? Int ?? 0) < ($1["sampleCount"] as? Int ?? 0) } }
        var path: [[String: Any]] = []
        var frame = mostSampled(stack["callStackRootFrames"])
        while let current = frame {
            path.append(current)
            frame = mostSampled(current["subFrames"])
        }
        let isOuterEnd = { (frame: [String: Any]?) in
            guard let frame else { return false }
            return ["dyld", "libdyld.dylib"].contains(frame["binaryName"] as? String ?? "") || frame["symbol"] as? String == "start"
        }
        // Apple doesn't document the order of a call stack tree: hang trees come outermost first, crash trees innermost first, so the end with dyld's start decides, and without one no place is sent rather than the outermost frames.
        let innermostFirst: [[String: Any]]
        switch (isOuterEnd(path.first), isOuterEnd(path.last)) {
        case (true, false): innermostFirst = path.reversed()
        case (false, true): innermostFirst = path
        default: return note
        }
        note["Cicero.problemPlace"] = place(innermostFirst.compactMap { frame in
            guard ownBinaries.contains(frame["binaryName"] as? String ?? ""), let uuid = frame["binaryUUID"] as? String,
                  let offset = frame["offsetIntoBinaryTextSegment"] as? Int else { return nil }
            return (uuid, offset)
        })
        return note
    }

    private nonisolated static let placesSent = 6

    private nonisolated static let ownBinaries: Set<String> = ["Cicero", "libCiceroShared.dylib"]

    private nonisolated static func place(_ frames: [(uuid: String, offset: Int)]) -> String? {
        var parts: [(uuid: String, offsets: [String])] = []
        for frame in frames.prefix(placesSent) {
            let uuid = frame.uuid.replacingOccurrences(of: "-", with: "").lowercased()
            if parts.last?.uuid != uuid { parts.append((uuid, [])) }
            parts[parts.count - 1].offsets.append(String(frame.offset, radix: 16))
        }
        return parts.isEmpty ? nil : parts.map { $0.uuid + ":" + $0.offsets.joined(separator: ",") }.joined(separator: ";")
    }

    private nonisolated static func save(_ text: String, named name: String) -> Bool {
        let home = NSHomeDirectory()
        let scrubbed = text.replacingOccurrences(of: home, with: "~").replacingOccurrences(of: home.replacingOccurrences(of: "/", with: "\\/"), with: "~")
        guard (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)) != nil else { return false }
        return (try? scrubbed.write(to: folder.appendingPathComponent(name), atomically: true, encoding: .utf8)) != nil
    }

    private nonisolated static func stamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        return formatter.string(from: date)
    }
}
