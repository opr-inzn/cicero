import Foundation

public enum SidebarItem: Hashable, Sendable {
    case all, active, inactive, system, problems
    case recent
    case temporary
    case folder(UUID)
    case subfolder(UUID, String)
    case set(UUID)
    case smartSet(UUID)
    case tag(String)
    case foundry(String)
    case classification(String)
    case characterSet(String)
}

extension LibraryFace {
    public var isOnUntilQuit: Bool { state == .active(.temporary(.untilQuit)) }
}

public struct CoverageAnswers {
    public var characterSet: (String) -> CharacterSetDefinition?
    public var missingCount: (CharacterSetDefinition, Family) -> Int?
    public var supports: (Family, String) -> Bool?

    public init(characterSet: @escaping (String) -> CharacterSetDefinition?,
                missingCount: @escaping (CharacterSetDefinition, Family) -> Int?,
                supports: @escaping (Family, String) -> Bool?) {
        self.characterSet = characterSet
        self.missingCount = missingCount
        self.supports = supports
    }

    public static var none: CoverageAnswers { CoverageAnswers(characterSet: { _ in nil }, missingCount: { _, _ in nil }, supports: { _, _ in nil }) }
}

public struct FamilyFilters {
    public var library: Library
    public var data: UserData
    public var classificationGuess: @Sendable (Family) -> Classification?
    public var coverage: CoverageAnswers
    public var now: Date

    public static let recentDays = 7

    public init(library: Library, data: UserData, classificationGuess: @escaping @Sendable (Family) -> Classification? = { _ in nil },
                coverage: CoverageAnswers = .none, now: Date = .now) {
        self.library = library
        self.data = data
        self.classificationGuess = classificationGuess
        self.coverage = coverage
        self.now = now
    }

    public func classificationNamer() -> @Sendable (Family) -> String {
        data.classificationNamer(guess: classificationGuess)
    }

    public func has(_ set: CharacterSetDefinition, _ family: Family) -> Bool? {
        coverage.missingCount(set, family).map { $0 == 0 }
    }

    // MARK: Search

    public func searchMatcher(_ search: SearchQuery, tokens: [SearchToken] = [],
                              moreTexts: @escaping @Sendable (Family) -> [String] = { _ in [] }) -> @Sendable (Family) -> Bool {
        guard !search.isEmpty else { return { tokens.isEmpty || $0.matches(tokens) } }
        let library = library, data = data
        let searchFields = library.resolvedSearchFields()
        let notes = data.familyNotes.mapValues { $0.lowercased() }
        let tagTerms = Dictionary(data.tags.map { ($0, $0.lowercased()) }, uniquingKeysWith: { first, _ in first })
        let foundryName = data.foundryNamer(), classificationName = classificationNamer()
        var classificationTerms: [String: [String]] = [:]
        for name in data.classifications { classificationTerms[name] = [name.lowercased()] }
        for classification in Classification.allCases {
            let shown = data.name(of: classification)
            classificationTerms[shown] = [shown.lowercased()] + classification.searchTerms
        }
        let classificationMatches = search.isSingleWord ? classificationTerms.mapValues { terms in
            terms.contains { $0.hasPrefix(search.text) }
        } : [:]
        return { [classificationTerms] family in
            guard tokens.isEmpty || family.matches(tokens) else { return false }
            let foundry = foundryName(family).flatMap { $0 == family.manufacturer ? nil : $0.lowercased() }
            let classification = classificationName(family)
            var terms: [String] = []
            if let matches = classificationMatches[classification] {
                if matches { return true }
            } else {
                terms = classificationTerms[classification] ?? [classification.lowercased()]
            }
            if let tags = data.familyTags[family.id] {
                for tag in tags {
                    if let term = tagTerms[tag] { terms.append(term) }
                }
            }
            return library.matches(family, search: search, fields: searchFields, note: notes[family.id],
                                   texts: (foundry.map { [$0] } ?? []) + moreTexts(family), terms: terms)
        }
    }

    // MARK: Sidebar items

    public func filter(for item: SidebarItem) -> (Family) -> Bool {
        switch item {
        case .all: return { _ in true }
        case .active: return { $0.hasActive }
        case .inactive: return { family in family.faces.contains { $0.state == .inactive } }
        case .system: return { $0.state == .system }
        case .temporary: return { $0.faces.contains(where: \.isOnUntilQuit) }
        case .recent:
            let cutoff = now.addingTimeInterval(-Double(Self.recentDays) * 86_400)
            return { $0.lastAdded.map { $0 > cutoff } ?? false }
        case .problems: return { _ in false }
        case .folder(let id): return { $0.folderIDs.contains(id) }
        case .subfolder(let id, let relativePath):
            let families = library.folderTree(for: id)?.nodes[relativePath]?.families ?? []
            return { families.contains($0.id) }
        case .set(let id):
            let members = data.members(ofSet: id).families
            return { members.contains($0.id) }
        case .smartSet(let id):
            guard let smartSet = data.smartSets.first(where: { $0.id == id }) else { return { _ in false } }
            return matcher(for: smartSet)
        case .tag(let name):
            let tagged = data.families(tagged: name)
            return { tagged.contains($0.id) }
        case .foundry(let name):
            let foundryName = data.foundryNamer()
            return { foundryName($0) == name }
        case .classification(let name):
            let classificationName = classificationNamer()
            return { classificationName($0) == name }
        case .characterSet(let id):
            guard let set = coverage.characterSet(id) else { return { _ in false } }
            let has = has
            return { has(set, $0) == true }
        }
    }

    // MARK: Smart folders

    public func matcher(for smartSet: SmartSet) -> (Family) -> Bool {
        guard !smartSet.rules.isEmpty else { return { _ in false } }
        return matcher(for: smartSet.rules, matchAll: smartSet.matchAll)
    }

    private func matcher(for rules: [SmartRule], matchAll: Bool) -> (Family) -> Bool {
        var checks = rules.map(check(for:))
        guard !checks.isEmpty else { return { _ in true } }
        let tokens = matchAll ? SearchToken.oneStyle(in: rules) : []
        if tokens.count > 1 { checks.append { $0.matches(tokens) } }
        return matchAll ? { family in checks.allSatisfy { $0(family) } } : { family in checks.contains { $0(family) } }
    }

    private func check(for rule: SmartRule) -> (Family) -> Bool {
        let value = rule.value
        let negate = rule.comparison == .isNot || rule.comparison == .notLessThan || rule.comparison == .notGreaterThan
        func compare(_ test: @escaping (Family) -> Bool) -> (Family) -> Bool {
            negate ? { !test($0) } : test
        }
        switch rule.field {
        case .group:
            return matcher(for: rule.rules, matchAll: rule.matchAll)
        case .name:
            let lower = value.lowercased()
            func names(_ family: Family) -> [String] {
                family.name == family.id ? [family.id.lowercased()] : [family.id.lowercased(), family.name.lowercased()]
            }
            switch rule.comparison {
            case .contains: return { family in lower.isEmpty || names(family).contains { $0.contains(lower) } }
            case .doesNotContain: return { family in lower.isEmpty || !names(family).contains { $0.contains(lower) } }
            case .beginsWith: return { family in names(family).contains { $0.hasPrefix(lower) } }
            default: return { family in names(family).contains(lower) }
            }
        case .foundry where rule.comparison == .contains:
            let foundryName = data.foundryNamer()
            let lower = value.lowercased()
            return { lower.isEmpty || (foundryName($0) ?? "").lowercased().contains(lower) }
        case .folder:
            let parts = value.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
            guard let first = parts.first, let id = UUID(uuidString: String(first)) else { return { _ in negate } }
            // A location only another Mac has, in a smart folder from its backup: "is not" would match every font.
            guard WatchedFolder.builtInIDs.contains(id) || data.folders.contains(where: { $0.id == id }) else { return { _ in false } }
            return compare(filter(for: parts.count == 1 ? .folder(id) : .subfolder(id, String(parts[1]))))
        case .foundry, .classification, .tag, .set:
            guard let item = rule.sidebarItem else { return { _ in negate } }
            return compare(filter(for: item))
        case .designer:
            let lower = value.lowercased()
            func designers(_ family: Family) -> [String] { family.faces.compactMap { $0.face.designer?.lowercased() } }
            switch rule.comparison {
            case .contains: return { family in lower.isEmpty || designers(family).contains { $0.contains(lower) } }
            case .doesNotContain: return { family in lower.isEmpty || !designers(family).contains { $0.contains(lower) } }
            default: return { family in designers(family).contains(lower) }
            }
        case .note:
            let lower = value.lowercased()
            guard !lower.isEmpty else { return { _ in true } }
            let notes = data.familyNotes.mapValues { $0.lowercased() }
            let contains = rule.comparison != .doesNotContain
            return { family in
                guard let note = notes[family.id] else { return !contains }
                return note.contains(lower) == contains
            }
        case .hasNote:
            let noted = data.familyNotes
            return compare { noted[$0.id] != nil }
        case .rating:
            let matches = data.ratingMatcher(for: rule)
            return { matches($0.id) }
        case .status where value == "hasActive":
            return compare(filter(for: .active))
        case .status where value == "hasInactive":
            return compare(filter(for: .inactive))
        case .status:
            return compare { family in
                switch (family.state, value) {
                case (.active, "active"), (.system, "active"), (.partial, "partial"), (.inactive, "inactive"),
                     (.appOnly, "appOnly"), (.system, "system"): true
                default: false
                }
            }
        case .kind:
            guard !value.isEmpty else { return { _ in true } }
            return compare { family in
                switch value {
                case "variable": family.isVariable
                case "monospaced": family.isMonospaced
                case "italics": family.hasItalics
                case "opticalSize": family.hasOpticalSize
                case "color": family.isColor
                default: false
                }
            }
        case .weight, .width, .figures:
            let positive = negate ? (rule.comparison.opposite ?? .is) : rule.comparison
            guard let token = SearchToken(rule: SmartRule(field: rule.field, comparison: positive, value: value)) else { return { _ in negate } }
            return compare { $0.matches([token]) }
        case .format:
            return compare { $0.faces.contains { FontFormat(rawValue: value).map($0.face.isFormat) == true } }
        case .styles:
            let number = Int(value) ?? 0
            switch rule.comparison {
            case .greaterThan: return { $0.faces.count > number }
            case .lessThan: return { $0.faces.count < number }
            default: return { $0.faces.count == number }
            }
        case .feature:
            guard let feature = OpenTypeFeature(rawValue: value) else { return { _ in false } }
            return compare { $0.features.contains(feature) }
        case .embedding:
            return compare { $0.embedding?.rawValue == value }
        case .language:
            let supports = coverage.supports
            return { family in
                guard let supported = supports(family, value) else { return false }
                return supported != negate
            }
        case .characterSet:
            guard let set = coverage.characterSet(value) else { return { _ in false } }
            let has = has
            return { family in
                guard let has = has(set, family) else { return false }
                return has != negate
            }
        case .added:
            let cutoff = now.addingTimeInterval(-Double(Int(value) ?? 0) * 86_400)
            let recent = rule.comparison != .notInLast
            return { family in
                guard let added = family.dateAdded else { return false }
                return (added > cutoff) == recent
            }
        case .timesActivated:
            let activations = data.activations
            let number = Int(value) ?? 0
            switch rule.comparison {
            case .greaterThan: return { activations[$0.id]?.count ?? 0 > number }
            case .lessThan: return { activations[$0.id]?.count ?? 0 < number }
            default: return { activations[$0.id]?.count ?? 0 == number }
            }
        case .lastActivated:
            let activations = data.activations
            let cutoff = now.addingTimeInterval(-Double(Int(value) ?? 0) * 86_400)
            let recent = rule.comparison != .notInLast
            return { family in
                guard let last = activations[family.id]?.last else { return !recent }
                return (last > cutoff) == recent
            }
        }
    }
}

extension UserData {
    public func ratingMatcher(for rule: SmartRule) -> (String) -> Bool {
        let ratings = familyRatings, stars = Int(rule.value) ?? 0
        switch rule.comparison {
        case .greaterThan: return { ratings[$0, default: 0] > stars }
        case .lessThan: return { ratings[$0, default: 0] < stars }
        case .isNot: return { ratings[$0, default: 0] != stars }
        default: return { ratings[$0, default: 0] == stars }
        }
    }

    public func smartRules(showing items: [SidebarItem], rules searchRules: [SmartRule] = [],
                           matchAll: Bool = true) -> (matchAll: Bool, rules: [SmartRule])? {
        var rules: [SmartRule] = []
        if items.count > 1 {
            var anyOf: [SmartRule] = []
            for item in items {
                guard let found = selectionRules(for: item), found.count == 1, found[0].field != .group else { return nil }
                anyOf += found
            }
            rules.append(.group(matchAll: false, rules: anyOf))
        } else if let item = items.first, item != .all {
            guard let found = selectionRules(for: item) else { return nil }
            let styled = { (rules: [SmartRule]) in rules.contains { SearchToken(rule: $0) != nil } }
            if styled(found), styled(searchRules) {
                guard !found.contains(where: { $0.field == .group }) else { return nil }
                rules.append(.group(matchAll: true, rules: found))
            } else {
                rules += found
            }
        }
        let own = searchRules.map(\.withNewIDs)
        if matchAll || own.count < 2 { return (true, rules + own) }
        if rules.isEmpty { return (false, own) }
        guard !own.contains(where: { $0.field == .group }) else { return nil }
        return (true, rules + [.group(matchAll: false, rules: own)])
    }

    public func smartRule(for item: SidebarItem, isExcluded: Bool) -> SmartRule? {
        func rule(_ field: SmartRule.Field, _ value: String) -> SmartRule {
            SmartRule(field: field, comparison: isExcluded ? .isNot : .is, value: value)
        }
        switch item {
        case .all, .recent, .temporary, .problems, .smartSet: return nil
        case .active: return rule(.status, "hasActive")
        case .inactive: return rule(.status, "hasInactive")
        case .system: return rule(.status, "system")
        case .folder(let id): return rule(.folder, id.uuidString)
        case .subfolder(let id, let relativePath): return rule(.folder, "\(id.uuidString)/\(relativePath)")
        case .set(let id): return rule(.set, id.uuidString)
        case .tag(let name): return rule(.tag, name)
        case .foundry(let name): return rule(.foundry, name)
        case .classification(let name): return rule(.classification, name)
        case .characterSet(let id): return rule(.characterSet, id)
        }
    }

    private func selectionRules(for item: SidebarItem) -> [SmartRule]? {
        guard case .smartSet(let id) = item else { return smartRule(for: item, isExcluded: false).map { [$0] } }
        guard let smartSet = smartSets.first(where: { $0.id == id }), !smartSet.rules.isEmpty else { return nil }
        let rules = smartSet.rules.map(\.withNewIDs)
        if smartSet.matchAll || rules.count == 1 { return rules }
        guard !rules.contains(where: { $0.field == .group }) else { return nil }
        return [.group(matchAll: false, rules: rules)]
    }
}
