import CoreText
import Foundation
import Synchronization

public struct FaceCoverage: Sendable {
    public let scalars: ScalarRanges
    let order: LanguageOrder
    let bits: LanguageBits

    public init(scalars: ScalarRanges, languageSupport: [String: LanguageSupport]) {
        let order = LanguageOrder(ids: languageSupport.keys.sorted())
        var bits = LanguageBits(count: order.ids.count)
        for (position, id) in order.ids.enumerated() {
            LanguageBits.set(&bits.base, position)
            if languageSupport[id] == .full { LanguageBits.set(&bits.full, position) }
        }
        self.init(scalars: scalars, order: order, bits: bits)
    }

    init(scalars: ScalarRanges, order: LanguageOrder, bits: LanguageBits) {
        self.scalars = scalars
        self.order = order
        self.bits = bits
    }

    public func support(for languageID: String) -> LanguageSupport? {
        guard let position = order.positions[languageID], LanguageBits.isSet(bits.base, position) else { return nil }
        return LanguageBits.isSet(bits.full, position) ? .full : .base
    }

    public var supportedLanguages: [String] {
        order.ids.indices.filter { LanguageBits.isSet(bits.base, $0) }.map { order.ids[$0] }
    }

    public var supportedLanguageCount: Int {
        bits.base.reduce(0) { $0 + $1.nonzeroBitCount }
    }
}

public final class CoverageIndex: Sendable {
    private let files: BinaryCacheFiles
    private let oldFile: URL
    private let languages: LanguageCatalog
    private let state = Mutex(State())
    private let loadLock = Mutex(())
    private let saveQueue = DispatchQueue(label: "Cicero.CoverageIndex.save", qos: .utility)

    public struct Snapshot: Sendable {
        fileprivate let entries: [FaceID: Entry]

        public func coverage(of face: FaceID) -> FaceCoverage? {
            entries[face]?.coverage
        }
    }

    fileprivate struct Entry: Sendable {
        var stamp: CoverageStamp
        var coverage: FaceCoverage
    }

    private struct State: Sendable {
        var entries: [FaceID: Entry] = [:]
        var loaded = false
        var dirty = false
        var saveScheduled = false
        var generation = 0
    }

    public init(caches: URL, languages: LanguageCatalog) {
        files = BinaryCacheFiles(file: caches.appendingPathComponent("coverage-v5.cache", isDirectory: false),
                                 legacy: [caches.appendingPathComponent("coverage-v4.plist", isDirectory: false)])
        oldFile = caches.appendingPathComponent("coverage-v3.plist", isDirectory: false)
        self.languages = languages
    }

    public func update(_ families: [Family], unavailable: Set<String> = [], keepingPaths kept: Set<String> = [], stamps: [String: CoverageStamp] = [:],
                       saves: Bool = true, progress: @escaping @Sendable (Int, Int) -> Void) async {
        let signpost = Signposts.library.beginInterval("Coverage")
        defer { Signposts.library.endInterval("Coverage", signpost) }
        _ = loadIfNeeded(removingOldFile: saves)
        let run = state.withLock { state -> Int in
            state.generation += 1
            return state.generation
        }
        let stamped = families.compactMap { family -> (FontFace, CoverageStamp)? in
            let face = family.regular.face
            guard !unavailable.contains(face.path) else { return nil }
            return (face, stamps[face.path] ?? CoverageStamp.of(path: face.path))
        }
        let work = state.withLock { state in
            stamped.filter { face, stamp in state.entries[face.id]?.stamp != stamp }
        }
        if !work.isEmpty, !Task.isCancelled {
            let total = work.count
            progress(0, total)
            var done = 0
            var lastSave = ContinuousClock.now
            await withTaskGroup(of: (FaceID, CoverageStamp, FaceCoverage?).self) { group in
                var pending = work.makeIterator()
                func addNext() {
                    guard !Task.isCancelled, let (face, stamp) = pending.next() else { return }
                    group.addTask(priority: .utility) {
                        // A file a cloud service took off the Mac reads as empty, which kept would stay after the file comes back with the same stamp.
                        guard !Reachability.isOnlineOnly(face.path) else { return (face.id, stamp, nil) }
                        let coverage = self.compute(face)
                        return (face.id, stamp, Self.canKeep(coverage, at: face.path) ? coverage : nil)
                    }
                }
                for _ in 0..<max(2, ProcessInfo.processInfo.activeProcessorCount) { addNext() }
                for await (id, stamp, coverage) in group {
                    let updated = state.withLock { state -> Bool in
                        guard state.generation == run else { return false }
                        done += 1
                        guard let coverage else { return false }
                        state.entries[id] = Entry(stamp: stamp, coverage: coverage)
                        state.dirty = true
                        return true
                    }
                    if updated, saves, done % 200 == 0, ContinuousClock.now - lastSave >= .seconds(5) {
                        lastSave = .now
                        scheduleSave()
                    }
                    progress(done, total)
                    addNext()
                }
            }
        }
        if saves, !Task.isCancelled, pruneEntries(keeping: Set(families.flatMap { $0.faces.map(\.id) }), paths: kept, generation: run) {
            scheduleSave()
        }
    }

    public func coverage(of face: FaceID) -> FaceCoverage? {
        state.withLock { $0.entries[face]?.coverage }
    }

    public func coverage(of face: FaceID, stamp: CoverageStamp?) -> FaceCoverage? {
        state.withLock { state in
            state.entries[face].flatMap { entry in stamp.map { $0 == entry.stamp } ?? true ? entry.coverage : nil }
        }
    }

    public func snapshot() -> Snapshot {
        state.withLock { Snapshot(entries: $0.entries) }
    }

    public func coverage(computing face: FontFace) async -> FaceCoverage {
        _ = loadIfNeeded()
        let source = FontLoader.shared.previewPath(face.path)
        if source != face.path {
            return await Task.detached(priority: .userInitiated) { self.compute(face.at(source)) }.value
        }
        let stamp = CoverageStamp.of(path: face.path)
        let (entry, generation) = state.withLock { ($0.entries[face.id], $0.generation) }
        if let entry, entry.stamp == stamp {
            return entry.coverage
        }
        let wasOnlineOnly = Reachability.isOnlineOnly(face.path)
        let coverage = await Task.detached(priority: .userInitiated) { self.compute(face) }.value
        if wasOnlineOnly || !Self.canKeep(coverage, at: face.path) { return coverage }
        state.withLock {
            guard $0.generation == generation else { return }
            $0.entries[face.id] = Entry(stamp: stamp, coverage: coverage)
            $0.dirty = true
        }
        return coverage
    }

    @discardableResult
    public func loadSaved(removingOldFile: Bool = false) -> Bool {
        loadIfNeeded(removingOldFile: removingOldFile)
    }

    public func forget(paths: Set<String>) {
        guard !paths.isEmpty else { return }
        state.withLock { state in
            state.generation += 1
            state.entries = state.entries.filter { !paths.contains($0.key.path) }
            state.dirty = true
        }
    }

    public func clearCache() {
        state.withLock {
            $0.generation += 1
            $0.entries = [:]
            $0.dirty = false
            $0.saveScheduled = false
            $0.loaded = true
        }
        saveQueue.async {
            self.files.removeAll()
        }
    }

    public func flush() {
        saveQueue.sync { self.saveIfNeeded() }
    }

    public func waitForSave() {
        saveQueue.sync {}
    }

    // MARK: - Computing

    private func compute(_ face: FontFace) -> FaceCoverage {
        let scalars = Self.scalars(of: face)
        return FaceCoverage(scalars: scalars, order: languages.order, bits: languages.support(in: scalars))
    }

    private static func canKeep(_ coverage: FaceCoverage, at path: String) -> Bool {
        coverage.scalars.isEmpty ? Reachability.canReadFile(path) : !Reachability.isOnlineOnly(path)
    }

    static func scalars(of face: FontFace) -> ScalarRanges {
        // From the file's own descriptors, never those kept for drawing: the outline of every glyph asked for its bounds stays as long as the font does.
        let list = FontFiles.descriptors(at: face.path)
        let fromFile = FontFiles.descriptor(for: face, in: list)
        let descriptor = fromFile ?? FontFiles.installedDescriptor(named: face.postScriptName)
        let font = CTFontCreateWithFontDescriptor(descriptor, 0, nil)
        guard FontFiles.isOwn(font, for: face, file: FontFiles.ownFile(of: fromFile, for: face, in: list)) else { return .empty }
        return EmptyGlyphs(font: font).drawn(CharacterMap.characters(of: font))
    }

    // MARK: - Disk cache

    private static let binaryMagic: UInt32 = 0x434F_5643
    private static let binaryVersion: UInt32 = 2
    private static let previousBinaryVersion: UInt32 = 1

    @discardableResult
    private func loadIfNeeded(removingOldFile: Bool = true) -> Bool {
        if state.withLock({ $0.loaded }) { return false }
        return loadLock.withLock { _ in
            guard let startGeneration = state.withLock({ $0.loaded ? nil : $0.generation }) else { return false }
            if removingOldFile { try? FileManager.default.removeItem(at: oldFile) }
            var decoded: [FaceID: Entry] = [:]
            var needsUpgrade = false
            if let data = files.readData() {
                if let binary = decodeBinary(data) {
                    decoded = binary.entries
                    needsUpgrade = binary.needsUpgrade
                } else if let cache = try? PropertyListDecoder().decode(CacheFile.self, from: data),
                          cache.language == languages.dataVersion {
                    let order = languages.order
                    decoded.reserveCapacity(cache.entries.count)
                    for entry in cache.entries {
                        let bounds = entry.bounds.array(of: UInt32.self)
                        guard ScalarRanges.isValid(bounds: bounds), !bounds.isEmpty else { continue }
                        let coverage = FaceCoverage(
                            scalars: ScalarRanges(bounds: bounds), order: order,
                            bits: LanguageBits(base: entry.base.array(of: UInt64.self), full: entry.full.array(of: UInt64.self))
                        )
                        decoded[FaceID(path: entry.path, index: entry.index)] = Entry(stamp: CoverageStamp(modified: entry.modified, size: entry.size), coverage: coverage)
                    }
                    needsUpgrade = true
                }
            }
            let loaded = state.withLock { state -> Bool in
                guard !state.loaded, state.generation == startGeneration else { return false }
                for (id, entry) in decoded where state.entries[id] == nil { state.entries[id] = entry }
                state.loaded = true
                if needsUpgrade, removingOldFile { state.dirty = true }
                return !decoded.isEmpty
            }
            if needsUpgrade, removingOldFile { scheduleSave() }
            return loaded
        }
    }

    private func decodeBinary(_ data: Data) -> (entries: [FaceID: Entry], needsUpgrade: Bool)? {
        data.withUnsafeBytes { buffer -> (entries: [FaceID: Entry], needsUpgrade: Bool)? in
            var reader = ByteReader(buffer: buffer)
            do {
                guard try reader.u32() == Self.binaryMagic else { return nil }
                let version = try reader.u32()
                guard version == Self.binaryVersion || version == Self.previousBinaryVersion else { return nil }
                let dropEmpty = version == Self.previousBinaryVersion
                let language = try reader.string()
                guard language == languages.dataVersion else { return ([:], false) }
                let order = languages.order
                let count = Int(try reader.u32())
                var decoded: [FaceID: Entry] = [:]
                decoded.reserveCapacity(min(count, reader.remaining / 24))
                for _ in 0..<count {
                    let path = try reader.string()
                    let index = Int(try reader.u32())
                    let modified = try reader.double()
                    let size = try reader.i64()
                    let bounds = try reader.array(of: UInt32.self)
                    let base = try reader.array(of: UInt64.self)
                    let full = try reader.array(of: UInt64.self)
                    guard ScalarRanges.isValid(bounds: bounds) else { continue }
                    if dropEmpty, bounds.isEmpty { continue }
                    let coverage = FaceCoverage(scalars: ScalarRanges(bounds: bounds), order: order, bits: LanguageBits(base: base, full: full))
                    decoded[FaceID(path: path, index: index)] = Entry(stamp: CoverageStamp(modified: modified, size: size), coverage: coverage)
                }
                return (decoded, dropEmpty)
            } catch {
                return nil
            }
        }
    }

    private func pruneEntries(keeping known: Set<FaceID>, paths: Set<String>, generation: Int) -> Bool {
        state.withLock { state in
            guard state.generation == generation else { return false }
            let kept = state.entries.filter { known.contains($0.key) || paths.contains($0.key.path) }
            guard state.dirty || kept.count != state.entries.count else { return false }
            state.entries = kept
            state.dirty = true
            return true
        }
    }

    private func scheduleSave() {
        let shouldEnqueue = state.withLock { state -> Bool in
            guard state.dirty, !state.saveScheduled else { return false }
            state.saveScheduled = true
            return true
        }
        guard shouldEnqueue else { return }
        saveQueue.async { self.saveIfNeeded() }
    }

    private func saveIfNeeded() {
        let snapshot: (entries: [FaceID: Entry], generation: Int)? = state.withLock { state in
            state.saveScheduled = false
            guard state.dirty else { return nil }
            state.dirty = false
            return (state.entries, state.generation)
        }
        guard let snapshot else { return }
        if !write(snapshot.entries) {
            state.withLock { state in
                if state.generation == snapshot.generation { state.dirty = true }
            }
        }
    }

    @discardableResult
    private func write(_ entries: [FaceID: Entry]) -> Bool {
        let signpost = Signposts.library.beginInterval("Save coverage")
        defer { Signposts.library.endInterval("Save coverage", signpost) }
        var writer = ByteWriter()
        writer.data.reserveCapacity(entries.count * 160 + 256)
        writer.write(Self.binaryMagic)
        writer.write(Self.binaryVersion)
        writer.write(languages.dataVersion)
        writer.write(UInt32(entries.count))
        for (id, entry) in entries {
            writer.write(id.path)
            writer.write(UInt32(id.index))
            writer.write(entry.stamp.modified)
            writer.write(entry.stamp.size)
            writer.write(array: entry.coverage.scalars.bounds)
            writer.write(array: entry.coverage.bits.base)
            writer.write(array: entry.coverage.bits.full)
        }
        return files.write(writer.data)
    }

    private struct CacheFile: Codable {
        var language: String
        var entries: [CacheEntry]
    }

    private struct CacheEntry: Codable {
        var path: String
        var index: Int
        var modified: Double
        var size: Int64
        var bounds: Data
        var base: Data
        var full: Data
    }
}

public struct CoverageStamp: Hashable, Sendable {
    public var modified: Double
    public var size: Int64

    public init(modified: Double, size: Int64) {
        self.modified = modified
        self.size = size
    }

    static let missing = CoverageStamp(modified: 0, size: -1)

    static func of(path: String) -> CoverageStamp {
        var info = stat()
        guard stat(path, &info) == 0 else { return .missing }
        return CoverageStamp(modified: Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1e9, size: Int64(info.st_size))
    }
}

extension Data {
    func array<T>(of type: T.Type) -> [T] {
        let count = self.count / MemoryLayout<T>.stride
        return [T](unsafeUninitializedCapacity: count) { buffer, initialized in
            _ = copyBytes(to: buffer)
            initialized = count
        }
    }
}

struct BinaryCacheFiles: Sendable {
    let file: URL
    let legacy: [URL]

    func readData() -> Data? {
        if let data = try? Data(contentsOf: file, options: .mappedIfSafe) { return data }
        for old in legacy {
            if let data = try? Data(contentsOf: old, options: .mappedIfSafe) { return data }
        }
        return nil
    }

    @discardableResult
    func write(_ data: Data) -> Bool {
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard (try? data.write(to: file, options: .atomic)) != nil else { return false }
        for old in legacy { try? FileManager.default.removeItem(at: old) }
        return true
    }

    func removeAll() {
        try? FileManager.default.removeItem(at: file)
        for old in legacy { try? FileManager.default.removeItem(at: old) }
    }
}
