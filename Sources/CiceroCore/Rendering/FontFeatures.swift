import CoreText
import Foundation
import Synchronization

public struct FontFeatureGroup: Identifiable, Sendable {
    public enum Kind: Int, Sendable, Comparable {
        case stylisticSets, figures, letterCase, ligatures, alternates, spacing, eastAsian, localized, characterVariants, vertical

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
            case .vertical: String(localized: "Vertical")
            }
        }
    }

    public struct Choice: Identifiable, Hashable, Sendable {
        public let name: String
        public let tag: String?
        public let setting: FeatureSetting?
        public var id: String { setting?.key ?? "" }
        public var checkboxName: String {
            switch setting?.feature {
            case .tag?, .type(Int(kNumberCaseType))?, .type(Int(kNumberSpacingType))?: name
            default: tag.flatMap { FontFeatureGroup.switchNames[$0] } ?? name
            }
        }
    }

    public struct Control: Identifiable, Sendable {
        struct FigureContext: Sendable {
            struct Pair: Hashable, Sendable {
                let mine: FeatureSetting?
                let other: FeatureSetting?
            }

            let isOpenType: Bool
            let defaultSetting: FeatureSetting?
            let otherSettings: Set<FeatureSetting>
            let otherOrderedSettings: [FeatureSetting]
            let otherDefaultSetting: FeatureSetting?
            let otherOwns: [FeatureSetting.Feature]
            let otherResting: FeatureSetting?
            let drawings: [Pair: Int]
            let unsetShown: [Pair: String?]
            let otherMeasuredClass: [Pair: String]
            let otherChoiceClass: [String: String]

            func isMasked(_ mine: FeatureSetting, by other: FeatureSetting?, mySettings: [FeatureSetting]) -> Bool {
                guard !isOpenType, let other else { return false }
                guard drawings[Pair(mine: mine, other: other)] == drawings[Pair(mine: nil, other: other)] else { return false }
                if mine == defaultSetting {
                    return mySettings.allSatisfy { drawings[Pair(mine: $0, other: other)] == drawings[Pair(mine: nil, other: other)] }
                }
                return true
            }

            func isOtherMasked(_ other: FeatureSetting, by mine: FeatureSetting?) -> Bool {
                guard !isOpenType, let mine else { return false }
                guard drawings[Pair(mine: mine, other: other)] == drawings[Pair(mine: mine, other: nil)] else { return false }
                if other == otherDefaultSetting {
                    return otherOrderedSettings.allSatisfy { drawings[Pair(mine: mine, other: $0)] == drawings[Pair(mine: mine, other: nil)] }
                }
                return true
            }
        }

        public let id: String
        public let name: String
        public let choices: [Choice]
        public let isSwitch: Bool
        public internal(set) var defaultChoice: String?
        public internal(set) var isFigurePair = false
        public internal(set) var resting: FeatureSetting?
        var owns: [FeatureSetting.Feature] = []
        var figureContext: FigureContext?

        public var settings: [FeatureSetting] { choices.compactMap(\.setting) }

        public func chosen(in settings: [FeatureSetting]) -> Choice {
            choices.first { $0.setting.map(settings.contains) == true } ?? choices.first { $0.setting == nil } ?? choices[0]
        }

        public var defaultSetting: FeatureSetting? {
            choices.first { $0.id == defaultChoice }?.setting ?? resting
        }

        public func shown(in settings: [FeatureSetting]) -> String? {
            if let context = figureContext {
                let mine = chosen(in: settings).setting
                let other = settings.first { context.otherSettings.contains($0) }
                if let mine, !context.isMasked(mine, by: other, mySettings: self.settings) {
                    return mine.key
                }
                return context.unsetShown[FigureContext.Pair(mine: mine, other: other)] ?? nil
            }
            let chosen = chosen(in: settings)
            if chosen.setting == nil, choices[0].setting == nil, let defaultChoice { return defaultChoice }
            return chosen.id
        }

        public func isDisabled(_ choice: Choice, in settings: [FeatureSetting]) -> Bool {
            guard let context = figureContext, !context.isOpenType else { return false }
            let targetID = choice.setting == nil ? (defaultChoice ?? choice.id) : choice.id
            if shown(in: settings) == targetID { return false }
            let targetSetting = choices.first { $0.id == targetID }?.setting
            let mine = chosen(in: settings).setting
            let other = settings.first { context.otherSettings.contains($0) }
            return context.drawings[FigureContext.Pair(mine: targetSetting, other: other)]
                == context.drawings[FigureContext.Pair(mine: mine, other: other)]
        }

        public func isAlwaysNeutral(_ setting: FeatureSetting) -> Bool {
            if let context = figureContext {
                return ([nil] + context.otherOrderedSettings).allSatisfy { other in
                    context.drawings[FigureContext.Pair(mine: setting, other: other)]
                        == context.drawings[FigureContext.Pair(mine: nil, other: other)]
                }
            }
            return setting == resting || setting.key == defaultChoice
        }

        public func choosing(_ choice: Choice, in settings: [FeatureSetting]) -> [FeatureSetting] {
            let mine = self.settings
            return settings.filter { !mine.contains($0) && $0 != resting && !owns.contains($0.feature) } + (choice.setting.map { [$0] } ?? [])
        }

        public func choosing(_ choice: Choice, in settings: [FeatureSetting], over search: [FeatureSetting]) -> [FeatureSetting]? {
            guard let context = figureContext else { return nil }
            let effective = settings + search.filter { feature in !settings.contains { $0.feature == feature.feature } }
            if isDisabled(choice, in: effective) { return settings }

            let mine = self.settings
            let currentSavedA = chosen(in: settings).setting
            let currentSavedB = settings.first { context.otherSettings.contains($0) }
            let searchA = search.first { mine.contains($0) }
            let searchB = search.first { context.otherSettings.contains($0) }
            let beforeA = currentSavedA ?? searchA
            let beforeB = currentSavedB ?? searchB

            let defaultID = defaultChoice ?? choices[0].id
            let targetID = choice.setting == nil ? defaultID : choice.id
            let targetSetting = choices.first { $0.id == targetID }?.setting

            func savedA(with effB: FeatureSetting?) -> FeatureSetting? {
                guard let targetSetting else { return nil }
                let needsOverride = searchA != nil && searchA != targetSetting
                let needsForOther = context.drawings[FigureContext.Pair(mine: searchA, other: effB)]
                    != context.drawings[FigureContext.Pair(mine: targetSetting, other: effB)]
                return (needsOverride || needsForOther) ? targetSetting : nil
            }

            let currentDrawing = context.drawings[FigureContext.Pair(mine: beforeA, other: beforeB)]
            let sameDrawingWithOther = context.isOpenType
                && shown(in: effective) != targetID
                && beforeB != nil
                && context.drawings[FigureContext.Pair(mine: targetSetting, other: beforeB)] == currentDrawing

            var saveB: FeatureSetting?
            var saveA: FeatureSetting?

            if sameDrawingWithOther, context.unsetShown[FigureContext.Pair(mine: nil, other: beforeB)] != targetID {
                let clearedB = (searchB != nil && searchB != context.otherDefaultSetting) ? context.otherDefaultSetting : nil
                let clearedEffB = clearedB ?? searchB
                let clearedDrawing = context.drawings[FigureContext.Pair(mine: targetSetting, other: clearedEffB)]
                let clearedChanges = clearedDrawing != currentDrawing
                    && (targetID == defaultID || clearedDrawing != context.drawings[FigureContext.Pair(mine: nil, other: clearedEffB)])
                if clearedChanges {
                    saveB = clearedB
                    saveA = savedA(with: clearedEffB)
                } else {
                    saveB = currentSavedB
                    saveA = targetSetting != searchA ? targetSetting : nil
                }
            } else {
                saveA = savedA(with: beforeB)
                let effA = saveA ?? searchA

                if let beforeB {
                    saveB = context.isOtherMasked(beforeB, by: effA) ? nil : currentSavedB
                } else {
                    let prevClass = context.otherMeasuredClass[FigureContext.Pair(mine: beforeA, other: nil)]
                    let nextClass = context.otherMeasuredClass[FigureContext.Pair(mine: effA, other: nil)]
                    if let prevClass, nextClass != prevClass {
                        let candidates = context.otherOrderedSettings.filter { candidate in
                            context.otherMeasuredClass[FigureContext.Pair(mine: effA, other: candidate)] == prevClass
                                && (effA == nil || !context.isMasked(effA!, by: candidate, mySettings: mine))
                        }
                        let byClass = candidates.filter { context.otherChoiceClass[$0.key] == prevClass }
                        let pool = byClass.isEmpty ? candidates : byClass
                        saveB = pool.first { $0 == context.otherDefaultSetting } ?? pool.first
                    }
                }

                if let keptB = saveB {
                    let needsOverride = searchB != nil && searchB != keptB
                    let needsForMine = context.drawings[FigureContext.Pair(mine: effA, other: searchB)]
                        != context.drawings[FigureContext.Pair(mine: effA, other: keptB)]
                    if !needsOverride && !needsForMine {
                        saveB = nil
                    }
                }

                saveA = savedA(with: saveB ?? searchB)
            }

            let hasStale = settings.contains { setting in
                let isMine = mine.contains(setting) || setting == resting || owns.contains(setting.feature)
                let isOther = context.otherSettings.contains(setting) || setting == context.otherResting || context.otherOwns.contains(setting.feature)
                return (isMine && setting != currentSavedA) || (isOther && setting != currentSavedB)
            }
            if !hasStale, saveA == currentSavedA, saveB == currentSavedB {
                return settings
            }
            let kept = settings.filter { setting in
                !mine.contains(setting) && setting != resting && !owns.contains(setting.feature)
                    && !context.otherSettings.contains(setting) && setting != context.otherResting && !context.otherOwns.contains(setting.feature)
            }
            let added = saveB != nil && saveB == currentSavedB
                ? [saveB, saveA].compactMap { $0 }
                : [saveA, saveB].compactMap { $0 }
            return kept + added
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
        guard let font = FontLoader.shared.ownFont(face, size: 12) else { return [] }
        let features = CTFontCopyFeatures(font) as? [[String: Any]] ?? []
        let hasMorx = CTFontCopyTable(font, CTFontTableTag(kCTFontTableMorx), []) != nil
        // Without a morx table, CoreText makes this type from aalt, whose "Alternate 3" is each glyph's third entry in a list, a different kind of shape for each letter.
        let hidesCharacterAlternatives = !hasMorx
        var placed: [(kind: Kind, rank: Int, control: Control)] = []
        var positions: [Choice] = []
        var positionOff: FeatureSetting?
        var positionDefault: String?
        var positionResting: FeatureSetting?
        var figureFeatures: [FigureFeature] = []
        for (order, feature) in features.enumerated() {
            let selectors = feature[kCTFontFeatureTypeSelectorsKey as String] as? [[String: Any]] ?? []
            let typeName = (feature[kCTFontFeatureTypeNameKey as String] as? String)?.trimmingCharacters(in: CharacterSet(charactersIn: "'")) ?? ""
            if let type = feature[kCTFontFeatureTypeIdentifierKey as String] as? Int {
                guard type != Int(kAllTypographicFeaturesType), hasMorx || !verticalTypes.contains(type),
                      !(hidesCharacterAlternatives && type == Int(kCharacterAlternativesType)) else { continue }
                let isShown = { (option: AATOption) in isShownAAT(option, type: type) }
                let options = selectors.compactMap(AATOption.init).map { option in
                    // CoreText labels kProportionalTextSelector as pkna even when the font defines only pwid in GSUB or GPOS.
                    if type == Int(kTextSpacingType), option.selector == Int(kProportionalTextSelector), option.tag == "pkna" {
                        let otTags = FontFileReader.featureTags(CTFontCopyTable(font, CTFontTableTag(kCTFontTableGSUB), []) as Data?)
                            .union(FontFileReader.featureTags(CTFontCopyTable(font, CTFontTableTag(kCTFontTableGPOS), []) as Data?))
                        if otTags.contains("pwid") && !otTags.contains("pkna") {
                            return AATOption(option, tag: "pwid")
                        }
                    }
                    return option
                }
                let shown = options.filter(isShown)
                let isExclusive = feature[kCTFontFeatureTypeExclusiveKey as String] as? Bool ?? false
                if type == Int(kNumberCaseType) || type == Int(kNumberSpacingType),
                   let figure = figureFeature(type: type, isExclusive: isExclusive, shown: shown, face: face) {
                    figureFeatures.append(figure)
                    continue
                }
                if type == Int(kVerticalPositionType), isExclusive {
                    let testSettings = shown.map { FeatureSetting(type: type, selector: $0.selector) }
                    if shown.allSatisfy({ $0.tag == nil }) && !changesFigureText(face, settings: testSettings) {
                        let menu = Menu(type: type, typeName: typeName, options: shown, kindOverride: .alternates)
                        if let control = menu.control { placed.append((.alternates, 100 + order, control)) }
                    } else {
                        let found = positionChoices(for: shown)
                        if !found.choices.isEmpty {
                            positions = found.choices + positions
                            positionOff = positionOff ?? found.off
                            positionDefault = positionDefault ?? found.defaultID
                            positionResting = positionResting ?? found.resting
                        }
                    }
                    continue
                }
                // Zapfino's Fractions type isn't marked exclusive, yet its selectors are one menu: 0 no fractions, 2 diagonal.
                if type == Int(kFractionsType) {
                    let testSettings = isExclusive ? shown.map { FeatureSetting(type: type, selector: $0.selector) }
                        : shown.flatMap { option in
                            option.selector.isMultiple(of: 2)
                                ? [FeatureSetting(type: type, selector: option.selector), FeatureSetting(type: type, selector: option.selector + 1)]
                                : [FeatureSetting(type: type, selector: option.selector)]
                        }
                    if shown.allSatisfy({ $0.tag == nil }) && !changesFigureText(face, settings: testSettings) {
                        if isExclusive {
                            let menu = Menu(type: type, typeName: typeName, options: shown, kindOverride: .alternates)
                            if let control = menu.control { placed.append((.alternates, 100 + order, control)) }
                            continue
                        }
                    } else {
                        if let control = fractionControl(for: shown) { placed.append((.figures, 3, control)) }
                        continue
                    }
                }
                if isExclusive {
                    let menu = Menu(type: type, typeName: typeName, options: shown)
                    if let kind = menu.kind, let control = menu.control {
                        placed.append((kind, menu.rank ?? 100 + order, control))
                    }
                } else {
                    for option in switches(options).filter(isShown) {
                        let on = FeatureSetting(type: type, selector: option.selector)
                        let off = FeatureSetting(type: type, selector: option.selector + 1)
                        var targetKind = option.tag.flatMap(kind(ofTag:)) ?? kind(ofType: type)
                        var name = type == Int(kLigaturesType) ? ligatureName(option.name)
                            : (option.name == "On" ? typeName : option.name)
                        if figureTypes.contains(type), option.tag == nil {
                            if changesFigureText(face, settings: [on, off]), let mapped = figureSwitchName(type: type, option: option) {
                                name = mapped
                            } else {
                                targetKind = .alternates
                            }
                        }
                        guard let kind = targetKind else { continue }
                        var control = switchControl(id: "\(type):\(option.selector)", name: name, tag: option.tag,
                                                    on: on, off: off, isOnByDefault: option.isDefault)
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
                    let base = singularFeatureName(name)
                    let listed = values.filter { $0.value != fallback }.map { value in
                        Choice(name: openTypeChoiceName(base: base, value: value.name), tag: tag, setting: FeatureSetting(tag: tag, value: value.value))
                    }
                    control = Control(id: tag, name: shown, choices: [Choice(name: String(localized: "Default"), tag: nil, setting: nil)] + listed, isSwitch: false)
                }
                placed.append((kind, rank(ofTag: tag) ?? 100 + order, control.owning([.tag(tag)])))
            }
        }
        let positionOrder = ["Superiors", "Inferiors", "Scientific Inferiors", "Ordinals"]
        var seenPositions = Set<String>()
        positions = positions.filter { seenPositions.insert($0.name).inserted }.enumerated().sorted { a, b in
            let rank = { (choice: Choice, offset: Int) in positionOrder.firstIndex(of: choice.name) ?? positionOrder.count + offset }
            return rank(a.element, a.offset) < rank(b.element, b.offset)
        }.map(\.element)
        let isInferior = { (choice: Choice) in
            choice.name == "Inferiors"
        }
        let isScientific = { (choice: Choice) in
            choice.name == "Scientific Inferiors"
        }
        if let inferior = positions.first(where: isInferior)?.setting, let scientific = positions.first(where: isScientific)?.setting,
           draws(face, with: inferior, sameAs: scientific) {
            positions.removeAll(where: isScientific)
        }
        if let first = positions.first {
            var control: Control
            if positions.count == 1, let setting = first.setting ?? positionResting {
                control = switchControl(id: "position", name: first.checkboxName, tag: first.tag,
                                        on: setting, off: positionOff, isOnByDefault: positionDefault != nil && positionOff != nil)
            } else {
                let offChoice = Choice(name: String(localized: "Default"), tag: nil, setting: positionDefault != nil ? positionOff : nil)
                control = Control(id: "position", name: String(localized: "Position"), choices: [offChoice] + positions, isSwitch: false)
                control.defaultChoice = positionDefault
            }
            control.resting = positionResting
            placed.append((.figures, 2, control.owning([.type(Int(kVerticalPositionType))])))
        }
        if !figureFeatures.isEmpty {
            let digits = Digits(face)
            var built = buildFigureControls(from: figureFeatures, digits: digits, isOpenType: !hasMorx)
            if built.count == 2, built[0].type != built[1].type, !digits.text.isEmpty {
                let styleIndex = built[0].type == Int(kNumberCaseType) ? 0 : 1
                let widthIndex = 1 - styleIndex
                let contexts = pairedContexts(style: built[styleIndex].control, width: built[widthIndex].control, digits: digits, isOpenType: !hasMorx)
                built[styleIndex].control.figureContext = contexts.style
                built[widthIndex].control.figureContext = contexts.width
            }
            for item in built {
                placed.append((.figures, item.type == Int(kNumberCaseType) ? 0 : 1, item.control))
            }
        }
        if !hasMorx {
            let tags = FontFileReader.featureTags(CTFontCopyTable(font, CTFontTableTag(kCTFontTableGSUB), []) as Data?)
                .union(FontFileReader.featureTags(CTFontCopyTable(font, CTFontTableTag(kCTFontTableGPOS), []) as Data?))
            for (rank, tag) in verticalOrder.enumerated() where tags.contains(tag) {
                let control = switchControl(id: tag, name: tag, tag: tag, on: FeatureSetting(tag: tag, value: 1),
                                            off: FeatureSetting(tag: tag, value: 0), isOnByDefault: verticalOnByDefault.contains(tag))
                placed.append((.vertical, rank, control.owning([.tag(tag)])))
            }
        }
        let grouped = Dictionary(grouping: placed, by: \.kind)
        return grouped.keys.sorted().map { kind in
            let controls = grouped[kind]!.enumerated().sorted { ($0.element.rank, $0.offset) < ($1.element.rank, $1.offset) }.map(\.element.control)
            return FontFeatureGroup(kind: kind, controls: controls)
        }
    }

    private struct ResolvedKey: Hashable, Sendable {
        let id: FaceID
        let generation: Int
    }

    private enum ResolvedFigures: Sendable {
        case openType
        case morx([FeatureSetting: FeatureSetting])
    }

    private static let resolvedFigures = Mutex<[ResolvedKey: ResolvedFigures]>([:])
    private static let resolvedFigureLimit = 4096

    private static let figureRuleSettings: Set<FeatureSetting> = [
        FeatureSetting(type: Int(kNumberSpacingType), selector: Int(kMonospacedNumbersSelector)),
        FeatureSetting(type: Int(kNumberSpacingType), selector: Int(kProportionalNumbersSelector)),
        FeatureSetting(type: Int(kNumberCaseType), selector: Int(kLowerCaseNumbersSelector)),
        FeatureSetting(type: Int(kNumberCaseType), selector: Int(kUpperCaseNumbersSelector)),
    ]

    public static func resolveFigures(_ settings: [FeatureSetting], for face: FontFace) -> [FeatureSetting] {
        guard !settings.isEmpty else { return [] }
        let key = ResolvedKey(id: face.id, generation: FontLoader.shared.generation(of: face.path))
        let resolved: ResolvedFigures
        if let cached = resolvedFigures.withLock({ $0[key] }) {
            resolved = cached
        } else {
            guard !FontLoader.shared.wouldWait(for: face.path), let font = FontLoader.shared.ownFont(face, size: 12) else {
                return settings
            }
            if CTFontCopyTable(font, CTFontTableTag(kCTFontTableMorx), []) == nil {
                resolved = .openType
            } else {
                resolved = .morx(morxFigureMap(for: face, font: font))
            }
            resolvedFigures.withLock { cache in
                if cache.count >= resolvedFigureLimit { cache.removeAll(keepingCapacity: true) }
                cache[key] = resolved
            }
        }
        switch resolved {
        case .openType:
            return settings
        case .morx(let map):
            return settings.compactMap { figureRuleSettings.contains($0) ? map[$0] : $0 }
        }
    }

    private static func isShownAAT(_ option: AATOption, type: Int) -> Bool {
        option.tag.map { hiddenTags.contains($0) || verticalTags.contains($0) && !verticalTypes.contains(type) } != true
            && !(type == Int(kAlternateKanaType) && option.selector / 2 == Int(kAlternateVertKanaOnSelector) / 2)
    }

    private static func figureFeature(type: Int, isExclusive: Bool, shown: [AATOption], face: FontFace) -> FigureFeature? {
        let isTaglessSwitch = !isExclusive && shown.allSatisfy { $0.tag == nil }
        guard !isTaglessSwitch || changesFigureText(face, settings: switchSettings(type: type, options: switches(shown))) else { return nil }
        return shown.isEmpty ? nil : FigureFeature(type: type, isExclusive: isExclusive, options: shown)
    }

    private static func buildFigureControls(from figureFeatures: [FigureFeature], digits: Digits, isOpenType: Bool) -> [(type: Int, control: Control)] {
        var built: [(type: Int, control: Control)] = []
        for (index, figure) in figureFeatures.enumerated() {
            let others = figureFeatures.enumerated().filter { $0.offset != index }.flatMap { candidates(for: $0.element).map(\.setting) }
            if let control = figureControl(for: figure, others: others, digits: digits, isOpenType: isOpenType) {
                built.append((figure.type, control))
            }
        }
        return built
    }

    private static func figureRuleSetting(type: Int, name: String) -> FeatureSetting? {
        if type == Int(kNumberSpacingType) {
            switch name {
            case "Tabular": return FeatureSetting(type: type, selector: Int(kMonospacedNumbersSelector))
            case "Proportional": return FeatureSetting(type: type, selector: Int(kProportionalNumbersSelector))
            default: return nil
            }
        }
        if type == Int(kNumberCaseType) {
            switch name {
            case "Oldstyle": return FeatureSetting(type: type, selector: Int(kLowerCaseNumbersSelector))
            case "Lining": return FeatureSetting(type: type, selector: Int(kUpperCaseNumbersSelector))
            default: return nil
            }
        }
        return nil
    }

    private static func morxFigureMap(for face: FontFace, font: CTFont) -> [FeatureSetting: FeatureSetting] {
        guard let features = CTFontCopyFeatures(font) as? [[String: Any]] else { return [:] }
        var figureFeatures: [FigureFeature] = []
        for feature in features {
            guard let type = feature[kCTFontFeatureTypeIdentifierKey as String] as? Int,
                  type == Int(kNumberCaseType) || type == Int(kNumberSpacingType) else { continue }
            let selectors = feature[kCTFontFeatureTypeSelectorsKey as String] as? [[String: Any]] ?? []
            let shown = selectors.compactMap(AATOption.init).filter { isShownAAT($0, type: type) }
            let isExclusive = feature[kCTFontFeatureTypeExclusiveKey as String] as? Bool ?? false
            if let figure = figureFeature(type: type, isExclusive: isExclusive, shown: shown, face: face) {
                figureFeatures.append(figure)
            }
        }
        guard !figureFeatures.isEmpty else { return [:] }
        let built = buildFigureControls(from: figureFeatures, digits: Digits(face), isOpenType: false)
        var map: [FeatureSetting: FeatureSetting] = [:]
        for (type, control) in built {
            for choice in control.choices.dropFirst() {
                guard let setting = choice.setting,
                      let rule = figureRuleSetting(type: type, name: choice.name),
                      map[rule] == nil else { continue }
                map[rule] = setting
            }
        }
        return map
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

        init(_ option: AATOption, tag: String?) {
            selector = option.selector
            name = option.name
            self.tag = tag
            isDefault = option.isDefault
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

        init(type: Int, typeName: String, options: [AATOption], kindOverride: Kind? = nil) {
            self.type = type
            self.typeName = typeName
            defaultOption = options.first(where: \.isDefault)
            kind = kindOverride ?? FontFeatureGroup.kind(ofType: type)
            let named: (String, Int?) = if kindOverride != nil {
                (typeName, nil)
            } else {
                switch type {
                case Int(kNumberCaseType): (String(localized: "Style"), 0)
                case Int(kNumberSpacingType): (String(localized: "Width"), 1)
                case Int(kVerticalPositionType): (String(localized: "Position"), 2)
                case Int(kFractionsType): (String(localized: "Fractions"), 3)
                case Int(kLowerCaseType): (String(localized: "Lowercase"), 0)
                case Int(kUpperCaseType): (String(localized: "Capitals"), 1)
                default: (typeName, nil)
                }
            }
            name = named.0
            rank = named.1
            let fallback = defaultOption?.selector
            let defaultName = kindOverride == nil && type == Int(kFractionsType) ? String(localized: "Off") : String(localized: "Default")
            let listed = options.map { option in
                option.selector == fallback
                    ? Choice(name: defaultName, tag: nil, setting: nil)
                    : Choice(name: kindOverride == nil ? (option.tag.flatMap { choiceNames[$0] } ?? (option.name == "No Change" ? String(localized: "Off") : option.name)) : (option.name == "No Change" ? String(localized: "Off") : option.name), tag: option.tag,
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
                return switchControl(id: "\(type)", name: name == typeName ? typeName : defaultOption.name, tag: defaultOption.tag,
                                     on: setting, off: setting, isOnByDefault: true).owning([.type(type)])
            }
            return switchControl(id: "\(type)", name: on.tag.flatMap { switchNames[$0] } ?? on.name, tag: on.tag,
                                 on: setting, off: nil, isOnByDefault: false).owning([.type(type)])
        }

        static func isUndoing(_ name: String) -> Bool {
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
        var on: [AATOption] = []
        for option in listed where option.selector.isMultiple(of: 2) {
            // New Peninim MT lists both Show and Hide Hebrew Diacritics under selector 0.
            if let existing = on.firstIndex(where: { $0.selector == option.selector }) {
                if option.isDefault && !on[existing].isDefault { on[existing] = option }
            } else {
                on.append(option)
            }
        }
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
        case Int(kVerticalSubstitutionType), Int(kCJKVerticalRomanPlacementType): .vertical
        default: nil
        }
    }

    private static let figureTypes: Set<Int> = [Int(kNumberCaseType), Int(kNumberSpacingType), Int(kVerticalPositionType), Int(kFractionsType)]
    private static let verticalTypes: Set<Int> = [Int(kVerticalSubstitutionType), Int(kCJKVerticalRomanPlacementType)]
    private static let verticalTags: Set<String> = Set(verticalOrder)
    private static let verticalOrder = ["vert", "vrt2", "vkna", "vhal", "vpal", "valt", "vrtr", "vchw"]
    // CoreText turns these on by itself in vertical text, unlike the others, which only switch on when asked.
    private static let verticalOnByDefault: Set<String> = ["vert", "vrt2", "vrtr"]

    public static func canBeVertical(_ font: CTFont) -> Bool {
        if CTFontCopyTable(font, CTFontTableTag(kCTFontTableVhea), []) != nil { return true }
        let types = (CTFontCopyFeatures(font) as? [[String: Any]] ?? []).compactMap { $0[kCTFontFeatureTypeIdentifierKey as String] as? Int }
        if types.contains(where: verticalTypes.contains) { return true }
        let tags = FontFileReader.featureTags(CTFontCopyTable(font, CTFontTableTag(kCTFontTableGSUB), []) as Data?)
        return !tags.isDisjoint(with: verticalTags)
    }

    public static func isVertical(_ setting: FeatureSetting) -> Bool {
        switch setting.feature {
        case .tag(let tag): verticalTags.contains(tag)
        case .type(let type): verticalTypes.contains(type)
        }
    }
    // CoreText kerns vertical text whatever vkrn is set to, as it does horizontal text with kern.
    private static let hiddenTags: Set<String> = ["kern", "vkrn", "numr", "dnom"]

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

    private struct FigureFeature {
        let type: Int
        let isExclusive: Bool
        let options: [AATOption]
    }

    private struct FigureCandidate {
        let setting: FeatureSetting
        let option: AATOption?
    }

    private static func candidates(for figure: FigureFeature) -> [FigureCandidate] {
        var unique: [AATOption] = []
        for option in figure.options where figure.isExclusive || option.selector.isMultiple(of: 2) {
            if let existing = unique.firstIndex(where: { $0.selector == option.selector }) {
                if candidatePriority(option) > candidatePriority(unique[existing]) { unique[existing] = option }
            } else {
                unique.append(option)
            }
        }
        if figure.isExclusive {
            return unique.map { FigureCandidate(setting: FeatureSetting(type: figure.type, selector: $0.selector), option: $0) }
        }
        return unique.flatMap { option in
            [
                FigureCandidate(setting: FeatureSetting(type: figure.type, selector: option.selector), option: option),
                FigureCandidate(setting: FeatureSetting(type: figure.type, selector: option.selector + 1), option: nil),
            ]
        }
    }

    private static func candidatePriority(_ option: AATOption?) -> Int {
        guard let option else { return 0 }
        if option.tag != nil { return 3 }
        if !Menu.isUndoing(option.name) { return 2 }
        return 1
    }

    private static func figureControl(for figure: FigureFeature, others: [FeatureSetting], digits: Digits, isOpenType: Bool) -> Control? {
        let list = candidates(for: figure)
        guard !list.isEmpty else { return nil }
        let controlName = figure.type == Int(kNumberCaseType) ? "Style" : "Width"
        if digits.text.isEmpty {
            let real = list.filter { $0.option.map { !Menu.isUndoing($0.name) } == true }
            let plain = list.first { $0.option == nil || Menu.isUndoing($0.option!.name) }
            guard !real.isEmpty else { return nil }
            if real.count == 1 {
                let (plainName, altName) = fallbackPairNames(type: figure.type, first: plain?.option, second: real[0].option)
                let plainChoice = Choice(name: plainName, tag: plain?.option?.tag, setting: plain?.setting)
                let altChoice = Choice(name: altName, tag: real[0].option?.tag, setting: real[0].setting)
                var control = Control(id: "\(figure.type)", name: controlName,
                                      choices: [Choice(name: "Default", tag: nil, setting: nil), plainChoice, altChoice], isSwitch: false).owning([.type(figure.type)])
                control.isFigurePair = true
                control.defaultChoice = plainChoice.id
                control.resting = plain?.setting
                return control
            }
            let names = uniqueFigureNames(real.map { figureClass(type: figure.type, sample: nil, option: $0.option) })
            let choices = zip(real, names).map { candidate, name in
                Choice(name: name, tag: candidate.option?.tag, setting: candidate.setting)
            }
            var control = Control(id: "\(figure.type)", name: controlName,
                                  choices: [Choice(name: "Default", tag: nil, setting: nil)] + choices, isSwitch: false).owning([.type(figure.type)])
            control.isFigurePair = true
            control.resting = plain?.setting
            return control
        }

        let plainHasInk = digits.layout([]).hasInk

        func deduplicate(in context: [FeatureSetting]) -> (base: Digits.Sample, plain: FigureCandidate?, alternates: [(candidate: FigureCandidate, sample: Digits.Sample)]) {
            let base = digits.layout(context)
            var plain: FigureCandidate?
            var alternates: [(candidate: FigureCandidate, sample: Digits.Sample)] = []
            for candidate in list {
                let sample = digits.layout(context + [candidate.setting])
                // Some fonts map onum to empty glyphs with no ink, which must count as no change.
                if plainHasInk && !sample.hasInk { continue }
                if sample.laid == base.laid {
                    if plain == nil || candidatePriority(candidate.option) > candidatePriority(plain?.option) { plain = candidate }
                } else if let existing = alternates.firstIndex(where: { $0.sample.laid == sample.laid }) {
                    if candidatePriority(candidate.option) > candidatePriority(alternates[existing].candidate.option) {
                        alternates[existing] = (candidate, sample)
                    }
                } else {
                    alternates.append((candidate, sample))
                }
            }
            return (base, plain, alternates)
        }

        var found = deduplicate(in: [])
        if found.alternates.isEmpty {
            for other in others {
                if plainHasInk && !digits.layout([other]).hasInk { continue }
                let trial = deduplicate(in: [other])
                if !trial.alternates.isEmpty {
                    found = trial
                    break
                }
            }
        }
        guard !found.alternates.isEmpty else { return nil }

        if found.alternates.count == 1 {
            let alt = found.alternates[0]
            let (plainName, altName) = isOpenType
                ? openTypePairNames(type: figure.type, first: (found.plain, found.base, isPlain: true), second: (alt.candidate, alt.sample, isPlain: false))
                : namePair(type: figure.type, first: (found.plain, found.base), second: (alt.candidate, alt.sample))
            let plainChoice = Choice(name: plainName, tag: found.plain?.option?.tag, setting: found.plain?.setting)
            let altChoice = Choice(name: altName, tag: alt.candidate.option?.tag, setting: alt.candidate.setting)
            var control = Control(id: "\(figure.type)", name: controlName,
                                  choices: [Choice(name: "Default", tag: nil, setting: nil), plainChoice, altChoice], isSwitch: false).owning([.type(figure.type)])
            control.isFigurePair = true
            control.defaultChoice = plainChoice.id
            control.resting = found.plain?.setting
            return control
        }

        if found.alternates.count == 2, found.plain == nil {
            let first = found.alternates[0], second = found.alternates[1]
            let (firstName, secondName) = isOpenType
                ? openTypePairNames(type: figure.type, first: (first.candidate, first.sample, isPlain: false), second: (second.candidate, second.sample, isPlain: false))
                : namePair(type: figure.type, first: (first.candidate, first.sample), second: (second.candidate, second.sample))
            let firstChoice = Choice(name: firstName, tag: first.candidate.option?.tag, setting: first.candidate.setting)
            let secondChoice = Choice(name: secondName, tag: second.candidate.option?.tag, setting: second.candidate.setting)
            var control = Control(id: "\(figure.type)", name: controlName,
                                  choices: [Choice(name: "Default", tag: nil, setting: nil), firstChoice, secondChoice], isSwitch: false).owning([.type(figure.type)])
            control.isFigurePair = true
            return control
        }

        var entries: [(candidate: FigureCandidate, sample: Digits.Sample, isPlain: Bool)] = []
        if let plain = found.plain { entries.append((plain, found.base, true)) }
        for alt in found.alternates { entries.append((alt.candidate, alt.sample, false)) }
        let names: [String]
        if isOpenType {
            let tagNames = Set(entries.compactMap { $0.candidate.option?.tag.flatMap { figureTagName(type: figure.type, tag: $0) } })
            names = uniqueFigureNames(entries.map {
                openTypeFigureName(type: figure.type, candidate: $0.candidate, sample: $0.sample, isPlain: $0.isPlain, otherTagNames: tagNames)
            })
        } else {
            names = uniqueFigureNames(entries.map { figureClass(type: figure.type, sample: $0.sample, option: $0.candidate.option) })
        }
        var listed: [Choice] = []
        var defaultID: String?
        for (entry, name) in zip(entries, names) {
            let choice = Choice(name: name, tag: entry.candidate.option?.tag, setting: entry.candidate.setting)
            listed.append(choice)
            if entry.isPlain { defaultID = choice.id }
        }
        var control = Control(id: "\(figure.type)", name: controlName,
                              choices: [Choice(name: "Default", tag: nil, setting: nil)] + listed, isSwitch: false).owning([.type(figure.type)])
        control.isFigurePair = true
        control.defaultChoice = defaultID
        control.resting = found.plain?.setting
        return control
    }

    private static func figureChoiceClasses(for control: Control, type: Int, digits: Digits) -> [String: String] {
        let standard = ["Oldstyle", "Lining", "Tabular", "Proportional"]
        var result: [String: String] = [:]
        for choice in control.choices.dropFirst() {
            if standard.contains(choice.name) {
                result[choice.id] = choice.name
            } else if let base = standard.first(where: { choice.name.hasPrefix($0 + " ") }) {
                result[choice.id] = base
            } else {
                result[choice.id] = figureClass(type: type, sample: digits.layout(choice.setting.map { [$0] } ?? []), option: nil)
            }
        }
        if control.defaultChoice == nil, let first = control.choices.first {
            result[first.id] = figureClass(type: type, sample: digits.layout([]), option: nil)
        }
        return result
    }

    private static func matchFigureRow(
        in control: Control,
        drawings: [Control.FigureContext.Pair: Int],
        pair: Control.FigureContext.Pair,
        choiceClass: [String: String],
        measured: String
    ) -> String? {
        let displayed = control.defaultChoice == nil ? control.choices : Array(control.choices.dropFirst())
        let defaultID = control.defaultChoice ?? control.choices[0].id
        if let current = drawings[pair] {
            let exact = displayed.filter { drawings[Control.FigureContext.Pair(mine: $0.setting, other: pair.other)] == current }
            if exact.count == 1 {
                return exact[0].id
            }
            if exact.count > 1, exact.count < displayed.count {
                let byClass = exact.filter { choiceClass[$0.id] == measured }
                if byClass.contains(where: { $0.id == defaultID }) { return defaultID }
                if let first = byClass.first { return first.id }
                if exact.contains(where: { $0.id == defaultID }) { return defaultID }
                return exact[0].id
            }
            if pair.mine == nil, pair.other == nil, exact.contains(where: { $0.id == defaultID }) {
                return defaultID
            }
        }
        let matches = displayed.filter { choiceClass[$0.id] == measured }
        if matches.contains(where: { $0.id == defaultID }) { return defaultID }
        return matches.first?.id
    }

    private static func pairedContexts(style: Control, width: Control, digits: Digits, isOpenType: Bool) -> (style: Control.FigureContext, width: Control.FigureContext) {
        let styleSettings = style.settings
        let widthSettings = width.settings
        let styleStates: [FeatureSetting?] = [nil] + styleSettings
        let widthStates: [FeatureSetting?] = [nil] + widthSettings
        let styleClass = figureChoiceClasses(for: style, type: Int(kNumberCaseType), digits: digits)
        let widthClass = figureChoiceClasses(for: width, type: Int(kNumberSpacingType), digits: digits)

        var unique: [Digits.Sample] = []
        var styleDrawings: [Control.FigureContext.Pair: Int] = [:]
        var widthDrawings: [Control.FigureContext.Pair: Int] = [:]
        var styleOtherMeasured: [Control.FigureContext.Pair: String] = [:]
        var widthOtherMeasured: [Control.FigureContext.Pair: String] = [:]

        for s in styleStates {
            for w in widthStates {
                let sample = digits.layout([s, w].compactMap { $0 })
                let drawingID: Int
                if let existing = unique.firstIndex(where: { $0.laid == sample.laid }) {
                    drawingID = existing
                } else {
                    drawingID = unique.count
                    unique.append(sample)
                }
                let measuredStyle = figureClass(type: Int(kNumberCaseType), sample: sample, option: nil)
                let measuredWidth = figureClass(type: Int(kNumberSpacingType), sample: sample, option: nil)
                let sPair = Control.FigureContext.Pair(mine: s, other: w)
                let wPair = Control.FigureContext.Pair(mine: w, other: s)
                styleDrawings[sPair] = drawingID
                widthDrawings[wPair] = drawingID
                styleOtherMeasured[sPair] = measuredWidth
                widthOtherMeasured[wPair] = measuredStyle
            }
        }

        var styleUnsetShown: [Control.FigureContext.Pair: String?] = [:]
        var widthUnsetShown: [Control.FigureContext.Pair: String?] = [:]
        for s in styleStates {
            for w in widthStates {
                let sPair = Control.FigureContext.Pair(mine: s, other: w)
                let wPair = Control.FigureContext.Pair(mine: w, other: s)
                styleUnsetShown[sPair] = matchFigureRow(
                    in: style, drawings: styleDrawings, pair: sPair, choiceClass: styleClass, measured: widthOtherMeasured[wPair] ?? ""
                )
                widthUnsetShown[wPair] = matchFigureRow(
                    in: width, drawings: widthDrawings, pair: wPair, choiceClass: widthClass, measured: styleOtherMeasured[sPair] ?? ""
                )
            }
        }

        let styleDefaultSetting = style.defaultChoice.flatMap { id in style.choices.first { $0.id == id }?.setting }
        let widthDefaultSetting = width.defaultChoice.flatMap { id in width.choices.first { $0.id == id }?.setting }

        let styleContext = Control.FigureContext(
            isOpenType: isOpenType,
            defaultSetting: styleDefaultSetting,
            otherSettings: Set(widthSettings),
            otherOrderedSettings: widthSettings,
            otherDefaultSetting: widthDefaultSetting,
            otherOwns: width.owns,
            otherResting: width.resting,
            drawings: styleDrawings,
            unsetShown: styleUnsetShown,
            otherMeasuredClass: styleOtherMeasured,
            otherChoiceClass: widthClass
        )
        let widthContext = Control.FigureContext(
            isOpenType: isOpenType,
            defaultSetting: widthDefaultSetting,
            otherSettings: Set(styleSettings),
            otherOrderedSettings: styleSettings,
            otherDefaultSetting: styleDefaultSetting,
            otherOwns: style.owns,
            otherResting: style.resting,
            drawings: widthDrawings,
            unsetShown: widthUnsetShown,
            otherMeasuredClass: widthOtherMeasured,
            otherChoiceClass: styleClass
        )
        return (styleContext, widthContext)
    }

    private static func openTypeFigureName(type: Int, candidate: FigureCandidate?, sample: Digits.Sample,
                                           isPlain: Bool, otherTagNames: Set<String>) -> String {
        if let tag = candidate?.option?.tag, let named = figureTagName(type: type, tag: tag) {
            return named
        }
        let measured = figureClass(type: type, sample: sample, option: candidate?.option)
        return isPlain && otherTagNames.contains(measured) ? "Default" : measured
    }

    private static func openTypePairNames(type: Int,
                                          first: (candidate: FigureCandidate?, sample: Digits.Sample, isPlain: Bool),
                                          second: (candidate: FigureCandidate?, sample: Digits.Sample, isPlain: Bool)) -> (String, String) {
        let firstTag = first.candidate?.option?.tag.flatMap { figureTagName(type: type, tag: $0) }
        let secondTag = second.candidate?.option?.tag.flatMap { figureTagName(type: type, tag: $0) }
        if firstTag == nil, secondTag == nil {
            return namePair(type: type, first: (first.candidate, first.sample), second: (second.candidate, second.sample))
        }
        let firstName = openTypeFigureName(type: type, candidate: first.candidate, sample: first.sample,
                                           isPlain: first.isPlain, otherTagNames: secondTag.map { [$0] } ?? [])
        let secondName = openTypeFigureName(type: type, candidate: second.candidate, sample: second.sample,
                                            isPlain: second.isPlain, otherTagNames: firstTag.map { [$0] } ?? [])
        return firstName == secondName ? (firstName, "\(firstName) 2") : (firstName, secondName)
    }

    private static func namePair(type: Int,
                                 first: (candidate: FigureCandidate?, sample: Digits.Sample),
                                 second: (candidate: FigureCandidate?, sample: Digits.Sample)) -> (String, String) {
        if type == Int(kNumberSpacingType), first.sample.laid.count > 1, second.sample.laid.count > 1 {
            let a = first.sample.spread, b = second.sample.spread
            if abs(a - b) >= 0.05 {
                return a < b ? ("Tabular", "Proportional") : ("Proportional", "Tabular")
            }
            let kind = (a + b) / 2 < 0.05 ? "Tabular" : "Proportional"
            return (kind, "\(kind) 2")
        } else if type == Int(kNumberCaseType), let a = first.sample.oldstyleScore, let b = second.sample.oldstyleScore {
            if abs(a - b) >= 0.12 {
                return a > b ? ("Oldstyle", "Lining") : ("Lining", "Oldstyle")
            }
            let kind = (a + b) / 2 >= 0.25 ? "Oldstyle" : "Lining"
            return (kind, "\(kind) 2")
        }
        return fallbackPairNames(type: type, first: first.candidate?.option, second: second.candidate?.option)
    }

    private static func fallbackPairNames(type: Int, first: AATOption?, second: AATOption?) -> (String, String) {
        let a = fallbackFigureName(type: type, option: first)
        let b = fallbackFigureName(type: type, option: second)
        if let a, let b { return a == b ? (a, "\(a) 2") : (a, b) }
        if let a, let opposite = oppositeFigureName(a) { return (a, opposite) }
        if let b, let opposite = oppositeFigureName(b) { return (opposite, b) }
        return type == Int(kNumberCaseType) ? ("Lining", "Oldstyle") : ("Tabular", "Proportional")
    }

    private static func fallbackFigureName(type: Int, option: AATOption?) -> String? {
        guard let option else { return nil }
        if let tag = option.tag, let named = figureTagName(type: type, tag: tag) { return named }
        return figureAxisName(type: type, name: option.name)
    }

    private static func figureClass(type: Int, sample: Digits.Sample?, option: AATOption?) -> String {
        if let sample {
            if type == Int(kNumberSpacingType), sample.laid.count > 1 {
                return sample.spread < 0.05 ? "Tabular" : "Proportional"
            }
            if type == Int(kNumberCaseType), let score = sample.oldstyleScore {
                return score >= 0.25 ? "Oldstyle" : "Lining"
            }
        }
        if let mapped = fallbackFigureName(type: type, option: option) { return mapped }
        return type == Int(kNumberCaseType) ? "Lining" : "Tabular"
    }

    private static func uniqueFigureNames(_ names: [String]) -> [String] {
        var counts: [String: Int] = [:]
        return names.map { name in
            let seen = counts[name, default: 0] + 1
            counts[name] = seen
            return seen == 1 ? name : "\(name) \(seen)"
        }
    }

    private static func figureTagName(type: Int, tag: String) -> String? {
        if type == Int(kNumberCaseType) {
            return ["onum": "Oldstyle", "lnum": "Lining"][tag]
        }
        return ["tnum": "Tabular", "pnum": "Proportional"][tag]
    }

    private static func figureAxisName(type: Int, name: String) -> String? {
        let lower = name.lowercased()
        if type == Int(kNumberCaseType) {
            if lower.contains("old") || lower.contains("lower") { return "Oldstyle" }
            if lower.contains("lining") || lower.contains("upper") { return "Lining" }
            return nil
        }
        if lower.contains("monospaced") || lower.contains("tabular") { return "Tabular" }
        if lower.contains("proportional") { return "Proportional" }
        return nil
    }

    private static func oppositeFigureName(_ name: String) -> String? {
        ["Oldstyle": "Lining", "Lining": "Oldstyle", "Tabular": "Proportional", "Proportional": "Tabular"][name]
    }

    private static func positionName(for option: AATOption) -> String? {
        if Menu.isUndoing(option.name) || option.selector == Int(kNormalPositionSelector) { return nil }
        if let tag = option.tag, let named = ["sups": "Superiors", "subs": "Inferiors", "sinf": "Scientific Inferiors", "ordn": "Ordinals"][tag] {
            return named
        }
        let lower = option.name.lowercased()
        if lower.contains("scientific") { return "Scientific Inferiors" }
        if lower.contains("superior") || lower.contains("superscript") { return "Superiors" }
        if lower.contains("inferior") || lower.contains("subscript") { return "Inferiors" }
        if lower.contains("ordinal") { return "Ordinals" }
        switch option.selector {
        case Int(kSuperiorsSelector): return "Superiors"
        case Int(kInferiorsSelector): return "Inferiors"
        case Int(kOrdinalsSelector): return "Ordinals"
        case Int(kScientificInferiorsSelector): return "Scientific Inferiors"
        default: return nil
        }
    }

    private static func positionChoices(for options: [AATOption]) -> (choices: [Choice], off: FeatureSetting?, defaultID: String?, resting: FeatureSetting?) {
        let offOption = options.first { positionName(for: $0) == nil }
        var onOptions: [(option: AATOption, name: String)] = []
        for option in options {
            guard let name = positionName(for: option) else { continue }
            if let existing = onOptions.firstIndex(where: { $0.name == name }) {
                if option.isDefault || (option.tag != nil && onOptions[existing].option.tag == nil) {
                    onOptions[existing] = (option, name)
                }
            } else {
                onOptions.append((option, name))
            }
        }
        let defaultOn = onOptions.first { $0.option.isDefault }?.option
        let offSetting = offOption.map { FeatureSetting(type: Int(kVerticalPositionType), selector: $0.selector) }
        let choices = onOptions.map { entry -> Choice in
            let isDef = defaultOn?.selector == entry.option.selector
            let setting = isDef && offSetting != nil ? nil : FeatureSetting(type: Int(kVerticalPositionType), selector: entry.option.selector)
            return Choice(name: entry.name, tag: entry.option.tag, setting: setting)
        }
        let defaultID = defaultOn.map { offSetting != nil ? "" : FeatureSetting(type: Int(kVerticalPositionType), selector: $0.selector).key }
        let resting = options.first(where: \.isDefault).map { FeatureSetting(type: Int(kVerticalPositionType), selector: $0.selector) }
        return (choices, offSetting, defaultID, resting)
    }

    private static func fractionName(for option: AATOption) -> String? {
        if Menu.isUndoing(option.name) || option.selector == Int(kNoFractionsSelector) { return nil }
        if let tag = option.tag, let named = ["frac": "Fractions", "afrc": "Stacked Fractions"][tag] { return named }
        let lower = option.name.lowercased()
        if lower.contains("vertical") || lower.contains("stacked") { return "Stacked Fractions" }
        if lower.contains("diagonal") || lower.contains("arbitrary") { return "Fractions" }
        switch option.selector {
        case Int(kVerticalFractionsSelector): return "Stacked Fractions"
        case Int(kDiagonalFractionsSelector): return "Fractions"
        default: return nil
        }
    }

    private static func fractionControl(for options: [AATOption]) -> Control? {
        let offOption = options.first { fractionName(for: $0) == nil }
        var onOptions: [(option: AATOption, name: String)] = []
        for option in options {
            guard let name = fractionName(for: option) else { continue }
            if let existing = onOptions.firstIndex(where: { $0.name == name }) {
                if option.isDefault || (option.tag != nil && onOptions[existing].option.tag == nil) {
                    onOptions[existing] = (option, name)
                }
            } else {
                onOptions.append((option, name))
            }
        }
        guard !onOptions.isEmpty else { return nil }
        let order = ["Fractions", "Stacked Fractions"]
        onOptions.sort { (order.firstIndex(of: $0.name) ?? order.count) < (order.firstIndex(of: $1.name) ?? order.count) }
        let type = Int(kFractionsType)
        let offSetting = offOption.map { FeatureSetting(type: type, selector: $0.selector) }
        let resting = options.first(where: \.isDefault).map { FeatureSetting(type: type, selector: $0.selector) }
        if onOptions.count == 1 {
            let only = onOptions[0]
            var control = switchControl(id: "\(type)", name: only.name, tag: only.option.tag,
                                        on: FeatureSetting(type: type, selector: only.option.selector),
                                        off: offSetting, isOnByDefault: only.option.isDefault && offSetting != nil).owning([.type(type)])
            control.resting = resting
            return control
        }
        let defaultOn = onOptions.first { $0.option.isDefault }?.option
        let explicitOff = defaultOn != nil ? offSetting : nil
        let listed = onOptions.map { entry -> Choice in
            let isDef = defaultOn?.selector == entry.option.selector
            let setting = isDef && explicitOff != nil ? nil : FeatureSetting(type: type, selector: entry.option.selector)
            return Choice(name: entry.name, tag: entry.option.tag, setting: setting)
        }
        var control = Control(id: "\(type)", name: "Fractions", choices: [Choice(name: "Off", tag: nil, setting: explicitOff)] + listed, isSwitch: false).owning([.type(type)])
        if let defaultOn {
            control.defaultChoice = explicitOff != nil ? "" : FeatureSetting(type: type, selector: defaultOn.selector).key
        }
        control.resting = resting
        return control
    }

    private static func figureSwitchName(type: Int, option: AATOption) -> String? {
        switch type {
        case Int(kVerticalPositionType): positionName(for: option)
        case Int(kFractionsType): fractionName(for: option)
        case Int(kNumberCaseType), Int(kNumberSpacingType): fallbackFigureName(type: type, option: option)
        default: nil
        }
    }

    private static func switchSettings(type: Int, options: [AATOption]) -> [FeatureSetting] {
        options.flatMap { [FeatureSetting(type: type, selector: $0.selector), FeatureSetting(type: type, selector: $0.selector + 1)] }
    }

    private static func changesFigureText(_ face: FontFace, settings: [FeatureSetting]) -> Bool {
        guard !settings.isEmpty else { return false }
        let digits = drawable("0123456789", in: face)
        let fractionSamples = ["1/2", "1⁄2", "1/4", "1⁄4", "1st", "1a", "1o"].filter { drawable($0, in: face) == $0 }
        let samples = (digits.isEmpty ? [] : [digits]) + fractionSamples
        for sample in samples {
            let base = measure(sample, in: face, with: [])
            for setting in settings {
                let drawn = measure(sample, in: face, with: [setting])
                if base.hasInk && !drawn.hasInk { continue }
                if drawn.laid != base.laid { return true }
            }
        }
        return false
    }

    private static func singularFeatureName(_ name: String) -> String {
        if name.hasSuffix("shes") || name.hasSuffix("ches") || name.hasSuffix("xes") { return String(name.dropLast(2)) }
        if name.hasSuffix("s") && !name.hasSuffix("ss") { return String(name.dropLast()) }
        return name
    }

    private static func openTypeChoiceName(base: String, value: String) -> String {
        if value.lowercased().hasPrefix(base.lowercased()) { return value }
        if value.allSatisfy(\.isNumber), base.last?.isNumber == true { return "\(base) (\(value))" }
        return "\(base) \(value)"
    }

    private final class Digits {
        struct Sample {
            let laid: [Laid]
            let bounds: [CGRect]
            let capHeight: CGFloat
            let isComplete: Bool

            var hasInk: Bool {
                bounds.contains { !$0.isNull && $0.width > 0 && $0.height > 0 }
            }

            var spread: CGFloat {
                let widths = laid.map(\.advance.width)
                guard let low = widths.min(), let high = widths.max(), high > 0 else { return 0 }
                return (high - low) / high
            }

            var oldstyleScore: CGFloat? {
                guard isComplete, bounds.count == 10, capHeight > 0 else { return nil }
                let descend = [3, 4, 5, 7, 9].map { -bounds[$0].minY }.reduce(0, +) / 5
                let low = [0, 1, 2].map { capHeight - bounds[$0].maxY }.reduce(0, +) / 3
                return (descend + low) / capHeight
            }
        }

        let face: FontFace
        lazy var text = FontFeatureGroup.drawable("0123456789", in: face)
        private var samples: [[FeatureSetting]: Sample] = [:]

        init(_ face: FontFace) { self.face = face }

        func layout(_ features: [FeatureSetting]) -> Sample {
            let key = features.count > 1 ? features.sorted { $0.key < $1.key } : features
            if let found = samples[key] { return found }
            let made = FontFeatureGroup.measure(text, in: face, with: key)
            samples[key] = made
            return made
        }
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
        measure(sample, in: face, with: features).laid
    }

    private static func measure(_ sample: String, in face: FontFace, with features: [FeatureSetting]) -> Digits.Sample {
        let font = FontLoader.shared.font(face, size: 12, features: features, cached: false)
        let text = NSAttributedString(string: sample, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
        var laid: [Laid] = []
        var bounds: [CGRect] = []
        for run in CTLineGetGlyphRuns(CTLineCreateWithAttributedString(text)) as? [CTRun] ?? [] {
            let count = CTRunGetGlyphCount(run)
            var glyphs = [CGGlyph](repeating: 0, count: count)
            var positions = [CGPoint](repeating: .zero, count: count)
            var advances = [CGSize](repeating: .zero, count: count)
            var rects = [CGRect](repeating: .zero, count: count)
            CTRunGetGlyphs(run, CFRange(), &glyphs)
            CTRunGetPositions(run, CFRange(), &positions)
            CTRunGetAdvances(run, CFRange(), &advances)
            CTFontGetBoundingRectsForGlyphs(font, .horizontal, glyphs, &rects, count)
            laid += (0..<count).map { Laid(glyph: glyphs[$0], position: positions[$0], advance: advances[$0]) }
            bounds += rects
        }
        return Digits.Sample(laid: laid, bounds: bounds, capHeight: CTFontGetCapHeight(font), isComplete: sample == "0123456789")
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

    public static func shownName(_ name: String) -> String {
        if let shown = shownNames[name] { return shown }
        guard let space = name.lastIndex(of: " "), let number = Int(name[name.index(after: space)...]),
              let shown = shownNames[String(name[..<space])] else { return name }
        return "\(shown) \(number)"
    }

    private static let shownNames: [String: String] = [
        "Default": String(localized: "Default"),
        "Off": String(localized: "Off"),
        "On": String(localized: "On"),
        "Style": String(localized: "Style"),
        "Width": String(localized: "Width"),
        "Oldstyle": String(localized: "Oldstyle"),
        "Lining": String(localized: "Lining"),
        "Tabular": String(localized: "Tabular"),
        "Proportional": String(localized: "Proportional"),
        "Superiors": String(localized: "Superiors"),
        "Inferiors": String(localized: "Inferiors"),
        "Scientific Inferiors": String(localized: "Scientific Inferiors"),
        "Ordinals": String(localized: "Ordinals"),
        "Fractions": String(localized: "Fractions"),
        "Stacked Fractions": String(localized: "Stacked Fractions"),
    ]

    static let switchNames: [String: String] = [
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
        "vert": String(localized: "Vertical Alternates"),
        "vrt2": String(localized: "Vertical Alternates and Rotation"),
        "vkna": String(localized: "Vertical Kana Alternates"),
        "vhal": String(localized: "Alternate Vertical Half Metrics"),
        "vpal": String(localized: "Proportional Alternate Vertical Metrics"),
        "valt": String(localized: "Alternate Vertical Metrics"),
        "vrtr": String(localized: "Vertical Alternates for Rotation"),
        "vchw": String(localized: "Vertical Contextual Half-Width Spacing"),
    ]
}
