import Foundation

public struct NameTableFile {
    private let names: NameTable

    public init?(path: String) {
        let file = open(path, O_RDONLY | O_CLOEXEC)
        guard file >= 0 else { return nil }
        defer { close(file) }
        func read(_ count: Int, at offset: Int) -> Data? {
            var data = Data(count: count)
            let got = data.withUnsafeMutableBytes { pread(file, $0.baseAddress, count, off_t(offset)) }
            return got == count ? data : nil
        }
        func number(_ data: Data, _ offset: Int) -> Int {
            data[offset..<(offset + 4)].reduce(0) { $0 << 8 | Int($1) }
        }
        guard let header = read(12, at: 0), [0x0001_0000, 0x4F54_544F, 0x7472_7565].contains(number(header, 0)) else { return nil }
        let count = Int(header[4]) << 8 | Int(header[5])
        guard count > 0, let directory = read(count * 16, at: 12) else { return nil }
        guard let entry = stride(from: 0, to: count * 16, by: 16).first(where: { number(directory, $0) == 0x6E61_6D65 }) else { return nil }
        let length = number(directory, entry + 12)
        guard length > 0, length < 1 << 24, let table = read(length, at: number(directory, entry + 8)), let names = NameTable(table) else { return nil }
        self.names = names
    }

    public func name(_ nameID: Int) -> String?? { names.name(nameID) }
}
