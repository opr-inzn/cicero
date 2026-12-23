import Foundation

public enum AgentAccess {
    public static let defaultsKey = "mcp.allowsAgents"

    public static func isAllowed(_ environment: ToolEnvironment) -> Bool {
        // Security: read anew for each call, since an agent keeps the server running for days and the switch must stop it at once.
        CFPreferencesAppSynchronize(environment.appBundleID as CFString)
        return environment.defaults.object(forKey: defaultsKey) as? Bool ?? true
    }

    @concurrent
    public static func serverStarts(_ tool: URL?) async -> Bool? {
        guard let tool else { return false }
        let process = Process()
        process.executableURL = tool
        process.arguments = ["mcp", "--help"]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return false }
        let deadline = ContinuousClock.now + .seconds(10)
        while process.isRunning {
            guard ContinuousClock.now < deadline, !Task.isCancelled else {
                process.terminate()
                return Task.isCancelled ? nil : false
            }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return process.terminationStatus == 0
    }
}
