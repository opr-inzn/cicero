import Compression
import CryptoKit
import Foundation

public struct SyncFile: Codable, Equatable, Sendable {
    public static let currentFormat = 1
    public static let currentDataVersion = 7
    private static let start = "Cicero sync "
    private static let largest = 256 << 20
    static let latestTime: Int64 = 95_617_584_000_000

    public enum Failure: Error, Equatable, Sendable {
        case damaged
        case newer
    }

    private struct Version: Decodable {
        var dataVersion: Int
    }

    public var library: UUID
    public var dataVersion: Int
    public var device: String
    public var name: String
    public var state: SyncState
    public var checkedIn: Date?

    public init(library: UUID, device: String, name: String, state: SyncState, dataVersion: Int? = nil) {
        self.library = library
        self.device = device
        self.name = name
        self.state = state
        self.dataVersion = dataVersion ?? Self.minimumVersion(state)
    }

    private static func minimumVersion(_ state: SyncState) -> Int {
        var minimum = 4
        for (key, entry) in state.entries {
            if key.text.hasPrefix("active/") || key.text.hasPrefix("fontChoice/") || key.text.hasPrefix("fontOrigin/") { continue }
            if !entry.extra.isEmpty || key.kind == nil { return currentDataVersion }
            if key.kind == .characterSet && entry.value.first == "{" { return 6 }
            guard key.kind == .smartRules else { continue }
            guard let rules = try? JSONDecoder().decode(SyncedRules.self, from: Data(entry.value.utf8)) else { return currentDataVersion }
            for rule in rules.rules {
                if [.group, .weight, .width, .figures].contains(rule.field)
                    || rule.field == .kind && ["color", "opticalSize"].contains(rule.value)
                    || rule.field == .format && rule.value == FontFormat.openTypePostScript2.rawValue { minimum = 5 }
            }
        }
        return minimum
    }

    public init(_ file: Data) throws(Failure) {
        let text = try Self.unpacked(file)
        guard let version = try? JSONDecoder().decode(Version.self, from: text) else { throw .damaged }
        guard version.dataVersion <= SyncFile.currentDataVersion else { throw .newer }
        guard version.dataVersion > 0, let decoded = try? JSONDecoder().decode(SyncFile.self, from: text),
              decoded.state.latest.map({ $0.time <= Self.latestTime }) ?? true else { throw .damaged }
        self = decoded
    }

    public func encoded() throws -> Data { try Self.packed(json()) }

    func json() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }

    private static func checksum(_ text: Data) -> String {
        Data(SHA256.hash(data: text)).base64EncodedString()
    }

    static func packed(_ text: Data) throws -> Data {
        try Data("\(start)\(currentFormat) \(text.count) \(checksum(text))\n".utf8) + ((text as NSData).compressed(using: .zlib) as Data)
    }

    static func unpacked(_ file: Data) throws(Failure) -> Data {
        guard file.starts(with: Data(start.utf8)) else { throw .damaged }
        let line = file.dropFirst(start.utf8.count).prefix(96).prefix { $0 != UInt8(ascii: "\n") }
        let numbers = String(decoding: line, as: UTF8.self).split(separator: " ", omittingEmptySubsequences: false)
        guard let format = numbers.first.flatMap({ Int($0) }), format > 0 else { throw .damaged }
        guard format <= currentFormat else { throw .newer }
        let packed = Data(file[line.endIndex...].dropFirst())
        // Deflate packs about a thousand to one at most, so a small file can't ask for a lot of memory.
        guard numbers.count == 3, let size = Int(numbers[1]), size > 0, size <= largest, !packed.isEmpty, size / 1_100 <= packed.count else { throw .damaged }
        // One byte more than it says, so a file that holds more than that shows.
        var text = Data(count: size + 1)
        let count = text.withUnsafeMutableBytes { into in
            packed.withUnsafeBytes { from in
                compression_decode_buffer(into.bindMemory(to: UInt8.self).baseAddress!, size + 1,
                                          from.bindMemory(to: UInt8.self).baseAddress!, packed.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard count == size, checksum(text.prefix(size)) == numbers[2] else { throw .damaged }
        return text.prefix(size)
    }
}
