import Foundation

public struct SearchQuery: Sendable {
    public let input: String
    public let text: String
    public private(set) var isAnywhereInNames = false
    private let runs: [[Run]]

    private struct Run: Sendable {
        var text: String
        var isKeyword: Bool
        var gapless: [Unicode.Scalar]?

        func beginsWordAcrossGaps(in name: String) -> Bool {
            gapless.map { SearchQuery.find($0, in: name, wordStart: true) } ?? false
        }
    }

    public init(_ typed: String) {
        input = typed
        let words = typed.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        text = words.joined(separator: " ")
        runs = words.indices.map { start in
            (start..<words.count).map { end in
                let run = words[start...end].joined(separator: " ")
                return Run(text: run, isKeyword: Self.keywords.contains(run), gapless: Self.gapless(run))
            }
        }
    }

    var isSingleWord: Bool { runs.count == 1 }

    public var isEmpty: Bool { text.isEmpty }

    public var anywhereInNames: SearchQuery {
        var query = self
        query.isAnywhereInNames = true
        return query
    }

    public func matches(names: [String], texts: [String], terms: [String]) -> Bool {
        matches(fields: nil, note: nil, names: names, texts: texts, terms: terms)
    }

    func matches(fields: Library.SearchFields?, note: String?, names: [String] = [], texts: [String], terms: [String]) -> Bool {
        guard !isEmpty else { return true }
        func found(_ run: Run) -> Bool {
            func nameMatches(_ name: String) -> Bool {
                isAnywhereInNames ? Self.contains(run.text, in: name) : Self.beginsWord(run.text, in: name)
            }
            if terms.contains(where: { $0.hasPrefix(run.text) }) { return true }
            if let fields {
                if fields.terms.contains(where: { $0.hasPrefix(run.text) }) || nameMatches(fields.names) { return true }
                if !run.isKeyword && Self.beginsWord(run.text, in: fields.others) { return true }
            }
            if let note, nameMatches(note) { return true }
            if names.contains(where: nameMatches) { return true }
            if !run.isKeyword && texts.contains(where: { Self.beginsWord(run.text, in: $0) }) { return true }
            guard let gapless = run.gapless else { return false }
            func acrossGaps(_ name: String) -> Bool { Self.find(gapless, in: name, wordStart: !isAnywhereInNames) }
            if let fields {
                if acrossGaps(fields.names) { return true }
                if !run.isKeyword && Self.find(gapless, in: fields.others, wordStart: true) { return true }
            }
            if let note, acrossGaps(note) { return true }
            return names.contains(where: acrossGaps) || !run.isKeyword && texts.contains { Self.find(gapless, in: $0, wordStart: true) }
        }
        if runs.count == 1 { return found(runs[0][0]) }
        var covered = [true] + Array(repeating: false, count: runs.count)
        for start in runs.indices where covered[start] {
            for (length, run) in runs[start].enumerated() where !covered[start + length + 1] && found(run) {
                covered[start + length + 1] = true
            }
            if covered[runs.count] { return true }
        }
        return false
    }

    public func suggestionRank(of name: String) -> Int? {
        guard let whole = runs.first?.last else { return nil }
        if name.hasPrefix(text) { return 0 }
        if Self.beginsWord(text, in: name) { return 1 }
        return whole.beginsWordAcrossGaps(in: name) ? 2 : nil
    }

    public func placeSuggestion(for title: String) -> (isExcluded: Bool, remaining: String)? {
        let name = title.lowercased()
        func matches(_ run: Run) -> Bool {
            run.text.count >= 2 && (Self.beginsWord(run.text, in: name) || run.beginsWordAcrossGaps(in: name))
        }
        for start in runs.indices {
            guard let suffix = runs[start].last else { continue }
            let spaced = start > 0 && runs[start - 1][0].text == "!"
            let kept = spaced ? start - 1 : start
            let remaining = kept == 0 ? "" : runs[0][kept - 1].text
            if matches(suffix) { return (spaced, remaining) }
            let word = runs[start][0].text
            guard word.count > 1, word.hasPrefix("!") else { continue }
            let text = String(suffix.text.dropFirst())
            if matches(Run(text: text, isKeyword: false, gapless: Self.gapless(text))) { return (true, remaining) }
        }
        return nil
    }

    static func beginsWord(_ run: String, in text: String) -> Bool {
        if let found = asciiFind(run, in: text, wordStart: true) { return found }
        guard let first = run.first, first.isLetter || first.isNumber else { return text.contains(run) }
        var rest = text[...]
        while let range = rest.range(of: run) {
            if range.lowerBound == text.startIndex { return true }
            let before = text[text.index(before: range.lowerBound)]
            if !before.isLetter && !before.isNumber { return true }
            rest = text[text.index(after: range.lowerBound)...]
        }
        return false
    }

    static func contains(_ run: String, in text: String) -> Bool {
        asciiFind(run, in: text, wordStart: false) ?? text.contains(run)
    }

    private static func gapless(_ run: String) -> [Unicode.Scalar]? {
        let text = run.precomposedStringWithCanonicalMapping.unicodeScalars
        guard let first = text.first, isWord(first) else { return nil }
        let scalars = Array(text.filter { !isGap($0) })
        return scalars.count >= 4 ? scalars : nil
    }

    private static func find(_ run: [Unicode.Scalar], in text: String, wordStart: Bool) -> Bool {
        guard let first = run.first else { return false }
        let text = (text.utf8.contains { $0 >= 0x80 } ? text.precomposedStringWithCanonicalMapping : text).unicodeScalars
        var start = text.startIndex
        while start != text.endIndex {
            let scalar = text[start]
            if scalar == first && (!wordStart || start == text.startIndex || !isWord(text[text.index(before: start)])) {
                var index = text.index(after: start), matched = 1
                while matched < run.count, index != text.endIndex {
                    let next = text[index]
                    if next == run[matched] { matched += 1 } else if !isGap(next) { break }
                    index = text.index(after: index)
                }
                if matched == run.count { return true }
            }
            start = text.index(after: start)
        }
        return false
    }

    private static func isGap(_ scalar: Unicode.Scalar) -> Bool { scalar == " " || scalar == "-" || scalar == "_" || scalar == "." }

    private static func isWord(_ scalar: Unicode.Scalar) -> Bool {
        if scalar.isASCII { return isASCIILetterOrDigit(UInt8(scalar.value)) }
        let properties = scalar.properties
        return properties.isAlphabetic || properties.numericType != nil
            || [.nonspacingMark, .spacingMark, .enclosingMark].contains(properties.generalCategory)
    }

    private static func asciiFind(_ run: String, in text: String, wordStart: Bool) -> Bool? {
        var run = run, text = text
        return run.withUTF8 { run in
            text.withUTF8 { text -> Bool? in
                // ASCII only: a byte over 127 could be part of a character the run's last letter only begins, like an e with a combining accent.
                guard let first = run.first, !run.contains(where: { $0 > 127 }), !text.contains(where: { $0 > 127 }) else { return nil }
                guard run.count <= text.count else { return false }
                let atWordStart = wordStart && isASCIILetterOrDigit(first)
                for start in 0...(text.count - run.count) where text[start] == first {
                    if atWordStart, start > 0, isASCIILetterOrDigit(text[start - 1]) { continue }
                    if memcmp(run.baseAddress! + 1, text.baseAddress! + start + 1, run.count - 1) == 0 { return true }
                }
                return false
            }
        }
    }

    private static func isASCIILetterOrDigit(_ byte: UInt8) -> Bool {
        let lower = byte | 0x20
        return (0x30...0x39).contains(byte) || (0x61...0x7A).contains(lower)
    }

    // MARK: Words for kinds of family

    static let narrow = ["condensed", "compressed", "narrow", "compact", "slim"]
    static let wide = ["extended", "expanded", "wide"]
    static let slab = ["slab serif", "slab"]
    static let opticalSize = ["optical size", "opsz"]

    static let keywords: Set<String> = Set(
        Classification.allCases.flatMap(\.searchTerms) + narrow + wide + slab + opticalSize + FontFormat.fileExtensions
            + ["variable", "italics", "italic", "text", "display"]
    )

    // MARK: Styles a search names

    public struct Style: Hashable, Sendable {
        public var isItalic = false
        public var width: Int?
        public var weight: Int?

        public init(isItalic: Bool = false, width: Int? = nil, weight: Int? = nil) {
            self.isItalic = isItalic
            self.width = width
            self.weight = weight
        }

        var side: Int { ((width ?? 5) - 5).signum() }
    }

    public func style(forFamilyNamed names: [String]) -> Style? {
        let words = text.split(separator: " ").filter { word in !names.contains { Self.beginsWord(String(word), in: $0) } }
        var style = Style()
        for word in StyleName.words(words.joined(separator: " ")) {
            if Self.slopeWords.contains(word) {
                style.isItalic = true
            } else if Self.widthWords.contains(word) {
                style.width = style.width ?? StyleName.widths[word]
            } else if Self.weightWords.contains(word) {
                style.weight = style.weight ?? StyleName.weights[word]
            }
        }
        return style == Style() ? nil : style
    }

    static let slopeWords: Set<String> = ["italic", "italics", "oblique"]
    static let widthWords = StyleName.familyWidthWords
    // Not "roman", "super" or "ultra", more often in a name than for a weight.
    static let weightWords: Set<String> = [
        "hairline", "thin", "extrathin", "ultrathin", "extralight", "ultralight", "light", "semilight", "book", "regular",
        "medium", "semibold", "demibold", "bold", "extrabold", "ultrabold", "heavy", "black", "extrablack", "ultrablack",
    ]
}

extension Classification {
    public var searchTerms: [String] {
        switch self {
        case .serif: ["serif"]
        case .sansSerif: ["sans serif", "sans-serif", "sans"]
        case .monospaced: ["monospaced", "mono"]
        case .script: ["script", "handwriting", "cursive"]
        case .ornamental: ["ornamental", "decorative", "display"]
        case .symbol: ["symbol", "dingbats"]
        case .unclassified: ["unclassified"]
        }
    }
}

extension Family {
    var searchTerms: [String] {
        let faces = faces.map(\.face)
        var terms: [String] = []
        if isVariable { terms.append("variable") }
        if isMonospaced { terms += ["monospaced", "mono"] }
        if hasItalics { terms += ["italics", "italic"] }
        let hasOpticalSize = faces.contains { $0.axes.contains { $0.tag == "opsz" } }
        if hasOpticalSize { terms += SearchQuery.opticalSize }
        let size = SimilarFonts.OpticalSize(name: id)
        if hasOpticalSize || size == .text { terms.append("text") }
        if hasOpticalSize || size == .display { terms.append("display") }
        let widths = faces.map { (widthClass(of: $0) - 5).signum() }
        if widths.contains(-1) { terms += SearchQuery.narrow }
        if widths.contains(1) { terms += SearchQuery.wide }
        let upright = Classification.judged(self.faces)[0]
        if upright.familyClass == 5 { terms += SearchQuery.slab }
        if let byClass = Classification(familyClass: upright.familyClass), byClass != classification { terms += byClass.searchTerms }
        terms += Set(faces.map { $0.kind.lowercased() }).sorted()
        return terms
    }

    public func namesStyle(_ query: SearchQuery, tokens: [SearchToken]) -> Bool {
        let typed = query.isEmpty ? nil : query.style(forFamilyNamed: [id.lowercased(), name.lowercased()])
        return SearchToken.style(of: tokens, over: typed) != nil
    }

    public func previewStyle(for query: SearchQuery, tokens: [SearchToken] = [], weight: Double = 400) -> (face: LibraryFace, weight: Double) {
        let typed = query.isEmpty ? nil : query.style(forFamilyNamed: [id.lowercased(), name.lowercased()])
        let variable = tokens.contains(.variable)
        let opticalSize = tokens.contains(.opticalSize)
        let color = tokens.contains(.color)
        guard let style = SearchToken.style(of: tokens, over: typed) else {
            let nearest = face(nearestWeight: weight)
            let mismatch = (variable && nearest.face.axes.isEmpty)
                || (opticalSize && !nearest.face.hasOpticalSize)
                || (color && !nearest.face.isColor)
            let face = mismatch ? face(for: SearchQuery.Style(), weight: weight, variable: variable, opticalSize: opticalSize, color: color) : nearest
            return (face, face.face.drawnWeight(weight))
        }
        guard let named = style.weight else {
            let face = face(for: style, weight: weight, variable: variable, opticalSize: opticalSize, color: color)
            return (face, face.face.drawnWeight(weight))
        }
        let face = face(for: style, weight: Double(named), variable: variable, opticalSize: opticalSize, color: color)
        // Where a variable style of the named weight sits on its axis, as not every font's weight axis is on the OS/2 scale (one has its Light at 450).
        let isNamed = face.face.weightAxis != nil && FontFace.weightBucket(face.face.namedWeight(nil)) == FontFace.weightBucket(Double(named))
        return (face, isNamed ? face.face.styleWeight : face.face.drawnWeight(Double(named)))
    }

    public func kind(of face: LibraryFace) -> SearchQuery.Style { kind(of: face, nil) }

    private func kind(of face: LibraryFace, _ names: StyleNames?) -> SearchQuery.Style {
        let width = widthClass(of: face.face, names)
        return SearchQuery.Style(isItalic: face.face.isItalic, width: width == 5 ? nil : width)
    }

    public var kinds: [SearchQuery.Style] { kinds(nil) }

    func kinds(_ names: StyleNames?) -> [SearchQuery.Style] {
        let letters = faces.filter { !$0.face.isOrnaments(names) }
        var kinds: [SearchQuery.Style] = []
        for face in letters.isEmpty ? faces : letters {
            let kind = kind(of: face, names)
            if !kinds.contains(kind) { kinds.append(kind) }
        }
        return kinds
    }

    public var weightNeighbors: [LibraryFace] { weightNeighbors(nil) }

    func weightNeighbors(_ names: StyleNames?) -> [LibraryFace] {
        let kind = kind(of: regular, names), weight = regular.face.namedWeight(names)
        let others = faces.filter { $0.id != regular.id && $0.face.weightAxis == nil && !$0.face.isOrnaments(names) && self.kind(of: $0, names) == kind }
        let lighter = others.filter { $0.face.namedWeight(names) < weight }.max { $0.face.namedWeight(names) < $1.face.namedWeight(names) }
        let heavier = others.filter { $0.face.namedWeight(names) > weight }.min { $0.face.namedWeight(names) < $1.face.namedWeight(names) }
        return [lighter, heavier].compactMap { $0 }
    }

    public func representative(of kind: SearchQuery.Style) -> LibraryFace? { representative(of: kind, nil) }

    func representative(of kind: SearchQuery.Style, _ names: StyleNames?) -> LibraryFace? {
        let face = face(for: SearchQuery.Style(isItalic: kind.isItalic, width: kind.width), weight: 400, names: names)
        let found = self.kind(of: face, names)
        return found.isItalic == kind.isItalic && found.side == kind.side ? face : nil
    }

    public func face(for style: SearchQuery.Style, weight: Double, variable: Bool = false, opticalSize: Bool = false, color: Bool = false) -> LibraryFace {
        face(for: style, weight: weight, variable: variable, opticalSize: opticalSize, color: color, names: nil)
    }

    private func face(for style: SearchQuery.Style, weight: Double, variable: Bool = false, opticalSize: Bool = false, color: Bool = false,
                      names: StyleNames?) -> LibraryFace {
        let letters = faces.filter { !$0.face.isOrnaments(names) }
        var candidates = letters.isEmpty ? faces : letters
        func keep(_ test: (LibraryFace) -> Bool) {
            let kept = candidates.filter(test)
            if !kept.isEmpty { candidates = kept }
        }
        if variable { keep { !$0.face.axes.isEmpty } }
        if opticalSize { keep { $0.face.hasOpticalSize } }
        if color { keep { $0.face.isColor } }
        keep { $0.face.isItalic == style.isItalic }
        if let wanted = style.width {
            keep { (widthClass(of: $0.face, names) - 5).signum() == (wanted - 5).signum() }
            let nearest = candidates.map { abs(widthClass(of: $0.face, names) - wanted) }.min()
            keep { abs(widthClass(of: $0.face, names) - wanted) == nearest }
        }
        keep { $0.face.weightAxis != nil }
        let named = ["wght"] + (style.isItalic ? ["ital", "slnt"] : []) + (style.width == nil ? [] : ["wdth"]) + (opticalSize ? ["opsz"] : [])
        let origin = Dictionary(regular.face.axes.map { ($0.tag, $0.value) }) { first, _ in first }
        func moved(_ face: FontFace) -> Int {
            face.axes.count { axis in !named.contains(axis.tag) && origin[axis.tag].map { abs($0 - axis.value) > 0.01 } == true }
        }
        let least = candidates.map { moved($0.face) }.min()
        keep { moved($0.face) == least }
        return candidates.min { a, b in
            let (first, second) = (abs(a.face.namedWeight(names) - weight), abs(b.face.namedWeight(names) - weight))
            return first != second ? first < second : abs(widthClass(of: a.face, names) - 5) < abs(widthClass(of: b.face, names) - 5)
        }!
    }

    func widthClass(of face: FontFace, _ names: StyleNames? = nil) -> Int {
        if let named = face.style(names).width { return named }
        if let value = face.axes.first(where: { $0.tag == "wdth" })?.value {
            // Against the regular's place on the axis, as not every font's width axis is in percent.
            let normal = regular.face.axes.first { $0.tag == "wdth" }?.value ?? 100
            if abs(value - normal) <= 0.01 || normal <= 0 { return 5 }
            let percent = (value / normal) * 100
            let classes: [(Int, Double)] = value < normal
                ? [(1, 50), (2, 62.5), (3, 75), (4, 87.5)]
                : [(6, 112.5), (7, 125), (8, 150), (9, 200)]
            return classes.min { abs($0.1 - percent) < abs($1.1 - percent) }!.0
        }
        return face.width
    }
}

extension FontFace {
    public var commonWeight: Double {
        guard weightAxis?.hasOwnScale == true else { return styleWeight }
        let name = StyleName(styleName)
        return name.weight.map(Double.init) ?? (name.isRegular ? 400 : Double(weight))
    }

    func style(_ names: StyleNames?) -> StyleName { names?.style(styleName) ?? StyleName(styleName) }

    func isOrnaments(_ names: StyleNames?) -> Bool {
        familyClass == 12 || names?.isOrnaments(styleName) ?? StyleName.isOrnaments(styleName)
    }

    func namedWeight(_ names: StyleNames?) -> Double {
        // By its name first: a Bold its file classes at 400 is still Bold.
        let name = style(names)
        return name.weight.map(Double.init) ?? (name.isRegular ? 400 : styleWeight)
    }

    static func weightBucket(_ weight: Double) -> Int {
        if weight < 90 { return 50 }
        if weight >= 950 { return 950 }
        return min(max(Int((weight / 100).rounded()) * 100, 100), 900)
    }
}

final class StyleNames {
    private var styles: [String: StyleName] = [:]
    private var ornaments: [String: Bool] = [:]

    func style(_ name: String) -> StyleName {
        if let style = styles[name] { return style }
        let style = StyleName(name)
        styles[name] = style
        return style
    }

    func isOrnaments(_ name: String) -> Bool {
        if let isOrnaments = ornaments[name] { return isOrnaments }
        let isOrnaments = StyleName.isOrnaments(name)
        ornaments[name] = isOrnaments
        return isOrnaments
    }
}
