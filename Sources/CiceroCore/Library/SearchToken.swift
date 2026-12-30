import CoreText
import Foundation

public enum SearchToken: Hashable, Identifiable, Sendable {
    case italic
    case weight(Int)
    case weightNamed(String, Int)
    case weightLighterThan(Int, String?)
    case weightHeavierThan(Int, String?)
    case width(Int)
    case widthNamed(String, Int)
    case widthNarrowerThan(Int, String?)
    case widthWiderThan(Int, String?)
    case tabularFigures
    case proportionalFigures
    case liningFigures
    case oldStyleFigures
    case variable
    case opticalSize
    case color

    public var id: Self { self }

    public static let condensed = SearchToken.widthNarrowerThan(5, nil)
    public static let extended = SearchToken.widthWiderThan(5, nil)

    public struct StyleOption: Hashable, Sendable {
        public let value: String
        public let rank: Int
        let name: String
        public let isClass: Bool
        let styleWords: [String]
        let searchWords: [String]

        public var title: String { name }
    }

    public static let allWeights: [StyleOption] = [
        StyleOption(value: "50", rank: 50, name: "Hairline", isClass: true, styleWords: ["hairline"], searchWords: []),
        StyleOption(value: "extrathin", rank: 70, name: "Extra Thin", isClass: false, styleWords: ["extrathin", "xthin"], searchWords: ["extra thin", "extrathin"]),
        StyleOption(value: "ultrathin", rank: 80, name: "Ultra Thin", isClass: false, styleWords: ["ultrathin", "lazer", "lz"], searchWords: ["ultra thin", "ultrathin"]),
        StyleOption(value: "100", rank: 100, name: "Thin", isClass: true, styleWords: ["thin", "th"], searchWords: []),
        StyleOption(value: "ultralight", rank: 190, name: "Ultra Light", isClass: false, styleWords: ["ultralight", "ultralt", "ult"], searchWords: ["ultra light", "ultralight"]),
        StyleOption(value: "200", rank: 200, name: "Extra Light", isClass: true, styleWords: ["extralight", "extralt", "xlight", "xlt"], searchWords: ["extralight"]),
        StyleOption(value: "300", rank: 300, name: "Light", isClass: true, styleWords: ["light", "lt"], searchWords: []),
        StyleOption(value: "semilight", rank: 340, name: "Semi Light", isClass: false, styleWords: ["semilight"], searchWords: ["semi light", "semilight"]),
        StyleOption(value: "book", rank: 350, name: "Book", isClass: false, styleWords: ["book", "bk"], searchWords: ["book"]),
        StyleOption(value: "400", rank: 400, name: "Regular", isClass: true, styleWords: ["regular", "rg", "reg", "normal", "plain"], searchWords: ["normal"]),
        StyleOption(value: "roman", rank: 400, name: "Roman", isClass: false, styleWords: ["roman"], searchWords: ["roman"]),
        StyleOption(value: "500", rank: 500, name: "Medium", isClass: true, styleWords: ["medium", "md", "med"], searchWords: []),
        StyleOption(value: "600", rank: 600, name: "Semibold", isClass: true, styleWords: ["semibold", "semibd", "sbd"], searchWords: ["semi bold"]),
        StyleOption(value: "demibold", rank: 610, name: "Demi Bold", isClass: false, styleWords: ["demibold", "demi"], searchWords: ["demibold", "demi bold", "demi"]),
        StyleOption(value: "700", rank: 700, name: "Bold", isClass: true, styleWords: ["bold", "bd"], searchWords: []),
        StyleOption(value: "800", rank: 800, name: "Extra Bold", isClass: true, styleWords: ["extrabold", "extrabd", "xbold", "xbd"], searchWords: ["extrabold"]),
        StyleOption(value: "ultrabold", rank: 810, name: "Ultra Bold", isClass: false, styleWords: ["ultrabold", "ultrabd", "ubd"], searchWords: ["ultra bold", "ultrabold"]),
        StyleOption(value: "heavy", rank: 850, name: "Heavy", isClass: false, styleWords: ["heavy", "hv"], searchWords: ["heavy"]),
        StyleOption(value: "900", rank: 900, name: "Black", isClass: true, styleWords: ["black", "bl", "blk"], searchWords: []),
        StyleOption(value: "950", rank: 950, name: "Extra Black", isClass: true, styleWords: ["extrablack", "extrablk", "xblack"], searchWords: ["extrablack"]),
        StyleOption(value: "nord", rank: 950, name: "Nord", isClass: false, styleWords: ["nord"], searchWords: ["nord"]),
        StyleOption(value: "fat", rank: 950, name: "Fat", isClass: false, styleWords: ["fat"], searchWords: ["fat"]),
        StyleOption(value: "ultrablack", rank: 960, name: "Ultra Black", isClass: false, styleWords: ["ultrablack", "ultrablk"], searchWords: ["ultra black", "ultrablack"]),
        StyleOption(value: "ultra", rank: 960, name: "Ultra", isClass: false, styleWords: ["ultra"], searchWords: ["ultra"]),
        StyleOption(value: "super", rank: 1000, name: "Super", isClass: false, styleWords: ["super"], searchWords: ["super"]),
    ]

    public static let allWidths: [StyleOption] = [
        StyleOption(value: "1", rank: 1, name: "Ultra Condensed", isClass: true, styleWords: ["ultracondensed", "xxcondensed", "supercondensed"], searchWords: ["ultracondensed"]),
        StyleOption(value: "ultracompressed", rank: 1, name: "Ultra Compressed", isClass: false, styleWords: ["ultracompressed", "xxcompressed", "supercompressed", "xcm"], searchWords: ["ultra compressed", "ultracompressed"]),
        StyleOption(value: "ultranarrow", rank: 1, name: "Ultra Narrow", isClass: false, styleWords: ["ultranarrow", "xxnarrow"], searchWords: ["ultra narrow", "ultranarrow"]),
        StyleOption(value: "2", rank: 2, name: "Extra Condensed", isClass: true, styleWords: ["extracondensed", "xcondensed"], searchWords: ["extracondensed"]),
        StyleOption(value: "compressed", rank: 2, name: "Compressed", isClass: false, styleWords: ["compressed", "comp", "cm", "extracompressed", "xcompressed"], searchWords: ["compressed", "extra compressed", "extracompressed"]),
        StyleOption(value: "extranarrow", rank: 2, name: "Extra Narrow", isClass: false, styleWords: ["extranarrow", "xnarrow"], searchWords: ["extra narrow", "extranarrow"]),
        StyleOption(value: "3", rank: 3, name: "Condensed", isClass: true, styleWords: ["condensed", "cond", "cn"], searchWords: []),
        StyleOption(value: "narrow", rank: 3, name: "Narrow", isClass: false, styleWords: ["narrow", "nar"], searchWords: ["narrow"]),
        StyleOption(value: "slim", rank: 3, name: "Slim", isClass: false, styleWords: ["slim"], searchWords: ["slim"]),
        StyleOption(value: "4", rank: 4, name: "Semi Condensed", isClass: true, styleWords: ["semicondensed", "semicond", "semicompressed", "seminarrow"], searchWords: ["semicondensed"]),
        StyleOption(value: "compact", rank: 4, name: "Compact", isClass: false, styleWords: ["compact"], searchWords: ["compact"]),
        StyleOption(value: "5", rank: 5, name: "Normal", isClass: true, styleWords: [], searchWords: ["normal width", "normalwidth"]),
        StyleOption(value: "6", rank: 6, name: "Semi Expanded", isClass: true, styleWords: ["semiexpanded", "semiexp"], searchWords: ["semiexpanded"]),
        StyleOption(value: "semiextended", rank: 6, name: "Semi Extended", isClass: false, styleWords: ["semiextended", "semiext"], searchWords: ["semi extended", "semiextended"]),
        StyleOption(value: "semiwide", rank: 6, name: "Semi Wide", isClass: false, styleWords: ["semiwide"], searchWords: ["semi wide", "semiwide"]),
        StyleOption(value: "7", rank: 7, name: "Expanded", isClass: true, styleWords: ["expanded", "exp"], searchWords: ["expanded"]),
        StyleOption(value: "extendedWidth", rank: 7, name: "Extended", isClass: false, styleWords: ["extended", "ext"], searchWords: ["extended"]),
        StyleOption(value: "wide", rank: 7, name: "Wide", isClass: false, styleWords: ["wide"], searchWords: ["wide"]),
        StyleOption(value: "8", rank: 8, name: "Extra Expanded", isClass: true, styleWords: ["extraexpanded", "xexpanded"], searchWords: ["extraexpanded"]),
        StyleOption(value: "extraextended", rank: 8, name: "Extra Extended", isClass: false, styleWords: ["extraextended", "xextended", "xext"], searchWords: ["extra extended", "extraextended"]),
        StyleOption(value: "extrawide", rank: 8, name: "Extra Wide", isClass: false, styleWords: ["extrawide", "xwide"], searchWords: ["extra wide", "extrawide"]),
        StyleOption(value: "9", rank: 9, name: "Ultra Expanded", isClass: true, styleWords: ["ultraexpanded", "xxexpanded", "superexpanded", "xexp"], searchWords: ["ultraexpanded"]),
        StyleOption(value: "ultraextended", rank: 9, name: "Ultra Extended", isClass: false, styleWords: ["ultraextended", "xxextended", "superextended"], searchWords: ["ultra extended", "ultraextended"]),
        StyleOption(value: "ultrawide", rank: 9, name: "Ultra Wide", isClass: false, styleWords: ["ultrawide", "xxwide", "superwide"], searchWords: ["ultra wide", "ultrawide"]),
    ]

    public static let canonicalWeights = allWeights.filter(\.isClass)
    public static let canonicalWidths = allWidths.filter(\.isClass)

    private static let weightByValue = Dictionary(uniqueKeysWithValues: allWeights.map { ($0.value, $0) })
    private static let widthByValue = Dictionary(uniqueKeysWithValues: allWidths.map { ($0.value, $0) })
    private static let weightValueByStyleWord: [String: String] = {
        var map: [String: String] = [:]
        for option in allWeights {
            for word in option.styleWords { map[word] = option.value }
        }
        return map
    }()
    private static let widthValueByStyleWord: [String: String] = {
        var map: [String: String] = [:]
        for option in allWidths {
            for word in option.styleWords { map[word] = option.value }
        }
        return map
    }()

    public static let figureOptions: [(value: String, menuTitle: String)] = [
        ("tabular", String(localized: "Tabular")),
        ("proportional", String(localized: "Proportional")),
        ("lining", String(localized: "Lining")),
        ("oldStyle", String(localized: "Oldstyle")),
    ]

    public static let all: [SearchToken] = [.italic]
        + canonicalWeights.map { .weight($0.rank) }
        + canonicalWidths.map { .width($0.rank) }
        + [.tabularFigures, .proportionalFigures, .liningFigures, .oldStyleFigures, .variable, .opticalSize, .color]

    public static func weightOption(named word: String) -> StyleOption? { weightValueByStyleWord[word].flatMap { weightByValue[$0] } }

    public static func widthOption(named word: String) -> StyleOption? {
        if word == "normal" { return widthByValue["5"] }
        return widthValueByStyleWord[word].flatMap { widthByValue[$0] }
    }

    public static func weightOption(for value: String) -> StyleOption? { weightByValue[value] }
    public static func widthOption(for value: String) -> StyleOption? { widthByValue[value] }

    public static func weightTitle(_ weight: Int, value: String? = nil) -> String {
        weightOption(weight, value: value)?.name ?? String(weight)
    }

    public static func widthTitle(_ width: Int, value: String? = nil) -> String {
        widthOption(width, value: value)?.name ?? String(width)
    }

    private static func weightOption(_ weight: Int, value: String?) -> StyleOption? {
        if let value, let option = weightByValue[value] { return option }
        return canonicalWeights.first { $0.rank == weight }
    }

    private static func widthOption(_ width: Int, value: String?) -> StyleOption? {
        if let value, let option = widthByValue[value] { return option }
        return canonicalWidths.first { $0.rank == width }
    }

    static func ruleWeight(of face: FontFace) -> Double {
        let name = StyleName(face.styleName)
        if let weight = name.weight {
            let isRegularClass = name.weightWord.flatMap { weightValueByStyleWord[$0] } == "400"
            if face.weightAxis == nil && isRegularClass && face.weight != 400 { return Double(face.weight) }
            return Double(weight)
        }
        return name.isRegular ? 400 : face.styleWeight
    }

    static func weightOptionValue(of face: FontFace) -> String {
        let name = StyleName(face.styleName)
        if let word = name.weightWord, let value = weightValueByStyleWord[word] {
            if face.weightAxis == nil && value == "400" && face.weight != 400 {
                return String(FontFace.weightBucket(Double(face.weight)))
            }
            return value
        }
        return String(FontFace.weightBucket(ruleWeight(of: face)))
    }

    static func ruleWidthClass(of face: FontFace, in family: Family) -> Int {
        let width = family.widthClass(of: face)
        if width != 5 { return width }
        return StyleName.familyWidth(of: face.familyName) ?? 5
    }

    static func widthOptionValue(of face: FontFace, in family: Family) -> String {
        if let word = StyleName(face.styleName).widthWord, let value = widthValueByStyleWord[word] { return value }
        let width = face.axes.contains(where: { $0.tag == "wdth" }) ? family.widthClass(of: face) : face.width
        if width != 5 { return String(width) }
        if let word = StyleName.familyWidthWord(of: face.familyName), let value = widthValueByStyleWord[word] { return value }
        return "5"
    }

    public var title: String {
        switch self {
        case .italic: "Italic"
        case .weight(let weight): Self.weightTitle(weight)
        case .weightNamed(let key, let weight): Self.weightTitle(weight, value: key)
        case .weightLighterThan(let weight, let key): "Lighter than \(Self.weightTitle(weight, value: key))"
        case .weightHeavierThan(let weight, let key): "Heavier than \(Self.weightTitle(weight, value: key))"
        case .width(let width): Self.widthTitle(width)
        case .widthNamed(let key, let width): Self.widthTitle(width, value: key)
        case .widthNarrowerThan(5, nil), .widthNarrowerThan(5, "5"): "Condensed"
        case .widthNarrowerThan(let width, let key): "Narrower than \(Self.widthTitle(width, value: key))"
        case .widthWiderThan(5, nil), .widthWiderThan(5, "5"): "Extended"
        case .widthWiderThan(let width, let key): "Wider than \(Self.widthTitle(width, value: key))"
        case .tabularFigures: "Tabular Figures"
        case .proportionalFigures: "Proportional Figures"
        case .liningFigures: "Lining Figures"
        case .oldStyleFigures: "Oldstyle Figures"
        case .variable: "Variable"
        case .opticalSize: "Optical Size"
        case .color: "Color"
        }
    }

    public var localizedTitle: String {
        return switch self {
        case .italic: String(localized: "Italic")
        case .weight(let value): Self.weightTitle(value)
        case .weightNamed(let key, let value): Self.weightTitle(value, value: key)
        case .weightLighterThan(let value, let key): String(localized: "Lighter than \(Self.weightTitle(value, value: key))")
        case .weightHeavierThan(let value, let key): String(localized: "Heavier than \(Self.weightTitle(value, value: key))")
        case .width(let value): Self.widthTitle(value)
        case .widthNamed(let key, let value): Self.widthTitle(value, value: key)
        case .widthNarrowerThan(5, nil), .widthNarrowerThan(5, "5"): String(localized: "Condensed")
        case .widthNarrowerThan(let value, let key): String(localized: "Narrower than \(Self.widthTitle(value, value: key))")
        case .widthWiderThan(5, nil), .widthWiderThan(5, "5"): String(localized: "Extended")
        case .widthWiderThan(let value, let key): String(localized: "Wider than \(Self.widthTitle(value, value: key))")
        case .tabularFigures: String(localized: "Tabular Figures")
        case .proportionalFigures: String(localized: "Proportional Figures")
        case .liningFigures: String(localized: "Lining Figures")
        case .oldStyleFigures: String(localized: "Oldstyle Figures")
        case .variable: String(localized: "Variable")
        case .opticalSize: String(localized: "Optical Size")
        case .color: String(localized: "Color")
        }
    }

    var words: [String] {
        switch self {
        case .italic: ["italic", "italics", "oblique", "slanted", "slant"]
        case .weight(let weight): [title.lowercased()] + (Self.canonicalWeights.first { $0.rank == weight }?.searchWords ?? [])
        case .width(let width): [title.lowercased()] + (Self.canonicalWidths.first { $0.rank == width }?.searchWords ?? [])
        case .weightNamed, .weightLighterThan, .weightHeavierThan, .widthNamed, .widthNarrowerThan, .widthWiderThan: []
        case .tabularFigures: ["tabular figures", "tabular", "tnum"]
        case .proportionalFigures: ["proportional figures", "proportional", "pnum"]
        case .liningFigures: ["lining figures", "lining", "lnum"]
        case .oldStyleFigures: ["oldstyle figures", "old-style figures", "old style figures", "oldstyle", "old-style", "onum"]
        case .variable: ["variable"]
        case .opticalSize: ["optical size", "opticalsize", "opsz"]
        case .color: ["color", "colour", "emoji"]
        }
    }

    public static func named(_ word: String) -> SearchToken? {
        let word = word.trimmingCharacters(in: .whitespaces).lowercased()
        if let weight = Int(word), canonicalWeights.contains(where: { $0.rank == weight }) { return .weight(weight) }
        if word == "condensed" { return .condensed }
        if word == "extended" { return .extended }
        if let found = all.first(where: { $0.words.contains(word) }) { return found }
        if let option = allWeights.first(where: { $0.name.lowercased() == word || $0.searchWords.contains(word) }) {
            return option.isClass ? .weight(option.rank) : .weightNamed(option.value, option.rank)
        }
        if let option = allWidths.first(where: { $0.name.lowercased() == word || $0.searchWords.contains(word) }) {
            return option.isClass ? .width(option.rank) : .widthNamed(option.value, option.rank)
        }
        return nil
    }

    private var kind: Int {
        switch self {
        case .italic: 0
        case .weight, .weightNamed, .weightLighterThan, .weightHeavierThan: 1
        case .width, .widthNamed, .widthNarrowerThan, .widthWiderThan: 2
        case .tabularFigures: 3
        case .oldStyleFigures: 4
        case .variable: 5
        case .proportionalFigures: 6
        case .liningFigures: 7
        case .opticalSize: 8
        case .color: 9
        }
    }

    var isWeight: Bool { kind == 1 }

    public static func normalized(_ tokens: [SearchToken]) -> [SearchToken] {
        tokens.indices.filter { index in !tokens[(index + 1)...].contains { $0.kind == tokens[index].kind } }.map { tokens[$0] }
    }

    public init?(rule: SmartRule) {
        switch (rule.field, rule.comparison, rule.value) {
        case (.kind, .is, "italics"): self = .italic
        case (.kind, .is, "variable"): self = .variable
        case (.kind, .is, "opticalSize"): self = .opticalSize
        case (.kind, .is, "color"): self = .color
        case (.weight, .is, let value):
            if let option = Self.weightByValue[value] {
                self = option.isClass ? .weight(option.rank) : .weightNamed(option.value, option.rank)
            } else if let weight = Int(value) {
                self = .weight(weight)
            } else { return nil }
        case (.weight, .lessThan, let value):
            if let option = Self.weightByValue[value] {
                self = .weightLighterThan(option.rank, option.value)
            } else if let weight = Int(value) {
                self = .weightLighterThan(weight, nil)
            } else { return nil }
        case (.weight, .greaterThan, let value):
            if let option = Self.weightByValue[value] {
                self = .weightHeavierThan(option.rank, option.value)
            } else if let weight = Int(value) {
                self = .weightHeavierThan(weight, nil)
            } else { return nil }
        case (.width, .is, "condensed"): self = .widthNarrowerThan(5, nil)
        case (.width, .lessThan, "condensed"): self = .widthNarrowerThan(3, nil)
        case (.width, .greaterThan, "condensed"): self = .widthWiderThan(3, nil)
        case (.width, .is, "extended"): self = .widthWiderThan(5, nil)
        case (.width, .lessThan, "extended"): self = .widthNarrowerThan(7, nil)
        case (.width, .greaterThan, "extended"): self = .widthWiderThan(7, nil)
        case (.width, .is, let value):
            if let option = Self.widthByValue[value] {
                self = option.isClass ? .width(option.rank) : .widthNamed(option.value, option.rank)
            } else if let width = Int(value), (1...9).contains(width) {
                self = .width(width)
            } else { return nil }
        case (.width, .lessThan, let value):
            if let option = Self.widthByValue[value] {
                self = .widthNarrowerThan(option.rank, option.value)
            } else if let width = Int(value), (1...9).contains(width) {
                self = .widthNarrowerThan(width, nil)
            } else { return nil }
        case (.width, .greaterThan, let value):
            if let option = Self.widthByValue[value] {
                self = .widthWiderThan(option.rank, option.value)
            } else if let width = Int(value), (1...9).contains(width) {
                self = .widthWiderThan(width, nil)
            } else { return nil }
        case (.figures, .is, "tabular"): self = .tabularFigures
        case (.figures, .is, "proportional"): self = .proportionalFigures
        case (.figures, .is, "lining"): self = .liningFigures
        case (.figures, .is, "oldStyle"): self = .oldStyleFigures
        default: return nil
        }
    }

    public static func ruleName(for rule: SmartRule) -> String? {
        let negated = rule.comparison == .isNot || rule.comparison == .notLessThan || rule.comparison == .notGreaterThan
        let positiveComparison = negated ? (rule.comparison.opposite ?? .is) : rule.comparison
        let positive = SmartRule(field: rule.field, comparison: positiveComparison, value: rule.value)
        let title: String?
        if let token = SearchToken(rule: positive) {
            title = token.localizedTitle
        } else if rule.field == .kind, rule.value == "monospaced" {
            title = String(localized: "Monospaced")
        } else {
            title = nil
        }
        return title.map { negated ? String(localized: "Not \($0)") : $0 }
    }

    public static func tokens(in rules: [SmartRule]) -> [SearchToken] {
        let all = rules.compactMap(SearchToken.init(rule:))
        let kept = Set(normalized(all) + oneStyle(in: rules))
        return all.filter(kept.contains)
    }

    public static func oneStyle(in rules: [SmartRule]) -> [SearchToken] {
        let all = rules.compactMap(SearchToken.init(rule:))
        return Dictionary(grouping: Set(all), by: \.kind).sorted { $0.key < $1.key }.flatMap { _, tokens in
            tokens.count == 1 || isRange(tokens) ? tokens : []
        }
    }

    private static func isRange(_ tokens: [SearchToken]) -> Bool {
        var above: Int?, below: Int?, exact: Int?
        for token in tokens {
            switch token {
            case .weightHeavierThan(let target, _), .widthWiderThan(let target, _): above = max(above ?? target, target)
            case .weightLighterThan(let target, _), .widthNarrowerThan(let target, _): below = min(below ?? target, target)
            case .weight(let target), .weightNamed(_, let target), .width(let target), .widthNamed(_, let target):
                guard exact == nil else { return false }
                exact = target
            default: return false
            }
        }
        if let exact { return exact > above ?? .min && exact < below ?? .max }
        guard let above, let below else { return true }
        return above + 1 < below
    }

    static func style(of tokens: [SearchToken], over typed: SearchQuery.Style? = nil) -> SearchQuery.Style? {
        var style = typed ?? SearchQuery.Style()
        var above: Int?, below: Int?
        for token in tokens {
            switch token {
            case .italic: style.isItalic = true
            case .weight(let weight), .weightNamed(_, let weight): style.weight = weight
            case .weightLighterThan(let weight, _): below = min(below ?? weight, weight)
            case .weightHeavierThan(let weight, _): above = max(above ?? weight, weight)
            case .width(let width), .widthNamed(_, let width): style.width = width
            case .widthNarrowerThan(let width, _):
                if width <= 5 { style.width = min(3, max(1, width - 1)) }
            case .widthWiderThan(let width, _):
                if width >= 5 { style.width = max(7, min(9, width + 1)) }
            case .tabularFigures, .proportionalFigures, .liningFigures, .oldStyleFigures, .variable, .opticalSize, .color: break
            }
        }
        func fits(_ weight: Int) -> Bool { weight > above ?? .min && weight < below ?? .max }
        let wanted = style.weight ?? 400
        if !fits(wanted) {
            if let nearest = canonicalWeights.map(\.rank).filter(fits).min(by: { abs($0 - wanted) < abs($1 - wanted) }) {
                style.weight = nearest
            } else if let above, let below {
                style.weight = (above + below) / 2
            } else {
                style.weight = above.map { max($0 + 1, 1000) } ?? below.map { min($0 - 1, 1) }
            }
        }
        return style == SearchQuery.Style() ? nil : style
    }

    public static func features(of tokens: [SearchToken]) -> [FeatureSetting] {
        var settings: [FeatureSetting] = []
        let tabular = tokens.contains(.tabularFigures), proportional = tokens.contains(.proportionalFigures)
        if tabular != proportional {
            settings.append(FeatureSetting(type: kNumberSpacingType, selector: tabular ? kMonospacedNumbersSelector : kProportionalNumbersSelector))
        }
        let lining = tokens.contains(.liningFigures), oldStyle = tokens.contains(.oldStyleFigures)
        if lining != oldStyle {
            settings.append(FeatureSetting(type: kNumberCaseType, selector: oldStyle ? kLowerCaseNumbersSelector : kUpperCaseNumbersSelector))
        }
        return settings
    }

    public static func features(of tokens: [SearchToken], for face: FontFace) -> [FeatureSetting] {
        let settings = features(of: tokens)
        return settings.isEmpty ? [] : FontFeatureGroup.resolveFigures(settings, for: face)
    }

    public static func libraryWeights(in families: [Family]) -> [StyleOption] {
        var seen: Set<String> = []
        for family in families {
            for libraryFace in family.faces {
                let face = libraryFace.face
                seen.insert(weightOptionValue(of: face))
                if let axis = face.weightAxis {
                    for option in canonicalWeights where axis.minimum <= Double(option.rank) && Double(option.rank) <= axis.maximum {
                        seen.insert(option.value)
                    }
                }
            }
        }
        let found = allWeights.filter { seen.contains($0.value) }
        return found.isEmpty ? canonicalWeights : found
    }

    public static func libraryWidths(in families: [Family]) -> [StyleOption] {
        var seen: Set<String> = []
        for family in families {
            for libraryFace in family.faces {
                seen.insert(widthOptionValue(of: libraryFace.face, in: family))
            }
        }
        let found = allWidths.filter { seen.contains($0.value) }
        return found.isEmpty ? canonicalWidths : found
    }
}

extension Family {
    public func matches(_ tokens: [SearchToken]) -> Bool {
        if tokens.contains(.tabularFigures), !faces.contains(where: { $0.face.figures.contains(.tabular) }) { return false }
        if tokens.contains(.proportionalFigures), !faces.contains(where: { $0.face.figures.contains(.proportional) }) { return false }
        if tokens.contains(.liningFigures), !faces.contains(where: { $0.face.figures.contains(.lining) }) { return false }
        if tokens.contains(.oldStyleFigures), !faces.contains(where: { $0.face.figures.contains(.oldStyle) }) { return false }
        if tokens.contains(.variable), !isVariable { return false }
        if tokens.contains(.opticalSize), !hasOpticalSize { return false }
        if tokens.contains(.color), !isColor { return false }
        return tokens.isEmpty || faces.contains(where: styleCheck(for: tokens))
    }

    func styleCheck(for tokens: [SearchToken], byName: Bool = false) -> (LibraryFace) -> Bool {
        let variable = tokens.contains(.variable)
        let opticalSize = tokens.contains(.opticalSize)
        let color = tokens.contains(.color)
        let italic = tokens.contains(.italic)
        let widthTokens = tokens.filter {
            switch $0 {
            case .width, .widthNamed, .widthNarrowerThan, .widthWiderThan: true
            default: false
            }
        }
        let weightTokens = tokens.filter {
            switch $0 {
            case .weight, .weightNamed, .weightLighterThan, .weightHeavierThan: true
            default: false
            }
        }
        let figures: [(SearchToken, Figures)] = [(.tabularFigures, .tabular), (.proportionalFigures, .proportional), (.liningFigures, .lining), (.oldStyleFigures, .oldStyle)]
        let wantedFigures = figures.filter { tokens.contains($0.0) }.map(\.1)
        return { library in
            let face = library.face
            let weightAxis = byName ? nil : face.weightAxis
            guard wantedFigures.allSatisfy(face.figures.contains) else { return false }
            if variable && face.axes.isEmpty { return false }
            if opticalSize && !face.hasOpticalSize { return false }
            if color && !face.isColor { return false }
            if italic && !face.isItalic { return false }
            if !widthTokens.isEmpty {
                let width = SearchToken.ruleWidthClass(of: face, in: self)
                for token in widthTokens {
                    switch token {
                    case .width(let target): if width != target { return false }
                    case .widthNamed(let key, _): if SearchToken.widthOptionValue(of: face, in: self) != key { return false }
                    case .widthNarrowerThan(let target, _): if width >= target { return false }
                    case .widthWiderThan(let target, _): if width <= target { return false }
                    default: break
                    }
                }
            }
            for token in weightTokens {
                switch token {
                case .weight(let target):
                    if let axis = weightAxis {
                        if Double(target) < axis.minimum || Double(target) > axis.maximum { return false }
                    } else if FontFace.weightBucket(SearchToken.ruleWeight(of: face)) != target {
                        return false
                    }
                case .weightNamed(let key, _):
                    if SearchToken.weightOptionValue(of: face) != key { return false }
                case .weightLighterThan(let target, _):
                    if let axis = weightAxis {
                        if Int(axis.minimum.rounded()) >= target { return false }
                    } else if Int(SearchToken.ruleWeight(of: face).rounded()) >= target {
                        return false
                    }
                case .weightHeavierThan(let target, _):
                    if let axis = weightAxis {
                        if Int(axis.maximum.rounded()) <= target { return false }
                    } else if Int(SearchToken.ruleWeight(of: face).rounded()) <= target {
                        return false
                    }
                default: break
                }
            }
            return true
        }
    }
}
