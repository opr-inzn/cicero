import CoreText
import Foundation

public struct FontFeatureGroup: Identifiable, Sendable {
    public enum Kind: Int, Sendable, Comparable {
        case stylisticSets, figures, letterCase, ligatures, alternates, spacing, eastAsian, localized, characterVariants

        public static func < (a: Kind, b: Kind) -> Bool { a.rawValue < b.rawValue }

        public var name: String {
            switch self {
            case .stylisticSets: String(localized: "Stylistic Sets")
            case .figures: String(localized: "Figures")
            case .letterCase: String(localized: "Case")
            case .ligatures: String(localized: "Ligatures")
            case .alternates: String(localized: "Alternates")
            case .spacing: String(localized: "Spacing")
            case .eastAsian: String(localized: "East Asian Forms")
            case .localized: String(localized: "Localized Forms")
            case .characterVariants: String(localized: "Character Variants")
            }
        }
    }

    public struct Choice: Identifiable, Hashable, Sendable {
        public let name: String
        public let tag: String?
        public let setting: FeatureSetting?
        public var id: String { setting?.key ?? "" }
    }

    public struct Control: Identifiable, Sendable {
        public let id: String
        public let name: String
        public let choices: [Choice]
        public let isSwitch: Bool
        var owns: [FeatureSetting.Feature] = []

        public var settings: [FeatureSetting] { choices.compactMap(\.setting) }

        public func chosen(in settings: [FeatureSetting]) -> Choice {
            choices.first { $0.setting.map(settings.contains) == true } ?? choices.first { $0.setting == nil } ?? choices[0]
        }

        public func choosing(_ choice: Choice, in settings: [FeatureSetting]) -> [FeatureSetting] {
            let mine = self.settings
            return settings.filter { !mine.contains($0) && !owns.contains($0.feature) } + (choice.setting.map { [$0] } ?? [])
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
                        let control = switchControl(id: "\(type):\(option.selector)", name: name, tag: option.tag,
                                                    on: FeatureSetting(type: type, selector: option.selector),
                                                    off: FeatureSetting(type: type, selector: option.selector + 1), isOnByDefault: option.isDefault)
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
                    control = Control(id: tag, name: shown, choices: [Choice(name: String(localized: "Default"), tag: nil, setting: nil)] + listed, isSwitch: false)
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
                : Control(id: "position", name: String(localized: "Position"), choices: [Choice(name: String(localized: "Default"), tag: nil, setting: nil)] + positionsOn, isSwitch: false)
            placed.append((.figures, 2, control.owning([.type(Int(kVerticalPositionType))])))
        }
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
            case Int(kNumberCaseType): (String(localized: "Style"), 0)
            case Int(kNumberSpacingType): (String(localized: "Width"), 1)
            case Int(kVerticalPositionType): (String(localized: "Position"), 2)
            case Int(kFractionsType): (String(localized: "Fractions"), 3)
            case Int(kLowerCaseType): (String(localized: "Lowercase"), 0)
            case Int(kUpperCaseType): (String(localized: "Capitals"), 1)
            default: (typeName, nil)
            }
            name = named.0
            rank = named.1
            let fallback = options.first(where: \.isDefault)?.selector
            let defaultName = type == Int(kFractionsType) ? String(localized: "Off") : String(localized: "Default")
            let listed = options.map { option in
                option.selector == fallback
                    ? Choice(name: defaultName, tag: nil, setting: nil)
                    : Choice(name: option.tag.flatMap { choiceNames[$0] } ?? (option.name == "No Change" ? String(localized: "Off") : option.name), tag: option.tag,
                             setting: FeatureSetting(type: type, selector: option.selector))
            }
            choices = [Choice(name: defaultName, tag: nil, setting: nil)] + listed.filter { $0.setting != nil }
        }

        var control: Control? {
            guard choices.count > 1 else { return nil }
            guard choices.count == 2, let on = choices.last, let setting = on.setting else {
                return Control(id: "\(type)", name: name, choices: choices, isSwitch: false).owning([.type(type)])
            }
            // The one choice besides the default undoes the feature, like Geeza Pro's Cursive Connections, whose letters join unless "No Change" is chosen.
            if isUndoing(on.name), let defaultOption, !isUndoing(defaultOption.name) {
                return switchControl(id: "\(type)", name: name == typeName ? typeName : defaultOption.name, tag: defaultOption.tag,
                                     on: setting, off: setting, isOnByDefault: true).owning([.type(type)])
            }
            return switchControl(id: "\(type)", name: on.tag.flatMap { switchNames[$0] } ?? on.name, tag: on.tag,
                                 on: setting, off: nil, isOnByDefault: false).owning([.type(type)])
        }

        private func isUndoing(_ name: String) -> Bool {
            ["Off", "None", "Normal", "Default", String(localized: "Off"), String(localized: "Default")].contains(name) || name.hasPrefix("No ")
        }
    }

    private static func switchControl(id: String, name: String, tag: String?, on: FeatureSetting, off: FeatureSetting?,
                                      isOnByDefault: Bool) -> Control {
        let shown = tag.flatMap { switchNames[$0] } ?? name
        let choices = [
            Choice(name: String(localized: "Off"), tag: nil, setting: isOnByDefault ? off : nil),
            Choice(name: String(localized: "On"), tag: tag, setting: isOnByDefault ? nil : on),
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
    }

    private static func draws(_ face: FontFace, with setting: FeatureSetting, sameAs other: FeatureSetting) -> Bool {
        let plain = FontLoader.shared.font(face, size: 12, cached: false)
        let sample = String("0123456789+-−=().,abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ".filter { character in
            var units = Array(String(character).utf16)
            var glyphs = [CGGlyph](repeating: 0, count: units.count)
            return CTFontGetGlyphsForCharacters(plain, &units, &glyphs, units.count)
        })
        guard !sample.isEmpty else { return false }
        func layout(_ features: [FeatureSetting]) -> [Laid] {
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
        let laid = layout([setting])
        return laid != layout([]) && laid == layout([other])
    }

    private static func ligatureName(_ name: String) -> String {
        let short = name.hasSuffix(" Ligatures") ? String(name.dropLast(" Ligatures".count)) : name
        return [
            "Common": String(localized: "Standard"),
            "Default": String(localized: "Standard"),
            "Rare": String(localized: "Discretionary"),
            "Additional": String(localized: "Discretionary"),
        ][short] ?? short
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

    private static let choiceNames: [String: String] = [
            "onum": String(localized: "Oldstyle"),
            "lnum": String(localized: "Lining"),
            "tnum": String(localized: "Tabular"),
            "pnum": String(localized: "Proportional"),
            "sups": String(localized: "Superior"),
            "subs": String(localized: "Inferior"),
            "sinf": String(localized: "Scientific Inferior"),
            "ordn": String(localized: "Ordinals"),
            "frac": String(localized: "Diagonal"),
            "afrc": String(localized: "Stacked"),
            "smcp": String(localized: "Small Caps"),
            "pcap": String(localized: "Petite Caps"),
            "c2sc": String(localized: "Small Caps"),
            "c2pc": String(localized: "Petite Caps"),
        ]

    private static let switchNames: [String: String] = [
            "onum": String(localized: "Oldstyle"),
            "lnum": String(localized: "Lining"),
            "tnum": String(localized: "Tabular"),
            "pnum": String(localized: "Proportional"),
            "zero": String(localized: "Slashed Zero"),
            "sups": String(localized: "Superiors"),
            "subs": String(localized: "Inferiors"),
            "sinf": String(localized: "Scientific Inferiors"),
            "ordn": String(localized: "Ordinals"),
            "frac": String(localized: "Fractions"),
            "afrc": String(localized: "Stacked Fractions"),
            "smcp": String(localized: "Small Caps"),
            "pcap": String(localized: "Petite Caps"),
            "c2sc": String(localized: "Caps to Small Caps"),
            "c2pc": String(localized: "Caps to Petite Caps"),
            "case": String(localized: "Case-Sensitive Forms"),
            "cpsp": String(localized: "Capital Spacing"),
            "unic": String(localized: "Unicase"),
            "titl": String(localized: "Titling"),
            "liga": String(localized: "Standard"),
            "clig": String(localized: "Contextual"),
            "dlig": String(localized: "Discretionary"),
            "hlig": String(localized: "Historical"),
            "rlig": String(localized: "Required"),
            "hkna": String(localized: "Horizontal Kana Alternates"),
            "calt": String(localized: "Contextual"),
            "salt": String(localized: "Stylistic"),
            "swsh": String(localized: "Swash"),
            "cswh": String(localized: "Contextual Swash"),
            "hist": String(localized: "Historical Forms"),
            "ornm": String(localized: "Ornaments"),
        ]
}
