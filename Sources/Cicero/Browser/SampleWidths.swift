import CiceroCore
import CoreText
import Foundation
import Synchronization

@Observable
final class SampleWidths {
    static let shared = SampleWidths()

    private(set) var listRatio: CGFloat?

    @ObservationIgnored private var lists: [List] = []
    @ObservationIgnored private var saved: [String: CGFloat]?
    @ObservationIgnored private var saving: Task<Void, Never>?
    @ObservationIgnored private var clears = 0
    #if CICERO_MEASURE
    @ObservationIgnored private(set) var measuredLog: [(new: Int, all: Int)] = []
    static var savedURL: URL { Saved.url }
    #endif
    private static let savedKey = "grid.sampleWidthRatio"
    private static let savedTextKey = "grid.sampleWidthText"
    nonisolated private static let ratios = Mutex(Ratios())

    nonisolated private struct Ratios {
        static let texts = 4
        static let entries = 4000
        var byText: [String: [String: CGFloat]] = [:]
        var recent: [String] = []

        func value(_ key: String, text: String) -> CGFloat? { byText[text]?[key] }

        mutating func add(_ ratios: [String: CGFloat], text: String) {
            recent.removeAll { $0 == text }
            recent.append(text)
            if (byText[text]?.count ?? 0) + ratios.count > Self.entries { byText[text] = [:] }
            byText[text, default: [:]].merge(ratios) { first, _ in first }
            while recent.count > Self.texts { byText[recent.removeFirst()] = nil }
        }
    }

    private struct List {
        var inputs: Int?
        var text: String
        var ratio: CGFloat
    }

    private init() {
        let defaults = UserDefaults.standard
        listRatio = (defaults.object(forKey: Self.savedKey) as? Double).map { CGFloat($0) }
        if let listRatio, let text = defaults.string(forKey: Self.savedTextKey) {
            lists = [List(text: text, ratio: listRatio)]
        }
    }

    nonisolated struct Sample: Sendable {
        var face: FontFace
        var family: String
        var text: String
        var weight: Double
        var variations: [String: Double]
        var features: [FeatureSetting]

        var filledText: String { PreviewVariable.filled(text, family: family, face: face) }

        func key(text: String) -> String {
            var key = "\(face.id)|\(FontLoader.shared.generation(of: face.path))|"
            if face.weightAxis != nil { key += "w\(weight)" }
            for (tag, value) in variations.sorted(by: { $0.key < $1.key }) { key += "|\(tag)=\(value)" }
            for feature in features.sorted(by: { $0.key < $1.key }) { key += "|\(feature.key)" }
            return key + "|" + text
        }

        func savedKey(_ file: stat) -> String {
            var key = "\(face.id.path)|\(face.id.index)|\(file.st_mtimespec.tv_sec).\(file.st_mtimespec.tv_nsec)|\(file.st_size)|"
            if face.weightAxis != nil { key += "w\(weight)" }
            for (tag, value) in variations.sorted(by: { $0.key < $1.key }) { key += "|\(tag)=\(value)" }
            for feature in features.sorted(by: { $0.key < $1.key }) { key += "|\(feature.key)" }
            return key + "|" + filledText
        }
    }

    func ratio(for inputs: Int) -> CGFloat? {
        lists.last { $0.inputs == inputs }?.ratio
    }

    func ratio(forText text: String) -> CGFloat? {
        lists.last { $0.text == text }?.ratio
    }

    private func remember(_ ratio: CGFloat, inputs: Int, text: String) {
        lists.removeAll { $0.inputs == inputs || $0.text == text }
        lists.append(List(inputs: inputs, text: text, ratio: ratio))
        if lists.count > 8 { lists.removeFirst() }
    }

    nonisolated static let mostMeasured = 2000

    nonisolated static func measured(of families: [Family]) -> [Family] {
        guard families.count > mostMeasured else { return families }
        let below = UInt64(mostMeasured) << 32 / UInt64(families.count)
        return families.filter { family in
            var hash: UInt64 = 0xcbf2_9ce4_8422_2325
            for byte in family.id.utf8 { hash = (hash ^ UInt64(byte)) &* 0x100_0000_01b3 }
            return hash >> 32 < below
        }
    }

    func measure(_ inputs: Int, text: String, samples: [Sample], scriptSamples: ScriptSamples) async -> CGFloat? {
        if let ratio = ratio(for: inputs) { return ratio }
        let clearsBefore = clears
        if saved == nil {
            let read = await Saved.read() ?? [:]
            if clears == clearsBefore { saved = read }
        }
        let known = saved ?? [:]
        guard let measured = await Self.listRatio(samples, known: known, scriptSamples: scriptSamples), !Task.isCancelled,
              clears == clearsBefore else { return ratio(forText: text) ?? listRatio }
        #if CICERO_MEASURE
        Measurements.record("sampleWidths", ms: 0, detail: "\(measured.new) measured, \(measured.used.count) saved")
        measuredLog.append((measured.new, measured.used.count))
        #endif
        if measured.new > 0 || measured.used.count != known.count {
            let defaultSuffix = "|\(PreviewSettings.tileSample)"
            var kept = known.filter { $0.key.hasSuffix(defaultSuffix) }
            kept.merge(measured.used) { _, new in new }
            if kept != saved {
                saved = kept
                save(kept)
            }
        }
        guard let ratio = measured.ratio else { return ratio(forText: text) ?? listRatio }
        remember(ratio, inputs: inputs, text: text)
        if listRatio != ratio { listRatio = ratio }
        let defaults = UserDefaults.standard
        if defaults.object(forKey: Self.savedKey) as? Double != Double(ratio) { defaults.set(Double(ratio), forKey: Self.savedKey) }
        if defaults.string(forKey: Self.savedTextKey) != text { defaults.set(text, forKey: Self.savedTextKey) }
        return ratio
    }

    func clearSaved() {
        clears += 1
        saved = [:]
        for index in lists.indices { lists[index].inputs = nil }
        save([:])
    }

    private func save(_ ratios: [String: CGFloat]) {
        saving?.cancel()
        saving = Task.detached(priority: .utility) {
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            Saved.write(ratios)
        }
    }

    nonisolated private enum Saved {
        static let url = Locations.standard.caches.appendingPathComponent("sample-widths.cache", isDirectory: false)
        static var version: String {
            let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
            // For this build of Cicero on this version of macOS only: a new one may put other text in a font's own script, or CoreText measure it differently.
            return "2|\(build)|\(ProcessInfo.processInfo.operatingSystemVersionString)"
        }

        @concurrent
        static func read() async -> [String: CGFloat]? {
            guard let data = try? Data(contentsOf: url, options: .mappedIfSafe),
                  let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                  plist["version"] as? String == version, let ratios = plist["ratios"] as? [String: Double]
            else { return nil }
            return ratios.mapValues { CGFloat($0) }
        }

        static func write(_ ratios: [String: CGFloat]) {
            let plist: [String: Any] = ["version": version, "ratios": ratios.mapValues { Double($0) }]
            guard let data = try? PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0) else { return }
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: url, options: .atomic)
        }
    }

    nonisolated static func ratio(of sample: Sample, text: String, in font: CTFont) -> CGFloat {
        let key = sample.key(text: text)
        if let ratio = ratios.withLock({ $0.value(key, text: sample.text) }) { return ratio }
        let ratio = width(of: text, in: font) / CTFontGetSize(font)
        ratios.withLock { $0.add([key: ratio], text: sample.text) }
        return ratio
    }

    nonisolated static func width(of text: String, in font: CTFont) -> CGFloat {
        let shown = NSMutableAttributedString(string: text, attributes: [.font: font])
        shown.showMissingAsNotdef(in: font)
        let line = CTLineCreateWithAttributedString(shown)
        let advance = CTLineGetTypographicBounds(line, nil, nil, nil)
        let ink = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
        guard !ink.isEmpty else { return advance }
        return max(advance, ink.maxX) - min(0, ink.minX)
    }

    nonisolated struct Measured: Sendable {
        var ratio: CGFloat?
        var used: [String: CGFloat]
        var new: Int
    }

    @concurrent
    nonisolated private static func listRatio(_ samples: [Sample], known: [String: CGFloat], scriptSamples: ScriptSamples) async -> Measured? {
        let lanes = ProcessInfo.processInfo.activeProcessorCount
        let share = max(1, (samples.count + lanes - 1) / lanes)
        let measured = await withTaskGroup(of: Lane?.self) { group -> Measured? in
            for start in stride(from: 0, to: samples.count, by: share) {
                let part = samples[start..<min(start + share, samples.count)]
                group.addTask { widths(of: part, known: known, scriptSamples: scriptSamples) }
            }
            var all: [CGFloat] = []
            all.reserveCapacity(samples.count)
            var used: [String: CGFloat] = [:]
            used.reserveCapacity(samples.count)
            var new = 0
            for await lane in group {
                guard let lane else { return nil }
                all += lane.widths
                used.merge(lane.used) { first, _ in first }
                new += lane.new
            }
            return Measured(ratio: widest(all), used: used, new: new)
        }
        return measured
    }

    nonisolated private struct Lane: Sendable {
        var widths: [CGFloat] = []
        var used: [String: CGFloat] = [:]
        var new = 0
    }

    nonisolated private static func widths(of samples: ArraySlice<Sample>, known: [String: CGFloat], scriptSamples: ScriptSamples) -> Lane? {
        var lane = Lane()
        lane.widths.reserveCapacity(samples.count)
        var measured: [String: [String: CGFloat]] = [:]
        defer {
            if !measured.isEmpty { ratios.withLock { ratios in for (text, found) in measured { ratios.add(found, text: text) } } }
        }
        for (index, sample) in samples.enumerated() {
            if index % 8 == 0, Task.isCancelled { return nil }
            let path = sample.face.path
            // Not a file on a server, which asking anything could hold up, unless it was read already.
            var file = stat()
            let local = Reachability.isOnLocalDisk(path)
            if local {
                guard lstat(path, &file) == 0 else { continue }
            } else if !FontLoader.shared.hasDescriptors(for: path) {
                continue
            }
            let savedKey = local ? sample.savedKey(file) : nil
            if let savedKey, let ratio = known[savedKey] {
                lane.widths.append(ratio)
                lane.used[savedKey] = ratio
                continue
            }
            // Nor one a cloud service keeps online only, which reads as empty and would leave a wrong width.
            if local, Reachability.isOnlineOnly(path), !FontLoader.shared.hasDescriptors(for: path) { continue }
            let font = FontLoader.shared.font(sample.face, size: 100, weight: sample.weight, variations: sample.variations,
                                              features: sample.features, cached: false)
            let text = scriptSamples.text(sample.filledText, for: sample.face, cached: false, font: font)
            let key = sample.key(text: text)
            let ratio: CGFloat
            if let known = measured[sample.text]?[key] ?? ratios.withLock({ $0.value(key, text: sample.text) }) {
                ratio = known
            } else {
                ratio = width(of: text, in: font) / CTFontGetSize(font)
                measured[sample.text, default: [:]][key] = ratio
            }
            lane.widths.append(ratio)
            if let savedKey { lane.used[savedKey] = ratio }
            lane.new += 1
        }
        return lane
    }

    nonisolated static func widest(_ ratios: [CGFloat]) -> CGFloat? {
        guard !ratios.isEmpty else { return nil }
        let sorted = ratios.sorted()
        return sorted[Int((Double(sorted.count) * 0.95).rounded(.up)) - 1]
    }
}
