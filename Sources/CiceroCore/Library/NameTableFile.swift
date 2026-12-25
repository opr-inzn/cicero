import Foundation

public struct NameTableFile: Sendable {
    public let isVariable: Bool
    private let names: NameTable

    public init?(path: String) {
        // Not blocking: opening a named pipe would wait for a writer.
        let file = open(path, O_RDONLY | O_CLOEXEC | O_NONBLOCK)
        guard file >= 0 else { return nil }
        defer { close(file) }
        var info = stat()
        guard fstat(file, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        let size = Int(info.st_size)
        func read(_ count: Int, at offset: Int) -> Data? {
            guard offset + count <= size else { return nil }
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
        let entries = stride(from: 0, to: count * 16, by: 16)
        // CoreText may refuse a file that was cut short, though its names are still there.
        guard entries.allSatisfy({ number(directory, $0 + 8) + number(directory, $0 + 12) <= size }) else { return nil }
        guard let entry = entries.first(where: { number(directory, $0) == 0x6E61_6D65 }) else { return nil }
        let length = number(directory, entry + 12)
        guard length >= 6, length <= 1 << 20, let table = read(length, at: number(directory, entry + 8)) else { return nil }
        // Records can share one text, so a small table with very many of them could take long to read.
        guard Int(table[2]) << 8 | Int(table[3]) <= 2000, let names = NameTable(table) else { return nil }
        self.names = names
        isVariable = entries.contains { number(directory, $0) == 0x6676_6172 }
    }

    public func name(_ nameID: Int) -> String?? { names.name(nameID) }

    public func holds(_ face: FontFace) -> Bool {
        guard let own = name(6) else { return false }
        if own == face.postScriptName { return true }
        guard isVariable, !face.axes.isEmpty, let prefix = name(25), let base = prefix ?? own?.prefix(while: { $0 != "-" }).description else { return false }
        return !base.isEmpty && (face.postScriptName == base || face.postScriptName.hasPrefix(base + "-"))
    }
}
