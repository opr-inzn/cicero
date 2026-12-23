import Compression
import Foundation

public struct SyncFile: Codable, Equatable, Sendable {
    public static let currentFormat = 1
    private static let start = "Cicero sync "
    private static let largest = 256 << 20

    public enum Failure: Error, Equatable, Sendable {
        case damaged
        case newer
    }

    private struct Version: Decodable {
        var dataVersion: Int
    }

    public var dataVersion: Int
    public var device: String
    public var name: String
    public var state: SyncState

    public init(device: String, name: String, state: SyncState, dataVersion: Int = UserData.currentVersion) {
        self.device = device
        self.name = name
        self.state = state
        self.dataVersion = dataVersion
    }

    public init(_ file: Data) throws(Failure) {
        let text = try Self.unpacked(file)
        guard let version = try? JSONDecoder().decode(Version.self, from: text) else { throw .damaged }
        guard version.dataVersion <= UserData.currentVersion else { throw .newer }
        guard let decoded = try? JSONDecoder().decode(SyncFile.self, from: text) else { throw .damaged }
        self = decoded
    }

    public func encoded() throws -> Data { try Self.packed(json()) }

    func json() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }

    // "Cicero sync <format> <size unpacked>", a line break, then the JSON, compressed.
    static func packed(_ text: Data) throws -> Data {
        try Data("\(start)\(currentFormat) \(text.count)\n".utf8) + ((text as NSData).compressed(using: .zlib) as Data)
    }

    private static func unpacked(_ file: Data) throws(Failure) -> Data {
        guard file.starts(with: Data(start.utf8)) else { throw .damaged }
        let rest = file.dropFirst(start.utf8.count)
        guard let format = Int(String(decoding: rest.prefix(12).prefix { $0 != UInt8(ascii: " ") }, as: UTF8.self)), format > 0 else { throw .damaged }
        guard format <= currentFormat else { throw .newer }
        guard let end = rest.prefix(40).firstIndex(of: UInt8(ascii: "\n")),
              let size = String(decoding: rest[..<end], as: UTF8.self).split(separator: " ").last.flatMap({ Int($0) }), (1...largest).contains(size)
        else { throw .damaged }
        let packed = Data(rest[(end + 1)...])
        guard !packed.isEmpty else { throw .damaged }
        // One byte more than it says, so a file that holds more than that shows.
        var text = Data(count: size + 1)
        let count = text.withUnsafeMutableBytes { into in
            packed.withUnsafeBytes { from in
                compression_decode_buffer(into.bindMemory(to: UInt8.self).baseAddress!, size + 1,
                                          from.bindMemory(to: UInt8.self).baseAddress!, packed.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard count == size else { throw .damaged }
        return text.prefix(size)
    }
}
