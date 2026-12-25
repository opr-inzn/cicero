import AppKit
import CiceroCore
import Observation

enum CommandLineTool {
    @Observable
    final class State {
        static let shared = State()
        private(set) var installed = false
        private(set) var isFromOtherCopy = false
        var isWorking = false

        private init() {
            refresh()
            NotificationCenter.default.addObserver(
                forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
            ) { _ in MainActor.assumeIsolated { State.shared.refresh() } }
        }

        func refresh() {
            let installed = links?.allSatisfy(\.isMade) ?? false
            if installed != self.installed { self.installed = installed }
            let isFromOtherCopy = CommandLineTool.isFromOtherCopy
            if isFromOtherCopy != self.isFromOtherCopy { self.isFromOtherCopy = isFromOtherCopy }
        }
    }

    enum Outcome { case done, cancelled, failed }

    nonisolated struct Link: Sendable {
        let at: URL
        let to: URL
        var linked: String? { try? FileManager.default.destinationOfSymbolicLink(atPath: at.path) }
        var isMade: Bool { linked == to.path }
        var replacesAnother: Bool {
            guard !isMade, linked != nil || FileManager.default.fileExists(atPath: at.path) else { return false }
            let script = to.pathComponents.suffix(2).joined(separator: "/")
            return at == CommandLineTool.link || linked?.hasSuffix(".app/Contents/Resources/\(script)") != true
        }
        var isBlockedByFolder: Bool {
            var isFolder: ObjCBool = false
            return linked == nil && FileManager.default.fileExists(atPath: at.path, isDirectory: &isFolder) && isFolder.boolValue
        }
        var temporary: URL { at.deletingLastPathComponent().appendingPathComponent(".cicero-\(UUID().uuidString)") }
    }

    nonisolated static let prefix = URL(fileURLWithPath: ProcessInfo.processInfo.environment["CICERO_INSTALL_PREFIX"].flatMap { $0.isEmpty ? nil : $0 } ?? "/usr/local")
    nonisolated static let link = prefix.appendingPathComponent("bin/cicero")
    nonisolated static let completionScripts = [
        (script: "zsh/_cicero", link: "share/zsh/site-functions/_cicero"),
        (script: "bash/cicero", link: "share/bash-completion/completions/cicero"),
        (script: "fish/cicero.fish", link: "share/fish/vendor_completions.d/cicero.fish"),
    ]

    static var tool: URL? {
        let url = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/cicero")
        return FileManager.default.isExecutableFile(atPath: url.path) ? url : nil
    }

    static var links: [Link]? {
        let resources = Bundle.main.bundleURL.appendingPathComponent("Contents/Resources")
        let scripts = completionScripts.map { Link(at: prefix.appendingPathComponent($0.link), to: resources.appendingPathComponent($0.script)) }
        guard let tool, scripts.allSatisfy({ FileManager.default.fileExists(atPath: $0.to.path) }) else { return nil }
        return [Link(at: link, to: tool)] + scripts
    }

    nonisolated static var linked: String? {
        try? FileManager.default.destinationOfSymbolicLink(atPath: link.path)
    }

    static var isFromOtherCopy: Bool {
        guard let linked, linked != tool?.path, linked.hasSuffix(".app/Contents/Helpers/cicero") else { return false }
        return FileManager.default.isExecutableFile(atPath: linked)
    }

    static func install(model: AppModel) {
        guard !State.shared.isWorking else { return }
        guard let links else { return model.showToast(String(localized: "This build of Cicero doesn’t include the CLI")) }
        guard ApplicationsFolder.isInApplicationsFolder else {
            return ApplicationsFolder.offerToMove(forOpenAtLogin: false)
        }
        for link in links where link.replacesAnother {
            let linked = link.linked
            let alert = NSAlert()
            alert.messageText = String(localized: "Replace the Cicero CLI?")
            alert.informativeText = linked.map {
                String(localized: "\(link.at.path) already exists (linked to \($0)). Replace it with this copy of Cicero’s CLI?")
            } ?? String(localized: "\(link.at.path) already exists. Replace it with this copy of Cicero’s CLI?")
            alert.addButton(withTitle: String(localized: "Replace"))
            alert.addButton(withTitle: String(localized: "Cancel"))
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        change(failure: String(localized: "Couldn’t Install the Cicero CLI"),
               explanation: String(localized: "Cicero couldn’t create links for it in \(prefix.path).")) {
            await make(links.filter { !$0.isMade })
        }
    }

    static func remove() {
        guard !State.shared.isWorking, let links else { return }
        change(failure: String(localized: "Couldn’t Remove the Cicero CLI"),
               explanation: String(localized: "Cicero couldn’t remove its links in \(prefix.path).")) {
            await unmake(links.filter(\.isMade))
        }
    }

    private static func change(failure: String, explanation: String, _ work: @escaping () async -> Outcome) {
        State.shared.isWorking = true
        Task {
            let outcome = await work()
            State.shared.isWorking = false
            State.shared.refresh()
            guard outcome == .failed else { return }
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = failure
            alert.informativeText = explanation
            NSApp.activate()
            alert.runModal()
        }
    }

    @concurrent
    nonisolated private static func make(_ links: [Link]) async -> Outcome {
        let fm = FileManager.default
        var needPassword: [Link] = []
        for link in links where !link.isBlockedByFolder {
            let folder = link.at.deletingLastPathComponent()
            try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
            if fm.isWritableFile(atPath: folder.path) {
                let new = link.temporary
                try? fm.createSymbolicLink(at: new, withDestinationURL: link.to)
                // rename replaces a file in one step and refuses a folder, so nothing is lost when it fails.
                if rename(new.path, link.at.path) != 0 { try? fm.removeItem(at: new) }
            }
            if !link.isMade {
                needPassword.append(link)
            }
        }
        let script = needPassword.map {
            let new = quoted($0.temporary.path)
            return "/bin/mkdir -p \(quoted($0.at.deletingLastPathComponent().path)) && /bin/ln -s \(quoted($0.to.path)) \(new) && /bin/mv -fh \(new) \(quoted($0.at.path)) || { /bin/rm -f \(new); false; }"
        }
        if await runAsAdministrator(script, prompt: String(localized: "Cicero wants to install its CLI in \(prefix.path).")) { return .cancelled }
        return links.allSatisfy(\.isMade) ? .done : .failed
    }

    @concurrent
    nonisolated private static func unmake(_ links: [Link]) async -> Outcome {
        for link in links { try? FileManager.default.removeItem(at: link.at) }
        let script = links.filter(\.isMade).map { "/bin/rm -f \(quoted($0.at.path))" }
        if await runAsAdministrator(script, prompt: String(localized: "Cicero wants to remove its CLI from \(prefix.path).")) { return .cancelled }
        return links.contains(where: \.isMade) ? .failed : .done
    }

    nonisolated private static func runAsAdministrator(_ commands: [String], prompt: String) async -> Bool {
        guard !commands.isEmpty else { return false }
        let source = "do shell script \(literal(commands.joined(separator: " && "))) with prompt \(literal(prompt)) with administrator privileges"
        return await AppleScript.run(source)?.number == -128
    }

    nonisolated private static func quoted(_ path: String) -> String {
        "'" + path.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
    }

    nonisolated private static func literal(_ text: String) -> String {
        let escaped = text
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\r", with: "\" & return & \"")
            .replacingOccurrences(of: "\n", with: "\" & linefeed & \"")
        return "\"" + escaped + "\""
    }
}
