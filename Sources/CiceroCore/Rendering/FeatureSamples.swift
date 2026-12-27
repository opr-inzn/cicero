import CoreText
import Foundation

public struct FeatureSample: Hashable, Sendable {
    public let text: String
    public let off: [FeatureSetting]
    public let on: [FeatureSetting]
    public var focus: Range<Int>? = nil
    public var lead: String? = nil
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
        let notdef = CTFontCreatePathForGlyph(base, 0, nil)
        let cgFont = CTFontCopyGraphicsFont(base, nil)
        var missingCache: [CGGlyph: Bool] = [0: true]
        func isMissing(_ glyph: CGGlyph) -> Bool {
            if let cached = missingCache[glyph] { return cached }
            let missing: Bool
            if let glyphName = cgFont.name(for: glyph) as String?, missingNames.contains(glyphName) {
                missing = true
            } else if let notdef, let path = CTFontCreatePathForGlyph(base, glyph, nil), path == notdef {
                missing = true
            } else {
                missing = false
            }
            missingCache[glyph] = missing
            return missing
        }
        var gsubEntries: [String: [GSUBSubstitutions.Entry]]?
        var gsubCharacters: [CGGlyph: [UInt32]]?
        func gsubCandidates(for tag: String) -> [Candidate] {
            if gsubEntries == nil {
                let tags = Set(shown.compactMap(\.choice.tag))
                if !tags.isEmpty, let table = CTFontCopyTable(base, CTFontTableTag(kCTFontTableGSUB), []) as Data? {
                    let found = GSUBSubstitutions.read(table, features: tags, keepsContext: true)
                    gsubEntries = found
                    var needed = Set<CGGlyph>()
                    for entries in found.values {
                        for entry in entries {
                            needed.formUnion(entry.components)
                            for choices in entry.before + entry.after { needed.formUnion(choices) }
                        }
                    }
                    gsubCharacters = needed.isEmpty ? [:] : LigatureGroup.allCharacters(of: base, needed: needed)
                } else {
                    gsubEntries = [:]
                    gsubCharacters = [:]
                }
            }
            guard let entries = gsubEntries?[tag], let characters = gsubCharacters else { return [] }
            var seen = Set<Candidate>()
            var result: [Candidate] = []
            for entry in entries where !entry.components.isEmpty {
                let before = entry.before.map { scalar(for: $0, characters, allowsSpace: true) }
                let own = entry.components.map { scalar(for: [$0], characters, allowsSpace: false) }
                let after = entry.after.map { scalar(for: $0, characters, allowsSpace: true) }
                guard !(before + own + after).contains(nil) else { continue }
                var text = ""
                text.unicodeScalars.append(contentsOf: before.compactMap { $0 })
                let start = text.utf16.count
                text.unicodeScalars.append(contentsOf: own.compactMap { $0 })
                let end = text.utf16.count
                text.unicodeScalars.append(contentsOf: after.compactMap { $0 })
                let candidate = Candidate(text: text, focus: before.isEmpty && after.isEmpty ? nil : start..<end)
                if seen.insert(candidate).inserted { result.append(candidate) }
            }
            return result
        }
        var fonts: [[FeatureSetting]: CTFont?] = [[]: base]
        func font(_ features: [FeatureSetting]) -> CTFont? {
            if let font = fonts[features] { return font }
            let made = FontLoader.shared.font(face, size: 12, features: features, cached: false)
            let font = CTFontCopyPostScriptName(made) as String == name ? made : nil
            fonts[features] = font
            return font
        }
        var plain: [String: Drawing?] = [:]
        var featured: [String: Drawing?] = [:]
        var budget = shapingBudget
        func drawing(_ text: String, _ features: [FeatureSetting]) -> Drawing? {
            let key = features.isEmpty ? text : "\(text) \(features.map(\.key))"
            if let drawn = features.isEmpty ? plain[key] : featured[key] { return drawn }
            guard budget > 0 else { return nil }
            budget -= 1
            let drawn = font(features).flatMap { Self.drawing(text, in: $0, named: name) }
            if features.isEmpty { plain[key] = drawn } else { featured[key] = drawn }
            return drawn
        }
        var others: [String]?
        var samples: [String: FeatureSample] = [:]
        for (control, choice) in shown.map({ ($0.control, $0.choice) }) {
            guard !Task.isCancelled else { return nil }
            if isSkipped(choice, in: control) { continue }
            featured.removeAll(keepingCapacity: true)
            let on = control.choosing(choice, in: [])
            let offs = ([control.choices[0]] + control.choices.dropFirst().filter { $0.id != choice.id }).map { control.choosing($0, in: []) }
            let first = preferred(for: choice)
            let texts = candidates(named: control.isSwitch ? control.name : choice.name).filter { !first.contains($0) }
            guard font(on) != nil else { return nil }
            func search(_ texts: [String], spacing: Bool) -> FeatureSample? {
                search(texts.map { Candidate(text: $0, focus: nil) }, spacing: spacing)
            }
            func search(_ candidates: [Candidate], spacing: Bool) -> FeatureSample? {
                for off in offs where off != on {
                    for (index, candidate) in candidates.enumerated() {
                        if index % 64 == 0, Task.isCancelled || budget <= 0 { return nil }
                        guard let before = drawing(candidate.text, off), let after = drawing(candidate.text, on),
                              !after.glyphs.contains(where: isMissing) else { continue }
                        if let focus = candidate.focus {
                            let was = before.part(in: focus), now = after.part(in: focus)
                            let edges = [focus.lowerBound] + (focus.upperBound < candidate.text.utf16.count ? [focus.upperBound] : [])
                            guard !was.isEmpty, !now.isEmpty, was != now,
                                  edges.allSatisfy({ before.indices.contains($0) && after.indices.contains($0) }) else { continue }
                        } else if spacing ? before == after : before.shape == after.shape {
                            continue
                        }
                        return FeatureSample(text: candidate.text, off: off, on: on, focus: candidate.focus)
                    }
                }
                return nil
            }
            if let sample = search(first, spacing: true) ?? search(texts, spacing: false) ?? search(texts, spacing: true) {
                samples[key(control, choice)] = sample
                continue
            }
            if let tag = choice.tag {
                let fromGSUB = gsubCandidates(for: tag)
                if let sample = search(fromGSUB, spacing: false) ?? search(fromGSUB, spacing: true) {
                    samples[key(control, choice)] = sample
                    continue
                }
                if pairsOnly.contains(tag) { continue }
            }
            if others == nil { others = characters(of: base, besides: Set(ordered + sequences)) }
            samples[key(control, choice)] = search(others ?? [], spacing: false) ?? search(others ?? [], spacing: true)
        }
        let glyphCount = CTFontGetGlyphCount(base)
        var brokenCache: [CGGlyph: Bool] = [:]
        func isBroken(_ glyph: CGGlyph) -> Bool {
            if let cached = brokenCache[glyph] { return cached }
            let broken = Int(glyph) >= glyphCount || isMissing(glyph) || hasDottedCircle(glyph, in: base)
            brokenCache[glyph] = broken
            return broken
        }
        func moreSample(for choice: FontFeatureGroup.Choice, in control: FontFeatureGroup.Control, from texts: [String]) -> FeatureSample? {
            let on = control.choosing(choice, in: [])
            let offs = ([control.choices[0]] + control.choices.dropFirst().filter { $0.id != choice.id }).map { control.choosing($0, in: []) }
            var spaced: FeatureSample?
            for off in offs where off != on {
                for text in texts {
                    guard !Task.isCancelled, budget > 0 else { return spaced }
                    guard let before = drawing(text, off), let after = drawing(text, on), before != after,
                          spaced == nil || before.shape != after.shape,
                          !(before.glyphs + after.glyphs).contains(where: isBroken),
                          let offFont = font(off), let onFont = font(on), !Task.isCancelled else { continue }
                    budget -= 2
                    guard visibleChange(of: text, from: offFont, to: onFont) >= leastVisibleChange else { continue }
                    let sample = FeatureSample(text: text, off: off, on: on)
                    if before.shape != after.shape { return sample }
                    spaced = sample
                }
            }
            return spaced
        }
        budget = moreShapingBudget
        for item in shown where samples[key(item.control, item.choice)] == nil && !isSkipped(item.choice, in: item.control) {
            guard !Task.isCancelled else { return nil }
            let texts = moreTexts(for: item.choice, in: item.control).filter { hasGlyphs(for: $0, in: base) }
            if texts.isEmpty { continue }
            featured.removeAll(keepingCapacity: true)
            samples[key(item.control, item.choice)] = moreSample(for: item.choice, in: item.control, from: texts)
        }
        guard !Task.isCancelled else { return nil }
        if hasGlyphs(for: "x", in: base) {
            for item in shown where isRaisedOrLowered(item.choice) { samples[key(item.control, item.choice)]?.lead = "x" }
        }
        return FontLoader.shared.generation(of: face.path) == generation ? samples : nil
    }

    private static let ordered = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.,:;!?¡¿'\"()[]{}-/@&%#*".map(String.init)
    private static let sequences = ["fi", "fl", "ff", "ffi", "ffl", "ft", "fj", "st", "ct", "sp", "ck", "ch", "tz", "tt", "ti", "fb", "fh", "fk", "Th", "Qu", "ae", "oe", "->", "<-", "1/2", "1st", "2nd", "1o", "1a", "No", "(H)", "H-H"]
    private static let preferredByTag = [
        "frac": ["1/2"], "afrc": ["1/2"],
        "tnum": ["123"], "pnum": ["123"], "onum": ["123"], "lnum": ["123"],
        "pkna": ["あい", "アイ", "「」", "ab", "12"],
        "pwid": ["「」", "あい", "ab", "12"],
        "fwid": ["ab", "12", "「」"],
        "hwid": ["「」", "アイ", "ab", "12"],
        "palt": ["「」", "（）", "あい", "、。", "ab"],
        "halt": ["「」", "（）", "、。", "ab"],
        "chws": ["」「", "。「", "、「"],
    ]
    private static let preferredByType = [Int(kFractionsType): ["1/2"], Int(kNumberSpacingType): ["123"], Int(kNumberCaseType): ["123"]]
    private static let numbering: Set<String> = ["set", "variant", "variants", "alternate", "alternates", "style", "form", "forms"]

    private static func isRaisedOrLowered(_ choice: FontFeatureGroup.Choice) -> Bool {
        if let tag = choice.tag { return ["sups", "subs", "sinf"].contains(tag) }
        guard let setting = choice.setting, setting.feature == .type(Int(kVerticalPositionType)) else { return false }
        return [Int(kSuperiorsSelector), Int(kInferiorsSelector), Int(kScientificInferiorsSelector)].contains(setting.selector)
    }

    private static func isSkipped(_ choice: FontFeatureGroup.Choice, in control: FontFeatureGroup.Control) -> Bool {
        if choice.tag == "calt" { return true }
        guard let setting = choice.setting ?? (control.isSwitch ? control.choices[0].setting : nil),
              case .type(let type) = setting.feature else { return false }
        return type == Int(kContextualAlternatesType) && setting.selector / 2 == Int(kContextualAlternatesOnSelector) / 2
    }

    static func preferred(for choice: FontFeatureGroup.Choice) -> [String] {
        if let tag = choice.tag, let texts = preferredByTag[tag] { return texts }
        if case .type(let type)? = choice.setting?.feature, let texts = preferredByType[type] { return texts }
        return []
    }

    static func candidates(named name: String) -> [String] {
        let words = name.split(separator: " ").map(String.init)
        let named = zip([""] + words, words).compactMap { before, word in
            word.count == 1 && !(word.allSatisfy(\.isNumber) && numbering.contains(before.lowercased())) ? word : nil
        }
        var seen = Set<String>()
        return (named + ordered + sequences).filter { seen.insert($0).inserted }
    }

    private static let fractions = ["1⁄2"]
    private static let latinPairs = ["or", "ea", "km"]
    private static let armenianPairs = ["մն"]
    private static let arabicPairs = ["لا", "بب", "تح", "بم", "بر", "بج"]
    private static let markedLetters = ["אָ", "אֽ"]
    private static let conjuncts = ["क्त", "द्ध", "কে", "ਕ੍ਯ", "રુ", "ର୍କ", "ତ୍ତ", "ணா", "ಕ್ಕ", "ರ್ಕ", "ക്ക"]

    private static func moreTexts(for choice: FontFeatureGroup.Choice, in control: FontFeatureGroup.Control) -> [String] {
        switch (choice.setting ?? control.choices[0].setting)?.feature {
        case .type(Int(kFractionsType)), .tag("afrc"): fractions
        case .type(Int(kLigaturesType)), .tag("hlig"): latinPairs + armenianPairs + arabicPairs + conjuncts
        case .type(Int(kCursiveConnectionType)): arabicPairs + conjuncts
        case .type(Int(kSmartSwashType)): latinPairs + conjuncts
        case .type(Int(kDiacriticsType)): markedLetters + conjuncts
        case .type(Int(kStylisticAlternativesType)): arabicPairs + conjuncts
        // Oriya MN has its Two-part Conjuncts under Number Spacing.
        case .type(Int(kNumberSpacingType)): choice.tag == nil ? conjuncts : []
        default: []
        }
    }

    private static func hasGlyphs(for text: String, in font: CTFont) -> Bool {
        let units = Array(text.utf16)
        var glyphs = [CGGlyph](repeating: 0, count: units.count)
        return CTFontGetGlyphsForCharacters(font, units, &glyphs, units.count)
    }

    // Kannada MN and Bangla MN draw the dotted circle inside a vowel sign's own glyph, so looking for the glyph of ◌ misses it.
    static func hasDottedCircle(_ glyph: CGGlyph, in font: CTFont) -> Bool {
        guard let path = CTFontCreatePathForGlyph(font, glyph, nil) else { return false }
        let widest = CTFontGetSize(font) / 10
        var dots = 0
        var box = CGRect.null
        func endContour() {
            if !box.isNull, max(box.width, box.height) < widest { dots += 1 }
            box = .null
        }
        path.applyWithBlock { element in
            let count = switch element.pointee.type {
            case .moveToPoint, .addLineToPoint: 1
            case .addQuadCurveToPoint: 2
            case .addCurveToPoint: 3
            default: 0
            }
            if element.pointee.type == .moveToPoint { endContour() }
            for index in 0..<count { box = box.union(CGRect(origin: element.pointee.points[index], size: .zero)) }
        }
        endContour()
        return dots >= 8
    }

    static func visibleChange(of text: String, from off: CTFont, to on: CTFont) -> Double {
        let lines = [off, on].map {
            let font = CTFontCreateCopyWithAttributes($0, previewSize, nil, nil)
            return CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [kCTFontAttributeName as NSAttributedString.Key: font]) as CFAttributedString)
        }
        let inks = lines.map { CTLineGetBoundsWithOptions($0, .useGlyphPathBounds) }
        let ink = inks[0].union(inks[1])
        // A broken font can have null, infinite or huge bounds, and Int(_:) crashes on them.
        guard inks.allSatisfy({ !$0.isNull && !$0.isInfinite && !$0.isEmpty }),
              [ink.minX, ink.minY, ink.maxX, ink.maxY].allSatisfy({ abs($0) < previewSize * 20 }) else { return 0 }
        let bottom = ink.minY
        let width = Int((max(inks[0].width, inks[1].width) * pixelsPerPoint).rounded(.up)) + 2
        let height = Int((ink.height * pixelsPerPoint).rounded(.up)) + 2
        let drawn = zip(lines, inks).map { line, ink in
            var pixels = [UInt8](repeating: 0, count: width * height)
            pixels.withUnsafeMutableBytes { bytes in
                guard let context = CGContext(data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                              space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue) else { return }
                context.setAllowsFontSubpixelPositioning(true)
                context.setShouldSubpixelPositionFonts(true)
                context.setAllowsFontSubpixelQuantization(false)
                context.setShouldSubpixelQuantizeFonts(false)
                context.scaleBy(x: pixelsPerPoint, y: pixelsPerPoint)
                context.textPosition = CGPoint(x: 1 / pixelsPerPoint - ink.minX, y: 1 / pixelsPerPoint - bottom)
                CTLineDraw(line, context)
            }
            return pixels
        }
        var inked = 0, changed = 0
        for (a, b) in zip(drawn[0], drawn[1]) {
            if max(a, b) > 127 { inked += 1 }
            if abs(Int(a) - Int(b)) > 127 { changed += 1 }
        }
        return inked == 0 ? 0 : Double(changed) / Double(inked)
    }

    public static let previewSize: CGFloat = 15
    private static let pixelsPerPoint: CGFloat = 4
    private static let leastVisibleChange = 0.05
    private static let otherLimit = 4000
    private static let shapingBudget = 30000
    private static let moreShapingBudget = 1000
    private static let missingNames: Set<String> = [".notdef", "notdef", "uniFFFD"]
    private static let pairsOnly: Set<String> = ["liga", "clig", "dlig", "hlig", "rlig", "curs", "kern", "rand"]
    private static let skipped: Set<Unicode.GeneralCategory> = [.control, .format, .privateUse, .unassigned, .nonspacingMark,
                                                                .spacingMark, .enclosingMark, .spaceSeparator, .lineSeparator,
                                                                .paragraphSeparator]

    private static func isUsable(_ scalar: Unicode.Scalar) -> Bool {
        !skipped.contains(scalar.properties.generalCategory)
            && !scalar.properties.isDefaultIgnorableCodePoint
            && !scalar.properties.isEmojiPresentation
    }

    private static func scalar(for choices: [CGGlyph], _ characters: [CGGlyph: [UInt32]], allowsSpace: Bool) -> Unicode.Scalar? {
        choices.lazy.flatMap { characters[$0] ?? [] }.compactMap(Unicode.Scalar.init)
            .first { isUsable($0) || allowsSpace && $0.properties.generalCategory == .spaceSeparator }
    }

    private static func characters(of font: CTFont, besides listed: Set<String>) -> [String] {
        let set = CTFontCopyCharacterSet(font) as CharacterSet
        var found: [String] = []
        for plane in 0...16 where set.hasMember(inPlane: UInt8(plane)) {
            guard !Task.isCancelled else { return found }
            for value in UInt32(plane) << 16..<(UInt32(plane) + 1) << 16 {
                guard let scalar = Unicode.Scalar(value), set.contains(scalar), isUsable(scalar) else { continue }
                let text = String(Character(scalar))
                if !listed.contains(text) { found.append(text) }
                if found.count >= otherLimit { return found }
            }
        }
        return found
    }

    private struct Candidate: Hashable {
        let text: String
        let focus: Range<Int>?
    }

    private struct Drawing: Equatable {
        var glyphs: [CGGlyph] = []
        var places: [Int] = []
        var heights: [Int] = []
        var indices: [Int] = []

        var shape: [[Int]] { [glyphs.map(Int.init), heights] }

        static func == (a: Drawing, b: Drawing) -> Bool {
            a.glyphs == b.glyphs && a.places == b.places && a.heights == b.heights
        }

        func part(in focus: Range<Int>) -> [[Int]] {
            glyphs.indices.filter { focus.contains(indices[$0]) }.map { [Int(glyphs[$0]), heights[$0]] }
        }
    }

    private static func drawing(_ text: String, in font: CTFont, named name: String) -> Drawing? {
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [kCTFontAttributeName as NSAttributedString.Key: font]) as CFAttributedString)
        var drawing = Drawing()
        var xs: [CGFloat] = []
        for run in CTLineGetGlyphRuns(line) as? [CTRun] ?? [] {
            let attributes = CTRunGetAttributes(run) as NSDictionary
            guard let used = attributes[kCTFontAttributeName] as! CTFont?, CFEqual(used, font) || CTFontCopyPostScriptName(used) as String == name
            else { return nil }
            let count = CTRunGetGlyphCount(run)
            var glyphs = [CGGlyph](repeating: 0, count: count), positions = [CGPoint](repeating: .zero, count: count)
            CTRunGetGlyphs(run, CFRange(location: 0, length: count), &glyphs)
            CTRunGetPositions(run, CFRange(location: 0, length: count), &positions)
            guard !glyphs.contains(0) else { return nil }
            var indices = [CFIndex](repeating: 0, count: count)
            CTRunGetStringIndices(run, CFRange(location: 0, length: count), &indices)
            drawing.indices += indices
            drawing.glyphs += glyphs
            xs += positions.map(\.x)
            drawing.heights += positions.map { Int(($0.y * 10).rounded()) }
        }
        let origin = xs.first ?? 0
        drawing.places = xs.map { Int((($0 - origin) * 10).rounded()) }
        return drawing.glyphs.isEmpty ? nil : drawing
    }
}
