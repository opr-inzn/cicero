import Darwin
import Foundation

public enum CommandLineEntry {
    @MainActor
    public static func run() async {
        let arguments = Array(CommandLine.arguments.dropFirst())
        if arguments.first == MCPServer._commandName { becomeMCP(Array(arguments.dropFirst())) }
        await Cicero.run(arguments)
    }

    @MainActor
    public static func runMCP() async {
        await Cicero.run([MCPServer._commandName] + CommandLine.arguments.dropFirst())
    }

    // Activity Monitor shows the name of the file a process started from, not of a link to it.
    private static func becomeMCP(_ arguments: [String]) {
        guard let tool = Bundle.main.executableURL?.resolvingSymlinksInPath().deletingLastPathComponent().appendingPathComponent("cicero-mcp").path else { return }
        var words = ([tool] + arguments).map { strdup($0) } + [nil]
        execv(tool, &words)
        words.forEach { free($0) }
    }
}
