import Darwin
import Foundation
import Synchronization

public enum SystemFontCaches {
    public enum Scope: Sendable {
        case currentUser
        case allUsers
    }

    public enum Failure: Error, Sendable {
        case cancelled
        case failed(String)
    }

    public static func clear(_ scope: Scope) async throws {
        switch scope {
        case .currentUser:
            let result = try await Process.run("/usr/bin/atsutil", ["databases", "-removeUser"])
            guard result.status == 0 else { throw Failure.failed(result.stderr) }
            _ = try? await Process.run("/usr/bin/killall", ["fontd"])
        case .allUsers:
            // Run in Cicero, not by osascript, so the password dialog names Cicero.
            let prompt = String(localized: "Cicero wants to clear the macOS font caches for all users.")
            let script = "do shell script \"/usr/bin/atsutil databases -remove && (/usr/bin/killall fontd || true)\" with prompt \(prompt.appleScriptLiteral) with administrator privileges"
            if let error = await AppleScript.run(script) {
                throw error.number == -128 ? Failure.cancelled : Failure.failed(error.message.isEmpty ? String(localized: "Couldn’t prepare the cache-clearing command.") : error.message)
            }
        }
    }
}

public enum AppFontCaches {
    public enum App: String, CaseIterable, Identifiable, Sendable {
        case adobe, office

        public var id: String { rawValue }

        public var title: String {
            switch self {
            case .adobe: String(localized: "Adobe apps")
            case .office: "Microsoft Office"
            }
        }

        public var bundleIDs: Set<String> {
            switch self {
            case .adobe: ["com.adobe.InDesign", "com.adobe.illustrator", "com.adobe.Photoshop", "com.adobe.Acrobat.Pro", "com.adobe.Reader"]
            case .office: ["com.microsoft.Word", "com.microsoft.Excel", "com.microsoft.Powerpoint", "com.microsoft.Outlook", "com.microsoft.onenote.mac"]
            }
        }
    }

    public struct Found: Sendable {
        public var items: [URL]
        public var size: Int64
        public var refused = 0

        public var isEmpty: Bool { items.isEmpty }
    }

    public struct Cleared: Sendable {
        public var moved: Int
        public var failed: Int
        public var refused: Int
    }

    // Only what these patterns match, and Office's paths below, may ever be touched, and only by moving it to the Trash.
    static func patterns(for app: App) -> [String] {
        switch app {
        case .adobe: [
            "Library/Caches/Adobe/TypeSupport/AdobeFnt*.lst",
            "Library/Caches/Adobe/Fonts/AdobeFnt*.lst",
            "Library/Caches/Adobe InDesign/Version */*/TypeSupport/AdobeFnt*.lst",
            "Library/Caches/Adobe InDesign/Version */*/FontMaskCache",
            "Library/Preferences/Adobe Illustrator * Settings/*/AdobeFnt*.lst",
            "Library/Preferences/AIRobin * Settings/*/AdobeFnt*.lst",
            "Library/Preferences/AIRobin * Settings/*/AIRobin/AdobeFnt*.lst",
            "Library/Application Support/Adobe/Adobe Photoshop */CT Font Cache",
            "Library/Application Support/Adobe/Acrobat/DC/Adobe{Sys,Com,CMap}Fnt*.lst",
            // Acrobat names these with a literal backslash.
            "Library/Application Support/Adobe/Acrobat/DC/ProtectedView\\\\Adobe{Sys,Com,CMap}Fnt*.lst",
        ]
        case .office: []
        }
    }

    // Looking in Office's app containers makes macOS 15 and 26 ask whether Cicero may access other apps' data, and macOS 27 refuse without asking, so only Clear looks there, once the user chooses Office.
    private static let officePaths = ["Library/Group Containers/UBF8T346G9.Office/FontCache"]
        + ["Word", "Excel", "Powerpoint", "Outlook", "onenote.mac"].flatMap { app in
            ["FontCache", "FontPreviewCache"].map { "Library/Containers/com.microsoft.\(app)/Data/Library/Application Support/Microsoft/\($0)" }
        }

    public static func find(_ app: App) -> Found {
        find(app, home: FileManager.default.homeDirectoryForCurrentUser)
    }

    static func find(_ app: App, home: URL) -> Found {
        var items: [URL] = []
        var refused = 0
        for pattern in patterns(for: app) {
            for path in glob(escapingGlobCharacters(home.path) + "/" + pattern) {
                items.append(URL(fileURLWithPath: path))
            }
        }
        if app == .office {
            for path in officePaths {
                let url = home.appendingPathComponent(path)
                var info = stat()
                if lstat(url.path, &info) == 0 {
                    items.append(url)
                } else if errno == EPERM || errno == EACCES {
                    refused += 1
                }
            }
        }
        let size = items.reduce(Int64(0)) { $0 + allocatedSize(of: $1) }
        return Found(items: items, size: size, refused: refused)
    }

    public static func clear(_ app: App) -> Cleared {
        let found = find(app)
        var refused = 0
        let failed = trash(found) { url in
            do {
                try FileManager.default.trashItem(at: url, resultingItemURL: nil)
            } catch {
                if app == .office, isRefusal(error as NSError) { refused += 1 }
                throw error
            }
        }
        return Cleared(moved: found.items.count - failed, failed: failed - refused, refused: found.refused + refused)
    }

    private static func isRefusal(_ error: NSError, depth: Int = 0) -> Bool {
        switch error.domain {
        case NSCocoaErrorDomain where [CocoaError.Code.fileWriteNoPermission.rawValue, CocoaError.Code.fileReadNoPermission.rawValue].contains(error.code): return true
        case NSPOSIXErrorDomain where [Int(EACCES), Int(EPERM)].contains(error.code): return true
        default: break
        }
        guard depth < 8, let cause = error.userInfo[NSUnderlyingErrorKey] as? NSError else { return false }
        return isRefusal(cause, depth: depth + 1)
    }

    static func trash(_ found: Found, using trash: (URL) throws -> Void) -> Int {
        found.items.count { (try? trash($0)) == nil }
    }

    private static func glob(_ pattern: String) -> [String] {
        var results = glob_t()
        defer { globfree(&results) }
        guard Darwin.glob(pattern, GLOB_BRACE | GLOB_NOSORT, nil, &results) == 0 else { return [] }
        return (0..<Int(results.gl_matchc)).compactMap { index in
            results.gl_pathv[index].map { String(cString: $0) }
        }
    }

    private static func escapingGlobCharacters(_ path: String) -> String {
        var escaped = ""
        for character in path {
            if "*?[]{}\\".contains(character) { escaped.append("\\") }
            escaped.append(character)
        }
        return escaped
    }

    private static func allocatedSize(of url: URL) -> Int64 {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .totalFileAllocatedSizeKey, .fileAllocatedSizeKey]
        func size(_ url: URL) -> Int64 {
            let values = try? url.resourceValues(forKeys: keys)
            return Int64(values?.totalFileAllocatedSize ?? values?.fileAllocatedSize ?? 0)
        }
        guard let values = try? url.resourceValues(forKeys: keys), values.isDirectory == true, values.isSymbolicLink != true else { return size(url) }
        var total = size(url)
        if let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(keys)) {
            for case let child as URL in enumerator { total += size(child) }
        }
        return total
    }
}

extension Process {
    struct Output: Sendable {
        var status: Int32
        var stderr: String
    }

    static func run(_ path: String, _ arguments: [String]) async throws -> Output {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        let errors = Pipe()
        process.standardError = errors
        process.standardOutput = FileHandle.nullDevice
        let cancelled = Mutex(false)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .utility).async {
                    do {
                        try cancelled.withLock { cancelled in
                            if cancelled { throw CancellationError() }
                            try process.run()
                        }
                    } catch {
                        continuation.resume(throwing: error)
                        return
                    }
                    // Read before waiting: a tool with more to say than a pipe holds waits until it's read.
                    let data = errors.fileHandleForReading.readDataToEndOfFile()
                    process.waitUntilExit()
                    continuation.resume(returning: Output(status: process.terminationStatus, stderr: String(decoding: data, as: UTF8.self)))
                }
            }
        } onCancel: {
            cancelled.withLock { cancelled in
                cancelled = true
                if process.isRunning { process.terminate() }
            }
        }
    }
}
