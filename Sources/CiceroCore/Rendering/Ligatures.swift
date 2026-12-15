import CoreText
import Foundation

public struct Ligature: Hashable, Sendable, Identifiable {
    public let glyph: CGGlyph
    public let characters: [UInt32]
    public let languages: [String]

    public init(glyph: CGGlyph, characters: [UInt32], languages: [String] = []) {
        self.glyph = glyph
        self.characters = characters
        self.languages = languages
    }

    public var id: Ligature { self }

    public var text: String {
        String(String.UnicodeScalarView(characters.compactMap(Unicode.Scalar.init)))
    }
}

public struct LigatureGroup: Identifiable, Sendable {
    public let tag: String
    public let ligatures: [Ligature]
    public let script: String?
    public var id: String { script.map { "\(tag) \($0)" } ?? tag }

    public init(tag: String, ligatures: [Ligature], script: String? = nil) {
        self.tag = tag
        self.ligatures = ligatures
        self.script = script
    }

    public static func byScript(_ groups: [LigatureGroup]) -> [LigatureGroup] {
        groups.flatMap { group in
            let scripts = group.ligatures.map { ligature in ligature.characters.lazy.compactMap { GlyphGroup.of($0)?.scriptName }.first }
            var order: [String?] = []
            for script in scripts where !order.contains(script) { order.append(script) }
            return order.map { script in
                LigatureGroup(tag: group.tag, ligatures: zip(group.ligatures, scripts).filter { $0.1 == script }.map(\.0), script: script)
            }
        }
    }

    public static let features: [(tag: String, name: String)] = [
            ("liga", String(localized: "Standard Ligatures")),
            ("dlig", String(localized: "Discretionary Ligatures")),
            ("hlig", String(localized: "Historical Ligatures")),
            ("clig", String(localized: "Contextual Ligatures")),
            ("rlig", String(localized: "Required Ligatures")),
            ("calt", String(localized: "Contextual Alternates")),
            ("locl", String(localized: "Localized Forms")),
        ]

    public var name: String { Self.features.first { $0.tag == tag }?.name ?? tag }

    public func name(of ligature: Ligature) -> String {
        tag == "locl" && !ligature.languages.isEmpty ? OpenTypeLanguages.names(of: ligature.languages) : name
    }

    public static func read(_ face: FontFace) -> [LigatureGroup] {
        guard let font = FontLoader.shared.ownFont(face, size: 12),
              let table = CTFontCopyTable(font, CTFontTableTag(kCTFontTableGSUB), []) as Data? else { return [] }
        // Only ligatures: a feature's lookups can substitute single glyphs too.
        let classic = GSUBSubstitutions.read(table, features: Set(features.map(\.tag).filter { !isAlternate($0) }))
        let found = classic.merging(GSUBSubstitutions.read(table, including: isAlternate)) { $1 }
            .mapValues { $0.filter { $0.components.count >= 2 } }.filter { !$0.value.isEmpty }
        guard !found.isEmpty else { return [] }
        return resolve(found, characters: characterGlyphs(of: font, needed: neededGlyphs(found)))
    }

    static func isAlternate(_ tag: String) -> Bool { tag == "calt" || tag == "locl" }

    static func neededGlyphs(_ found: [String: [GSUBSubstitutions.Entry]]) -> Set<CGGlyph> {
        var needed = Set<CGGlyph>()
        for (tag, entries) in found {
            for entry in entries {
                needed.formUnion(entry.components)
                if isAlternate(tag) { needed.insert(entry.glyph) }
            }
        }
        return needed
    }

    static func resolve(_ found: [String: [GSUBSubstitutions.Entry]], characters: [CGGlyph: UInt32],
                        languages: [CGGlyph: [String]] = [:]) -> [LigatureGroup] {
        var made: [CGGlyph: [UInt32]] = [:]
        var pending = features.flatMap { feature in (found[feature.tag] ?? []).map { (feature.tag, $0) } }
        var resolved: [(String, GSUBSubstitutions.Entry, [UInt32])] = []
        for _ in 0..<16 {
            var next: [(String, GSUBSubstitutions.Entry)] = []
            for (tag, entry) in pending {
                var text: [UInt32] = []
                for component in entry.components {
                    if let scalar = characters[component] {
                        text.append(scalar)
                    } else if let ligature = made[component] {
                        text += ligature
                    } else {
                        text = []
                        break
                    }
                }
                if text.isEmpty {
                    next.append((tag, entry))
                } else {
                    resolved.append((tag, entry, text))
                    if made[entry.glyph] == nil { made[entry.glyph] = text }
                }
            }
            guard !next.isEmpty, next.count < pending.count else { break }
            pending = next
        }
        var listed = Set<CGGlyph>()
        return features.compactMap { feature in
            var seen = Set<Ligature>()
            var ligatures: [Ligature] = []
            let isAlternate = Self.isAlternate(feature.tag)
            // Dutch locl makes I and J into Ĳ, which already has a tile as U+0132.
            for (tag, entry, text) in resolved where tag == feature.tag && !(isAlternate && (listed.contains(entry.glyph) || characters[entry.glyph] != nil)) {
                let ligature = Ligature(glyph: entry.glyph, characters: text, languages: tag == "locl" ? languages[entry.glyph] ?? [] : [])
                if seen.insert(ligature).inserted { ligatures.append(ligature) }
            }
            listed.formUnion(ligatures.map(\.glyph))
            return ligatures.isEmpty ? nil : LigatureGroup(tag: feature.tag, ligatures: ligatures)
        }
    }

    static func characterGlyphs(of font: CTFont, needed: Set<CGGlyph>) -> [CGGlyph: UInt32] {
        var result: [CGGlyph: UInt32] = [:]
        forEachCharacter(of: font) { scalar, glyph in
            if needed.contains(glyph), result[glyph] == nil { result[glyph] = scalar }
            return result.count < needed.count
        }
        return result
    }

    static func allCharacters(of font: CTFont, needed: Set<CGGlyph>) -> [CGGlyph: [UInt32]] {
        var result: [CGGlyph: [UInt32]] = [:]
        forEachCharacter(of: font) { scalar, glyph in
            if needed.contains(glyph) { result[glyph, default: []].append(scalar) }
            return true
        }
        return result
    }

    static func characterMaps(of font: CTFont, firstNeeded: Set<CGGlyph>, allNeeded: Set<CGGlyph>) -> (first: [CGGlyph: UInt32], all: [CGGlyph: [UInt32]]) {
        guard !firstNeeded.isEmpty || !allNeeded.isEmpty else { return ([:], [:]) }
        var first: [CGGlyph: UInt32] = [:]
        var all: [CGGlyph: [UInt32]] = [:]
        forEachCharacter(of: font) { scalar, glyph in
            if firstNeeded.contains(glyph), first[glyph] == nil { first[glyph] = scalar }
            if allNeeded.contains(glyph) { all[glyph, default: []].append(scalar) }
            return !allNeeded.isEmpty || first.count < firstNeeded.count
        }
        return (first, all)
    }

    private static func forEachCharacter(of font: CTFont, _ body: (UInt32, CGGlyph) -> Bool) {
        var scalars: [UInt32] = []
        var units: [UniChar] = []
        var glyphs: [CGGlyph] = []
        func flush() -> Bool {
            defer { scalars.removeAll(keepingCapacity: true) }
            guard !scalars.isEmpty else { return true }
            units.removeAll(keepingCapacity: true)
            for scalar in scalars {
                if scalar < 0x10000 {
                    units.append(UniChar(scalar))
                } else {
                    let value = scalar - 0x10000
                    units.append(UniChar(0xD800 + (value >> 10)))
                    units.append(UniChar(0xDC00 + (value & 0x3FF)))
                }
            }
            glyphs = [CGGlyph](repeating: 0, count: units.count)
            CTFontGetGlyphsForCharacters(font, units, &glyphs, units.count)
            var index = 0
            for scalar in scalars {
                var glyph = glyphs[index]
                index += scalar < 0x10000 ? 1 : 2
                // Right after another character, CoreText reads a variation selector as part of a variation sequence and gives it no glyph of its own (0xFFFF). Alone, it gets the font's, as Cambria Math has for U+FE00.
                if isVariationSelector(scalar) { glyph = self.glyph(for: scalar, in: font) }
                if glyph != 0, !body(scalar, glyph) { return false }
            }
            return true
        }
        for range in CharacterMap.characters(of: font).ranges {
            for scalar in range {
                scalars.append(scalar)
                if scalars.count == 1024, !flush() { return }
            }
        }
        _ = flush()
    }

    private static func isVariationSelector(_ scalar: UInt32) -> Bool {
        (0x180B...0x180D).contains(scalar) || scalar == 0x180F || (0xFE00...0xFE0F).contains(scalar) || (0xE0100...0xE01EF).contains(scalar)
    }

    private static func glyph(for scalar: UInt32, in font: CTFont) -> CGGlyph {
        var units: [UniChar] = scalar < 0x10000 ? [UniChar(scalar)]
            : [UniChar(0xD800 + ((scalar - 0x10000) >> 10)), UniChar(0xDC00 + ((scalar - 0x10000) & 0x3FF))]
        var glyphs: [CGGlyph] = [0, 0]
        guard CTFontGetGlyphsForCharacters(font, &units, &glyphs, units.count) else { return 0 }
        return glyphs[0]
    }
}

enum GSUBSubstitutions {
    struct Entry: Hashable, Sendable {
        var glyph: CGGlyph
        var components: [CGGlyph]
        var before: [[CGGlyph]] = []
        var after: [[CGGlyph]] = []
    }

    static func read(_ table: Data, features tags: Set<String>, keepsContext: Bool = false) -> [String: [Entry]] {
        read(table, keepsContext: keepsContext) { tags.contains($0) }
    }

    static func read(_ table: Data, keepsContext: Bool = false, including includes: (String) -> Bool) -> [String: [Entry]] {
        let reader = Reader(bytes: [UInt8](table))
        guard let featureList = reader.u16(6), let lookupList = reader.u16(8) else { return [:] }
        let lookups = Lookups(reader: reader, list: lookupList, keepsContext: keepsContext)
        var result: [String: [Entry]] = [:]
        var visited: [String: Lookups.Visited] = [:]
        for record in 0..<(reader.u16(featureList) ?? 0) where !lookups.isSpent {
            let at = featureList + 2 + record * 6
            guard let tag = reader.tag(at), includes(tag), let offset = reader.u16(at + 4) else { continue }
            let feature = featureList + offset
            for index in 0..<(reader.u16(feature + 2) ?? 0) {
                guard !lookups.isSpent else { break }
                guard let lookup = reader.u16(feature + 4 + index * 2) else { continue }
                result[tag, default: []] += lookups.ligatures(in: lookup, visited: &visited[tag, default: Lookups.Visited()])
            }
        }
        return result.filter { !$0.value.isEmpty }
    }

    static func readByLanguage(_ table: Data, feature tag: String) -> [(languages: [String], entries: [Entry])] {
        let reader = Reader(bytes: [UInt8](table))
        guard let scriptList = reader.u16(4), let featureList = reader.u16(6), let lookupList = reader.u16(8) else { return [] }
        var headerSteps = 200_000
        func headerStep() -> Bool {
            headerSteps -= 1
            return headerSteps >= 0
        }
        func features(of langSys: Int) -> [Int] {
            var list: [Int] = []
            if let required = reader.u16(langSys + 2), required != 0xFFFF { list.append(required) }
            let count = reader.u16(langSys + 4) ?? 0
            for index in 0..<count {
                guard headerStep() else { break }
                if let feature = reader.u16(langSys + 6 + index * 2) { list.append(feature) }
            }
            return list
        }
        var languages: [Int: [String]] = [:]
        var seenScripts = Set<Int>()
        var cachedLangSys: [Int: [Int]] = [:]
        struct LangKey: Hashable { var language: String; var offset: Int }
        var seenLangSys = Set<LangKey>()
        for script in 0..<(reader.u16(scriptList) ?? 0) {
            guard headerStep() else { break }
            guard let offset = reader.u16(scriptList + 2 + script * 6 + 4) else { continue }
            let start = scriptList + offset
            guard seenScripts.insert(start).inserted else { continue }
            for system in 0..<(reader.u16(start + 2) ?? 0) {
                guard headerStep() else { break }
                let at = start + 4 + system * 6
                guard let language = reader.tag(at)?.trimmingCharacters(in: .whitespaces), let offset = reader.u16(at + 4) else { continue }
                let langSys = start + offset
                guard seenLangSys.insert(LangKey(language: language, offset: langSys)).inserted else { continue }
                let featureIndices = cachedLangSys[langSys] ?? {
                    let list = features(of: langSys)
                    cachedLangSys[langSys] = list
                    return list
                }()
                for index in featureIndices {
                    guard headerStep() else { break }
                    if !languages[index, default: []].contains(language) { languages[index, default: []].append(language) }
                }
            }
        }
        let lookups = Lookups(reader: reader, list: lookupList)
        var result: [(languages: [String], entries: [Entry])] = []
        for record in 0..<(reader.u16(featureList) ?? 0) where !lookups.isSpent {
            let at = featureList + 2 + record * 6
            guard reader.tag(at) == tag, let names = languages[record], let offset = reader.u16(at + 4) else { continue }
            let feature = featureList + offset
            var entries: [Entry] = []
            var visited = Lookups.Visited()
            for index in 0..<(reader.u16(feature + 2) ?? 0) {
                guard !lookups.isSpent else { break }
                guard let lookup = reader.u16(feature + 4 + index * 2) else { continue }
                entries += lookups.ligatures(in: lookup, visited: &visited)
            }
            if !entries.isEmpty { result.append((names, entries)) }
        }
        return result
    }

    // Security: a few kilobytes of hostile GSUB can point thousands of lookups at one huge subtable, or nest context rules, and ask for billions of entries.
    final class Lookups {
        struct Visited {
            var lookups = Set<Int>()
            var subtables = Set<Int>()
            var found: [Int: [Entry]] = [:]
        }

        struct Rule {
            var lookup: Int
            var sequence = 0
            var before: [[CGGlyph]] = []
            var input: [[CGGlyph]] = []
            var after: [[CGGlyph]] = []

            func around(_ entry: Entry) -> Entry {
                guard entry.before.isEmpty, entry.after.isEmpty else { return entry }
                var entry = entry
                entry.before = Array((before + input.prefix(sequence)).suffix(Lookups.contextLength)) + entry.before
                entry.after += Array((input.dropFirst(sequence + max(1, entry.components.count)) + after).prefix(Lookups.contextLength))
                return entry
            }
        }

        static let entryBudget = 200_000
        static let stepBudget = 2_000_000
        static let contextLength = 3
        static let contextChoices = 64
        static let cacheBudget = 20_000

        let reader: Reader
        let list: Int
        let keepsContext: Bool
        private var entriesLeft = Lookups.entryBudget
        private var stepsLeft = Lookups.stepBudget
        private var cacheLeft = Lookups.cacheBudget

        init(reader: Reader, list: Int, keepsContext: Bool = false) {
            self.reader = reader
            self.list = list
            self.keepsContext = keepsContext
        }

        var isSpent: Bool { entriesLeft <= 0 || stepsLeft <= 0 }

        func step() -> Bool {
            stepsLeft -= 1
            return !isSpent
        }

        func ligatures(in index: Int, visited: inout Visited, depth: Int = 0) -> [Entry] {
            guard step(), depth < 64, index < reader.u16(list) ?? 0, let offset = reader.u16(list + 2 + index * 2) else { return [] }
            let lookup = list + offset
            if keepsContext, depth > 0, let cached = visited.found[lookup] {
                let kept = Array(cached.prefix(max(0, entriesLeft)))
                entriesLeft -= cached.count
                return kept
            }
            guard visited.lookups.insert(lookup).inserted else { return [] }
            let found = entries(in: lookup, visited: &visited, depth: depth)
            if keepsContext, depth > 0, !isSpent, found.count <= cacheLeft {
                cacheLeft -= found.count
                visited.found[lookup] = found
            }
            return found
        }

        private func entries(in lookup: Int, visited: inout Visited, depth: Int) -> [Entry] {
            guard let type = reader.u16(lookup), let count = reader.u16(lookup + 4) else { return [] }
            var entries: [Entry] = []
            for subtable in 0..<count {
                guard step() else { break }
                guard let offset = reader.u16(lookup + 6 + subtable * 2) else { continue }
                entries += self.subtable(lookup + offset, type: type, visited: &visited, depth: depth)
            }
            return entries
        }

        private func subtable(_ start: Int, type: Int, visited: inout Visited, depth: Int) -> [Entry] {
            guard type == 7 || visited.subtables.insert(start).inserted else { return [] }
            let entries: [Entry]
            switch type {
            case 1:
                entries = singleSubstitution(start)
            case 3:
                entries = alternateSubstitution(start)
            case 4:
                entries = ligatureSubstitution(start)
            case 5, 6:
                var nested: [Entry] = []
                for rule in applied(in: start, chained: type == 6) {
                    guard !isSpent else { break }
                    let found = ligatures(in: rule.lookup, visited: &visited, depth: depth + 1)
                    guard keepsContext, !rule.input.isEmpty else {
                        nested += found
                        continue
                    }
                    nested += found.prefix(max(0, stepsLeft)).map(rule.around)
                    stepsLeft -= found.count
                }
                return nested
            case 7:
                guard reader.u16(start) == 1, let type = reader.u16(start + 2), type != 7, let offset = reader.u32(start + 4) else { return [] }
                return subtable(start + offset, type: type, visited: &visited, depth: depth)
            default:
                return []
            }
            let kept = Array(entries.prefix(max(0, entriesLeft)))
            entriesLeft -= entries.count
            return kept
        }

        private func singleSubstitution(_ start: Int) -> [Entry] {
            guard let format = reader.u16(start), let coverage = reader.u16(start + 2) else { return [] }
            let inputs = reader.coverage(start + coverage)
            switch format {
            case 1:
                guard let delta = reader.u16(start + 4) else { return [] }
                return inputs.map { Entry(glyph: CGGlyph((Int($0) + delta) & 0xFFFF), components: [$0]) }
            case 2:
                guard let count = reader.u16(start + 4) else { return [] }
                return inputs.enumerated().compactMap { index, input in
                    guard index < count, let glyph = reader.u16(start + 6 + index * 2) else { return nil }
                    return Entry(glyph: CGGlyph(glyph), components: [input])
                }
            default:
                return []
            }
        }

        private func alternateSubstitution(_ start: Int) -> [Entry] {
            guard reader.u16(start) == 1, let coverage = reader.u16(start + 2), let setCount = reader.u16(start + 4) else { return [] }
            var entries: [Entry] = []
            for (index, input) in reader.coverage(start + coverage).enumerated() {
                guard index < setCount, step() else { break }
                guard let offset = reader.u16(start + 6 + index * 2), let count = reader.u16(start + offset) else { continue }
                for choice in 0..<count {
                    guard step() else { break }
                    if let glyph = reader.u16(start + offset + 2 + choice * 2) { entries.append(Entry(glyph: CGGlyph(glyph), components: [input])) }
                }
            }
            return entries
        }

        private func ligatureSubstitution(_ start: Int) -> [Entry] {
            guard reader.u16(start) == 1, let coverage = reader.u16(start + 2), let setCount = reader.u16(start + 4) else { return [] }
            let firsts = reader.coverage(start + coverage)
            var entries: [Entry] = []
            for (index, first) in firsts.enumerated() {
                guard index < setCount, step() else { break }
                guard let setOffset = reader.u16(start + 6 + index * 2) else { continue }
                let set = start + setOffset
                for ligature in 0..<(reader.u16(set) ?? 0) {
                    guard step() else { break }
                    guard let offset = reader.u16(set + 2 + ligature * 2), let glyph = reader.u16(set + offset),
                          let count = reader.u16(set + offset + 2), count >= 2
                    else { continue }
                    let rest = (0..<count - 1).compactMap { reader.u16(set + offset + 4 + $0 * 2) }
                    guard rest.count == count - 1 else { continue }
                    entries.append(Entry(glyph: CGGlyph(glyph), components: [first] + rest.map(CGGlyph.init)))
                }
            }
            return entries
        }

        private func applied(in start: Int, chained: Bool) -> [Rule] {
            guard let format = reader.u16(start) else { return [] }
            switch format {
            case 1, 2:
                let first = start + (chained && format == 2 ? 10 : format == 2 ? 6 : 4)
                guard let setCount = reader.u16(first) else { return [] }
                var indices: [Int] = []
                for set in 0..<setCount {
                    guard step() else { break }
                    guard let setOffset = reader.u16(first + 2 + set * 2), setOffset != 0 else { continue }
                    let ruleSet = start + setOffset
                    for rule in 0..<(reader.u16(ruleSet) ?? 0) {
                        guard step() else { break }
                        guard let offset = reader.u16(ruleSet + 2 + rule * 2) else { continue }
                        indices += chained ? chainedRuleRecords(ruleSet + offset) : ruleRecords(ruleSet + offset)
                    }
                }
                return indices.map { Rule(lookup: $0) }
            case 3:
                if chained {
                    guard let backtrack = reader.u16(start + 2) else { return [] }
                    let backtracks = start + 4
                    let inputs = backtracks + backtrack * 2
                    guard let input = reader.u16(inputs) else { return [] }
                    let lookaheads = inputs + 2 + input * 2
                    guard let lookahead = reader.u16(lookaheads) else { return [] }
                    let at = lookaheads + 2 + lookahead * 2
                    guard let count = reader.u16(at) else { return [] }
                    return rules(sequenced(at + 2, count: count), in: start, before: (backtracks, backtrack), input: (inputs + 2, input),
                                 after: (lookaheads + 2, lookahead))
                }
                guard let glyphs = reader.u16(start + 2), let count = reader.u16(start + 4) else { return [] }
                return rules(sequenced(start + 6 + glyphs * 2, count: count), in: start, before: (0, 0), input: (start + 6, glyphs), after: (0, 0))
            default:
                return []
            }
        }

        private func rules(_ records: [(sequence: Int, lookup: Int)], in start: Int, before: (at: Int, count: Int), input: (at: Int, count: Int),
                           after: (at: Int, count: Int)) -> [Rule] {
            guard keepsContext, !records.isEmpty else { return records.map { Rule(lookup: $0.lookup) } }
            func glyphs(_ at: Int, _ indices: [Int]) -> [[CGGlyph]] {
                indices.map { index in
                    guard step(), let offset = reader.u16(at + index * 2) else { return [] }
                    let glyphs = reader.coverage(start + offset)
                    stepsLeft -= glyphs.count + (reader.u16(start + offset + 2) ?? 0)
                    return Array(glyphs.prefix(Self.contextChoices))
                }
            }
            let length = Self.contextLength
            let before = glyphs(before.at, (0..<min(before.count, length)).reversed())
            let input = glyphs(input.at, Array(0..<min(input.count, 2 * length + 2)))
            let after = glyphs(after.at, Array(0..<min(after.count, length)))
            return records.map { Rule(lookup: $0.lookup, sequence: $0.sequence, before: before, input: input, after: after) }
        }

        private func sequenced(_ at: Int, count: Int) -> [(sequence: Int, lookup: Int)] {
            let count = min(count, max(0, stepsLeft))
            stepsLeft -= count
            return (0..<count).compactMap { index in
                guard let sequence = reader.u16(at + index * 4), let lookup = reader.u16(at + index * 4 + 2) else { return nil }
                return (sequence, lookup)
            }
        }

        private func ruleRecords(_ rule: Int) -> [Int] {
            guard let glyphs = reader.u16(rule), glyphs >= 1, let count = reader.u16(rule + 2) else { return [] }
            return records(rule + 4 + (glyphs - 1) * 2, count: count)
        }

        private func chainedRuleRecords(_ rule: Int) -> [Int] {
            guard let backtrack = reader.u16(rule) else { return [] }
            var at = rule + 2 + backtrack * 2
            guard let input = reader.u16(at), input >= 1 else { return [] }
            at += 2 + (input - 1) * 2
            guard let lookahead = reader.u16(at) else { return [] }
            return records(at + 2 + lookahead * 2)
        }

        private func records(_ at: Int) -> [Int] {
            guard let count = reader.u16(at) else { return [] }
            return records(at + 2, count: count)
        }

        private func records(_ at: Int, count: Int) -> [Int] {
            let count = min(count, max(0, stepsLeft))
            stepsLeft -= count
            return (0..<count).compactMap { reader.u16(at + $0 * 4 + 2) }
        }
    }

    // Font files are anyone's: check every offset and count against the table, so a damaged one gives fewer ligatures, never a crash.
    struct Reader {
        let bytes: [UInt8]

        func u16(_ offset: Int) -> Int? {
            guard offset >= 0, offset + 2 <= bytes.count else { return nil }
            return Int(bytes[offset]) << 8 | Int(bytes[offset + 1])
        }

        func u32(_ offset: Int) -> Int? {
            guard let high = u16(offset), let low = u16(offset + 2) else { return nil }
            return high << 16 | low
        }

        func tag(_ offset: Int) -> String? {
            guard offset >= 0, offset + 4 <= bytes.count else { return nil }
            return String(decoding: bytes[offset..<offset + 4], as: UTF8.self)
        }

        func coverage(_ start: Int) -> [CGGlyph] {
            switch u16(start) {
            case 1:
                guard let count = u16(start + 2) else { return [] }
                return (0..<min(count, max(0, (bytes.count - start - 4) / 2))).compactMap { u16(start + 4 + $0 * 2) }.map(CGGlyph.init)
            case 2:
                guard let declared = u16(start + 2) else { return [] }
                let count = min(declared, max(0, (bytes.count - start - 4) / 6))
                var glyphs: [(index: Int, glyph: CGGlyph)] = []
                for range in 0..<count {
                    let at = start + 4 + range * 6
                    guard let first = u16(at), let last = u16(at + 2), let index = u16(at + 4), first <= last else { continue }
                    // No more than a font has glyphs: a damaged table's ranges could otherwise add up to billions.
                    guard glyphs.count + (last - first + 1) <= 0x10000 else { break }
                    for glyph in first...last { glyphs.append((index + glyph - first, CGGlyph(glyph))) }
                }
                return glyphs.sorted { $0.index < $1.index }.map(\.glyph)
            default:
                return []
            }
        }
    }
}

public struct FeatureGlyph: Hashable, Sendable {
    public let glyph: CGGlyph
    public let character: UInt32
    public let feature: String
    public let alongWith: [String]
    public let alongWithNames: [String]
    public let isAlternate: Bool
    public let languages: [String]
    public let setName: String?

    public init(glyph: CGGlyph, character: UInt32, feature: String, alongWith: [String] = [], alongWithNames: [String]? = nil,
                isAlternate: Bool = false, languages: [String] = [], setName: String? = nil) {
        self.glyph = glyph
        self.character = character
        self.feature = feature
        self.alongWith = alongWith
        self.alongWithNames = alongWithNames ?? alongWith.map { FeatureAlternates.name(of: $0, in: [:]) }
        self.isAlternate = isAlternate
        self.languages = languages
        self.setName = setName
    }

    public static let features: [(tag: String, name: String, group: GlyphGroup)] = [
            ("smcp", String(localized: "Small Capitals"), .smallCaps),
            ("c2sc", String(localized: "Capitals to Small Capitals"), .smallCaps),
            ("tnum", String(localized: "Tabular Figures"), .tabularFigures),
            ("sups", String(localized: "Superscript"), .superscripts),
            ("subs", String(localized: "Subscript"), .subscripts),
            ("sinf", String(localized: "Scientific Inferiors"), .subscripts),
            ("numr", String(localized: "Numerators"), .numerators),
            ("dnom", String(localized: "Denominators"), .denominators),
            ("ordn", String(localized: "Ordinals"), .ordinals),
            ("case", String(localized: "Case-Sensitive Forms"), .caseSensitiveForms),
            ("locl", String(localized: "Localized Forms"), .localizedForms),
            ("init", String(localized: "Initial Forms"), .initialForms),
            ("medi", String(localized: "Medial Forms"), .medialForms),
            ("fina", String(localized: "Final Forms"), .finalForms),
            ("isol", String(localized: "Isolated Forms"), .isolatedForms),
        ]

    static let letterGroups: [GlyphGroup] = [.smallCaps, .initialForms, .medialForms, .finalForms, .isolatedForms]

    public var featureName: String {
        if let setName { return setName }
        if feature == "locl", !languages.isEmpty { return OpenTypeLanguages.names(of: languages) }
        return Self.features.first { $0.tag == feature }?.name ?? feature
    }
    public var featureTags: [String] { [feature] + alongWith }
    public var featureNames: [String] { [featureName] + alongWithNames }
    public var group: GlyphGroup {
        if let setName { return .featureSet(tag: feature, name: setName) }
        return Self.features.first { $0.tag == feature }?.group ?? .graphical
    }

    public static func read(_ face: FontFace) -> [FeatureGlyph] {
        guard let font = FontLoader.shared.ownFont(face, size: 12),
              let table = CTFontCopyTable(font, CTFontTableTag(kCTFontTableGSUB), []) as Data? else { return [] }
        let tags = Set(features.map(\.tag)).union(figureStyles)
        let found = GSUBSubstitutions.read(table) { tags.contains($0) || drawsGroupAlternates($0) }
            .mapValues { $0.filter { $0.components.count == 1 } }
        let glyphs = Set(found.values.flatMap { $0.flatMap { [$0.glyph] + $0.components } })
        guard !glyphs.isEmpty else { return [] }
        let localized = found["locl"] == nil ? [] : GSUBSubstitutions.readByLanguage(table, feature: "locl")
            .map { (languages: $0.languages, entries: $0.entries.filter { $0.components.count == 1 }) }
        let shared = localized.isEmpty ? [:] : LigatureGroup.allCharacters(of: font, needed: Set(localized.flatMap { $0.entries.compactMap(\.components.first) }))
        let characters = LigatureGroup.characterGlyphs(of: font, needed: glyphs)
        let names = FeatureAlternates.names(in: font)
        return resolve(found, characters: characters, names: names, localized: localized, shared: shared,
                       sets: featureSets(in: found, names: names))
    }

    static func featureSets(in found: [String: [GSUBSubstitutions.Entry]], names: [String: String]) -> [(tag: String, name: String)] {
        let tags = found.keys.compactMap { tag in FeatureAlternates.setRank(of: tag).map { (rank: $0, tag: tag) } }
        return tags.sorted { ($0.rank, $0.tag) < ($1.rank, $1.tag) }.map { set in
            (set.tag, FeatureAlternates.name(of: set.tag, in: set.rank < 2 ? names : [:]))
        }
    }

    static func drawsGroupAlternates(_ tag: String) -> Bool {
        FeatureAlternates.rank(of: tag) != nil || tag == "locl" || tag == "tnum"
    }

    static func isLeftOut(_ tag: String, of character: UInt32) -> Bool {
        if isOtherPosition(tag, of: character) { return true }
        guard tag == "case", let group = GlyphGroup.of(character) else { return false }
        return group == .diacriticalMarks || group == .combiningMarks
            || (group == .greek && Unicode.Scalar(character)?.properties.generalCategory == .modifierSymbol)
    }

    static func isOtherPosition(_ tag: String, of character: UInt32) -> Bool {
        guard let own = exclusiveGroups[tag], own.kind == 0 else { return false }
        if own.group == .numerators || own.group == .denominators {
            return Unicode.Scalar(character)?.properties.numericType != .decimal
        }
        guard let group = GlyphGroup.of(character) else { return false }
        return [.superscripts, .subscripts, .ordinals, .fractions].contains(group) && group != own.group
    }

    static func isPrivateUse(_ character: UInt32) -> Bool {
        Unicode.Scalar(character)?.properties.generalCategory == .privateUse
    }

    static let figureStyles = ["onum", "lnum", "zero"]

    static func resolve(_ found: [String: [GSUBSubstitutions.Entry]], characters: [CGGlyph: UInt32],
                        names: [String: String] = [:],
                        localized: [(languages: [String], entries: [GSUBSubstitutions.Entry])] = [],
                        shared: [CGGlyph: [UInt32]] = [:], sets: [(tag: String, name: String)] = []) -> [FeatureGlyph] {
        var seen = Set<CGGlyph>()
        var result: [FeatureGlyph] = []
        for feature in features {
            if feature.tag == "locl" {
                for glyph in localizedForms(localized, characters: characters, shared: shared) where seen.insert(glyph.glyph).inserted {
                    result.append(glyph)
                }
                continue
            }
            let entries = (found[feature.tag] ?? []).compactMap { entry -> FeatureGlyph? in
                guard let input = entry.components.first, let character = characters[input], entry.glyph != input,
                      characters[entry.glyph] == nil || feature.group == .smallCaps && isPrivateUse(characters[entry.glyph]!),
                      !isLeftOut(feature.tag, of: character)
                else { return nil }
                return FeatureGlyph(glyph: entry.glyph, character: character, feature: feature.tag)
            }
            let byValue: Set<GlyphGroup> = [.superscripts, .subscripts, .numerators, .denominators]
            let sorted = feature.tag == "case" ? entries.sorted { GlyphSection.signPrecedes($0.character, $1.character) }
                : byValue.contains(feature.group) ? entries.sorted { a, b in
                    let (x, y) = (GlyphSection.valueOrder(of: a.character, in: feature.group), GlyphSection.valueOrder(of: b.character, in: feature.group))
                    return x != y ? x < y : a.glyph < b.glyph
                }
                : entries.sorted { $0.character < $1.character }
            let combined = feature.tag == "tnum" ? tabularFigures(in: found, characters: characters) : []
            var list = sorted + combined.filter { !$0.isAlternate }
            for alternate in combined where alternate.isAlternate {
                guard var at = list.firstIndex(where: { $0.character == alternate.character && $0.alongWith.isEmpty && !$0.isAlternate })
                else { list.append(alternate); continue }
                at += 1
                while at < list.count, list[at].isAlternate, list[at].character == alternate.character { at += 1 }
                list.insert(alternate, at: at)
            }
            for glyph in list where seen.insert(glyph.glyph).inserted {
                result.append(glyph)
            }
        }
        let ways = Ways(found, characters: characters)
        let byGroup = Dictionary(grouping: result, by: \.group)
        let claimed = sets.map { set in
            (set: set, own: (found[set.tag] ?? []).compactMap { entry -> FeatureGlyph? in
                guard let input = entry.components.first, let character = characters[input], entry.glyph != input,
                      characters[entry.glyph] == nil, seen.insert(entry.glyph).inserted
                else { return nil }
                return FeatureGlyph(glyph: entry.glyph, character: character, feature: set.tag, setName: set.name)
            })
        }.filter { !$0.own.isEmpty }
        let sets = claimed.map(\.set), owns = claimed.map(\.own)
        var others: [GlyphGroup] = []
        for feature in features where !letterGroups.contains(feature.group) && !others.contains(feature.group) { others.append(feature.group) }
        let setGroups = sets.map { GlyphGroup.featureSet(tag: $0.tag, name: $0.name) }
        let order = letterGroups + others + setGroups
        let setTags = Set(found.keys.filter { FeatureAlternates.setRank(of: $0) != nil })
        var ownOf: [GlyphGroup: [FeatureGlyph]] = byGroup
        for (group, own) in zip(setGroups, owns) { ownOf[group] = own }
        func tags(of group: GlyphGroup) -> Set<String> {
            if case .featureSet(let tag, _) = group { return [tag] }
            return Set(features.filter { $0.group == group }.map(\.tag))
        }
        let positionTags = Set(features.filter { exclusiveKinds[0].contains($0.group) }.map(\.tag))
        var plain = Set<CGGlyph>()
        if !setGroups.isEmpty {
            var level = Array(characters.keys)
            for _ in 0..<FeatureAlternates.chainLength where !level.isEmpty {
                var following: [CGGlyph] = []
                for glyph in level {
                    for edge in ways.next[glyph] ?? [] where !setTags.contains(edge.tag) && plain.insert(edge.glyph).inserted {
                        following.append(edge.glyph)
                    }
                }
                level = following
            }
        }
        func avoided(by group: GlyphGroup) -> Set<String> {
            if setGroups.contains(group) { return [] }
            if exclusiveKinds[0].contains(group) { return setTags.union(spacingTags) }
            if group == .tabularFigures || group == .caseSensitiveForms { return setTags.union(positionTags) }
            return setTags
        }
        var candidates: [GlyphGroup: [(glyph: FeatureGlyph, of: CGGlyph?, closeness: Closeness)]] = [:]
        var closest: [CGGlyph: (closeness: Closeness, index: Int)] = [:]
        for (index, group) in order.enumerated() {
            let own = ownOf[group] ?? []
            let isSet = setGroups.contains(group)
            let byGlyph = group == .localizedForms ? Dictionary(own.map { ($0.glyph, $0) }, uniquingKeysWith: { first, _ in first }) : [:]
            var list: [(glyph: FeatureGlyph, of: CGGlyph?, closeness: Closeness)] = []
            for (alternate, of, closeness) in groupAlternates(of: group, tags: tags(of: group), in: found,
                                                              ways: ways, characters: characters, listed: own, names: names,
                                                              avoiding: avoided(by: group))
            where !isLeftOut(alternate.feature, of: alternate.character) && !seen.contains(alternate.glyph) && !(isSet && plain.contains(alternate.glyph)) {
                var glyph = alternate
                if case .featureSet(_, let name) = group {
                    glyph = FeatureGlyph(glyph: alternate.glyph, character: alternate.character, feature: alternate.feature,
                                         alongWith: alternate.alongWith, alongWithNames: alternate.alongWithNames, isAlternate: true, setName: name)
                } else if group == .localizedForms {
                    guard let of, let base = byGlyph[of] else { continue }
                    glyph = FeatureGlyph(glyph: alternate.glyph, character: alternate.character, feature: alternate.feature,
                                         alongWith: alternate.alongWith, alongWithNames: alternate.alongWithNames, isAlternate: true,
                                         languages: base.languages)
                }
                list.append((glyph, of, closeness))
                if let best = closest[glyph.glyph], (best.closeness, best.index) <= (closeness, index) { continue }
                closest[glyph.glyph] = (closeness, index)
            }
            candidates[group] = list
        }
        func alternates(of group: GlyphGroup) -> [(FeatureGlyph, of: CGGlyph?)] {
            let index = order.firstIndex(of: group)!
            return (candidates[group] ?? []).compactMap { alternate in
                closest[alternate.glyph.glyph]?.index == index ? (alternate.glyph, alternate.of) : nil
            }
        }
        func lettersOrder(of group: GlyphGroup, own: [FeatureGlyph]) -> [FeatureGlyph] {
            var after: [CGGlyph: [FeatureGlyph]] = [:]
            var blocks = own.map { [$0] }
            for (alternate, of) in alternates(of: group) {
                if let of { after[of, default: []].append(alternate) } else { blocks.append([alternate]) }
            }
            let enclosures = Set(blocks.lazy.map { $0[0].character }.filter { GlyphGroup.of($0) == .circledFigures }.map(GlyphGroup.enclosureKind(of:)))
                .sorted { GlyphGroup.enclosureRank(of: $0) < GlyphGroup.enclosureRank(of: $1) }
            typealias Place = (GlyphGroup, UInt32, UInt32, UInt32, Int, UInt32)
            func place(of character: UInt32) -> Place {
                if group == .smallCaps { return letterOrder(of: character) }
                let order = GlyphSection.letterOrder(of: character)
                var kind = GlyphGroup.of(character) ?? .graphical
                if case .featureSet = group {
                    if kind == .uppercaseAccents { kind = .uppercase } else if kind == .lowercaseAccents { kind = .lowercase }
                }
                if kind == .circledFigures {
                    let value = Unicode.Scalar(character)?.properties.numericValue ?? 0
                    return (kind, UInt32(enclosures.firstIndex(of: GlyphGroup.enclosureKind(of: character)) ?? 0), UInt32(max(0, value)), 0, 0, character)
                }
                return (kind, order.0, order.1, order.2, order.3, order.4)
            }
            var places: [UInt32: Place] = [:]
            for block in blocks where places[block[0].character] == nil { places[block[0].character] = place(of: block[0].character) }
            let ordered = blocks.sorted { a, b in
                let (x, y) = (places[a[0].character]!, places[b[0].character]!)
                return x != y ? x < y : (a[0].isAlternate ? 1 : 0, a[0].glyph) < (b[0].isAlternate ? 1 : 0, b[0].glyph)
            }
            return ordered.flatMap { $0 + (after[$0[0].glyph] ?? []) }
        }
        let grouped = letterGroups.flatMap { lettersOrder(of: $0, own: byGroup[$0] ?? []) }
        var after: [CGGlyph: [FeatureGlyph]] = [:]
        var trailing: [FeatureGlyph] = []
        for group in others {
            for (alternate, of) in alternates(of: group) {
                if let of { after[of, default: []].append(alternate) } else { trailing.append(alternate) }
            }
        }
        let setGlyphs = zip(setGroups, owns).flatMap { lettersOrder(of: $0, own: $1) }
        return grouped + others.flatMap { byGroup[$0] ?? [] }.flatMap { [$0] + (after[$0.glyph] ?? []) } + trailing + setGlyphs
    }

    static func localizedForms(_ localized: [(languages: [String], entries: [GSUBSubstitutions.Entry])],
                               characters: [CGGlyph: UInt32], shared: [CGGlyph: [UInt32]] = [:]) -> [FeatureGlyph] {
        var order: [CGGlyph] = []
        var forms: [CGGlyph: (character: UInt32, languages: [String])] = [:]
        for (languages, entries) in localized {
            let scripts = entries.compactMap { $0.components.first.flatMap { characters[$0] }.flatMap(UnicodeScripts.script(of:)) }
            let main = Dictionary(grouping: scripts, by: { $0 }).max { ($0.value.count, $1.key) < ($1.value.count, $0.key) }?.key
            for entry in entries {
                guard let input = entry.components.first, var character = characters[input], entry.glyph != input,
                      characters[entry.glyph] == nil
                else { continue }
                if let main, UnicodeScripts.script(of: character) != main,
                   let other = shared[input]?.first(where: { UnicodeScripts.script(of: $0) == main }) {
                    character = other
                }
                if let form = forms[entry.glyph] {
                    guard form.character == character else { continue }
                    forms[entry.glyph]!.languages += languages.filter { !form.languages.contains($0) }
                } else {
                    order.append(entry.glyph)
                    forms[entry.glyph] = (character, languages)
                }
            }
        }
        let glyphs = order.map { FeatureGlyph(glyph: $0, character: forms[$0]!.character, feature: "locl", languages: forms[$0]!.languages) }
        let runs = Dictionary(grouping: glyphs, by: \.languages).values.map { run in
            let sorted = run.map { (order: letterOrder(of: $0.character), glyph: $0) }
                .sorted { $0.order != $1.order ? $0.order < $1.order : $0.glyph.glyph < $1.glyph.glyph }.map(\.glyph)
            return (script: letterOrder(of: sorted[0].character).0, name: OpenTypeLanguages.names(of: sorted[0].languages), glyphs: sorted)
        }
        return runs.sorted { ($0.script, $0.name) < ($1.script, $1.name) }.flatMap(\.glyphs)
    }

    struct Ways {
        var next: [CGGlyph: [(glyph: CGGlyph, tag: String)]] = [:]
        var into: [CGGlyph: [CGGlyph]] = [:]

        init(_ found: [String: [GSUBSubstitutions.Entry]], characters: [CGGlyph: UInt32]) {
            let groupsTags = Set(FeatureGlyph.features.map(\.tag))
            let tags = found.keys.filter { groupsTags.contains($0) || drawsGroupAlternates($0) }
            for tag in tags.sorted(by: { (FeatureAlternates.rank(of: $0) ?? .max, $0) < (FeatureAlternates.rank(of: $1) ?? .max, $1) }) {
                for entry in found[tag] ?? [] {
                    guard let input = entry.components.first, input != entry.glyph,
                          characters[entry.glyph].map(isPrivateUse) ?? true
                    else { continue }
                    next[input, default: []].append((entry.glyph, tag))
                    into[entry.glyph, default: []].append(input)
                }
            }
        }
    }

    struct Closeness: Comparable {
        let features: Int

        static func < (a: Closeness, b: Closeness) -> Bool { a.features < b.features }
    }

    // Fonts like ABC Repro draw these together anyway, like zero.subs.numr and zero.numr.dnom, as each feature takes every glyph.
    static let exclusiveKinds: [[GlyphGroup]] = [
        [.superscripts, .subscripts, .numerators, .denominators, .ordinals],
        [.initialForms, .medialForms, .finalForms, .isolatedForms],
    ]

    static let spacingTags: Set<String> = ["tnum", "pnum", "case", "lnum", "onum"]

    static let opposites = ["tnum": "pnum", "pnum": "tnum", "onum": "lnum", "lnum": "onum"]

    static func clashes(_ tag: String, with tags: [String]) -> Bool {
        if let opposite = opposites[tag], tags.contains(opposite) { return true }
        if spacingTags.contains(tag) { return tags.contains { exclusiveGroups[$0]?.kind == 0 } }
        guard let group = exclusiveGroups[tag] else { return false }
        if group.kind == 0, tags.contains(where: spacingTags.contains) { return true }
        return tags.contains { exclusiveGroups[$0].map { $0.kind == group.kind && $0.group != group.group } == true }
    }

    private static let exclusiveGroups: [String: (kind: Int, group: GlyphGroup)] = Dictionary(
        features.compactMap { feature in
            exclusiveKinds.firstIndex { $0.contains(feature.group) }.map { (feature.tag, (kind: $0, group: feature.group)) }
        }, uniquingKeysWith: { first, _ in first })

    static func groupAlternates(of group: GlyphGroup, tags groupTags: Set<String>, in found: [String: [GSUBSubstitutions.Entry]],
                                ways: Ways? = nil, characters: [CGGlyph: UInt32], listed own: [FeatureGlyph],
                                names: [String: String], avoiding: Set<String> = []) -> [(FeatureGlyph, of: CGGlyph?, closeness: Closeness)] {
        guard !own.isEmpty || groupTags.contains(where: { found[$0] != nil }) else { return [] }
        let ways = ways ?? Ways(found, characters: characters)
        guard !ways.next.isEmpty else { return [] }
        func next(_ glyph: CGGlyph) -> [(glyph: CGGlyph, tag: String)] {
            guard let edges = ways.next[glyph]?.filter({ edge in
                (group != .smallCaps || edge.tag != "lnum") && (group == .smallCaps || characters[edge.glyph] == nil)
            }), !edges.isEmpty else { return [] }
            // Another feature's step first: a contextual lookup of Small Capitals can draw a stylistic set's small capital from the small capital too, and that one is the set's.
            return edges.filter { !groupTags.contains($0.tag) } + edges.filter { groupTags.contains($0.tag) }
        }
        let fullSize = Set(groupTags.flatMap { found[$0] ?? [] }.compactMap(\.components.first))
        struct Step: Hashable {
            let glyph: CGGlyph
            let small: Bool
        }
        struct Path {
            let character: UInt32
            let tags: [String]
            let through: CGGlyph?
        }
        var paths: [Step: Path] = [:]
        var frontier: [Step] = []
        for glyph in own where ways.next[glyph.glyph] != nil {
            let step = Step(glyph: glyph.glyph, small: true)
            paths[step] = Path(character: glyph.character, tags: glyph.featureTags, through: glyph.glyph)
            frontier.append(step)
        }
        let listed = Set(own.lazy.map(\.glyph))
        var toGroup: [CGGlyph: Int] = [:]
        for tag in groupTags {
            for entry in found[tag] ?? [] { if let input = entry.components.first { toGroup[input] = 0 } }
        }
        var level = Array(toGroup.keys)
        for distance in 1..<FeatureAlternates.chainLength where !level.isEmpty {
            var before: [CGGlyph] = []
            for glyph in level {
                for input in ways.into[glyph] ?? [] where toGroup[input] == nil {
                    toGroup[input] = distance
                    before.append(input)
                }
            }
            level = before
        }
        func reaches(_ glyph: CGGlyph, after count: Int) -> Bool {
            toGroup[glyph].map { count + $0 < FeatureAlternates.chainLength } == true
        }
        let starts = (group == .localizedForms ? [:] : characters).filter { reaches($0.key, after: 0) && !listed.contains($0.key) }.map { glyph, character in
            let group = GlyphGroup.of(character)
            return (key: (group == .uppercase || group == .uppercaseAccents ? 1 : 0, character, glyph), glyph: glyph, character: character)
        }
        for (_, glyph, character) in starts.sorted(by: { $0.key < $1.key }) {
            let step = Step(glyph: glyph, small: false)
            paths[step] = Path(character: character, tags: [], through: nil)
            frontier.append(step)
        }
        var reached: [Step] = []
        for _ in 0..<FeatureAlternates.chainLength {
            var following: [Step] = []
            for step in frontier {
                let path = paths[step]!
                guard path.tags.count < FeatureAlternates.chainLength else { continue }
                for (glyph, tag) in next(step.glyph) where !path.tags.contains(tag) && !avoiding.contains(tag) && !clashes(tag, with: path.tags)
                    && !isLeftOut(tag, of: path.character) {
                    let to = Step(glyph: glyph, small: step.small || groupTags.contains(tag))
                    guard paths[to] == nil, to.small || reaches(glyph, after: path.tags.count + 1) else { continue }
                    paths[to] = Path(character: path.character, tags: path.tags + [tag],
                                     through: path.through ?? (listed.contains(glyph) ? glyph : nil))
                    following.append(to)
                    if to.small, !listed.contains(glyph), !fullSize.contains(glyph) { reached.append(to) }
                }
            }
            frontier = following
        }
        var ownGlyphs: [UInt32: CGGlyph] = [:]
        for glyph in own where ownGlyphs[glyph.character] == nil { ownGlyphs[glyph.character] = glyph.glyph }
        func ownGlyph(of character: UInt32) -> CGGlyph? {
            guard group != .localizedForms else { return nil }
            if let glyph = ownGlyphs[character] { return glyph }
            guard group == .smallCaps else { return nil }
            let lowercase = Unicode.Scalar(character).map { Array(String(Character($0)).lowercased().unicodeScalars) } ?? []
            return lowercase.count == 1 ? ownGlyphs[lowercase[0].value] : nil
        }
        let alternates = reached.map { step -> (FeatureGlyph, of: CGGlyph?, closeness: Closeness) in
            let path = paths[step]!
            var others: [String] = []
            for tag in path.tags where !groupTags.contains(tag) && !others.contains(tag) { others.append(tag) }
            others = others.enumerated().sorted { a, b in
                (FeatureAlternates.rank(of: a.element) ?? 20, a.offset) < (FeatureAlternates.rank(of: b.element) ?? 20, b.offset)
            }.map(\.element)
            let glyph = FeatureGlyph(glyph: step.glyph, character: path.character, feature: path.tags.first { groupTags.contains($0) }!,
                                     alongWith: others, alongWithNames: others.map { FeatureAlternates.name(of: $0, in: names) },
                                     isAlternate: true)
            return (glyph, path.through ?? ownGlyph(of: path.character),
                    Closeness(features: path.tags.count))
        }
        var ranks: [String: Int] = [:]
        let ordered = alternates.map { alternate in
            (order: alternate.0.alongWith.map { tag in
                if let rank = ranks[tag] { return rank }
                let rank = FeatureAlternates.rank(of: tag) ?? (tag == "locl" ? 20 : 21)
                ranks[tag] = rank
                return rank
            }, alternate: alternate)
        }
        return ordered.sorted { a, b in
            if a.order != b.order { return a.order.lexicographicallyPrecedes(b.order) }
            let (x, y) = (a.alternate.0, b.alternate.0)
            if x.alongWith != y.alongWith { return x.alongWith.lexicographicallyPrecedes(y.alongWith) }
            return x.glyph < y.glyph
        }.map(\.alternate)
    }

    static func letterOrder(of character: UInt32) -> (GlyphGroup, UInt32, UInt32, UInt32, Int, UInt32) {
        let group: GlyphGroup = switch GlyphGroup.of(character) ?? .graphical {
        case .uppercase, .lowercase, .uppercaseAccents, .lowercaseAccents, .phoneticLetters: .lowercase
        case let other: other
        }
        let text = Unicode.Scalar(character).map { String(Character($0)) } ?? ""
        let lower = text.lowercased()
        let own = lower == text && Unicode.Scalar(character)?.properties.isUppercase == true ? text.decomposedStringWithCompatibilityMapping.lowercased() : lower
        let lowercase = own.unicodeScalars.first?.value ?? character
        let (base, kind, letter, _, _) = GlyphSection.letterOrder(of: lowercase)
        return (group, base, kind, letter, lowercase == character ? 0 : 1, character)
    }

    static func tabularFigures(in found: [String: [GSUBSubstitutions.Entry]], characters: [CGGlyph: UInt32]) -> [FeatureGlyph] {
        let tabular = found["tnum"] ?? []
        func drawn(by entries: [GSUBSubstitutions.Entry]) -> [CGGlyph: UInt32] {
            entries.reduce(into: [:]) { drawn, entry in
                if let input = entry.components.first, let character = characters[input], characters[entry.glyph] == nil {
                    drawn[entry.glyph] = character
                }
            }
        }
        let tabularFor = drawn(by: tabular)
        return figureStyles.flatMap { style -> [FeatureGlyph] in
            let styled = found[style] ?? []
            let styledFor = drawn(by: styled)
            let entries = tabular.map { ($0, styledFor) } + styled.map { ($0, tabularFor) }
            return entries.compactMap { entry, from -> FeatureGlyph? in
                guard let input = entry.components.first, let character = from[input], characters[entry.glyph] == nil,
                      entry.glyph != input
                else { return nil }
                return FeatureGlyph(glyph: entry.glyph, character: character, feature: "tnum", alongWith: [style],
                                    isAlternate: !FeatureAlternates.figureStyles.contains(style))
            }
            .sorted { $0.character < $1.character }
        }
    }
}

public enum PageSubstitutions {
    public struct Result: Sendable {
        public let ligatures: [LigatureGroup]
        public let features: [FeatureGlyph]
        public let alternates: [UInt32: [FeatureAlternate]]
        public let privateUse: PrivateUseNames
    }

    public struct GSUBData: Sendable {
        fileprivate let ligatures: [String: [GSUBSubstitutions.Entry]]
        fileprivate let features: [String: [GSUBSubstitutions.Entry]]
        fileprivate let alternates: [String: [GSUBSubstitutions.Entry]]
        fileprivate let localized: [(languages: [String], entries: [GSUBSubstitutions.Entry])]
        fileprivate let localizedLigatures: [CGGlyph: [String]]
        fileprivate let needed: Set<CGGlyph>
        fileprivate let sharedNeeded: Set<CGGlyph>
    }

    public static func readGSUB(ownFont: CTFont?) -> GSUBData? {
        guard let ownFont, let table = CTFontCopyTable(ownFont, CTFontTableTag(kCTFontTableGSUB), []) as Data? else { return nil }
        let ligatureTags = Set(LigatureGroup.features.map(\.tag).filter { !LigatureGroup.isAlternate($0) })
        let featureTags = Set(FeatureGlyph.features.map(\.tag)).union(FeatureGlyph.figureStyles)
        let featureRead = GSUBSubstitutions.read(table) { featureTags.contains($0) || FeatureGlyph.drawsGroupAlternates($0) }
        let ligatureFound = GSUBSubstitutions.read(table, features: ligatureTags)
            .merging(featureRead.filter { LigatureGroup.isAlternate($0.key) }) { $1 }
            .mapValues { $0.filter { $0.components.count >= 2 } }
            .filter { !$0.value.isEmpty }
        let featureFound = featureRead
            .mapValues { $0.filter { $0.components.count == 1 } }
            .filter { !$0.value.isEmpty }
        let alternateFound = featureFound.filter { FeatureAlternates.rank(of: $0.key) != nil }
        var needed = LigatureGroup.neededGlyphs(ligatureFound)
        for entries in featureFound.values {
            for entry in entries {
                needed.insert(entry.glyph)
                needed.formUnion(entry.components)
            }
        }
        let byLanguage = featureFound["locl"] == nil && ligatureFound["locl"] == nil ? [] : GSUBSubstitutions.readByLanguage(table, feature: "locl")
        let localized = featureFound["locl"] == nil ? [] : byLanguage.map { (languages: $0.languages, entries: $0.entries.filter { $0.components.count == 1 }) }
        var localizedLigatures: [CGGlyph: [String]] = [:]
        for (languages, entries) in byLanguage {
            for entry in entries where entry.components.count >= 2 {
                localizedLigatures[entry.glyph, default: []] += languages.filter { !localizedLigatures[entry.glyph, default: []].contains($0) }
            }
        }
        let sharedNeeded = localized.isEmpty ? Set<CGGlyph>() : Set(localized.flatMap { $0.entries.compactMap(\.components.first) })
        return GSUBData(ligatures: ligatureFound, features: featureFound, alternates: alternateFound,
                        localized: localized, localizedLigatures: localizedLigatures, needed: needed, sharedNeeded: sharedNeeded)
    }

    public static func resolve(_ gsub: GSUBData?, ownFont: CTFont?, font: CTFont, coverage: ScalarRanges) -> Result {
        let pua = GlyphSection.collectPrivateUse(in: font, coverage: coverage)
        guard let ownFont, let gsub else {
            let characters = pua.needed.isEmpty ? [:] : LigatureGroup.characterGlyphs(of: font, needed: pua.needed)
            return Result(ligatures: [], features: [], alternates: [:],
                          privateUse: GlyphSection.resolvePrivateUse(pua, characters: characters))
        }
        let (characters, shared) = LigatureGroup.characterMaps(of: ownFont, firstNeeded: gsub.needed.union(pua.needed), allNeeded: gsub.sharedNeeded)
        let names = gsub.features.isEmpty && gsub.alternates.isEmpty ? [:] : FeatureAlternates.names(in: ownFont)
        let features = gsub.features.isEmpty ? [] : FeatureGlyph.resolve(
            gsub.features, characters: characters, names: names, localized: gsub.localized, shared: shared,
            sets: FeatureGlyph.featureSets(in: gsub.features, names: names)
        )
        let alternates = gsub.alternates.isEmpty ? [:] : FeatureAlternates.resolve(gsub.alternates, characters: characters, excluding: [], names: names)
        let tiles = Set(features.map(\.glyph)).union(alternates.values.lazy.flatMap { $0.map(\.glyph) })
        let ligatures: [LigatureGroup] = gsub.ligatures.isEmpty ? [] : LigatureGroup.resolve(gsub.ligatures, characters: characters, languages: gsub.localizedLigatures)
            .compactMap { group -> LigatureGroup? in
                guard LigatureGroup.isAlternate(group.tag) else { return group }
                let left = group.ligatures.filter { !tiles.contains($0.glyph) }
                return left.isEmpty ? nil : LigatureGroup(tag: group.tag, ligatures: left)
            }
        let privateUse = GlyphSection.resolvePrivateUse(pua, characters: characters)
        return Result(ligatures: ligatures, features: features, alternates: alternates, privateUse: privateUse)
    }
}
