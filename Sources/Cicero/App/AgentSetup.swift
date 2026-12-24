import AppKit

enum AgentSetup: CaseIterable, Identifiable {
    case claudeCode, claudeDesktop, codex, antigravity, geminiCLI, grokBuild, pi, visualStudioCode, other

    var id: Self { self }

    var name: String {
        switch self {
        case .claudeCode: "Claude Code"
        case .claudeDesktop: "Claude Desktop"
        case .codex: "ChatGPT, Codex"
        case .antigravity: "Antigravity"
        case .geminiCLI: "Gemini CLI"
        case .grokBuild: "Grok Build (Cursor)"
        case .pi: "Pi"
        case .visualStudioCode: "Visual Studio Code"
        case .other: String(localized: "Other Agent")
        }
    }

    var explanation: String {
        switch self {
        case .claudeCode, .codex, .antigravity, .geminiCLI, .pi, .visualStudioCode: String(localized: "Copied. Paste it in Terminal.")
        case .claudeDesktop: String(localized: "Copied. In Claude Desktop, paste it in Settings → Developer → Edit Config.")
        case .grokBuild: String(localized: "Copied. Paste it in the file ~/.cursor/mcp.json.")
        case .other: String(localized: "Copied. Paste it in a chat with your agent.")
        }
    }

    func text(tool: URL) -> String {
        let arguments = ["mcp"]
        let command = Self.commandLine(tool, arguments)
        let list = arguments.map(Self.quoted).joined(separator: ", ")
        let server = "\"command\": \(Self.quoted(tool.path)), \"args\": [\(list)]"
        let configuration = """
            {
              "mcpServers": {
                "cicero": { \(server) }
              }
            }
            """
        switch self {
        case .claudeCode: return "claude mcp add --scope user cicero -- " + command
        case .claudeDesktop, .grokBuild: return configuration
        case .codex: return "codex mcp add cicero -- " + command
        case .antigravity: return "agy mcp add cicero " + command
        case .geminiCLI: return "gemini mcp add --scope user cicero " + command
        case .pi: return "pi mcp add cicero -- " + command
        case .visualStudioCode:
            let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.microsoft.VSCode")?.path ?? "/Applications/Visual Studio Code.app"
            return Self.shellQuoted(app + "/Contents/Resources/app/bin/code") + " --add-mcp " + Self.shellQuoted("{ \"name\": \"cicero\", \"type\": \"stdio\", \(server) }")
        case .other:
            return """
                Add Cicero, my Mac’s font manager, as an MCP server for all my projects.

                Name: cicero
                Command: \(tool.path)
                Arguments: \(arguments.joined(separator: " "))
                Transport: stdio

                If you have a command for adding MCP servers, use it. If not, add it to your MCP config file and keep everything that’s there. Then call Cicero’s status tool to check that it works. If you can’t see the tool yet, tell me to restart you and ask again.
                """
        }
    }

    private static func commandLine(_ tool: URL, _ arguments: [String]) -> String {
        let plain = tool.path.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) || "/._-".unicodeScalars.contains($0) }
        let path = plain ? tool.path : shellQuoted(tool.path)
        return ([path] + arguments).joined(separator: " ")
    }

    private static func shellQuoted(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
    }

    private static func quoted(_ text: String) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        return String(decoding: (try? encoder.encode(text)) ?? Data(), as: UTF8.self)
    }
}
