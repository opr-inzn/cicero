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
        let script = moves.map { "/bin/mv -n \(quoted($0.source)) \(quoted($0.destination)) && /usr/sbin/chown -h \(user) \(quoted($0.destination))" }
            .joined(separator: "; ")
        let prompt = moves.count == 1
            ? String(localized: "Cicero wants to move “\((moves[0].source as NSString).lastPathComponent)” to the Trash.")
            : String(localized: "Cicero wants to move \(moves.count.plain) files to the Trash.")
        let source = "do shell script \(literal(script)) with prompt \(literal(prompt)) with administrator privileges"
        _ = await AppleScript.run(source)
        return Set(moves.filter { !ActivationEngine.exists($0.source) && ActivationEngine.exists($0.destination) }.map(\.source))
    }

    private static func destination(for url: URL, in trash: URL, taken: inout Set<String>) -> String {
        let candidate = ActivationEngine.uniqueURL(for: url.lastPathComponent, in: trash, taken: taken).path
        taken.insert(candidate.lowercased())
        return candidate
    }

    private static func quoted(_ path: String) -> String {
        "'" + path.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
    }

    private static func literal(_ text: String) -> String {
        let escaped = text
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\r", with: "\" & return & \"")
            .replacingOccurrences(of: "\n", with: "\" & linefeed & \"")
        return "\"" + escaped + "\""
    }
}
