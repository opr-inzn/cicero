import CoreText
import Foundation
import Synchronization
import Observation

public struct FeatureSetting: Hashable, Codable, Sendable {
    public enum Feature: Hashable, Codable, Sendable {
        case type(Int)
        case tag(String)
    }

    public var feature: Feature
    public var selector: Int

    public init(type: Int, selector: Int) {
        feature = .type(type)
        self.selector = selector
    }

    public init(tag: String, value: Int) {
        feature = .tag(tag)
        selector = value
    }

    public var key: String {
        switch feature {
        case .type(let type): "\(type):\(selector)"
        case .tag(let tag): "\(tag)=\(selector)"
        }
    }
}

public final class FontLoader: Sendable, Observable {
    private let recovery = ObservationRegistrar()
    public static let shared = FontLoader()

    private let state = Mutex(State())
    private let fonts = FontCache(limit: 2000)
    private static let prefetchLanes = 4
    static let keptFiles = 3000

    private struct State: Sendable {
        var copies: [String: KeptCopy] = [:]
        var awaited: Set<String> = []
        var arriving = false
        var descriptors: [String: FileDescriptors] = [:]
        var lastUse: [String: Int] = [:]
        var clock = 0
        var office: [String: String] = [:]
        var drawnFromOffice = Set<String>()
        var failed: Set<String> = []
        var pending: Set<String> = []
        var queue: [String] = []
        var lanes = 0
        var generations: [String: Int] = [:]
        var loading: [String: Int] = [:]
        var drawn: Set<String> = []
        var changes: [String: Int] = [:]
        var axes: [String: [AxisRange]] = [:]

        mutating func use(_ path: String) {
            clock += 1
            lastUse[path] = clock
            if !copies.isEmpty { copies[path]?.used = .now }
        }

        mutating func keep(_ fileDescriptors: FileDescriptors, for path: String) {
            descriptors[path] = fileDescriptors
            if let copy = fileDescriptors.copy { copies[path] = KeptCopy(copy) }
            use(path)
            guard descriptors.count > FontLoader.keptFiles else { return }
            let drop = descriptors.count - FontLoader.keptFiles * 9 / 10
            for (old, _) in lastUse.sorted(by: { $0.value < $1.value }).prefix(drop) {
                descriptors[old] = nil
                lastUse[old] = nil
            }
        }

        func isRead(_ path: String) -> Bool { descriptors[path] != nil || copies[path]?.copy != nil }

        mutating func forget(_ path: String) {
            descriptors[path] = nil
            lastUse[path] = nil
        }

        mutating func changed(_ path: String) {
            generations[path, default: 0] += 1
            if drawn.remove(path) != nil { changes[path, default: 0] += 1 }
        }
    }

    private let didRead: (@Sendable (String) -> Void)?

    public init() { didRead = nil }

    init(didRead: @escaping @Sendable (String) -> Void) {
        self.didRead = didRead
    }

    public struct ReturnedPreviews: Sendable {
        fileprivate var files: [String: (Int, FileDescriptors)] = [:]
    }

    public func returnedPreviews(in library: Library) -> ReturnedPreviews {
        let paths = state.withLock { state in
            state.drawnFromOffice.intersection(library.activePaths).subtracting(library.unavailableOfficeSources)
                .subtracting(library.offlinePaths).map { ($0, state.generations[$0] ?? 0) }
        }
        var previews = ReturnedPreviews()
        for (path, version) in paths {
            guard !Task.isCancelled else { break }
            let descriptors = MappedFonts.readWhenStaying(path) { readFile(path) }
            if !descriptors.list.isEmpty { previews.files[path] = (version, descriptors) }
        }
        return previews
    }

    @discardableResult
    public func setOfficePreviews(_ copies: [String: String], returned: ReturnedPreviews? = nil) -> Set<String> {
        let changed = state.withLock { state in
            let paths = Set(state.office.keys).union(copies.keys).filter { state.office[$0] != copies[$0] }
            guard !paths.isEmpty else { return paths }
            state.drawnFromOffice.subtract(paths)
            state.office = copies
            fonts.forget(paths.intersection(state.copies.keys))
            _ = Self.invalidate(paths, in: &state, redraw: false)
            if let returned {
                for (path, (version, descriptors)) in returned.files where paths.contains(path) && copies[path] == nil {
                    if state.generations[path] == version + 1 { state.keep(descriptors, for: path) }
                }
            }
            return paths
        }
        guard !changed.isEmpty else { return [] }
        notifyRecovery()
        return changed
    }

    private func notifyRecovery() {
        if Thread.isMainThread {
            MainActor.assumeIsolated { signalRecovery() }
        } else {
            Task { @MainActor in signalRecovery() }
        }
    }

    @MainActor private func signalRecovery() {
        recovery.withMutation(of: self, keyPath: \.failedPaths) {}
    }

    func previewPath(_ path: String) -> String {
        state.withLock { $0.office[path] ?? path }
    }

    public func font(_ face: FontFace, size: CGFloat, weight: Double? = nil, variations: [String: Double] = [:],
                     features: [FeatureSetting] = [], cached: Bool = true) -> CTFont {
        made(face, size: size, weight: weight, variations: variations, features: features, cached: cached).font
    }

    public func ownFont(_ face: FontFace, size: CGFloat, cached: Bool = true) -> CTFont? {
        let made = made(face, size: size, weight: nil, variations: [:], features: [], cached: cached)
        return made.isOwn ? made.font : nil
    }

    private func made(_ face: FontFace, size: CGFloat, weight: Double?, variations: [String: Double],
                      features: [FeatureSetting], cached: Bool) -> MadeFont {
        let weight = face.weightAxis.flatMap { axis in weight.map { min(max($0, axis.minimum), axis.maximum) } }
        let variations = face.axes.isEmpty ? [] : variations.sorted { $0.key < $1.key }
        let features = features.sorted { $0.key < $1.key }
        let (generation, changes) = state.withLock { state in
            state.drawn.insert(face.path)
            if !state.copies.isEmpty { state.copies[face.path]?.isDrawn = true }
            if state.office[face.path] != nil { state.drawnFromOffice.insert(face.path) }
            if state.descriptors[face.path] != nil { state.use(face.path) }
            return (state.generations[face.path] ?? 0, state.changes[face.path] ?? 0)
        }
        var key = "\(face.id)|\(generation)|\(Int((size * 2).rounded()))"
        if let weight { key += "|w\(Int(weight.rounded()))" }
        for (tag, value) in variations { key += "|\(tag)=\(value)" }
        for feature in features { key += "|\(feature.key)" }
        if let made = fonts[key] { return made }

        let read = fileDescriptors(at: face.path, cache: cached), list = read.list
        let fromFile = FontFiles.descriptor(for: face, in: list)
        var descriptor = fromFile ?? FontFiles.installedDescriptor(named: face.postScriptName)
        // Its name before the variation is set again, which makes CoreText rename a variable font's named style, like ".SFNS-Thin" to ".SFNS-Regular_Thin".
        let file = read.copy != nil ? nil : FontFiles.postScriptName(of: descriptor) == face.postScriptName
            ? FontFiles.fileURL(of: descriptor)
            : FontFiles.ownFile(of: fromFile, for: face, in: list)
        if face.weightAxis != nil || !face.axes.isEmpty {
            descriptor = Self.descriptor(descriptor, weight: weight, variations: variations)
        }
        for feature in features {
            switch feature.feature {
            case .type(let type):
                descriptor = CTFontDescriptorCreateCopyWithFeature(descriptor, NSNumber(value: type), NSNumber(value: feature.selector))
            case .tag(let tag):
                let settings = CTFontDescriptorCopyAttribute(descriptor, kCTFontFeatureSettingsAttribute) as? [[String: Any]] ?? []
                let setting: [String: Any] = [kCTFontOpenTypeFeatureTag as String: tag, kCTFontOpenTypeFeatureValue as String: feature.selector]
                descriptor = CTFontDescriptorCreateCopyWithAttributes(descriptor, [kCTFontFeatureSettingsAttribute: settings + [setting]] as CFDictionary)
            }
        }
        // A millionth of a point larger for each time the file changed: CoreText calls fonts of the same file, name and size equal whatever the file holds now, and text reuses an equal font it already has, so it kept drawing the old letters.
        let font = CTFontCreateWithFontDescriptor(descriptor, size + CGFloat(changes) / 1_000_000, nil)
        // A font from a copy has no file to compare. One macOS puts in its place has.
        let isOwn = read.copy == nil ? FontFiles.isOwn(font, for: face, file: file)
            : CTFontCopyAttribute(font, kCTFontURLAttribute) == nil && (face.id.index < list.count || CTFontCopyPostScriptName(font) as String == face.postScriptName)
        let made = MadeFont(font: font, isOwn: isOwn)
        if cached, !list.isEmpty || hasDescriptors(for: face.path) {
            state.withLock { if ($0.generations[face.path] ?? 0) == generation { fonts.keep(made, key: key, path: face.path) } }
        }
        return made
    }

    public func generation(of path: String) -> Int {
        recovery.access(self, keyPath: \.failedPaths)
        return state.withLock { $0.generations[path] ?? 0 }
    }

    private static func descriptor(_ descriptor: CTFontDescriptor, weight: Double?,
                                   variations: [(key: String, value: Double)]) -> CTFontDescriptor {
        var values = CTFontDescriptorCopyAttribute(descriptor, kCTFontVariationAttribute) as? [NSNumber: NSNumber] ?? [:]
        if let weight { values[NSNumber(value: AxisTag.weight)] = NSNumber(value: weight) }
        for (tag, value) in variations { values[NSNumber(value: AxisTag.identifier(tag))] = NSNumber(value: value) }
        let axes = CTFontDescriptorCopyAttribute(descriptor, kCTFontVariationAxesAttribute) as? [[String: Any]] ?? []
        let defaults = axes.reduce(into: [NSNumber: NSNumber]()) { defaults, axis in
            guard let identifier = axis[kCTFontVariationAxisIdentifierKey as String] as? NSNumber,
                  let value = axis[kCTFontVariationAxisDefaultValueKey as String] as? NSNumber else { return }
            defaults[identifier] = value
        }
        // Optical size "none", or CoreText matches it to the point size and drops a setting of the default. Set every axis at once, after a step to the defaults, as CoreText reads a setting that leaves a descriptor where it is, like a weight set again, as the named style itself, which "none" then draws at the default optical size.
        let atDefaults = CTFontDescriptorCreateCopyWithAttributes(descriptor, [kCTFontVariationAttribute: defaults] as CFDictionary)
        return CTFontDescriptorCreateCopyWithAttributes(
            atDefaults, [kCTFontOpticalSizeAttribute: "none", kCTFontVariationAttribute: values] as CFDictionary)
    }

    public func axes(of face: FontFace) -> [AxisRange] {
        guard !face.axes.isEmpty else { return [] }
        let (key, cached): (String, [AxisRange]?) = state.withLock { state in
            let key = "\(face.id)|\(state.generations[face.path] ?? 0)"
            return (key, state.axes[key])
        }
        if let cached { return cached }
        let entries = CTFontCopyVariationAxes(font(face, size: 12)) as? [[String: Any]] ?? []
        if entries.isEmpty, !hasDescriptors(for: face.path) { return [] }
        let axes = entries.compactMap { entry -> AxisRange? in
            guard let identifier = (entry[kCTFontVariationAxisIdentifierKey as String] as? NSNumber)?.uint32Value,
                  let minimum = entry[kCTFontVariationAxisMinimumValueKey as String] as? Double,
                  let maximum = entry[kCTFontVariationAxisMaximumValueKey as String] as? Double,
                  let defaultValue = entry[kCTFontVariationAxisDefaultValueKey as String] as? Double,
                  minimum < maximum
            else { return nil }
            let tag = AxisTag.string(identifier)
            return AxisRange(tag: tag, name: AxisTag.name(of: tag, given: entry[kCTFontVariationAxisNameKey as String] as? String ?? ""),
                             minimum: minimum, maximum: maximum, defaultValue: defaultValue,
                             isHidden: entry[kCTFontVariationAxisHiddenKey as String] as? Bool == true)
        }
        state.withLock { state in
            if state.axes.count >= 512 { state.axes.removeAll(keepingCapacity: true) }
            state.axes[key] = axes
        }
        return axes
    }

    public static func variation(of font: CTFont) -> [String: Double] {
        (CTFontCopyVariation(font) as? [NSNumber: NSNumber] ?? [:]).reduce(into: [:]) {
            $0[AxisTag.string($1.key.uint32Value)] = $1.value.doubleValue
        }
    }

    private static let prefetchLimit = 256

    public func prefetch(_ faces: [FontFace]) {
        let lanes: Int = state.withLock { state in
            var paths: [String] = []
            for face in faces where state.descriptors[face.path] == nil && !state.failed.contains(face.path) && state.pending.insert(face.path).inserted {
                paths.append(face.path)
            }
            state.queue += paths.reversed()
            if state.queue.count > Self.prefetchLimit {
                let drop = state.queue.count - Self.prefetchLimit
                for stale in state.queue.prefix(drop) { state.pending.remove(stale) }
                state.queue.removeFirst(drop)
            }
            let added = min(Self.prefetchLanes - state.lanes, state.queue.count)
            state.lanes += max(added, 0)
            return max(added, 0)
        }
        for _ in 0..<lanes {
            DispatchQueue.global(qos: .utility).async { [self] in readQueue() }
        }
    }

    private func readQueue() {
        while let path = state.withLock({ state -> String? in
            guard let path = state.queue.popLast() else {
                state.lanes -= 1
                return nil
            }
            return path
        }) {
            guard state.withLock({ $0.pending.contains(path) }) else { continue }
            _ = fileDescriptors(at: path, ahead: true)
        }
    }

    private static func readAhead(_ path: String) -> Bool {
        let fd = open(path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_size > 0 else { return true }
        let count = min(info.st_size, Self.mostReadAhead)
        var advice = radvisory(ra_offset: 0, ra_count: Int32(count))
        _ = fcntl(fd, F_RDADVISE, &advice)
        #if CICERO_MEASURE
        Measurements.record("readAhead.mb", ms: Double(count) / 1_048_576, detail: path)
        #endif
        return true
    }

    private static let mostReadAhead: Int64 = 32 << 20

    func descriptors(at path: String) -> [CTFontDescriptor] {
        fileDescriptors(at: path, cache: false).list
    }

    public var failedPaths: Set<String> { state.withLock { $0.failed } }

    private let previewSearch = SyncSearch<Set<String>>()

    public func returnedFiles(in root: String) async -> Set<String> {
        let paths = failedPaths
        guard !paths.isEmpty else { return [] }
        return await previewSearch.read(root) {
            let prefix = root == "/" ? root : root + "/"
            let candidates = paths.filter { $0.hasPrefix(prefix) && !$0.contains("/../") }
            let deadline = ContinuousClock.now + .seconds(4)
            guard !candidates.isEmpty, FolderAvailability.of(root) == nil else { return [] }
            return Self.probe(candidates, until: deadline, status: Reachability.fileStatus)
        } ?? []
    }

    static func probe(_ paths: some Sequence<String>, until deadline: ContinuousClock.Instant,
                      status: (String) -> Reachability.FileStatus) -> Set<String> {
        var recovered = Set<String>()
        for path in paths {
            guard ContinuousClock.now < deadline else { break }
            switch status(path) {
            case .readable: recovered.insert(path)
            case .missing: continue
            case .unavailable: return recovered
            }
        }
        return recovered
    }

    public func hasDescriptors(for path: String) -> Bool {
        state.withLock { $0.isRead(path) }
    }

    var arrivals: Int { 0 }

    func waitsAndTells(for path: String) -> Bool {
        guard wouldWait(for: path) else { return false }
        recovery.access(self, keyPath: \.arrivals)
        return state.withLock { state in
            guard !state.isRead(path) else { return false }
            state.awaited.insert(path)
            return true
        }
    }

    private func arrived() {
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(50))
            state.withLock { $0.arriving = false }
            recovery.withMutation(of: self, keyPath: \.arrivals) {}
        }
    }

    public func wouldWait(for path: String) -> Bool {
        if MappedFonts.volume(of: path) != nil {
            recovery.access(self, keyPath: \.failedPaths)
            let (isRead, source) = state.withLock { ($0.isRead(path), $0.office[path] ?? path) }
            if isRead { return false }
            if MappedFonts.volume(of: source) != nil { return true }
        }
        let (ready, failed, source) = state.withLock { ($0.descriptors[path] != nil, $0.failed.contains(path), $0.office[path] ?? path) }
        if ready { return false }
        return failed || FontFiles.needsValidation(source) || !Reachability.isOnLocalDisk(source) || Reachability.isOnlineOnly(source)
    }

    public func read(_ path: String) async {
        guard state.withLock({ $0.descriptors[path] == nil && !$0.failed.contains(path) }) else { return }
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async { [self] in
                _ = fileDescriptors(at: path, ahead: true)
                continuation.resume()
            }
        }
    }

    public func read(_ paths: [String]) async {
        var iterator = paths.makeIterator()
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<4 {
                guard !Task.isCancelled, let path = iterator.next() else { break }
                group.addTask { await self.read(path) }
            }
            for await _ in group {
                guard !Task.isCancelled, let path = iterator.next() else { continue }
                group.addTask { await self.read(path) }
            }
        }
    }

    public func paths(under prefixes: Set<String>, including known: some Sequence<String>) -> Set<String> {
        let snapshot = state.withLock { $0 }
        var paths = Set(known)
        paths.formUnion(snapshot.descriptors.keys)
        paths.formUnion(snapshot.drawn)
        paths.formUnion(snapshot.loading.keys)
        paths.formUnion(snapshot.pending)
        paths.formUnion(snapshot.failed)
        paths.formUnion(snapshot.generations.keys)
        return paths.filter { path in prefixes.contains { path.hasPrefix($0) } }
    }

    public func releaseForTrash(_ paths: Set<String>) {
        guard !paths.isEmpty else { return }
        invalidate(paths: paths, redraw: false)
        fonts.forget(paths)
    }

    public func invalidate(paths: Set<String>, redraw: Bool? = nil) {
        guard !paths.isEmpty else { return }
        if redraw == true { FontFiles.volumeReturned(paths) }
        let (copied, retry) = state.withLock { (paths.intersection($0.copies.keys), Self.invalidate(paths, in: &$0, redraw: redraw)) }
        if !copied.isEmpty { fonts.forget(copied) }
        if redraw ?? retry { notifyRecovery() }
    }

    private static func invalidate(_ paths: Set<String>, in state: inout State, redraw: Bool?) -> Bool {
        let failed = state.failed.intersection(paths)
        state.failed.subtract(failed)
        state.drawn.formUnion(redraw == nil ? failed : paths)
        let knownCount = state.descriptors.count + state.pending.count + state.drawn.count + state.loading.count
        if paths.count <= knownCount {
            for path in paths {
                state.forget(path)
                state.pending.remove(path)
                if state.loading[path] != nil || state.drawn.contains(path) { state.changed(path) }
            }
        } else {
            for path in Array(state.descriptors.keys) where paths.contains(path) { state.forget(path) }
            state.pending.subtract(paths)
            for path in state.loading.keys where paths.contains(path) { state.generations[path, default: 0] += 1 }
            for path in Array(state.drawn) where paths.contains(path) { state.changed(path) }
        }
        for path in paths.intersection(state.copies.keys) { state.copies[path] = nil }
        if !state.queue.isEmpty { state.queue.removeAll(where: paths.contains) }
        if !state.axes.isEmpty {
            state.axes = state.axes.filter { key, _ in
                let path = key.firstIndex(of: "#").map { String(key[..<$0]) } ?? key
                return !paths.contains(path)
            }
        }
        return !failed.isEmpty
    }

    private func readFile(_ path: String) -> FileDescriptors {
        if !Thread.isMainThread, MappedFonts.volume(of: path) != nil {
            for _ in 0..<5 {
                do throws(FontCopy.Failure) {
                    let copy = try FontCopy.make(of: path), list = copy.descriptors
                    if !list.isEmpty { return FileDescriptors(list, copy: copy) }
                } catch {
                    if case .changed = error { continue }
                    if case .full(let bytes) = error, makeRoom(for: bytes) { continue }
                }
                break
            }
        }
        return FileDescriptors(FontFiles.descriptors(at: path))
    }

    // Only the references kept here: a font still drawn somewhere keeps its copy, which is found again without reading.
    private func makeRoom(for bytes: Int) -> Bool {
        let old = ContinuousClock.now - .seconds(3)
        var candidates = state.withLock { $0.copies.filter { $0.value.used < old } }.sorted { $0.value.used < $1.value.used }.map(\.key)[...]
        var freed = 0, asks = false
        while freed < bytes, !candidates.isEmpty {
            let batch = candidates.prefix(16)
            candidates = candidates.dropFirst(16)
            let counts = state.withLock { state in batch.map { path in (state.copies[path]?.copy?.count ?? 0, state.forget(path)).0 } }
            fonts.forget(Set(batch))
            // A view that waited for one of them, or remembers it as read, has to ask again.
            state.withLock { state in
                for (path, count) in zip(batch, counts) {
                    state.copies[path]?.used = .now
                    guard state.copies[path]?.copy == nil else { continue }
                    freed += count
                    if state.copies.removeValue(forKey: path)?.isDrawn == false { asks = true }
                    state.generations[path, default: 0] += 1
                }
            }
        }
        if asks { notifyRecovery() }
        return freed >= bytes
    }

    private func fileDescriptors(at path: String, ahead: Bool = false, cache: Bool = true) -> FileDescriptors {
        let (cached, generation, source, copy) = state.withLock { state -> (FileDescriptors?, Int, String, FontCopy?) in
            if let cached = state.descriptors[path] { return (cached, 0, path, nil) }
            if state.failed.contains(path) { return (FileDescriptors([]), 0, path, nil) }
            state.loading[path, default: 0] += 1
            return (nil, state.generations[path] ?? 0, state.office[path] ?? path, state.copies[path]?.copy)
        }
        if let cached { return cached }
        #if CICERO_MEASURE
        let measuring = Thread.isMainThread ? Measurements.begin("mainThreadFileRead") : nil
        defer { measuring?.end(detail: path) }
        #endif
        if copy == nil { didRead?(source) }
        func load() -> (FileDescriptors, deferred: Bool, keeps: Bool) {
            let opened = copy != nil || !ahead || Self.readAhead(source)
            let descriptors = copy.map { FileDescriptors($0.descriptors, copy: $0) }
                ?? (!opened ? FileDescriptors([]) : cache ? readFile(source) : FileDescriptors(FontFiles.descriptors(at: source)))
            // A file a cloud service took off the Mac reads as empty, which kept would stay after the file comes back.
            let deferred = descriptors.list.isEmpty && Thread.isMainThread && FontFiles.needsValidation(source)
            return (descriptors, deferred, !deferred && opened && (!descriptors.list.isEmpty || Reachability.canReadFile(source)))
        }
        let (descriptors, deferred, keeps) = copy != nil || !cache || Thread.isMainThread ? load() : MappedFonts.readWhenStaying(source, load)
        let tells = state.withLock { state -> Bool in
            if let count = state.loading[path] {
                if count <= 1 { state.loading[path] = nil } else { state.loading[path] = count - 1 }
            }
            guard !deferred, state.generations[path] ?? 0 == generation else { return false }
            if keeps {
                state.failed.remove(path)
                guard cache else { return false }
                state.keep(descriptors, for: path)
            } else if state.descriptors[path] == nil {
                state.failed.insert(path)
            }
            state.pending.remove(path)
            guard state.awaited.remove(path) != nil, keeps, !state.arriving else { return false }
            state.arriving = true
            return true
        }
        if tells { arrived() }
        return descriptors
    }
}

enum AxisTag {
    static let weight: UInt32 = 0x7767_6874

    static func string(_ identifier: UInt32) -> String {
        String(bytes: [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: identifier >> $0) }, encoding: .isoLatin1) ?? ""
    }

    static func identifier(_ tag: String) -> UInt32 {
        tag.unicodeScalars.prefix(4).reduce(0) { $0 << 8 | ($1.value & 0xFF) }
    }

    static let registeredNames = ["wght": "Weight", "wdth": "Width", "opsz": "Optical Size", "ital": "Italic",
                                  "slnt": "Slant", "GRAD": "Grade"]

    static func localizedName(of tag: String, name: String) -> String {
        switch tag {
        case "wght": String(localized: "Weight")
        case "wdth": String(localized: "Width")
        case "opsz": String(localized: "Optical Size")
        case "ital": String(localized: "Italic")
        case "slnt": String(localized: "Slant")
        case "GRAD": String(localized: "Grade")
        default: name
        }
    }

    static func name(of tag: String, given: String) -> String {
        // macOS names the registered axes in the Mac's language, like Breite in German, and a library read before the language changed would keep that name.
        if tag.first?.isLowercase == true, let name = registeredNames[tag] { return name }
        let given = given.trimmingCharacters(in: .whitespaces)
        return given.isEmpty || given == tag ? registeredNames[tag] ?? tag : given
    }
}

fileprivate struct FileDescriptors: @unchecked Sendable {
    let list: [CTFontDescriptor]
    let copy: FontCopy?

    init(_ list: [CTFontDescriptor], copy: FontCopy? = nil) {
        self.list = list
        self.copy = copy
    }
}

private struct KeptCopy: Sendable {
    private(set) weak var copy: FontCopy?
    var used = ContinuousClock.now
    var isDrawn = false

    init(_ copy: FontCopy) { self.copy = copy }
}

private final class MadeFont {
    let font: CTFont
    let isOwn: Bool

    init(font: CTFont, isOwn: Bool) {
        self.font = font
        self.isOwn = isOwn
    }
}

private final class FontCache: @unchecked Sendable {
    private let cache = NSCache<NSString, MadeFont>()

    init(limit: Int) {
        cache.countLimit = limit
    }

    private let lock = NSLock()
    private let paths = NSMapTable<NSString, NSString>.weakToStrongObjects()

    subscript(key: String) -> MadeFont? { cache.object(forKey: key as NSString) }

    func keep(_ font: MadeFont, key: String, path: String) {
        let name = key as NSString
        lock.withLock {
            paths.setObject(path as NSString, forKey: name)
            cache.setObject(font, forKey: name)
        }
    }

    func forget(_ removed: Set<String>) {
        lock.withLock {
            for case let key as NSString in paths.keyEnumerator().allObjects {
                if let path = paths.object(forKey: key), removed.contains(path as String) {
                    cache.removeObject(forKey: key)
                }
            }
        }
    }
}
