import CoreText
import Foundation

public struct FeatureDetails: Sendable {
    public struct Pair: Identifiable, Hashable, Sendable {
        public let id: Int
        public let glyphs: [CGGlyph]
        public let results: [[CGGlyph]]
        public let text: String?
        public let glyphNames: String
        public let resultNames: String
        public var isRightToLeft: Bool { text?.unicodeScalars.contains { (0x590...0x8FF).contains($0.value) || (0xFB1D...0xFEFC).contains($0.value) } == true }

        public func matches(_ filter: String) -> Bool {
            if let text {
                if text.contains(filter) { return true }
                let code = filter.uppercased().replacingOccurrences(of: "U+", with: "")
                if code.count >= 4, let value = UInt32(code, radix: 16), text.unicodeScalars.contains(where: { $0.value == value }) { return true }
            }
            return filter.count > 1 && (glyphNames.localizedCaseInsensitiveContains(filter) || resultNames.localizedCaseInsensitiveContains(filter))
        }
    }

    public let off: FontFeatureGroup.Choice
    public let offFeatures: [FeatureSetting]
    public let onFeatures: [FeatureSetting]
    public let texts: [String]
    public let tables: [String]
    public let pairs: [Pair]
    public let code: String

    public static func read(_ control: FontFeatureGroup.Control, _ choice: FontFeatureGroup.Choice, face: FontFace) -> FeatureDetails? {
        guard let base = FontLoader.shared.ownFont(face, size: 12) else { return nil }
        var tables: [String] = [], code: [String] = [], pairs: [Pair] = []
        if let tag = choice.tag ?? control.choices[0].tag {
            let found = rules(of: tag, in: base)
            for (table, rules) in found where !rules.code.isEmpty {
                tables.append(table)
                code.append(rules.code)
            }
            pairs = named(found.flatMap(\.rules.pairs), in: base)
        }
        guard !Task.isCancelled else { return nil }
        let on = control.choosing(choice, in: [])
        let others = ([control.choices[0]] + control.choices.dropFirst().filter { $0.id != choice.id }).filter { $0.id != choice.id }
        func details(_ off: FontFeatureGroup.Choice, _ features: [FeatureSetting], _ texts: [String]) -> FeatureDetails {
            FeatureDetails(off: off, offFeatures: features, onFeatures: on, texts: texts, tables: tables, pairs: pairs, code: code.joined(separator: "\n\n"))
        }
        guard let first = others.first else { return nil }
        for other in others {
            let off = control.choosing(other, in: [])
            guard off != on else { continue }
            let texts = texts(for: choice.tag, pairs: pairs, face: face, off: off, on: on)
            if !texts.isEmpty { return details(other, off, texts) }
        }
        guard !Task.isCancelled else { return nil }
        let shown = FeatureSamples.Shown(control: control, choice: choice)
        if let sample = FeatureSamples.find([shown], face: face)?[FeatureSamples.key(control, choice)],
           let other = others.first(where: { control.choosing($0, in: []) == sample.off }) {
            return details(other, sample.off, [sample.text])
        }
        return Task.isCancelled ? nil : details(first, control.choosing(first, in: []), [])
    }

    public func excerpt(of text: String, face: FontFace) -> (text: String, changes: Bool?) {
        let words = text.split(whereSeparator: \.isWhitespace).map(String.init)
        let off = FontLoader.shared.font(face, size: 12, features: offFeatures, cached: false)
        let on = FontLoader.shared.font(face, size: 12, features: onFeatures, cached: false)
        func excerpt(from start: Int) -> String {
            var result = ""
            for word in words[start...] {
                guard result.isEmpty || result.count + word.count < Self.excerptLength else { break }
                result += (result.isEmpty ? "" : " ") + word.prefix(Self.excerptLength)
            }
            return result
        }
        guard !words.isEmpty else { return ("", false) }
        let opening = excerpt(from: 0)
        let changes = Self.changes(opening, from: off, to: on)
        if changes == true { return (opening, true) }
        for start in words.indices.prefix(200) where !Task.isCancelled && Self.changes(String(words[start].prefix(Self.excerptLength)), from: off, to: on) == true {
            return (excerpt(from: start), true)
        }
        return (opening, changes)
    }

    private static let excerptLength = 26
    private static let mostTexts = 6
    private static let mostPairs = 5000
    private static let mostGlyphs = 64
    private static let figures = ["0123456789"]
    private static let textsByTag = [
        "tnum": figures, "pnum": figures, "onum": figures, "lnum": figures, "numr": figures, "dnom": figures,
        "frac": ["1/2", "3/4", "5/8"], "afrc": ["1/2", "3/4", "5/8"], "sinf": ["H2O", "CO2"], "subs": ["H2O", "CO2"], "sups": ["x2", "m3"],
        "ordn": ["1a", "2o"],
    ]

    private static func changes(_ text: String, from off: CTFont, to on: CTFont) -> Bool? {
        let name = CTFontCopyPostScriptName(off) as String
        guard let before = FeatureSamples.drawing(text, in: off, named: name), let after = FeatureSamples.drawing(text, in: on, named: name) else { return nil }
        return before != after
    }

    private static func texts(for tag: String?, pairs: [Pair], face: FontFace, off: [FeatureSetting], on: [FeatureSetting]) -> [String] {
        if tag == "calt" { return [] }
        let off = FontLoader.shared.font(face, size: 12, features: off, cached: false)
        let on = FontLoader.shared.font(face, size: 12, features: on, cached: false)
        let known = (tag.flatMap { textsByTag[$0] } ?? []).filter { changes($0, from: off, to: on) == true }
        if !known.isEmpty { return known }
        let written = pairs.lazy.compactMap(\.text)
        func rank(_ text: String) -> Int { text.allSatisfy(\.isASCII) ? text.allSatisfy(\.isLetter) ? 0 : 1 : 2 }
        let ordered = (0...2).flatMap { order in written.filter { rank($0) == order } }
        var seen = Set<String>(), found: [String] = []
        for text in ordered.prefix(500) where seen.insert(text).inserted && changes(text, from: off, to: on) == true {
            guard !Task.isCancelled else { return [] }
            found.append(text)
            if found.count == mostTexts { break }
        }
        return found
    }

    private static func rules(of tag: String, in font: CTFont) -> [(table: String, rules: FeatureRules)] {
        let cgFont = CTFontCopyGraphicsFont(font, nil)
        func name(_ glyph: CGGlyph) -> String { cgFont.name(for: glyph) as String? ?? "glyph\(glyph)" }
        var characters: [CGGlyph: UInt32] = [:]
        if CTFontCopyTable(font, CTFontTableTag(kCTFontTableGSUB), []) != nil {
            let all = Set((0..<CTFontGetGlyphCount(font)).compactMap { CGGlyph(exactly: $0) })
            characters = LigatureGroup.characterGlyphs(of: font, needed: all)
        }
        func comment(_ glyph: CGGlyph) -> String? {
            guard let scalar = characters[glyph].flatMap(Unicode.Scalar.init), FeatureSamples.isUsable(scalar) else { return nil }
            let name = name(glyph)
            guard ["uni", "u1", "u2", "glyph", "gid", "cid", "afii"].contains(where: name.hasPrefix) else { return nil }
            return "\(scalar) (\(String(format: "U+%04X", scalar.value)))"
        }
        return [("GSUB", kCTFontTableGSUB), ("GPOS", kCTFontTableGPOS)].compactMap { table, tableTag in
            guard let data = CTFontCopyTable(font, CTFontTableTag(tableTag), []) as Data? else { return nil }
            return (table, FeatureRules.read(data, tag: tag, isPositioning: table == "GPOS", name: name, comment: comment))
        }
    }

    private static func named(_ pairs: [FeatureRules.Pair], in font: CTFont) -> [Pair] {
        // A hostile font can give one glyph 65,535 alternates.
        let pairs = pairs.prefix(mostPairs).map { pair in
            FeatureRules.Pair(glyphs: Array(pair.glyphs.prefix(mostGlyphs)), results: pair.results.prefix(mostGlyphs).map { Array($0.prefix(mostGlyphs)) })
        }
        let cgFont = CTFontCopyGraphicsFont(font, nil)
        func names(_ glyphs: [CGGlyph]) -> String {
            glyphs.map { cgFont.name(for: $0) as String? ?? "glyph\($0)" }.joined(separator: " ")
        }
        let characters = LigatureGroup.characterGlyphs(of: font, needed: Set(pairs.flatMap(\.glyphs)))
        return pairs.enumerated().map { index, pair in
            let scalars = pair.glyphs.compactMap { characters[$0].flatMap(Unicode.Scalar.init) }.filter(FeatureSamples.isUsable)
            var text = ""
            text.unicodeScalars.append(contentsOf: scalars)
            return Pair(id: index, glyphs: pair.glyphs, results: pair.results, text: scalars.count == pair.glyphs.count ? text : nil,
                        glyphNames: names(pair.glyphs), resultNames: pair.results.map(names).joined(separator: ", "))
        }
    }
}
