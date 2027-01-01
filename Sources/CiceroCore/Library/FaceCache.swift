import Foundation

struct FaceStamp: Hashable, Sendable {
    var modified: Int64
    var size: Int64

    init(modified: Date, size: Int64) {
        self.modified = Int64((modified.timeIntervalSince1970 * 1000).rounded(.down))
        self.size = size
    }

    init(modified: Int64, size: Int64) {
        self.modified = modified
        self.size = size
    }
}

struct CachedFile: Hashable, Sendable {
    var stamp: FaceStamp
    var dateAdded: Date?
    var faces: [FontFace]
}

extension Classification {
    fileprivate static let saved: [Classification] = [.serif, .sansSerif, .monospaced, .script, .ornamental, .symbol]
}

enum FaceCache {
    private static let magic: UInt32 = 0x4346_5450
    static let version: UInt32 = 15
    static let withoutOutlines: UInt32 = 14
    static let withoutColorAndFigures: UInt32 = 13
    static let withoutSymbols: UInt32 = 12
    static let withoutFigures: UInt32 = 11
    static let readable: Set<UInt32> = [version, withoutOutlines, withoutColorAndFigures, withoutSymbols, withoutFigures]

    static func encode(_ files: [String: CachedFile], version: UInt32 = Self.version) -> Data {
        var writer = ByteWriter()
        writer.data.reserveCapacity(files.count * 256 + 64)
        writer.write(magic)
        writer.write(version)
        writer.write(UInt32(files.count))
        for (path, file) in files {
            writer.write(path)
            writer.write(file.stamp.modified)
            writer.write(file.stamp.size)
            // Reference-date intervals round-trip exactly, so cached dates hash like fresh ones.
            writer.write(file.dateAdded?.timeIntervalSinceReferenceDate)
            writer.write(UInt32(file.faces.count))
            for face in file.faces { writer.write(face, faceVersion: version) }
        }
        return writer.data
    }

    static func hasCurrentHeader(at url: URL, requireNonEmpty: Bool) -> Bool {
        let fd = open(url.path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var header = [UInt8](repeating: 0, count: 12)
        guard read(fd, &header, 12) == 12 else { return false }
        return header.withUnsafeBytes { buffer in
            var reader = ByteReader(buffer: buffer)
            guard let m = try? reader.u32(), m == magic,
                  let v = try? reader.u32(), v == version,
                  let count = try? reader.u32()
            else { return false }
            return !requireNonEmpty || count > 0
        }
    }

    static func decode(_ data: Data) -> [String: CachedFile]? {
        data.withUnsafeBytes { buffer -> [String: CachedFile]? in
            var reader = ByteReader(buffer: buffer)
            do {
                guard try reader.u32() == magic else { return nil }
                let saved = try reader.u32()
                guard readable.contains(saved) else { return nil }
                reader.faceVersion = saved
                let count = Int(try reader.u32())
                var files: [String: CachedFile] = [:]
                files.reserveCapacity(min(count, reader.remaining / 32))
                for _ in 0..<count {
                    let path = try reader.string()
                    var stamp = FaceStamp(modified: try reader.i64(), size: try reader.i64())
                    if saved != version { stamp.size = -1 }
                    let dateAdded = try reader.optionalDouble().map { Date(timeIntervalSinceReferenceDate: $0) }
                    let faceCount = Int(try reader.u32())
                    var faces: [FontFace] = []
                    faces.reserveCapacity(min(faceCount, reader.remaining / 16))
                    for _ in 0..<faceCount { faces.append(try reader.face(path: path)) }
                    files[path] = CachedFile(stamp: stamp, dateAdded: dateAdded, faces: faces)
                }
                return files
            } catch {
                return nil
            }
        }
    }
}

struct ByteWriter {
    var data = Data()

    mutating func write(_ value: UInt8) {
        data.append(value)
    }

    mutating func write(_ value: UInt32) {
        withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
    }

    mutating func write(_ value: Int64) {
        withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
    }

    mutating func write(_ value: UInt64) {
        withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
    }

    mutating func write<T>(array: [T]) {
        array.withUnsafeBytes { bytes in
            write(UInt32(bytes.count))
            data.append(contentsOf: bytes)
        }
    }

    mutating func write(_ value: Double) {
        withUnsafeBytes(of: value.bitPattern.littleEndian) { data.append(contentsOf: $0) }
    }

    mutating func write(_ value: Double?) {
        guard let value else { return write(UInt8(0)) }
        write(UInt8(1))
        write(value)
    }

    mutating func write(_ strings: [String]) {
        write(UInt32(strings.count))
        for string in strings { write(string) }
    }

    mutating func write(_ string: String) {
        var string = string
        string.withUTF8 { bytes in
            write(UInt32(bytes.count))
            data.append(contentsOf: bytes)
        }
    }

    mutating func write(_ string: String?) {
        guard let string else { return write(UInt8(0)) }
        write(UInt8(1))
        write(string)
    }

    mutating func write(_ id: UUID) {
        withUnsafeBytes(of: id.uuid) { data.append(contentsOf: $0) }
    }

    mutating func write(_ classification: Classification?) {
        write(UInt8(classification.flatMap { Classification.saved.firstIndex(of: $0) }.map { $0 + 1 } ?? 0))
    }

    mutating func write(_ face: FontFace, faceVersion: UInt32 = FaceCache.version) {
        write(UInt32(face.id.index))
        write(face.postScriptName)
        write(face.familyName)
        write(face.styleName)
        write(face.fullName)
        write(UInt32(face.weight))
        write(UInt8(face.familyClass))
        write(face.panose)
        write(face.letterShape)
        write(UInt8((face.isItalic ? 1 : 0) | (face.isMonospaced ? 2 : 0) | (face.isAtOrigin ? 4 : 0) | (face.isColor ? 128 : 0)) | (face.figures.rawValue & 0x0F) << 3)
        write(face.manufacturer)
        write(face.version)
        write(face.designer)
        write(face.vendorID)
        write(face.weightAxis?.minimum)
        write(face.weightAxis?.maximum)
        write(face.weightAxis?.defaultValue)
        write(UInt8(face.width))
        write(UInt32(face.axes.count))
        for axis in face.axes {
            write(axis.tag)
            write(axis.name)
            write(axis.value)
        }
        write(UInt32(face.year ?? 0))
        write(UInt8(face.embedding.map { $0.rank + 1 } ?? 0))
        write(Int64(bitPattern: face.features.rawValue))
        write(UInt32(face.localizedFamilyNames.count))
        for (language, name) in face.localizedFamilyNames.sorted(by: { $0.key < $1.key }) {
            write(language)
            write(name)
        }
        if faceVersion == FaceCache.version {
            write(UInt8(face.outlines?.rawValue ?? 0) | (face.isInCollection ? 0x80 : 0))
        }
    }
}

struct ByteReader {
    struct Truncated: Error {}

    let buffer: UnsafeRawBufferPointer
    var offset = 0
    var faceVersion = FaceCache.version

    var remaining: Int { buffer.count - offset }

    private mutating func take(_ count: Int) throws -> Int {
        guard count >= 0, offset + count <= buffer.count else { throw Truncated() }
        defer { offset += count }
        return offset
    }

    mutating func u8() throws -> UInt8 {
        buffer[try take(1)]
    }

    mutating func u32() throws -> UInt32 {
        UInt32(littleEndian: buffer.loadUnaligned(fromByteOffset: try take(4), as: UInt32.self))
    }

    mutating func i64() throws -> Int64 {
        Int64(littleEndian: buffer.loadUnaligned(fromByteOffset: try take(8), as: Int64.self))
    }

    mutating func u64() throws -> UInt64 {
        UInt64(littleEndian: buffer.loadUnaligned(fromByteOffset: try take(8), as: UInt64.self))
    }

    mutating func rawSlice(_ count: Int) throws -> UnsafeRawBufferPointer {
        let start = try take(count)
        return UnsafeRawBufferPointer(rebasing: buffer[start..<start + count])
    }

    mutating func array<T>(of type: T.Type) throws -> [T] {
        let byteCount = Int(try u32())
        let stride = MemoryLayout<T>.stride
        guard byteCount % stride == 0 else { throw Truncated() }
        let start = try take(byteCount)
        let count = byteCount / stride
        return [T](unsafeUninitializedCapacity: count) { out, initialized in
            if byteCount > 0, let base = buffer.baseAddress {
                memcpy(out.baseAddress, base + start, byteCount)
            }
            initialized = count
        }
    }

    mutating func double() throws -> Double {
        Double(bitPattern: UInt64(littleEndian: buffer.loadUnaligned(fromByteOffset: try take(8), as: UInt64.self)))
    }

    mutating func optionalAxisValue() throws -> Double? {
        guard let value = try optionalDouble(), value.isFinite else { return nil }
        return min(max(value, -100_000), 100_000)
    }

    mutating func axisValue() throws -> Double {
        let value = try double()
        return value.isFinite ? min(max(value, -100_000), 100_000) : 0
    }

    mutating func optionalDouble() throws -> Double? {
        try u8() == 1 ? try double() : nil
    }

    mutating func strings() throws -> [String] {
        let count = Int(try u32())
        var strings: [String] = []
        strings.reserveCapacity(min(count, remaining / 4))
        for _ in 0..<count { strings.append(try string()) }
        return strings
    }

    mutating func string() throws -> String {
        let count = Int(try u32())
        let start = try take(count)
        return String(decoding: UnsafeRawBufferPointer(rebasing: buffer[start..<start + count]), as: UTF8.self)
    }

    mutating func optionalString() throws -> String? {
        try u8() == 1 ? try string() : nil
    }

    mutating func uuid() throws -> UUID {
        UUID(uuid: buffer.loadUnaligned(fromByteOffset: try take(16), as: uuid_t.self))
    }

    mutating func classification() throws -> Classification? {
        let code = Int(try u8())
        guard code > 0 else { return nil }
        guard code <= Classification.saved.count else { throw Truncated() }
        return Classification.saved[code - 1]
    }

    mutating func face(path: String) throws -> FontFace {
        let index = Int(try u32())
        let postScriptName = try string()
        let familyName = try string()
        let styleName = try string()
        let fullName = try string()
        let weight = Int(try u32())
        let familyClass = Int(try u8())
        let panose = try classification()
        let letterShape = try classification()
        let flags = try u8()
        let manufacturer = try optionalString()
        let version = try optionalString()
        let designer = try optionalString()
        let vendorID = try optionalString()
        let minimum = try optionalAxisValue()
        let maximum = try optionalAxisValue()
        let defaultValue = try optionalAxisValue()
        let width = Int(try u8())
        let axisCount = Int(try u32())
        var axes: [VariationAxis] = []
        for _ in 0..<axisCount {
            axes.append(VariationAxis(tag: try string(), name: try string(), value: try axisValue()))
        }
        let year = Int(try u32())
        let embedding = Int(try u8())
        guard embedding <= Embedding.allCases.count else { throw Truncated() }
        let features = OpenTypeFeatures(rawValue: UInt64(bitPattern: try i64()))
        var localizedFamilyNames: [String: String] = [:]
        for _ in 0..<Int(try u32()) {
            let language = try string()
            localizedFamilyNames[language] = try string()
        }
        let format = faceVersion == FaceCache.version ? try u8() : 0
        guard format & 0x7F == 0 || FontOutlines(rawValue: format & 0x7F) != nil else { throw Truncated() }
        var axis: WeightAxis?
        if let minimum, let maximum, let defaultValue {
            axis = WeightAxis(minimum: minimum, maximum: maximum, defaultValue: defaultValue)
        }
        return FontFace(
            id: FaceID(path: path, index: index), postScriptName: postScriptName, familyName: familyName,
            styleName: styleName, fullName: fullName, weight: weight, isItalic: flags & 1 != 0,
            isMonospaced: flags & 2 != 0, isColor: flags & 128 != 0, familyClass: familyClass, panose: panose, letterShape: letterShape, manufacturer: manufacturer,
            version: version, designer: designer, vendorID: vendorID, weightAxis: axis, width: width, axes: axes,
            isAtOrigin: flags & 4 != 0, year: year == 0 ? nil : year, embedding: embedding == 0 ? nil : Embedding.allCases[embedding - 1], features: features,
            figures: Figures(rawValue: flags >> 3 & 0x0F), localizedFamilyNames: localizedFamilyNames,
            outlines: FontOutlines(rawValue: format & 0x7F), isInCollection: format & 0x80 != 0
        )
    }
}
