import Foundation

enum AgentSetup: CaseIterable, Identifiable {
    case claudeCode, codex, claudeDesktop

    var id: Self { self }

    var name: String {
        switch self {
        case .claudeCode: "Claude Code"
        case .codex: "Codex"
        case .claudeDesktop: "Claude Desktop"
        }
    }

    var explanation: String {
        switch self {
        case .claudeCode, .codex: String(localized: "Paste the command in Terminal.")
        case .claudeDesktop: String(localized: "In Claude Desktop, choose Settings → Developer → Edit Config, paste the text in the file, and open Claude Desktop again.")
        }
    }

    var copyTitle: String {
        switch self {
        case .claudeCode, .codex: String(localized: "Copy Command")
        case .claudeDesktop: String(localized: "Copy Configuration")
        }
    }

    func text(tool: URL, readOnly: Bool) -> String {
        let arguments = ["mcp"] + (readOnly ? ["--read-only"] : [])
        switch self {
        case .claudeCode: return "claude mcp add --scope user cicero -- " + Self.commandLine(tool, arguments)
        case .codex: return "codex mcp add cicero -- " + Self.commandLine(tool, arguments)
        case .claudeDesktop:
            let list = arguments.map(Self.quoted).joined(separator: ", ")
            return """
                {
                  "mcpServers": {
                    "cicero": { "command": \(Self.quoted(tool.path)), "args": [\(list)] }
                  }
                }
                """
        }
    }

    private static func commandLine(_ tool: URL, _ arguments: [String]) -> String {
        let plain = tool.path.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) || "/._-".unicodeScalars.contains($0) }
        let path = plain ? tool.path : "'" + tool.path.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
        return ([path] + arguments).joined(separator: " ")
    }

    private static func quoted(_ text: String) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        return String(decoding: (try? encoder.encode(text)) ?? Data(), as: UTF8.self)
    }
}
