import Foundation

public struct SyncFile: Codable, Equatable, Sendable {
    public static let currentFormat = 1

    public enum Failure: Error, Equatable, Sendable {
        case damaged
        case newer
    }

    private struct Version: Decodable {
        var format: Int
        var dataVersion: Int
    }

    public var format = Self.currentFormat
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
        guard let text = try? (file as NSData).decompressed(using: .zlib) as Data,
              let version = try? JSONDecoder().decode(Version.self, from: text) else { throw .damaged }
        guard version.format <= Self.currentFormat, version.dataVersion <= UserData.currentVersion else { throw .newer }
        guard let decoded = try? JSONDecoder().decode(SyncFile.self, from: text) else { throw .damaged }
        self = decoded
    }

    public func encoded(compressed: Bool = true) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let text = try encoder.encode(self)
        return compressed ? try (text as NSData).compressed(using: .zlib) as Data : text
    }
}
