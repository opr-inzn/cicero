import Foundation

enum LibraryCache {
    private static let magic: UInt32 = 0x4243_4C43
    private static let legacyVersion: UInt32 = 2
    private static let withLocalLabels: UInt32 = 3
    private static let withOldRegulars: UInt32 = 4
    private static let version: UInt32 = 5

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

    static func encode(_ library: Library, digest: ScanDigest? = nil, faceVersion: UInt32 = FaceCache.version) -> Data {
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
                chunk.write(family.storedRangeLabel)
                chunk.write(family.fileKinds)
                chunk.write(UInt32(family.faces.count))
                for face in family.faces {
                    chunk.write(face.face.path)
                    chunk.write(face.face, faceVersion: faceVersion)
                    chunk.write(face.app)
                    chunk.write(face.state)
                    chunk.write(face.dateAdded?.timeIntervalSinceReferenceDate)
                    chunk.write(UInt32(face.folderIDs.count))
                    for id in face.folderIDs { chunk.write(id) }
                    chunk.write(UInt32(face.copies.count))
                    for copy in face.copies {
                        chunk.write(copy.face.path)
                        chunk.write(copy.face, faceVersion: faceVersion)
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
        writer.write(faceVersion)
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
        writer.write(library.namelessFiles)
        return writer.data
    }

    static func decode(_ data: Data, current: @escaping @Sendable (FaceState, String, String?) -> FaceState = { state, _, _ in state },
                       first: @escaping @Sendable (FontFace) -> String? = { _ in nil }) -> Library? {
        decodeFull(data, current: current, first: first)?.library
    }

    static func decodeFull(_ data: Data, current: @escaping @Sendable (FaceState, String, String?) -> FaceState,
                           first: @escaping @Sendable (FontFace) -> String? = { _ in nil }) -> Decoded? {
        data.withUnsafeBytes { buffer -> Decoded? in
            var reader = ByteReader(buffer: buffer)
            do {
                guard try reader.u32() == magic else { return nil }
                let savedVersion = try reader.u32()
                guard [version, withOldRegulars, withLocalLabels, legacyVersion].contains(savedVersion) else { return nil }
                let facesVersion = try reader.u32()
                guard FaceCache.readable.contains(facesVersion) else { return nil }
                reader.faceVersion = facesVersion
                let fingerprint = Int(try reader.i64())
                let families: [Family]
                let anyStateChanged: Bool
                if savedVersion != legacyVersion {
                    struct Chunk: @unchecked Sendable {
                        let bytes: UnsafeRawBufferPointer
                    }
                    let chunkCount = Int(try reader.u32())
                    guard chunkCount <= reader.remaining / 8 else { return nil }
                    let lengths = try (0..<chunkCount).map { _ in Int(try reader.u32()) }
                    let chunks = try lengths.map { Chunk(bytes: try reader.rawSlice($0)) }
                    let parts = chunks.concurrentMap { chunk in
                        var reader = ByteReader(buffer: chunk.bytes)
                        reader.faceVersion = facesVersion
                        return try? decodeFamilies(&reader, legacy: false, withLabels: savedVersion == version, current: current, first: first)
                    }.compactMap { $0 }
                    guard parts.count == chunkCount else { return nil }
                    anyStateChanged = parts.contains(where: \.changed)
                    var combined: [Family] = []
                    combined.reserveCapacity(parts.reduce(0) { $0 + $1.families.count })
                    for part in parts { combined.append(contentsOf: part.families) }
                    families = combined
                } else {
                    (families, anyStateChanged) = try decodeFamilies(&reader, legacy: true, current: current, first: first)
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
                let nameless = savedVersion == version && reader.remaining > 0 ? try reader.strings() : []
                let library = Library(
                    families: families, unreadableFiles: unreadable, namelessFiles: nameless, activePaths: activePaths, fingerprint: fingerprint,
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
                                   folderIDs: Set<UUID>, rerank: Bool, first: (FontFace) -> String?) -> LibraryFace {
        guard rerank, !copies.isEmpty else {
            return LibraryFace(face: face, state: state, copies: copies, dateAdded: dateAdded, app: app, folderIDs: folderIDs, isRow: true)
        }
        var all = ([FaceCopy(face: face, state: state, app: app)] + copies).sorted(by: LibraryFace.precedes)
        if all[0].state == .inactive, all.allSatisfy({ $0.app == nil }), let path = first(all[0].face), let index = all.firstIndex(where: { $0.face.path == path }) { all.insert(all.remove(at: index), at: 0) }
        let winner = all[0]
        return LibraryFace(face: winner.face, state: winner.state, copies: Array(all.dropFirst()), dateAdded: dateAdded, app: winner.app, folderIDs: folderIDs, isRow: true)
    }

    private static func decodeFamilies(_ reader: inout ByteReader, legacy: Bool, withLabels: Bool = false, current: (FaceState, String, String?) -> FaceState,
                                       first: (FontFace) -> String?) throws -> (families: [Family], changed: Bool) {
        let count = Int(try reader.u32())
        var anyChanged = false
        var singleFolderCache: [UUID: Set<UUID>] = [:]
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
            guard n <= reader.remaining / 16 else { throw LibraryCacheUnknown() }
            var set = Set<UUID>()
            set.reserveCapacity(n)
            for _ in 0..<n { set.insert(try reader.uuid()) }
            return set
        }
        func readFaces(regularIndex: Int) throws -> [LibraryFace] {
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
                                        folderIDs: faceFolderIDs, rerank: faceChanged, first: first))
            }
            return faces
        }
        if legacy {
            var members: [SavedFamily] = []
            members.reserveCapacity(min(count, reader.remaining / 32))
            for _ in 0..<count {
                let name = try reader.string()
                let manufacturer = try reader.optionalString()
                let folderIDs = try folderSet()
                let faces = try readFaces(regularIndex: 0)
                members.append(SavedFamily(name: name, manufacturer: manufacturer, folderIDs: folderIDs, faces: faces))
            }
            let families = members.concurrentMap { family in
                Family(name: family.name, faces: family.faces, state: LibraryScanner.familyState(of: family.faces),
                       folderIDs: family.folderIDs, manufacturer: family.manufacturer)
            }
            return (families, anyChanged)
        }
        var manufacturerCache: [String: String] = [:]
        var families: [Family] = []
        families.reserveCapacity(min(count, reader.remaining / 32))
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
            let faces = try readFaces(regularIndex: regularIndex)
            guard withLabels else {
                families.append(Family(name: name, faces: faces, state: LibraryScanner.familyState(of: faces), folderIDs: folderIDs, manufacturer: manufacturer))
                continue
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
