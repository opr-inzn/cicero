import Foundation

enum AdministratorTrash {
    @concurrent
    static func move(_ urls: [URL]) async -> Set<String> {
        let fm = FileManager.default
        var taken = Set<String>()
        var moves: [(source: String, destination: String)] = []
        for url in urls {
            guard let trash = try? fm.url(for: .trashDirectory, in: .userDomainMask, appropriateFor: url, create: false) else { continue }
            moves.append((url.path, destination(for: url, in: trash, taken: &taken)))
        }
        guard !moves.isEmpty else { return [] }
        let user = getuid()
        let script = moves.map { "/bin/mv -n \($0.source.shellQuoted) \($0.destination.shellQuoted) && /usr/sbin/chown -h \(user) \($0.destination.shellQuoted)" }
            .joined(separator: "; ")
        let prompt = moves.count == 1
            ? String(localized: "Cicero wants to move “\((moves[0].source as NSString).lastPathComponent)” to the Trash.")
            : String(localized: "Cicero wants to move \(moves.count.plain) files to the Trash.")
        let source = "do shell script \(script.appleScriptLiteral) with prompt \(prompt.appleScriptLiteral) with administrator privileges"
        _ = await AppleScript.run(source)
        return Set(moves.filter { !ActivationEngine.exists($0.source) && ActivationEngine.exists($0.destination) }.map(\.source))
    }

    private static func destination(for url: URL, in trash: URL, taken: inout Set<String>) -> String {
        let candidate = ActivationEngine.uniqueURL(for: url.lastPathComponent, in: trash, taken: taken).path
        taken.insert(candidate.lowercased())
        return candidate
    }
}
