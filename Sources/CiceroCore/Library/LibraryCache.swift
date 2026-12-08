import Foundation

enum LibraryCache {
    private static let magic: UInt32 = 0x4243_4C43
    private static let legacyVersion: UInt32 = 2
    private static let version: UInt32 = 3

    struct Decoded: Sendable {
        var library: Library
        var facesVersion: UInt32
        var digest: ScanDigest?
    }

    private struct SavedFamily: Sendable {
        var name: String
        var manufacturer: String?
        var folderIDs: Set<UUID>
        var faces: [LibraryFace]
    }

    private static let classifications: [Classification] = [.serif, .sansSerif, .monospaced, .script, .ornamental, .symbol, .unclassified]

    static func encode(_ library: Library, digest: ScanDigest? = nil) -> Data {
        let families = library.families
        let chunkCount = families.count < 128 ? 1 : min(max(2, ProcessInfo.processInfo.activeProcessorCount * 2), 16)
        let chunkSize = (families.count + chunkCount - 1) / chunkCount
        var ranges: [Range<Int>] = []
        ranges.reserveCapacity(chunkCount)
        for start in stride(from: 0, to: families.count, by: max(1, chunkSize)) {
            ranges.append(start..<min(start + chunkSize, families.count))
        }
        let encodedChunks = ranges.concurrentMap { range -> Data in
            var chunk = ByteWriter()
            chunk.write(UInt32(range.count))
            for index in range {
                let family = families[index]
                chunk.write(family.id)
                chunk.write(family.manufacturer)
                chunk.write(UInt32(family.folderIDs.count))
                for id in family.folderIDs { chunk.write(id) }
                chunk.write(UInt32(family.regularIndex))
                chunk.write(UInt8(classifications.firstIndex(of: family.classification) ?? 0))
                chunk.write(UInt8(family.mixesSerifAndSans ? 1 : 0))
                chunk.write(family.rangeLabel)
                chunk.write(family.fileKinds)
                chunk.write(UInt32(family.faces.count))
                for face in family.faces {
                    chunk.write(face.face.path)
                    chunk.write(face.face)
                    chunk.write(face.app)
                    chunk.write(face.state)
                    chunk.write(face.dateAdded?.timeIntervalSinceReferenceDate)
                    chunk.write(UInt32(face.folderIDs.count))
                    for id in face.folderIDs { chunk.write(id) }
                    chunk.write(UInt32(face.copies.count))
                    for copy in face.copies {
                        chunk.write(copy.face.path)
                        chunk.write(copy.face)
                        chunk.write(copy.app)
                        chunk.write(copy.state)
                    }
                }
            }
            return chunk.data
        }
        var writer = ByteWriter()
        let totalChunkBytes = encodedChunks.reduce(0) { $0 + $1.count }
        writer.data.reserveCapacity(totalChunkBytes + 4096)
        writer.write(magic)
        writer.write(version)
        writer.write(FaceCache.version)
        writer.write(Int64(library.fingerprint))
        writer.write(UInt32(encodedChunks.count))
        for chunk in encodedChunks { writer.write(UInt32(chunk.count)) }
        for chunk in encodedChunks { writer.data.append(chunk) }
        writer.write(library.unreadableFiles)
        writer.write(Array(library.activePaths))
        writer.write(UInt32(library.unavailableFolders.count))
        for (id, availability) in library.unavailableFolders {
            let tag: UInt8 = switch availability {
            case .notFound, .disconnected: 0
            case .noAccess: 1
            }
            writer.write(id)
            writer.write(tag)
        }
        writer.write(UInt32(library.onlineOnlyFiles.count))
        for (id, paths) in library.onlineOnlyFiles {
            writer.write(id)
            writer.write(paths)
        }
        writer.write(Array(library.offlineFamilies))
        writer.write(Array(library.offlinePaths))
        let disconnected = library.unavailableFolders.compactMap { id, availability in
            if case .disconnected(let volume) = availability { (id, volume) } else { nil }
        }
        writer.write(UInt32(disconnected.count))
        for (id, volume) in disconnected {
            writer.write(id)
            writer.write(volume)
        }
        writer.write(UInt32(library.onlineOnlyFamilies.count))
        for (name, paths) in library.onlineOnlyFamilies {
            writer.write(name)
            writer.write(paths)
        }
        writer.write(Array(library.neverOnDisk))
        if let digest {
            writer.write(UInt8(1))
            writer.write(digest.high)
            writer.write(digest.low)
            writer.write(digest.locale)
        } else {
            writer.write(UInt8(0))
        }
        return writer.data
    }

    static func decode(_ data: Data, current: @escaping @Sendable (FaceState, String, String?) -> FaceState = { state, _, _ in state }) -> Library? {
        decodeFull(data, current: current)?.library
    }

    static func decodeFull(_ data: Data, current: @escaping @Sendable (FaceState, String, String?) -> FaceState = { state, _, _ in state }) -> Decoded? {
        data.withUnsafeBytes { buffer -> Decoded? in
            var reader = ByteReader(buffer: buffer)
            do {
                guard try reader.u32() == magic else { return nil }
                let savedVersion = try reader.u32()
                guard savedVersion == version || savedVersion == legacyVersion else { return nil }
                let facesVersion = try reader.u32()
                guard facesVersion == FaceCache.version || facesVersion == FaceCache.withoutSymbols || facesVersion == FaceCache.withoutFigures else { return nil }
                let fingerprint = Int(try reader.i64())
                let families: [Family]
                var anyStateChanged = false
                if savedVersion == version {
                    let chunkCount = Int(try reader.u32())
                    var lengths: [Int] = []
                    lengths.reserveCapacity(chunkCount)
                    for _ in 0..<chunkCount { lengths.append(Int(try reader.u32())) }
                    var slices: [(offset: Int, length: Int)] = []
                    slices.reserveCapacity(chunkCount)
                    for length in lengths {
                        let start = reader.offset
                        _ = try reader.rawSlice(length)
                        slices.append((start, length))
                    }
                    struct BufferBox: @unchecked Sendable {
                        let base: UnsafeRawPointer
                        let count: Int
                    }
                    guard let rawBase = buffer.baseAddress else { return nil }
                    let box = BufferBox(base: rawBase, count: buffer.count)
                    let results = slices.concurrentMap { slice -> (families: [Family], changed: Bool)? in
                        guard slice.offset + slice.length <= box.count else { return nil }
                        let sub = UnsafeRawBufferPointer(start: box.base + slice.offset, count: slice.length)
                        return try? decodeChunk(sub, current: current)
                    }
                    var combined: [Family] = []
                    var totalFamilies = 0
                    for part in results {
                        guard let part else { return nil }
                        totalFamilies += part.families.count
                        if part.changed { anyStateChanged = true }
                    }
                    combined.reserveCapacity(totalFamilies)
                    for part in results { combined.append(contentsOf: part!.families) }
                    families = combined
                } else {
                    let count = Int(try reader.u32())
                    var members: [SavedFamily] = []
                    members.reserveCapacity(min(count, reader.remaining / 32))
                    for _ in 0..<count {
                        let name = try reader.string()
                        let manufacturer = try reader.optionalString()
                        var folderIDs = Set<UUID>()
                        for _ in 0..<Int(try reader.u32()) { folderIDs.insert(try reader.uuid()) }
                        let faceCount = Int(try reader.u32())
                        var faces: [LibraryFace] = []
                        faces.reserveCapacity(min(faceCount, reader.remaining / 16))
                        for _ in 0..<faceCount {
                            let path = try reader.string()
                            let face = try reader.face(path: path)
                            let app = try reader.optionalString()
                            let savedState = try reader.state()
                            let state = current(savedState, path, app)
                            var faceChanged = state != savedState
                            let dateAdded = try reader.optionalDouble().map { Date(timeIntervalSinceReferenceDate: $0) }
                            var faceFolderIDs = Set<UUID>()
                            for _ in 0..<Int(try reader.u32()) { faceFolderIDs.insert(try reader.uuid()) }
                            var copies: [FaceCopy] = []
                            for _ in 0..<Int(try reader.u32()) {
                                let path = try reader.string()
                                let face = try reader.face(path: path)
                                let app = try reader.optionalString()
                                let savedCopyState = try reader.state()
                                let copyState = current(savedCopyState, path, app)
                                if copyState != savedCopyState { faceChanged = true }
                                copies.append(FaceCopy(face: face, state: copyState, app: app))
                            }
                            if faceChanged { anyStateChanged = true }
                            faces.append(rankedFace(face: face, state: state, app: app, copies: copies, dateAdded: dateAdded,
                                                    folderIDs: faceFolderIDs, rerank: faceChanged))
                        }
                        guard !faces.isEmpty else { return nil }
                        members.append(SavedFamily(name: name, manufacturer: manufacturer, folderIDs: folderIDs, faces: faces))
                    }
                    families = members.concurrentMap { family in
                        Family(name: family.name, faces: family.faces, state: LibraryScanner.familyState(of: family.faces),
                               folderIDs: family.folderIDs, manufacturer: family.manufacturer)
                    }
                }
                let unreadable = try reader.strings()
                var activePaths = Set(try reader.strings())
                if anyStateChanged {
                    var inactive = Set<String>()
                    var active = Set<String>()
                    for family in families {
                        for face in family.faces {
                            if face.state.isActive { active.insert(face.face.path) } else { inactive.insert(face.face.path) }
                            for copy in face.copies {
                                if copy.state.isActive { active.insert(copy.face.path) } else { inactive.insert(copy.face.path) }
                            }
                        }
                    }
                    activePaths.subtract(inactive)
                    activePaths.formUnion(active)
                }
                var unavailable: [UUID: FolderAvailability] = [:]
                for _ in 0..<Int(try reader.u32()) {
                    let id = try reader.uuid()
                    switch try reader.u8() {
                    case 0: unavailable[id] = .notFound
                    case 1: unavailable[id] = .noAccess
                    default: throw LibraryCacheUnknown()
                    }
                }
                var onlineOnly: [UUID: [String]] = [:]
                for _ in 0..<Int(try reader.u32()) {
                    let id = try reader.uuid()
                    onlineOnly[id] = try reader.strings()
                }
                let offline = Set(try reader.strings())
                let offlinePaths = Set(try reader.strings())
                for _ in 0..<Int(try reader.u32()) {
                    let id = try reader.uuid()
                    unavailable[id] = .disconnected(try reader.string())
                }
                var onlineOnlyFamilies: [String: [String]] = [:]
                var neverOnDisk = Set<String>()
                if reader.remaining > 0 {
                    for _ in 0..<Int(try reader.u32()) {
                        let name = try reader.string()
                        onlineOnlyFamilies[name] = try reader.strings()
                    }
                    neverOnDisk = Set(try reader.strings())
                }
                var digest: ScanDigest?
                if savedVersion == version, reader.remaining > 0, try reader.u8() == 1 {
                    let high = try reader.u64()
                    let low = try reader.u64()
                    let locale = try reader.string()
                    digest = ScanDigest(high: high, low: low, locale: locale)
                }
                let library = Library(
                    families: families, unreadableFiles: unreadable, activePaths: activePaths, fingerprint: fingerprint,
                    unavailableFolders: unavailable, onlineOnlyFiles: onlineOnly, offlineFamilies: offline, offlinePaths: offlinePaths,
                    onlineOnlyFamilies: onlineOnlyFamilies, neverOnDisk: neverOnDisk
                )
                return Decoded(library: library, facesVersion: facesVersion, digest: digest)
            } catch {
                return nil
            }
        }
    }

    private static func rankedFace(face: FontFace, state: FaceState, app: String?, copies: [FaceCopy], dateAdded: Date?,
                                   folderIDs: Set<UUID>, rerank: Bool) -> LibraryFace {
        guard rerank, !copies.isEmpty else {
            return LibraryFace(face: face, state: state, copies: copies, dateAdded: dateAdded, app: app, folderIDs: folderIDs)
        }
        let all = ([FaceCopy(face: face, state: state, app: app)] + copies).sorted { a, b in
            let rankA = LibraryScanner.copyRank(a.state, path: a.face.path)
            let rankB = LibraryScanner.copyRank(b.state, path: b.face.path)
            return rankA != rankB ? rankA < rankB : a.face.id < b.face.id
        }
        let winner = all[0]
        return LibraryFace(face: winner.face, state: winner.state, copies: Array(all.dropFirst()), dateAdded: dateAdded, app: winner.app, folderIDs: folderIDs)
    }

    private static func decodeChunk(_ buffer: UnsafeRawBufferPointer, current: (FaceState, String, String?) -> FaceState) throws -> (families: [Family], changed: Bool) {
        var reader = ByteReader(buffer: buffer)
        let count = Int(try reader.u32())
        var families: [Family] = []
        families.reserveCapacity(min(count, reader.remaining / 32))
        var anyChanged = false
        var singleFolderCache: [UUID: Set<UUID>] = [:]
        var manufacturerCache: [String: String] = [:]
        func folderSet() throws -> Set<UUID> {
            let n = Int(try reader.u32())
            if n == 0 { return [] }
            if n == 1 {
                let id = try reader.uuid()
                if let existing = singleFolderCache[id] { return existing }
                let set: Set<UUID> = [id]
                singleFolderCache[id] = set
                return set
            }
            var set = Set<UUID>()
            set.reserveCapacity(n)
            for _ in 0..<n { set.insert(try reader.uuid()) }
            return set
        }
        for _ in 0..<count {
            let name = try reader.string()
            var manufacturer = try reader.optionalString()
            if let m = manufacturer {
                if let interned = manufacturerCache[m] { manufacturer = interned } else { manufacturerCache[m] = m }
            }
            let folderIDs = try folderSet()
            let regularIndex = Int(try reader.u32())
            let classCode = Int(try reader.u8())
            guard classCode < classifications.count else { throw LibraryCacheUnknown() }
            let classification = classifications[classCode]
            let mixesSerifAndSans = try reader.u8() != 0
            let rangeLabel = try reader.string()
            let fileKinds = try reader.string()
            let faceCount = Int(try reader.u32())
            guard faceCount > 0, regularIndex < faceCount else { throw LibraryCacheUnknown() }
            var faces: [LibraryFace] = []
            faces.reserveCapacity(min(faceCount, reader.remaining / 16))
            for _ in 0..<faceCount {
                let path = try reader.string()
                let face = try reader.face(path: path)
                let app = try reader.optionalString()
                let savedState = try reader.state()
                let state = current(savedState, path, app)
                var faceChanged = state != savedState
                let dateAdded = try reader.optionalDouble().map { Date(timeIntervalSinceReferenceDate: $0) }
                let faceFolderIDs = try folderSet()
                let copyCount = Int(try reader.u32())
                var copies: [FaceCopy] = []
                if copyCount > 0 { copies.reserveCapacity(min(copyCount, reader.remaining / 16)) }
                for _ in 0..<copyCount {
                    let path = try reader.string()
                    let face = try reader.face(path: path)
                    let app = try reader.optionalString()
                    let savedCopyState = try reader.state()
                    let copyState = current(savedCopyState, path, app)
                    if copyState != savedCopyState { faceChanged = true }
                    copies.append(FaceCopy(face: face, state: copyState, app: app))
                }
                if faceChanged { anyChanged = true }
                faces.append(rankedFace(face: face, state: state, app: app, copies: copies, dateAdded: dateAdded,
                                        folderIDs: faceFolderIDs, rerank: faceChanged))
            }
            families.append(Family(
                name: name, faces: faces, state: LibraryScanner.familyState(of: faces), folderIDs: folderIDs,
                manufacturer: manufacturer, regularIndex: regularIndex, classification: classification,
                mixesSerifAndSans: mixesSerifAndSans, rangeLabel: rangeLabel, fileKinds: fileKinds
            ))
        }
        return (families, anyChanged)
    }
}

private extension ByteWriter {
    mutating func write(_ strings: [String]) {
        write(UInt32(strings.count))
        for string in strings { write(string) }
    }

    mutating func write(_ state: FaceState) {
        switch state {
        case .inactive:
            write(UInt8(0))
        case .appOnly(let app):
            write(UInt8(1))
            write(app)
        case .active(let source):
            let tag: UInt8 = switch source {
            case .macOS: 0
            case .allUsers: 1
            case .app: 2
            case .adobeFonts: 3
            case .fontsFolder: 4
            case .inPlace: 5
            case .temporary(.untilQuit): 6
            case .temporary(.whileAppsRun): 7
            case .otherApp: 8
            }
            write(UInt8(2))
            write(tag)
        }
    }
}

private extension ByteReader {
    mutating func strings() throws -> [String] {
        let count = Int(try u32())
        var strings: [String] = []
        strings.reserveCapacity(min(count, remaining / 4))
        for _ in 0..<count { strings.append(try string()) }
        return strings
    }

    mutating func state() throws -> FaceState {
        switch try u8() {
        case 0: return .inactive
        case 1: return .appOnly(try string())
        case 2:
            switch try u8() {
            case 0: return .active(.macOS)
            case 1: return .active(.allUsers)
            case 2: return .active(.app)
            case 3: return .active(.adobeFonts)
            case 4: return .active(.fontsFolder)
            case 5: return .active(.inPlace)
            case 6: return .active(.temporary(.untilQuit))
            case 7: return .active(.temporary(.whileAppsRun))
            case 8: return .active(.otherApp)
            default: throw LibraryCacheUnknown()
            }
        default: throw LibraryCacheUnknown()
        }
    }
}

private struct LibraryCacheUnknown: Error {}
