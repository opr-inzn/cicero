import CoreGraphics
import Foundation

struct FeatureRules {
    struct Pair: Hashable {
        let glyphs: [CGGlyph]
        let results: [[CGGlyph]]
    }

    var code = ""
    var pairs: [Pair] = []

    static func read(_ table: Data, tag: String, isPositioning: Bool, name: @escaping (CGGlyph) -> String,
                     comment: @escaping (CGGlyph) -> String?) -> FeatureRules {
        let writer = Writer(reader: GSUBSubstitutions.Reader(bytes: [UInt8](table)), isPositioning: isPositioning, name: name, comment: comment)
        return writer.write(tag)
    }

    // Security: a few kilobytes of a hostile font can ask for billions of rules, so every loop here spends steps and every line spends characters.
    private final class Writer {
        struct Lookup {
            var lines: [String] = []
            var pairs: [Pair] = []
            var nested: [Int] = []
        }

        struct Use {
            let script: String
            let language: String?
            let lookups: [Int]
        }

        let reader: GSUBSubstitutions.Reader
        let isPositioning: Bool
        let name: (CGGlyph) -> String
        let comment: (CGGlyph) -> String?
        private var stepsLeft = 1_000_000
        private var charactersLeft = 400_000
        private var isCut = false
        private var classes: [[CGGlyph]: String] = [:]
        private var classLines: [String] = []
        private var lookups: [Int: Lookup] = [:]

        private var verb: String { isPositioning ? "pos" : "sub" }

        init(reader: GSUBSubstitutions.Reader, isPositioning: Bool, name: @escaping (CGGlyph) -> String, comment: @escaping (CGGlyph) -> String?) {
            self.reader = reader
            self.isPositioning = isPositioning
            self.name = name
            self.comment = comment
        }

        private func step(_ count: Int = 1) -> Bool {
            stepsLeft -= count
            if stepsLeft <= 0 || charactersLeft <= 0 { isCut = true }
            return !isCut
        }

        private func add(_ line: String, to lookup: inout Lookup) {
            guard !isCut else { return }
            charactersLeft -= line.utf8.count
            lookup.lines.append(line)
        }

        // MARK: - Feature

        func write(_ tag: String) -> FeatureRules {
            let uses = self.uses(of: tag)
            guard !uses.isEmpty else { return FeatureRules() }
            let wanted = Set(uses.flatMap(\.lookups)).sorted()
            var order: [Int] = []
            var nested = Set<Int>()
            func visit(_ index: Int, depth: Int) {
                guard lookups[index] == nil, depth < 64, step() else { return }
                lookups[index] = Lookup()
                let lookup = read(index)
                lookups[index] = lookup
                for inner in lookup.nested {
                    nested.insert(inner)
                    visit(inner, depth: depth + 1)
                }
                order.append(index)
            }
            for index in wanted { visit(index, depth: 0) }
            let direct = wanted.filter { lookups[$0] != nil }
            guard order.contains(where: { !lookups[$0]!.lines.isEmpty }) else { return FeatureRules() }

            let isUniform = uses.allSatisfy { $0.lookups == uses[0].lookups }
            var blocks: [String] = []
            var defined = Set<Int>()
            for index in order where nested.contains(index) || !isUniform || tag == "aalt" {
                blocks.append(block(index, indent: ""))
                defined.insert(index)
            }
            var body = ["    # \(isPositioning ? "GPOS" : "GSUB"), scripts: \(Self.scripts(in: uses))"]
            if isUniform {
                let isOnly = direct.count == 1
                for index in direct {
                    if defined.contains(index) {
                        body.append("    lookup \(Self.label(index));")
                    } else if isOnly {
                        body += lookups[index]!.lines.map { "    \($0)" }
                    } else {
                        body.append(block(index, indent: "    "))
                    }
                }
            } else {
                var script: String?
                for use in uses {
                    if use.script != script { body.append("    script \(use.script);") }
                    script = use.script
                    if let language = use.language { body.append("    language \(language) exclude_dflt;") }
                    body += use.lookups.filter { lookups[$0] != nil }.map { "    lookup \(Self.label($0));" }
                }
            }
            if isCut { body.append("    # The font has more rules than fit here.") }
            blocks.append("feature \(tag) {\n\(body.joined(separator: "\n"))\n} \(tag);")
            if !classLines.isEmpty { blocks.insert(classLines.joined(separator: "\n"), at: 0) }
            var seen = Set<Pair>()
            let pairs = order.sorted().flatMap { lookups[$0]!.pairs }.filter { seen.insert($0).inserted }
            return FeatureRules(code: blocks.joined(separator: "\n\n"), pairs: pairs)
        }

        private static func label(_ index: Int) -> String { "lookup_\(index)" }

        private func block(_ index: Int, indent: String) -> String {
            let label = Self.label(index)
            return (["\(indent)lookup \(label) {"] + lookups[index]!.lines.map { "\(indent)    \($0)" } + ["\(indent)} \(label);"]).joined(separator: "\n")
        }

        private static func scripts(in uses: [Use]) -> String {
            var scripts: [(script: String, languages: [String], hasDefault: Bool)] = []
            for use in uses {
                if scripts.last?.script != use.script { scripts.append((use.script, [], false)) }
                if let language = use.language { scripts[scripts.count - 1].languages.append(language) } else { scripts[scripts.count - 1].hasDefault = true }
            }
            return scripts.map { $0.hasDefault || $0.languages.isEmpty ? $0.script : "\($0.script) (\($0.languages.joined(separator: " ")))" }.joined(separator: ", ")
        }

        private func uses(of tag: String) -> [Use] {
            guard let scriptList = reader.u16(4), let featureList = reader.u16(6) else { return [] }
            var records: [Int: [Int]] = [:]
            for record in 0..<(reader.u16(featureList) ?? 0) {
                guard step() else { break }
                let at = featureList + 2 + record * 6
                guard reader.tag(at) == tag, let offset = reader.u16(at + 4) else { continue }
                let feature = featureList + offset
                records[record] = (0..<(reader.u16(feature + 2) ?? 0)).compactMap { step() ? reader.u16(feature + 4 + $0 * 2) : nil }
            }
            guard !records.isEmpty else { return [] }
            func lookups(of system: Int) -> [Int]? {
                var features: [Int] = []
                if let required = reader.u16(system + 2), required != 0xFFFF { features.append(required) }
                features += (0..<(reader.u16(system + 4) ?? 0)).compactMap { step() ? reader.u16(system + 6 + $0 * 2) : nil }
                let found = features.compactMap { records[$0] }
                return found.isEmpty ? nil : Set(found.joined()).sorted()
            }
            var uses: [Use] = []
            for script in 0..<(reader.u16(scriptList) ?? 0) {
                guard step() else { break }
                let at = scriptList + 2 + script * 6
                guard let name = reader.tag(at)?.trimmingCharacters(in: .whitespaces), let offset = reader.u16(at + 4) else { continue }
                let start = scriptList + offset
                if let system = reader.u16(start), system != 0, let found = lookups(of: start + system) {
                    uses.append(Use(script: name, language: nil, lookups: found))
                }
                for language in 0..<(reader.u16(start + 2) ?? 0) {
                    guard step() else { break }
                    let at = start + 4 + language * 6
                    guard let language = reader.tag(at)?.trimmingCharacters(in: .whitespaces), let system = reader.u16(at + 4),
                          let found = lookups(of: start + system) else { continue }
                    uses.append(Use(script: name, language: language, lookups: found))
                }
            }
            return uses
        }

        // MARK: - Lookups

        private func read(_ index: Int) -> Lookup {
            var result = Lookup()
            guard let list = reader.u16(8), index < reader.u16(list) ?? 0, let offset = reader.u16(list + 2 + index * 2) else { return result }
            let start = list + offset
            guard let type = reader.u16(start), let flag = reader.u16(start + 2), let count = reader.u16(start + 4) else { return result }
            if let flags = flags(flag, filteringSet: reader.u16(start + 6 + count * 2)) { result.lines.append(flags) }
            for subtable in 0..<count {
                guard step() else { break }
                guard let offset = reader.u16(start + 6 + subtable * 2) else { continue }
                var at = start + offset, type = type
                if type == (isPositioning ? 9 : 7) {
                    guard let inner = reader.u16(at + 2), let offset = reader.u32(at + 4) else { continue }
                    at += offset
                    type = inner
                }
                if isPositioning { position(at, type: type, into: &result) } else { substitute(at, type: type, into: &result) }
            }
            return result
        }

        private func flags(_ flag: Int, filteringSet: Int?) -> String? {
            var names = [(1, "RightToLeft"), (2, "IgnoreBaseGlyphs"), (4, "IgnoreLigatures"), (8, "IgnoreMarks")].filter { flag & $0.0 != 0 }.map(\.1)
            if names.isEmpty { names = ["0"] }
            var note = ""
            if flag & 0x10 != 0, let filteringSet { note = "  # with the font’s mark filtering set \(filteringSet)" }
            if flag >> 8 != 0 { note = "  # with the font’s mark class \(flag >> 8)" }
            return flag == 0 ? nil : "lookupflag \(names.joined(separator: " "));\(note)"
        }

        private func substitute(_ start: Int, type: Int, into lookup: inout Lookup) {
            guard let format = reader.u16(start) else { return }
            switch type {
            case 1:
                for (index, glyph) in coverage(at: start, 2).enumerated() {
                    guard step() else { return }
                    let value = format == 1 ? reader.u16(start + 4).map { (Int(glyph) + $0) & 0xFFFF }
                        : index < reader.u16(start + 4) ?? 0 ? reader.u16(start + 6 + index * 2) : nil
                    guard let value else { continue }
                    replace([glyph], with: [CGGlyph(value)], into: &lookup)
                }
            case 2, 3:
                for (index, glyph) in coverage(at: start, 2).enumerated() where index < reader.u16(start + 4) ?? 0 {
                    guard step(), let offset = reader.u16(start + 6 + index * 2) else { return }
                    let results = glyphs(start + offset + 2, count: reader.u16(start + offset) ?? 0)
                    if type == 2 {
                        replace([glyph], with: results, into: &lookup)
                    } else if !results.isEmpty {
                        add("sub \(name(glyph)) from [\(names(results))];\(note(glyph))", to: &lookup)
                        lookup.pairs.append(Pair(glyphs: [glyph], results: results.map { [$0] }))
                    }
                }
            case 4:
                for (index, first) in coverage(at: start, 2).enumerated() where index < reader.u16(start + 4) ?? 0 {
                    guard step(), let offset = reader.u16(start + 6 + index * 2) else { return }
                    let set = start + offset
                    for ligature in 0..<(reader.u16(set) ?? 0) {
                        guard step() else { return }
                        guard let offset = reader.u16(set + 2 + ligature * 2), let result = reader.u16(set + offset),
                              let count = reader.u16(set + offset + 2), count >= 1 else { continue }
                        let rest = glyphs(set + offset + 4, count: count - 1)
                        guard rest.count == count - 1 else { continue }
                        replace([first] + rest, with: [CGGlyph(result)], into: &lookup)
                    }
                }
            case 5, 6:
                context(start, format: format, isChained: type == 6, into: &lookup)
            case 8:
                let input = coverage(at: start, 2)
                guard let backtrack = reader.u16(start + 4) else { return }
                let before = coverages(start + 6, count: backtrack, in: start)
                let lookaheads = start + 6 + backtrack * 2
                guard let lookahead = reader.u16(lookaheads) else { return }
                let after = coverages(lookaheads + 2, count: lookahead, in: start)
                let at = lookaheads + 2 + lookahead * 2
                let results = glyphs(at + 2, count: reader.u16(at) ?? 0)
                guard !input.isEmpty, input.count == results.count else { return }
                let parts = before.reversed().map(set) + ["\(list(input))'"] + after.map(set)
                add("rsub \(parts.joined(separator: " ")) by \(list(results));", to: &lookup)
                lookup.pairs += zip(input, results).map { Pair(glyphs: [$0], results: [[$1]]) }
            default:
                break
            }
        }

        private func replace(_ glyphs: [CGGlyph], with results: [CGGlyph], into lookup: inout Lookup) {
            let result = results.isEmpty ? "NULL" : names(results)
            add("sub \(names(glyphs)) by \(result);\(glyphs.count == 1 ? note(glyphs[0]) : "")", to: &lookup)
            if !results.isEmpty, glyphs != results { lookup.pairs.append(Pair(glyphs: glyphs, results: [results])) }
        }

        private func note(_ glyph: CGGlyph) -> String { comment(glyph).map { "  # \($0)" } ?? "" }

        // MARK: - Positioning

        private func position(_ start: Int, type: Int, into lookup: inout Lookup) {
            guard let format = reader.u16(start) else { return }
            switch type {
            case 1:
                guard let valueFormat = reader.u16(start + 4) else { return }
                let covered = coverage(at: start, 2)
                if format == 1 {
                    if !covered.isEmpty { add("pos \(set(covered)) \(value(start + 6, valueFormat));", to: &lookup) }
                    return
                }
                for (index, glyph) in covered.enumerated() where index < reader.u16(start + 6) ?? 0 {
                    guard step() else { return }
                    add("pos \(name(glyph)) \(value(start + 8 + index * size(of: valueFormat), valueFormat));", to: &lookup)
                }
            case 2:
                guard let first = reader.u16(start + 4), let second = reader.u16(start + 6) else { return }
                let covered = coverage(at: start, 2)
                func pair(_ a: String, _ b: String, at: Int) {
                    if second == 0 {
                        add("pos \(a) \(b) \(value(at, first));", to: &lookup)
                    } else {
                        add("pos \(a) \(value(at, first)) \(b) \(value(at + size(of: first), second));", to: &lookup)
                    }
                }
                let recordSize = size(of: first) + size(of: second)
                if format == 1 {
                    for (index, glyph) in covered.enumerated() where index < reader.u16(start + 8) ?? 0 {
                        guard step(), let offset = reader.u16(start + 10 + index * 2) else { return }
                        for record in 0..<(reader.u16(start + offset) ?? 0) {
                            guard step() else { return }
                            let at = start + offset + 2 + record * (2 + recordSize)
                            if let other = reader.u16(at) { pair(name(glyph), name(CGGlyph(other)), at: at + 2) }
                        }
                    }
                    return
                }
                guard let firstClasses = reader.u16(start + 8), let secondClasses = reader.u16(start + 10),
                      let firstCount = reader.u16(start + 12), let secondCount = reader.u16(start + 14) else { return }
                let left = classed(start + firstClasses, covering: covered), right = classed(start + secondClasses)
                for one in 0..<firstCount {
                    for two in 0..<secondCount {
                        guard step() else { return }
                        let at = start + 16 + (one * secondCount + two) * recordSize
                        guard (0..<recordSize / 2).contains(where: { reader.u16(at + $0 * 2) ?? 0 != 0 }), let a = left[one] else { continue }
                        if let b = right[two] {
                            pair(set(a), set(b), at: at)
                        } else if two == 0 {
                            add("# Left out: \(set(a)) before every glyph of no class", to: &lookup)
                        }
                    }
                }
            case 7, 8:
                context(start, format: format, isChained: type == 8, into: &lookup)
            case 3:
                add("# Cursive attachment, not written out", to: &lookup)
            case 4, 5, 6:
                add("# Mark attachment, not written out", to: &lookup)
            default:
                break
            }
        }

        private func size(of format: Int) -> Int { (format & 0xFF).nonzeroBitCount * 2 }

        private func value(_ start: Int, _ format: Int) -> String {
            var at = start
            let values = (0..<4).map { bit -> Int in
                guard format & 1 << bit != 0 else { return 0 }
                defer { at += 2 }
                return Int(Int16(truncatingIfNeeded: reader.u16(at) ?? 0))
            }
            return format & 0b1011 == 0 ? "\(values[2])" : "<\(values.map(String.init).joined(separator: " "))>"
        }

        // MARK: - Contexts

        private func context(_ start: Int, format: Int, isChained: Bool, into lookup: inout Lookup) {
            switch format {
            case 1, 2:
                let covered = coverage(at: start, 2)
                var classes: [[Int: [CGGlyph]]] = []
                if format == 2 {
                    classes = (0..<(isChained ? 3 : 1)).map { index in
                        reader.u16(start + 4 + index * 2).map { $0 == 0 ? [:] : classed(start + $0) } ?? [:]
                    }
                }
                let input = isChained ? 1 : 0
                let firsts = format == 2 ? reader.u16(start + 4 + input * 2).map { classed(start + $0, covering: covered) } ?? [:] : [:]
                func glyphs(_ value: Int, _ part: Int) -> [CGGlyph]? {
                    format == 1 ? [CGGlyph(value)] : classes[part][value]
                }
                let sets = start + (format == 1 ? 4 : isChained ? 10 : 6)
                for index in 0..<(reader.u16(sets) ?? 0) {
                    guard step() else { return }
                    guard let offset = reader.u16(sets + 2 + index * 2), offset != 0 else { continue }
                    let first = format == 1 ? (index < covered.count ? [covered[index]] : nil) : firsts[index]
                    guard let first, !first.isEmpty else { continue }
                    let ruleSet = start + offset
                    for rule in 0..<(reader.u16(ruleSet) ?? 0) {
                        guard step() else { return }
                        guard let offset = reader.u16(ruleSet + 2 + rule * 2) else { continue }
                        var at = ruleSet + offset
                        func values(_ count: Int) -> [Int] {
                            defer { at += count * 2 }
                            return (0..<count).compactMap { step() ? reader.u16(at + $0 * 2) : nil }
                        }
                        func count() -> Int {
                            defer { at += 2 }
                            return reader.u16(at) ?? 0
                        }
                        var before: [[CGGlyph]?] = [], after: [[CGGlyph]?] = [], rest: [[CGGlyph]?], records: Int
                        if isChained {
                            before = values(count()).map { glyphs($0, 0) }
                            rest = values(max(0, count() - 1)).map { glyphs($0, 1) }
                            after = values(count()).map { glyphs($0, 2) }
                            records = count()
                        } else {
                            let length = count()
                            records = count()
                            rest = values(max(0, length - 1)).map { glyphs($0, 0) }
                        }
                        guard !(before + rest + after).contains(where: { $0 == nil }) else {
                            add("# Left out: a rule for every glyph of no class", to: &lookup)
                            continue
                        }
                        write(before: before.compactMap { $0 }, input: [first] + rest.compactMap { $0 }, after: after.compactMap { $0 },
                              records: at, count: records, into: &lookup)
                    }
                }
            case 3:
                var before: [[CGGlyph]] = [], after: [[CGGlyph]] = []
                var at = start + 2
                if isChained {
                    guard let count = reader.u16(at) else { return }
                    before = coverages(at + 2, count: count, in: start)
                    at += 2 + count * 2
                }
                guard let count = reader.u16(at) else { return }
                let input = coverages(at + (isChained ? 2 : 4), count: count, in: start)
                var records = isChained ? 0 : reader.u16(at + 2) ?? 0
                at += (isChained ? 2 : 4) + count * 2
                if isChained {
                    guard let count = reader.u16(at) else { return }
                    after = coverages(at + 2, count: count, in: start)
                    at += 2 + count * 2
                    records = reader.u16(at) ?? 0
                    at += 2
                }
                write(before: before, input: input, after: after, records: at, count: records, into: &lookup)
            default:
                break
            }
        }

        private func write(before: [[CGGlyph]], input: [[CGGlyph]], after: [[CGGlyph]], records: Int, count: Int, into lookup: inout Lookup) {
            guard !(before + input + after).contains(where: \.isEmpty), !input.isEmpty else { return }
            var applied: [Int: [Int]] = [:]
            for record in 0..<count {
                guard step(), let sequence = reader.u16(records + record * 4), let index = reader.u16(records + record * 4 + 2) else { return }
                applied[sequence, default: []].append(index)
                lookup.nested.append(index)
            }
            let marked = input.enumerated().map { index, glyphs in
                (["\(set(glyphs))'"] + (applied[index] ?? []).map { "lookup \(Self.label($0))" }).joined(separator: " ")
            }
            let parts = before.reversed().map(set) + marked + after.map(set)
            add("\(applied.isEmpty ? "ignore " : "")\(verb) \(parts.joined(separator: " "));", to: &lookup)
        }

        // MARK: - Glyph sets

        private func coverage(at start: Int, _ field: Int) -> [CGGlyph] {
            guard let offset = reader.u16(start + field) else { return [] }
            return coverage(start + offset)
        }

        private func coverage(_ start: Int) -> [CGGlyph] {
            guard step() else { return [] }
            let glyphs = reader.coverage(start)
            return step(glyphs.count / 8) ? glyphs : []
        }

        private func coverages(_ at: Int, count: Int, in start: Int) -> [[CGGlyph]] {
            (0..<count).map { index in
                guard step(), let offset = reader.u16(at + index * 2) else { return [] }
                return coverage(start + offset)
            }
        }

        private func glyphs(_ at: Int, count: Int) -> [CGGlyph] {
            guard step(count) else { return [] }
            return (0..<count).compactMap { reader.u16(at + $0 * 2) }.map(CGGlyph.init)
        }

        private func classed(_ start: Int, covering covered: [CGGlyph]? = nil) -> [Int: [CGGlyph]] {
            var classOf: [CGGlyph: Int] = [:]
            switch reader.u16(start) {
            case 1:
                guard let first = reader.u16(start + 2), let count = reader.u16(start + 4), step(count / 8 + 1) else { return [:] }
                for index in 0..<count where first + index <= 0xFFFF {
                    if let value = reader.u16(start + 6 + index * 2) { classOf[CGGlyph(first + index)] = value }
                }
            case 2:
                for range in 0..<(reader.u16(start + 2) ?? 0) {
                    let at = start + 4 + range * 6
                    guard let first = reader.u16(at), let last = reader.u16(at + 2), let value = reader.u16(at + 4), first <= last,
                          step((last - first) / 8 + 1) else { break }
                    for glyph in first...last { classOf[CGGlyph(glyph)] = value }
                }
            default:
                break
            }
            guard let covered else { return Dictionary(grouping: classOf.keys.sorted()) { classOf[$0]! }.filter { $0.key != 0 } }
            return Dictionary(grouping: covered) { classOf[$0] ?? 0 }
        }

        private func list(_ glyphs: [CGGlyph]) -> String {
            glyphs.count == 1 ? name(glyphs[0]) : "[\(names(glyphs))]"
        }

        private func names(_ glyphs: [CGGlyph]) -> String {
            var result = ""
            for glyph in glyphs {
                guard !isCut else { break }
                let name = name(glyph)
                charactersLeft -= name.utf8.count + 1
                if charactersLeft <= 0 { isCut = true }
                result += result.isEmpty ? name : " \(name)"
            }
            return result
        }

        private func set(_ glyphs: [CGGlyph]) -> String {
            guard glyphs.count > 6 else { return list(glyphs) }
            if let label = classes[glyphs] { return label }
            let label = "@class_\(classes.count + 1)"
            let line = "\(label) = \(list(glyphs));"
            guard !isCut else { return label }
            classes[glyphs] = label
            classLines.append(line)
            return label
        }
    }
}
