import Foundation

enum AgentSetup {
    static func prompt(tool: URL) -> String {
        """
        Add Cicero, my Mac’s font manager, as an MCP server for all my projects.

        Name: cicero
        Command: \(tool.path)
        Arguments: mcp
        Transport: stdio

        If you have a command for adding MCP servers, use it. If not, add it to your MCP config file and keep everything that’s there. Then call Cicero’s status tool to check that it works. If you can’t see the tool yet, tell me to restart you and ask again.
        """
    }
}
