import CoreText
import Foundation

public struct FeatureSample: Hashable, Sendable {
    public let text: String
    public let off: [FeatureSetting]
    public let on: [FeatureSetting]
}

public enum FeatureSamples {
    public struct Shown: Sendable {
        public let control: FontFeatureGroup.Control
        public let choice: FontFeatureGroup.Choice

        public init(control: FontFeatureGroup.Control, choice: FontFeatureGroup.Choice) {
            self.control = control
            self.choice = choice
        }
    }

    public static func key(_ control: FontFeatureGroup.Control, _ choice: FontFeatureGroup.Choice) -> String {
        "\(control.id) \(choice.id)"
    }

    public static func find(_ shown: [Shown], face: FontFace) -> [String: FeatureSample]? {
        let generation = FontLoader.shared.generation(of: face.path)
        guard let base = FontLoader.shared.ownFont(face, size: 12) else { return nil }
        let name = CTFontCopyPostScriptName(base) as String
        var fonts: [[FeatureSetting]: CTFont?] = [[]: base]
        func font(_ features: [FeatureSetting]) -> CTFont? {
            if let font = fonts[features] { return font }
            let made = FontLoader.shared.font(face, size: 12, features: features, cached: false)
            let font = CTFontCopyPostScriptName(made) as String == name ? made : nil
            fonts[features] = font
            return font
        }
        var drawings: [String: Drawing?] = [:]
        func drawing(_ text: String, _ features: [FeatureSetting]) -> Drawing? {
            let key = "\(text) \(features.map(\.key))"
            if let drawn = drawings[key] { return drawn }
            let drawn = font(features).flatMap { Self.drawing(text, in: $0) }
            drawings[key] = drawn
            return drawn
        }
        var samples: [String: FeatureSample] = [:]
        for (control, choice) in shown.map({ ($0.control, $0.choice) }) {
            guard !Task.isCancelled else { return nil }
            let on = control.choosing(choice, in: [])
            let offs = ([control.choices[0]] + control.choices.dropFirst().filter { $0.id != choice.id }).map { control.choosing($0, in: []) }
            let texts = candidates(named: control.isSwitch ? control.name : choice.name, tag: choice.tag)
            guard font(on) != nil else { return nil }
            search: for off in offs where off != on {
                for text in texts {
                    guard let before = drawing(text, off), let after = drawing(text, on), before != after else { continue }
                    samples[key(control, choice)] = FeatureSample(text: text, off: off, on: on)
                    break search
                }
            }
        }
        return FontLoader.shared.generation(of: face.path) == generation ? samples : nil
    }

    private static let ordered = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.,:;!?¡¿'\"()[]{}-/@&%#*".map(String.init)
    private static let sequences = ["fi", "fl", "ff", "ffi", "ffl", "ft", "fj", "st", "ct", "Th", "1/2", "1st", "2nd", "1o", "1a", "No", "(H)", "H-H"]
    private static let preferred = ["frac": ["1/2"], "afrc": ["1/2"]]
    private static let numbering: Set<String> = ["set", "variant", "variants", "alternate", "alternates", "style", "form", "forms"]

    static func candidates(named name: String, tag: String?) -> [String] {
        let words = name.split(separator: " ").map(String.init)
        let named = zip([""] + words, words).compactMap { before, word in
            word.count == 1 && !(word.allSatisfy(\.isNumber) && numbering.contains(before.lowercased())) ? word : nil
        }
        var seen = Set<String>()
        return ((tag.flatMap { preferred[$0] } ?? []) + named + ordered + sequences).filter { seen.insert($0).inserted }
    }

    private struct Drawing: Equatable {
        var glyphs: [CGGlyph] = []
        var heights: [Int] = []
    }

    private static func drawing(_ text: String, in font: CTFont) -> Drawing? {
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [kCTFontAttributeName as NSAttributedString.Key: font]) as CFAttributedString)
        let name = CTFontCopyPostScriptName(font) as String
        var drawing = Drawing()
        for run in CTLineGetGlyphRuns(line) as? [CTRun] ?? [] {
            let attributes = CTRunGetAttributes(run) as NSDictionary
            guard let used = attributes[kCTFontAttributeName] as! CTFont?, CTFontCopyPostScriptName(used) as String == name else { return nil }
            let count = CTRunGetGlyphCount(run)
            var glyphs = [CGGlyph](repeating: 0, count: count), positions = [CGPoint](repeating: .zero, count: count)
            CTRunGetGlyphs(run, CFRange(location: 0, length: count), &glyphs)
            CTRunGetPositions(run, CFRange(location: 0, length: count), &positions)
            guard !glyphs.contains(0) else { return nil }
            drawing.glyphs += glyphs
            drawing.heights += positions.map { Int(($0.y * 10).rounded()) }
        }
        return drawing.glyphs.isEmpty ? nil : drawing
    }
}
