import CoreText
import Foundation

public struct FontFeatureGroup: Identifiable, Sendable {
    public enum Kind: Int, Sendable, Comparable {
        case stylisticSets, figures, letterCase, ligatures, alternates, spacing, eastAsian, localized, characterVariants

        public static func < (a: Kind, b: Kind) -> Bool { a.rawValue < b.rawValue }

        public var name: String {
            switch self {
            case .stylisticSets: "Stylistic Sets"
            case .figures: "Figures"
            case .letterCase: "Case"
            case .ligatures: "Ligatures"
            case .alternates: "Alternates"
            case .spacing: "Spacing"
            case .eastAsian: "East Asian Forms"
            case .localized: "Localized Forms"
            case .characterVariants: "Character Variants"
            }
        }
    }

    public struct Choice: Identifiable, Hashable, Sendable {
        public let name: String
        public let tag: String?
        public let setting: FeatureSetting?
        public var id: String { setting?.key ?? "" }
        public var checkboxName: String {
            if case .tag? = setting?.feature { return name }
            return tag.flatMap { FontFeatureGroup.switchNames[$0] } ?? name
        }
    }

    public struct Control: Identifiable, Sendable {
        public let id: String
        public let name: String
        public let choices: [Choice]
        public let isSwitch: Bool
        public internal(set) var defaultChoice: String?
        public internal(set) var isFigurePair = false
        public internal(set) var resting: FeatureSetting?
        var owns: [FeatureSetting.Feature] = []

        public var settings: [FeatureSetting] { choices.compactMap(\.setting) }

        public func chosen(in settings: [FeatureSetting]) -> Choice {
            choices.first { $0.setting.map(settings.contains) == true } ?? choices.first { $0.setting == nil } ?? choices[0]
        }

        public func choosing(_ choice: Choice, in settings: [FeatureSetting]) -> [FeatureSetting] {
            let mine = self.settings
            return settings.filter { !mine.contains($0) && $0 != resting && !owns.contains($0.feature) } + (choice.setting.map { [$0] } ?? [])
        }

        func owning(_ features: [FeatureSetting.Feature]) -> Control {
            var control = self
            control.owns = features
            return control
        }
    }

    public let kind: Kind
    public let controls: [Control]
    public var id: Kind { kind }
    public var name: String { kind.name }

    public static func load(for face: FontFace) -> [FontFeatureGroup] {
        guard let font = FontLoader.shared.ownFont(face, size: 12),
              let features = CTFontCopyFeatures(font) as? [[String: Any]] else { return [] }
        // Without a morx table, CoreText makes this type from aalt, whose "Alternate 3" is each glyph's third entry in a list, a different kind of shape for each letter.
        let hidesCharacterAlternatives = CTFontCopyTable(font, CTFontTableTag(kCTFontTableMorx), []) == nil
        var placed: [(kind: Kind, rank: Int, control: Control)] = []
        var positions: [Choice] = []
        for (order, feature) in features.enumerated() {
            let selectors = feature[kCTFontFeatureTypeSelectorsKey as String] as? [[String: Any]] ?? []
            let typeName = (feature[kCTFontFeatureTypeNameKey as String] as? String)?.trimmingCharacters(in: CharacterSet(charactersIn: "'")) ?? ""
            if let type = feature[kCTFontFeatureTypeIdentifierKey as String] as? Int {
                guard type != Int(kAllTypographicFeaturesType), !verticalTypes.contains(type),
                      !(hidesCharacterAlternatives && type == Int(kCharacterAlternativesType)) else { continue }
                let isShown = { (option: AATOption) in
                    option.tag.map { hiddenTags.contains($0) || verticalTags.contains($0) } != true
                        && !(type == Int(kAlternateKanaType) && option.selector / 2 == Int(kAlternateVertKanaOnSelector) / 2)
                }
                let options = selectors.compactMap(AATOption.init)
                if feature[kCTFontFeatureTypeExclusiveKey as String] as? Bool ?? false {
                    let menu = Menu(type: type, typeName: typeName, options: options.filter(isShown))
                    if type == Int(kVerticalPositionType), !menu.choices.isEmpty {
                        positions = menu.choices + positions.filter { $0.setting != nil }
                    } else if let kind = menu.kind, let control = menu.control {
                        placed.append((kind, menu.rank ?? 100 + order, control))
                    }
                } else {
                    for option in switches(options).filter(isShown) {
                        guard let kind = option.tag.flatMap(kind(ofTag:)) ?? kind(ofType: type) else { continue }
                        let name = type == Int(kLigaturesType) ? ligatureName(option.name) : option.name == "On" ? typeName : option.name
                        var control = switchControl(id: "\(type):\(option.selector)", name: name, tag: option.tag,
                                                    on: FeatureSetting(type: type, selector: option.selector),
                                                    off: FeatureSetting(type: type, selector: option.selector + 1), isOnByDefault: option.isDefault)
                        control.resting = FeatureSetting(type: type, selector: option.selector + (option.isDefault ? 0 : 1))
                        placed.append((kind, rank(ofTag: option.tag) ?? 100 + order, control))
                    }
                }
            } else if let tag = feature[kCTFontOpenTypeFeatureTag as String] as? String {
                let values = selectors.compactMap { selector -> (value: Int, name: String, isDefault: Bool)? in
                    guard let value = selector[kCTFontOpenTypeFeatureValue as String] as? Int,
                          let name = selector[kCTFontFeatureSelectorNameKey as String] as? String else { return nil }
                    return (value, name, selector[kCTFontFeatureSelectorDefaultKey as String] as? Bool ?? false)
                }
                guard values.count > 1, !hiddenTags.contains(tag), !verticalTags.contains(tag), let kind = kind(ofTag: tag) else { continue }
                let name = typeName.isEmpty ? tag : typeName
                let shown = switchNames[tag] ?? name
                let control: Control
                if values.count == 2, values.map(\.value).sorted() == [0, 1] {
                    let isOnByDefault = values.first { $0.value == 1 }?.isDefault ?? false
                    control = switchControl(id: tag, name: shown, tag: tag, on: FeatureSetting(tag: tag, value: 1),
                                            off: FeatureSetting(tag: tag, value: 0), isOnByDefault: isOnByDefault)
                } else {
                    let fallback = values.first(where: \.isDefault)?.value ?? values.first { $0.value == 0 }?.value
                    let listed = values.filter { $0.value != fallback }.map { value in
                        Choice(name: value.name, tag: tag, setting: FeatureSetting(tag: tag, value: value.value))
                    }
                    control = Control(id: tag, name: shown, choices: [Choice(name: "Default", tag: nil, setting: nil)] + listed, isSwitch: false)
                }
                placed.append((kind, rank(ofTag: tag) ?? 100 + order, control.owning([.tag(tag)])))
            }
        }
        let positionOrder = ["sups", "subs", "sinf", "ordn"]
        positions = positions.enumerated().sorted { a, b in
            let rank = { (choice: Choice, offset: Int) in choice.setting == nil ? -1 : choice.tag.flatMap(positionOrder.firstIndex) ?? positionOrder.count + offset }
            return rank(a.element, a.offset) < rank(b.element, b.offset)
        }.map(\.element)
        let isInferior = { (choice: Choice) in
            choice.tag == "subs" || choice.setting == FeatureSetting(type: Int(kVerticalPositionType), selector: Int(kInferiorsSelector))
        }
        let isScientific = { (choice: Choice) in
            choice.tag == "sinf" || choice.setting == FeatureSetting(type: Int(kVerticalPositionType), selector: Int(kScientificInferiorsSelector))
        }
        if let inferior = positions.first(where: isInferior)?.setting, let scientific = positions.first(where: isScientific)?.setting,
           draws(face, with: inferior, sameAs: scientific) {
            positions.removeAll(where: isScientific)
        }
        let positionsOn = positions.filter { $0.setting != nil }
        if let first = positionsOn.first, let setting = first.setting {
            let control = positionsOn.count == 1
                ? switchControl(id: "position", name: switchNames[first.tag ?? ""] ?? first.name, tag: first.tag,
                                on: setting, off: nil, isOnByDefault: false)
                : Control(id: "position", name: "Position", choices: [Choice(name: "Default", tag: nil, setting: nil)] + positionsOn, isSwitch: false)
            placed.append((.figures, 2, control.owning([.type(Int(kVerticalPositionType))])))
        }
        let figureTypes: [FeatureSetting.Feature] = [.type(Int(kNumberSpacingType)), .type(Int(kNumberCaseType))]
        let figures = placed.indices.filter { placed[$0].control.settings.contains { figureTypes.contains($0.feature) } }
        let digits = Digits(face)
        var unused = Set<Int>()
        for index in figures where isPair(placed[index].control) {
            let others = figures.filter { $0 != index }.flatMap { placed[$0].control.settings }
            let contexts = [[]] + others.map { [$0] }
            guard digits.change(placed[index].control, besides: contexts) else {
                unused.insert(index)
                continue
            }
            placed[index].control.isFigurePair = true
            placed[index].control.defaultChoice = digits.sameAsDefault(placed[index].control, besides: contexts)
        }
        placed = placed.enumerated().filter { !unused.contains($0.offset) }.map(\.element)
        let grouped = Dictionary(grouping: placed, by: \.kind)
        return grouped.keys.sorted().map { kind in
            let controls = grouped[kind]!.enumerated().sorted { ($0.element.rank, $0.offset) < ($1.element.rank, $1.offset) }.map(\.element.control)
            return FontFeatureGroup(kind: kind, controls: controls)
        }
    }

    private struct AATOption {
        let selector: Int
        let name: String
        let tag: String?
        let isDefault: Bool

        init?(_ selector: [String: Any]) {
            guard let id = selector[kCTFontFeatureSelectorIdentifierKey as String] as? Int,
                  let name = selector[kCTFontFeatureSelectorNameKey as String] as? String else { return nil }
            self.selector = id
            self.name = name
            tag = selector[kCTFontOpenTypeFeatureTag as String] as? String
            isDefault = selector[kCTFontFeatureSelectorDefaultKey as String] as? Bool ?? false
        }

        init(_ option: AATOption, isDefault: Bool) {
            selector = option.selector
            name = option.name
            tag = option.tag
            self.isDefault = isDefault
        }
    }

    private struct Menu {
        let type: Int
        let kind: Kind?
        let rank: Int?
        let name: String
        let typeName: String
        let defaultOption: AATOption?
        let choices: [Choice]

        init(type: Int, typeName: String, options: [AATOption]) {
            self.type = type
            self.typeName = typeName
            defaultOption = options.first(where: \.isDefault)
            kind = FontFeatureGroup.kind(ofType: type)
            let named: (String, Int?) = switch type {
            case Int(kNumberCaseType): ("Style", 0)
            case Int(kNumberSpacingType): ("Width", 1)
            case Int(kVerticalPositionType): ("Position", 2)
            case Int(kFractionsType): ("Fractions", 3)
            case Int(kLowerCaseType): ("Lowercase", 0)
            case Int(kUpperCaseType): ("Capitals", 1)
            default: (typeName, nil)
            }
            name = named.0
            rank = named.1
            let isFigures = type == Int(kNumberCaseType) || type == Int(kNumberSpacingType)
            let fallback = options.first(where: \.isDefault).flatMap { isFigures && options.count == 2 && !options.contains { Menu.isUndoing($0.name) } ? nil : $0.selector }
            let defaultName = type == Int(kFractionsType) ? "Off" : "Default"
            let listed = options.map { option in
                option.selector == fallback
                    ? Choice(name: defaultName, tag: nil, setting: nil)
                    : Choice(name: option.tag.flatMap { choiceNames[$0] } ?? (isFigures ? figureName(option.name) : nil) ?? (option.name == "No Change" ? "Off" : option.name), tag: option.tag,
                             setting: FeatureSetting(type: type, selector: option.selector))
            }
            choices = [Choice(name: defaultName, tag: nil, setting: nil)] + listed.filter { $0.setting != nil }
        }

        var control: Control? {
            var control = plainControl
            control?.resting = defaultOption.map { FeatureSetting(type: type, selector: $0.selector) }
            return control
        }

        private var plainControl: Control? {
            guard choices.count > 1 else { return nil }
            guard choices.count == 2, let on = choices.last, let setting = on.setting else {
                return Control(id: "\(type)", name: name, choices: choices, isSwitch: false).owning([.type(type)])
            }
            // The one choice besides the default undoes the feature, like Geeza Pro's Cursive Connections, whose letters join unless "No Change" is chosen.
            if Menu.isUndoing(on.name), let defaultOption, !Menu.isUndoing(defaultOption.name) {
                let shown = [Int(kNumberCaseType), Int(kNumberSpacingType)].contains(type) ? figureName(defaultOption.name) : nil
                return switchControl(id: "\(type)", name: shown ?? (name == typeName ? typeName : defaultOption.name), tag: defaultOption.tag,
                                     on: setting, off: setting, isOnByDefault: true).owning([.type(type)])
            }
            return switchControl(id: "\(type)", name: on.tag.flatMap { switchNames[$0] } ?? on.name, tag: on.tag,
                                 on: setting, off: nil, isOnByDefault: false).owning([.type(type)])
        }

        static func isUndoing(_ name: String) -> Bool {
            ["Off", "None", "Normal", "Default"].contains(name) || name.hasPrefix("No ")
        }
    }

    private static func switchControl(id: String, name: String, tag: String?, on: FeatureSetting, off: FeatureSetting?,
                                      isOnByDefault: Bool) -> Control {
        let shown = tag.flatMap { switchNames[$0] } ?? name
        let choices = [
            Choice(name: "Off", tag: nil, setting: isOnByDefault ? off : nil),
            Choice(name: "On", tag: tag, setting: isOnByDefault ? nil : on),
        ]
        return Control(id: id, name: shown, choices: choices, isSwitch: true)
    }

    private static func switches(_ listed: [AATOption]) -> [AATOption] {
        // AAT pairs each switch's on selector, an even number, with an off one, the next odd number.
        let on = listed.filter { $0.selector.isMultiple(of: 2) }
        let off = Dictionary(listed.filter { !$0.selector.isMultiple(of: 2) }.map { ($0.selector - 1, $0.isDefault) }, uniquingKeysWith: { a, _ in a })
        guard !on.isEmpty, off.keys.allSatisfy({ key in on.contains { $0.selector == key } }) else { return [] }
        return on.map { option in
            guard let offIsDefault = off[option.selector] else { return option }
            return AATOption(option, isDefault: option.isDefault || !offIsDefault)
        }
    }

    private static func kind(ofType type: Int) -> Kind? {
        switch type {
        case Int(kLigaturesType): .ligatures
        case Int(kNumberSpacingType), Int(kNumberCaseType), Int(kVerticalPositionType), Int(kFractionsType): .figures
        case Int(kLetterCaseType), Int(kLowerCaseType), Int(kUpperCaseType), Int(kCaseSensitiveLayoutType): .letterCase
        case Int(kContextualAlternatesType), Int(kSmartSwashType), Int(kCharacterAlternativesType), Int(kOrnamentSetsType),
             Int(kTypographicExtrasType), Int(kCursiveConnectionType), Int(kItalicCJKRomanType), Int(kDesignComplexityType),
             Int(kStyleOptionsType), Int(kDiacriticsType): .alternates
        case Int(kStylisticAlternativesType): .stylisticSets
        case Int(kTextSpacingType), Int(kKanaSpacingType), Int(kIdeographicSpacingType), Int(kCJKRomanSpacingType),
             Int(kOverlappingCharactersType): .spacing
        case Int(kCharacterShapeType), Int(kTransliterationType), Int(kAnnotationType), Int(kRubyKanaType),
             Int(kCJKSymbolAlternativesType), Int(kIdeographicAlternativesType), Int(kAlternateKanaType): .eastAsian
        case Int(kLanguageTagType): .localized
        default: nil
        }
    }

    private static let verticalTypes: Set<Int> = [Int(kVerticalSubstitutionType), Int(kCJKVerticalRomanPlacementType)]
    private static let verticalTags: Set<String> = ["vert", "vrt2", "vkna", "vhal", "vpal", "valt", "vkrn", "vrtr", "vchw"]
    private static let hiddenTags: Set<String> = ["kern", "numr", "dnom"]

    private struct Laid: Equatable {
        let glyph: CGGlyph
        let position: CGPoint
        let advance: CGSize

        // A variable font's instance lays out the same glyphs a hair apart with a feature on, in the last digits of a Double.
        static func == (a: Laid, b: Laid) -> Bool {
            a.glyph == b.glyph && abs(a.position.x - b.position.x) < 0.01 && abs(a.position.y - b.position.y) < 0.01
                && abs(a.advance.width - b.advance.width) < 0.01 && abs(a.advance.height - b.advance.height) < 0.01
        }
    }

    private static func draws(_ face: FontFace, with setting: FeatureSetting, sameAs other: FeatureSetting) -> Bool {
        let sample = drawable("0123456789+-−=().,abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ", in: face)
        guard !sample.isEmpty else { return false }
        let laid = layout(sample, in: face, with: [setting])
        return laid != layout(sample, in: face, with: []) && laid == layout(sample, in: face, with: [other])
    }

    private static func isPair(_ control: Control) -> Bool {
        control.choices.count == 3 && control.choices[0].setting == nil
            && Set(control.choices.dropFirst().compactMap(\.setting?.selector)) == [0, 1]
    }

    private final class Digits {
        let face: FontFace
        lazy var text = FontFeatureGroup.drawable("0123456789", in: face)
        private var laid: [[FeatureSetting]: [Laid]] = [:]

        init(_ face: FontFace) { self.face = face }

        func layout(_ features: [FeatureSetting]) -> [Laid] {
            if let found = laid[features] { return found }
            let made = FontFeatureGroup.layout(text, in: face, with: features)
            laid[features] = made
            return made
        }

        func change(_ control: Control, besides contexts: [[FeatureSetting]]) -> Bool {
            guard !text.isEmpty else { return true }
            return contexts.contains { context in control.settings.contains { layout(context + [$0]) != layout(context) } }
        }

        func sameAsDefault(_ control: Control, besides contexts: [[FeatureSetting]]) -> String? {
            guard !text.isEmpty else { return nil }
            let same = control.choices.dropFirst().filter { choice in
                choice.setting.map { setting in contexts.allSatisfy { layout($0 + [setting]) == layout($0) } } == true
            }
            return same.count == 1 ? same[0].id : nil
        }
    }

    private static func figureName(_ name: String) -> String? {
        let name = name.lowercased()
        if name.contains("old") || name.contains("lower") { return "Oldstyle" }
        if name.contains("lining") || name.contains("upper") { return "Lining" }
        if name.contains("monospaced") || name.contains("tabular") { return "Tabular" }
        if name.contains("proportional") { return "Proportional" }
        return nil
    }

    private static func drawable(_ characters: String, in face: FontFace) -> String {
        let plain = FontLoader.shared.font(face, size: 12, cached: false)
        return String(characters.filter { character in
            var units = Array(String(character).utf16)
            var glyphs = [CGGlyph](repeating: 0, count: units.count)
            return CTFontGetGlyphsForCharacters(plain, &units, &glyphs, units.count)
        })
    }

    private static func layout(_ sample: String, in face: FontFace, with features: [FeatureSetting]) -> [Laid] {
        let font = FontLoader.shared.font(face, size: 12, features: features, cached: false)
        let text = NSAttributedString(string: sample, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
        return (CTLineGetGlyphRuns(CTLineCreateWithAttributedString(text)) as? [CTRun] ?? []).flatMap { run in
            let count = CTRunGetGlyphCount(run)
            var glyphs = [CGGlyph](repeating: 0, count: count)
            var positions = [CGPoint](repeating: .zero, count: count)
            var advances = [CGSize](repeating: .zero, count: count)
            CTRunGetGlyphs(run, CFRange(), &glyphs)
            CTRunGetPositions(run, CFRange(), &positions)
            CTRunGetAdvances(run, CFRange(), &advances)
            return (0..<count).map { Laid(glyph: glyphs[$0], position: positions[$0], advance: advances[$0]) }
        }
    }

    private static func ligatureName(_ name: String) -> String {
        let short = name.hasSuffix(" Ligatures") ? String(name.dropLast(" Ligatures".count)) : name
        return ["Common": "Standard", "Default": "Standard", "Rare": "Discretionary", "Additional": "Discretionary"][short] ?? short
    }

    private static func kind(ofTag tag: String) -> Kind? {
        if tag.hasPrefix("ss"), Int(tag.dropFirst(2)) != nil { return .stylisticSets }
        if tag.hasPrefix("cv"), Int(tag.dropFirst(2)) != nil { return .characterVariants }
        switch tag {
        case "liga", "clig", "dlig", "hlig", "rlig": return .ligatures
        case "onum", "lnum", "tnum", "pnum", "zero", "frac", "afrc", "sups", "subs", "sinf", "ordn": return .figures
        case "case", "cpsp", "smcp", "c2sc", "pcap", "c2pc", "unic", "titl": return .letterCase
        case "calt", "salt", "swsh", "cswh", "hist", "ornm", "ital": return .alternates
        case "pwid", "fwid", "hwid", "twid", "qwid", "palt", "halt", "pkna", "chws", "opbd", "lfbd", "rtbd": return .spacing
        case "trad", "smpl", "jp78", "jp83", "jp90", "jp04", "expt", "nlck", "hojo", "tnam", "ruby", "hkna", "nalt", "ljmo", "vjmo", "tjmo": return .eastAsian
        case "locl": return .localized
        default: return nil
        }
    }

    private static func rank(ofTag tag: String?) -> Int? {
        guard let tag else { return nil }
        if let number = Int(tag.dropFirst(2)), tag.hasPrefix("ss") || tag.hasPrefix("cv") { return number }
        let orders = [
            ["onum", "lnum", "tnum", "pnum", "sups", "frac", "zero"],
            ["smcp", "c2sc", "case", "cpsp", "unic", "titl"],
            ["liga", "clig", "dlig", "hlig", "rlig"],
            ["calt", "salt", "swsh", "cswh", "hist", "ornm"],
        ]
        for order in orders {
            if let index = order.firstIndex(of: tag) { return tag == "zero" ? 4 : index }
        }
        return nil
    }

    private static let choiceNames = [
        "onum": "Oldstyle", "lnum": "Lining", "tnum": "Tabular", "pnum": "Proportional",
        "sups": "Superior", "subs": "Inferior", "sinf": "Scientific Inferior", "ordn": "Ordinals",
        "frac": "Diagonal", "afrc": "Stacked", "smcp": "Small Caps", "pcap": "Petite Caps", "c2sc": "Small Caps", "c2pc": "Petite Caps",
    ]

    static let switchNames = [
        "onum": "Oldstyle", "lnum": "Lining", "tnum": "Tabular", "pnum": "Proportional", "zero": "Slashed Zero",
        "sups": "Superiors", "subs": "Inferiors", "sinf": "Scientific Inferiors", "ordn": "Ordinals",
        "frac": "Fractions", "afrc": "Stacked Fractions",
        "smcp": "Small Caps", "pcap": "Petite Caps", "c2sc": "Caps to Small Caps", "c2pc": "Caps to Petite Caps",
        "case": "Case-Sensitive Forms", "cpsp": "Capital Spacing", "unic": "Unicase", "titl": "Titling",
        "liga": "Standard", "clig": "Contextual", "dlig": "Discretionary", "hlig": "Historical", "rlig": "Required",
        "hkna": "Horizontal Kana Alternates", "calt": "Contextual", "salt": "Stylistic", "swsh": "Swash", "cswh": "Contextual Swash", "hist": "Historical Forms", "ornm": "Ornaments",
    ]
}
