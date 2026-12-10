import CoreText
import Foundation
import Synchronization

public final class MeasurementIndex: Sendable {
    private let files: BinaryCacheFiles
    private let embedder: LetterEmbedding?
    private let state = Mutex(State())
    private let loadLock = Mutex(())
    private let saveQueue = DispatchQueue(label: "Cicero.MeasurementIndex.save", qos: .utility)

    public static let version = 12
    private static let previousVersion = 11

    public struct Snapshot: Sendable {
        fileprivate let entries: [FaceID: Entry]

        public func measurements(of face: FaceID) -> LetterMeasurements? {
            entries[face]?.measurements
        }

        public func embedding(of face: FaceID) -> [Float]? {
            entries[face]?.embedding
        }

        public func tags(of face: FaceID) -> [Float]? {
            entries[face]?.tags
        }

        public func classifications(of face: FaceID) -> [Float]? {
            entries[face]?.classification
        }

        public func classification(of face: FaceID) -> (classification: Classification, likelihood: Float)? {
            guard let chances = entries[face]?.classification,
                  let best = chances.indices.max(by: { chances[$0] < chances[$1] }) else { return nil }
            return (LetterEmbedding.classifications[best], chances[best])
        }
    }

    fileprivate struct Entry: Sendable {
        var stamp: CoverageStamp
        var measurements: LetterMeasurements?
        var embedding: [Float]?
        var classification: [Float]?
        var tags: [Float]?
        var undrawable = false
    }

    private struct State: Sendable {
        var entries: [FaceID: Entry] = [:]
        var loaded = false
        var dirty = false
        var saveScheduled = false
        var generation = 0
        var active = 0
        var tagNames: [String]?
    }

    public init(caches: URL, embedder: LetterEmbedding? = nil) {
        files = BinaryCacheFiles(file: caches.appendingPathComponent("letters.cache", isDirectory: false),
                                 legacy: [caches.appendingPathComponent("letters.plist", isDirectory: false)])
        self.embedder = embedder
    }

    public func update(_ families: [Family], keepingPaths: Set<String> = [], stamps: [String: CoverageStamp] = [:], progress: @escaping @Sendable (Int, Int) -> Void) async {
        let signpost = Signposts.library.beginInterval("Letters")
        defer { Signposts.library.endInterval("Letters", signpost) }
        loadIfNeeded()
        let run = state.withLock { state -> Int in
            state.generation += 1
            return state.generation
        }
        let faces = Self.measuredFaces(of: families)
        let stamped = faces.map { ($0, stamps[$0.path] ?? CoverageStamp.of(path: $0.path)) }
        let retries = embedder.map { !$0.hasFailed } ?? false
        let work = state.withLock { state in
            stamped.filter { face, stamp in
                guard let entry = state.entries[face.id], entry.stamp == stamp else { return true }
                return retries && entry.embedding == nil && entry.measurements != nil && !entry.undrawable
            }
        }
        let needsTagNames = retries && state.withLock { $0.tagNames == nil }
        if !work.isEmpty || needsTagNames, !Task.isCancelled {
            beginEmbedderUse()
            defer { endEmbedderUse() }
            await embedder?.prepare()
            guard !Task.isCancelled else { return }
            if let names = embedder?.tagNames {
                state.withLock { state in
                    guard state.generation == run, state.tagNames != names else { return }
                    state.tagNames = names
                    state.dirty = true
                }
            }
            if !work.isEmpty {
                let total = work.count
                let byFile = Dictionary(grouping: work, by: { $0.0.path }).values.map { $0 }
                progress(0, total)
                var done = 0
                var lastSave = ContinuousClock.now
                let embedder = embedder
                await withTaskGroup(of: (skipped: Int, read: [(FaceID, CoverageStamp, LetterMeasurements?, LetterEmbedding.Outcome?)]).self) { group in
                    var pending = byFile.makeIterator()
                    func addNext() {
                        guard !Task.isCancelled, let fileWork = pending.next() else { return }
                        group.addTask(priority: .utility) {
                            let path = fileWork[0].0.path
                            if Reachability.isOnlineOnly(path) { return (fileWork.count, []) }
                            let descriptors = FontFiles.descriptors(at: path)
                            // A file a cloud service took off the Mac reads as empty, which kept would stay after the file comes back with the same stamp.
                            if descriptors.isEmpty, Reachability.isOnlineOnly(path) { return (fileWork.count, []) }
                            let results = fileWork.map { face, stamp in
                                let font = Self.font(face, in: descriptors)
                                return (face.id, stamp, font.flatMap { LetterMeasurements.measure($0) }, font.flatMap { embedder?.outcome($0) })
                            }
                            if Reachability.isOnlineOnly(path) { return (fileWork.count, []) }
                            return (0, results)
                        }
                    }
                    for _ in 0..<max(2, ProcessInfo.processInfo.activeProcessorCount) { addNext() }
                    for await (skipped, results) in group {
                        let shouldCheckpoint = state.withLock { state -> Bool in
                            guard state.generation == run else { return false }
                            done += skipped
                            var hit = false
                            for (id, stamp, measurements, outcome) in results {
                                let reading: LetterEmbedding.Reading? = if case .read(let reading) = outcome { reading } else { nil }
                                let undrawable = if case .undrawable = outcome { true } else { false }
                                state.entries[id] = Entry(stamp: stamp, measurements: measurements, embedding: reading?.embedding,
                                                          classification: reading?.classification, tags: reading?.tags, undrawable: undrawable)
                                state.dirty = true
                                done += 1
                                if done % 200 == 0 { hit = true }
                            }
                            return hit
                        }
                        if shouldCheckpoint, ContinuousClock.now - lastSave >= .seconds(5) {
                            lastSave = .now
                            scheduleSave()
                        }
                        progress(done, total)
                        addNext()
                    }
                }
            }
        }
        if !Task.isCancelled, pruneEntries(keeping: Set(faces.map(\.id)), keepingPaths: keepingPaths, generation: run) {
            scheduleSave()
        }
    }

    public func measuredFaceIDs(of families: [Family]) -> [FaceID] {
        Self.measuredFaces(of: families).map(\.id)
    }

    static func measuredFaces(of families: [Family]) -> [FontFace] {
        let perFamily = families.concurrentMap { family -> [FontFace] in
            var faces = [family.regular.face]
            let extraWeights = family.classification == .unclassified && !family.mixesSerifAndSans
            for face in family.kinds.compactMap(family.representative(of:)) + (extraWeights ? family.weightNeighbors : [])
            where !faces.contains(where: { $0.id == face.id }) {
                faces.append(face.face)
            }
            return faces
        }
        var total = 0
        for group in perFamily { total += group.count }
        var result: [FontFace] = []
        result.reserveCapacity(total)
        for group in perFamily { result.append(contentsOf: group) }
        return result
    }

    public func snapshot() -> Snapshot {
        state.withLock { Snapshot(entries: $0.entries) }
    }

    public func measurements(of face: FaceID) -> LetterMeasurements? {
        state.withLock { $0.entries[face]?.measurements }
    }

    public func embedding(of face: FaceID) -> [Float]? {
        state.withLock { $0.entries[face]?.embedding }
    }

    public func tags(of face: FaceID) -> [Float]? {
        state.withLock { $0.entries[face]?.tags }
    }

    public var tagNames: [String] {
        state.withLock { $0.tagNames } ?? []
    }

    public func inspect(_ font: CTFont, glyphMap: ((Character) -> CGGlyph?)? = nil) -> (measurements: LetterMeasurements?, reading: LetterEmbedding.Reading?) {
        beginEmbedderUse()
        defer { endEmbedderUse() }
        return (LetterMeasurements.measure(font, glyphMap: glyphMap), embedder?.read(font, glyphMap: glyphMap))
    }

    private func beginEmbedderUse() {
        state.withLock { $0.active += 1 }
    }

    private func endEmbedderUse() {
        let done = state.withLock { state -> Bool in
            state.active -= 1
            return state.active == 0
        }
        if done { embedder?.unload { self.state.withLock { $0.active == 0 } } }
    }

    public func classifications(of face: FaceID) -> [Float]? {
        state.withLock { $0.entries[face]?.classification }
    }

    public func classification(of face: FaceID) -> (classification: Classification, likelihood: Float)? {
        guard let chances = classifications(of: face),
              let best = chances.indices.max(by: { chances[$0] < chances[$1] }) else { return nil }
        return (LetterEmbedding.classifications[best], chances[best])
    }

    public func hasMeasured(_ faces: [FaceID]) -> Bool {
        state.withLock { state in faces.allSatisfy { state.entries[$0] != nil } }
    }

    public func loadSaved(upgrading: Bool = false) {
        loadIfNeeded(upgrading: upgrading)
    }

    public func clearCache() {
        state.withLock {
            $0.generation += 1
            $0.entries = [:]
            $0.tagNames = nil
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

    func waitForSave() {
        saveQueue.sync {}
    }

    static func measure(_ face: FontFace) -> LetterMeasurements? {
        font(face).flatMap { LetterMeasurements.measure($0) }
    }

    static func font(_ face: FontFace, in descriptors: [CTFontDescriptor]? = nil) -> CTFont? {
        // From the file's own descriptors, never those kept for drawing, so what CoreText works out for measuring goes with the font.
        let list = descriptors ?? FontFiles.descriptors(at: face.path)
        let fromFile = FontFiles.descriptor(for: face, in: list)
        let descriptor = fromFile ?? FontFiles.installedDescriptor(named: face.postScriptName)
        let font = CTFontCreateWithFontDescriptor(descriptor, 0, nil)
        guard FontFiles.isOwn(font, for: face, file: FontFiles.ownFile(of: fromFile, for: face, in: list)) else { return nil }
        guard let axis = face.weightAxis else { return font }
        let weighted = CTFontDescriptorCreateCopyWithVariation(descriptor, NSNumber(value: AxisTag.weight), min(max(400, axis.minimum), axis.maximum))
        return CTFontCreateWithFontDescriptor(weighted, 0, nil)
    }

    // MARK: - Disk cache

    private static let binaryMagic: UInt32 = 0x4C45_5443

    private func loadIfNeeded(upgrading: Bool = true) {
        if state.withLock({ $0.loaded }) { return }
        loadLock.withLock { _ in
            guard let startGeneration = state.withLock({ $0.loaded ? nil : $0.generation }) else { return }
            var decoded: [FaceID: Entry] = [:]
            var tagNames: [String]?
            var needsUpgrade = false
            if let data = files.readData() {
                if let binary = decodeBinary(data) {
                    decoded = binary.entries
                    tagNames = binary.tagNames
                    needsUpgrade = binary.needsUpgrade
                } else if let cache = try? PropertyListDecoder().decode(CacheFile.self, from: data),
                          cache.version == Self.version || cache.version == Self.previousVersion {
                    let dropEmpty = cache.version == Self.previousVersion
                    let count = LetterMeasurements.Measure.allCases.count
                    decoded.reserveCapacity(cache.entries.count)
                    tagNames = cache.tagNames
                    for entry in cache.entries {
                        let values = entry.values.array(of: Float.self), embedding = entry.embedding.array(of: Float.self)
                        let classification = entry.classification.array(of: Float.self)
                        let tags = (entry.tags ?? Data()).array(of: Float.self)
                        guard values.isEmpty || values.count == count, embedding.isEmpty || embedding.count == LetterEmbedding.dimensions,
                              classification.isEmpty || classification.count == LetterEmbedding.classifications.count else { continue }
                        if dropEmpty, values.isEmpty { continue }
                        decoded[FaceID(path: entry.path, index: entry.index)] = Entry(
                            stamp: CoverageStamp(modified: entry.modified, size: entry.size),
                            measurements: values.isEmpty ? nil : LetterMeasurements(values: values),
                            embedding: embedding.isEmpty ? nil : embedding,
                            classification: classification.isEmpty ? nil : classification,
                            tags: tags.isEmpty ? nil : tags,
                            undrawable: entry.undrawable ?? false
                        )
                    }
                    needsUpgrade = true
                }
            }
            state.withLock { state in
                guard !state.loaded, state.generation == startGeneration else { return }
                for (id, entry) in decoded where state.entries[id] == nil { state.entries[id] = entry }
                if state.tagNames == nil { state.tagNames = tagNames }
                state.loaded = true
                if needsUpgrade, upgrading { state.dirty = true }
            }
            if needsUpgrade, upgrading { scheduleSave() }
        }
    }

    private func decodeBinary(_ data: Data) -> (entries: [FaceID: Entry], tagNames: [String]?, needsUpgrade: Bool)? {
        data.withUnsafeBytes { buffer -> (entries: [FaceID: Entry], tagNames: [String]?, needsUpgrade: Bool)? in
            var reader = ByteReader(buffer: buffer)
            do {
                guard try reader.u32() == Self.binaryMagic else { return nil }
                let version = Int(try reader.u32())
                guard version == Self.version || version == Self.previousVersion else { return ([:], nil, false) }
                let dropEmpty = version == Self.previousVersion
                let tagNames: [String]?
                if try reader.u8() == 1 {
                    let n = Int(try reader.u32())
                    var names: [String] = []
                    names.reserveCapacity(min(n, reader.remaining))
                    for _ in 0..<n { names.append(try reader.string()) }
                    tagNames = names
                } else {
                    tagNames = nil
                }
                let measureCount = LetterMeasurements.Measure.allCases.count
                let entryCount = Int(try reader.u32())
                var decoded: [FaceID: Entry] = [:]
                decoded.reserveCapacity(min(entryCount, reader.remaining / 32))
                for _ in 0..<entryCount {
                    let path = try reader.string()
                    let index = Int(try reader.u32())
                    let modified = try reader.double()
                    let size = try reader.i64()
                    let flags = try reader.u8()
                    let values = flags & 2 != 0 ? try reader.array(of: Float.self) : []
                    let embedding = flags & 4 != 0 ? try reader.array(of: Float.self) : []
                    let classification = flags & 8 != 0 ? try reader.array(of: Float.self) : []
                    let tags = flags & 16 != 0 ? try reader.array(of: Float.self) : []
                    guard values.isEmpty || values.count == measureCount, embedding.isEmpty || embedding.count == LetterEmbedding.dimensions,
                          classification.isEmpty || classification.count == LetterEmbedding.classifications.count else { continue }
                    if dropEmpty, values.isEmpty { continue }
                    decoded[FaceID(path: path, index: index)] = Entry(
                        stamp: CoverageStamp(modified: modified, size: size),
                        measurements: values.isEmpty ? nil : LetterMeasurements(values: values),
                        embedding: embedding.isEmpty ? nil : embedding,
                        classification: classification.isEmpty ? nil : classification,
                        tags: tags.isEmpty ? nil : tags,
                        undrawable: flags & 1 != 0
                    )
                }
                return (decoded, tagNames, dropEmpty)
            } catch {
                return nil
            }
        }
    }

    private func pruneEntries(keeping known: Set<FaceID>, keepingPaths: Set<String>, generation: Int) -> Bool {
        state.withLock { state in
            guard state.generation == generation else { return false }
            let kept = state.entries.filter { known.contains($0.key) || keepingPaths.contains($0.key.path) }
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
        let snapshot: (entries: [FaceID: Entry], tagNames: [String]?, generation: Int)? = state.withLock { state in
            state.saveScheduled = false
            guard state.dirty else { return nil }
            state.dirty = false
            return (state.entries, state.tagNames, state.generation)
        }
        guard let snapshot else { return }
        if !write(snapshot.entries, tagNames: snapshot.tagNames) {
            state.withLock { state in
                if state.generation == snapshot.generation { state.dirty = true }
            }
        }
    }

    @discardableResult
    private func write(_ entries: [FaceID: Entry], tagNames: [String]?) -> Bool {
        let signpost = Signposts.library.beginInterval("Save letters")
        defer { Signposts.library.endInterval("Save letters", signpost) }
        var writer = ByteWriter()
        writer.data.reserveCapacity(entries.count * 768 + 512)
        writer.write(Self.binaryMagic)
        writer.write(UInt32(Self.version))
        if let tagNames {
            writer.write(UInt8(1))
            writer.write(UInt32(tagNames.count))
            for name in tagNames { writer.write(name) }
        } else {
            writer.write(UInt8(0))
        }
        writer.write(UInt32(entries.count))
        for (id, entry) in entries {
            writer.write(id.path)
            writer.write(UInt32(id.index))
            writer.write(entry.stamp.modified)
            writer.write(entry.stamp.size)
            let values = entry.measurements?.values ?? []
            let embedding = entry.embedding ?? []
            let classification = entry.classification ?? []
            let tags = entry.tags ?? []
            let flags: UInt8 = (entry.undrawable ? 1 : 0) | (values.isEmpty ? 0 : 2) | (embedding.isEmpty ? 0 : 4)
                | (classification.isEmpty ? 0 : 8) | (tags.isEmpty ? 0 : 16)
            writer.write(flags)
            if !values.isEmpty { writer.write(array: values) }
            if !embedding.isEmpty { writer.write(array: embedding) }
            if !classification.isEmpty { writer.write(array: classification) }
            if !tags.isEmpty { writer.write(array: tags) }
        }
        return files.write(writer.data)
    }

    private struct CacheFile: Codable {
        var version: Int
        var entries: [CacheEntry]
        var tagNames: [String]?
    }

    private struct CacheEntry: Codable {
        var path: String
        var index: Int
        var modified: Double
        var size: Int64
        var values: Data
        var embedding: Data
        var classification: Data
        var tags: Data?
        var undrawable: Bool?
    }
}
