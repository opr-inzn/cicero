import CiceroCore
import Foundation

public enum SmartRules {
    static let fields: [(word: String, field: SmartRule.Field)] = [
        ("name", .name), ("foundry", .foundry), ("designer", .designer), ("class", .classification), ("tag", .tag), ("rating", .rating),
        ("note", .note), ("folder", .set), ("location", .folder), ("status", .status), ("kind", .kind), ("weight", .weight), ("width", .width),
        ("figures", .figures), ("format", .format), ("styles", .styles), ("feature", .feature), ("embedding", .embedding),
        ("language", .language), ("coverage", .characterSet), ("added", .added),
    ]

    public static let fieldWords = fields.map(\.word).joined(separator: ", ")

    static let comparisons: [(words: String, comparison: SmartRule.Comparison)] = [
        ("does not contain", .doesNotContain), ("not in last", .notInLast), ("greater than", .greaterThan), ("begins with", .beginsWith),
        ("less than", .lessThan), ("at least", .notLessThan), ("contains", .contains), ("at most", .notGreaterThan), ("in last", .inLast),
        ("is not", .isNot), ("is", .is),
    ]

    public static func parse(_ texts: [String], in context: LibraryContext) throws -> [SmartRule] {
        try texts.map { try parse($0, in: context) }
    }

    static func parse(_ text: String, in context: LibraryContext) throws -> SmartRule {
        let words = text.split(whereSeparator: \.isWhitespace).map(String.init)
        guard let first = words.first, let field = fields.first(where: { $0.word == Names.fold(first) })?.field else {
            throw CommandError(.invalidArgument, "“\(text)” doesn’t start with a field. A rule is a field, a comparison and a value, like “language is Greek”. The fields:",
                               suggestions: fields.map(\.word))
        }
        let rest = words.dropFirst().joined(separator: " ")
        let offered = comparisons.filter { field.comparisons.contains($0.comparison) }
        let typedComparison = comparisons.first { (rest.lowercased() + " ").hasPrefix($0.words + " ") }
        guard let found = offered.first(where: { $0.comparison == typedComparison?.comparison }) else {
            throw CommandError(.invalidArgument, "“\(text)” needs a comparison and a value after “\(first)”. The comparisons:", suggestions: offered.map(\.words))
        }
        let typed = FindCommand.unquoted(String(rest.dropFirst(found.words.count + 1)))
        guard !typed.isEmpty else { throw CommandError.invalid("“\(text)” needs a value.") }
        let rule = SmartRule(field: field, comparison: found.comparison, value: try value(typed, for: field, comparison: found.comparison, in: context))
        if [.weight, .width, .figures].contains(field) {
            guard SearchToken(rule: SmartRule(field: field, comparison: .is, value: rule.value)) != nil else {
                throw CommandError.invalid("“\(typed)” isn’t a \(first) Cicero knows.")
            }
        }
        return atLeastOrAtMost(rule)
    }

    // Saved as heavier than 699 for “at least 700”: older versions can read that, and “isn’t lighter than” leaves out families that also have a lighter style.
    private static func atLeastOrAtMost(_ rule: SmartRule) -> SmartRule {
        let atLeast = rule.comparison == .notLessThan
        guard atLeast || rule.comparison == .notGreaterThan else { return rule }
        let rank: Int? = switch (rule.field, rule.value) {
        case (.weight, let value): SearchToken.weightOption(for: value)?.rank ?? Int(value)
        case (.width, "condensed"): 3
        case (.width, "extended"): 7
        case (.width, let value): SearchToken.widthOption(for: value)?.rank ?? Int(value)
        default: nil
        }
        guard let rank else { return rule }
        // No width lies beyond the first or the last, and there the negated rule already matches every family.
        if rule.field == .width, rank == (atLeast ? 1 : 9) { return rule }
        return SmartRule(field: rule.field, comparison: atLeast ? .greaterThan : .lessThan, value: String(atLeast ? rank - 1 : rank + 1))
    }

    private static func value(_ typed: String, for field: SmartRule.Field, comparison: SmartRule.Comparison, in context: LibraryContext) throws -> String {
        func choice(_ values: [String]) throws -> String {
            guard let found = values.first(where: { Names.fold($0) == Names.fold(typed) }) else {
                throw CommandError(.invalidArgument, "“\(typed)” isn’t one of the values.", suggestions: values)
            }
            return found
        }
        func number(_ range: ClosedRange<Int>, _ text: String = typed) throws -> String {
            guard let number = Int(text), range.contains(number) else { throw CommandError.invalid("“\(typed)” must be a whole number from \(range.lowerBound) to \(range.upperBound).") }
            return String(number)
        }
        let word = typed.lowercased().filter { $0.isLetter || $0.isNumber }
        switch field {
        case .classification: return try FindCommand.exact(typed, among: Set(context.data.classificationNames), kind: "class")
        case .foundry where comparison != .contains:
            return try FindCommand.exact(typed, among: Set(context.listedFamilies.compactMap(context.foundryName)), kind: "foundry")
        case .tag: return try Names.tag(typed, in: context.data)
        case .set: return try Names.plainFolder(typed, in: context.data).id.uuidString
        case .folder: return try Names.location(typed, in: context.data).id.uuidString
        case .status: return try choice(SmartRuleValue.statuses)
        case .kind: return try choice(SmartRuleValue.kinds)
        case .figures: return try choice(SmartRuleValue.figures)
        case .weight:
            if let option = SearchToken.weightOption(named: word) { return option.value }
            return Int(typed) == nil ? typed : try number(1...1000)
        case .width: return ["condensed", "extended"].contains(word) ? word : SearchToken.widthOption(named: word)?.value ?? word
        case .rating: return try number(0...5)
        case .styles: return try number(0...10_000)
        case .added:
            let parts = typed.lowercased().split(separator: " ")
            guard parts.count == 1 || (parts.count == 2 && ["day", "days"].contains(parts[1])) else {
                throw CommandError.invalid("“\(typed)” must be a number of days, like “added in last 30”.")
            }
            return try number(1...36_500, String(parts[0]))
        case .format: return try choice(FontFormat.allCases.map(\.rawValue))
        case .embedding: return try choice(Embedding.allCases.map(\.rawValue))
        case .feature: return try choice(OpenTypeFeature.allCases.map(\.rawValue))
        case .language:
            try FindCommand.needsCoverage(context)
            return try Names.language(typed, in: context).id
        case .characterSet:
            try FindCommand.needsCoverage(context)
            return try FindCommand.characterSet(typed, in: context).id
        default: return typed
        }
    }
}
