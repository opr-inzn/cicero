public enum FeatureCSS {
    public static func code(for control: FontFeatureGroup.Control, _ choice: FontFeatureGroup.Choice, in groups: [FontFeatureGroup]) -> String? {
        value(of: choice, in: control).flatMap { code([$0.tag: $0.value], known: tags(of: groups)) }
    }

    public static func code(for settings: [FeatureSetting], in groups: [FontFeatureGroup]) -> String? {
        let controls = groups.flatMap(\.controls)
        var values: [String: Int] = [:]
        for setting in settings {
            guard let control = controls.first(where: { $0.settings.contains(setting) }), !control.isAlwaysNeutral(setting),
                  let choice = control.choices.first(where: { $0.setting == setting }), let found = value(of: choice, in: control) else { continue }
            values[found.tag] = found.value
        }
        return code(values, known: tags(of: groups))
    }

    private static func tags(of groups: [FontFeatureGroup]) -> Set<String> {
        Set(groups.flatMap(\.controls).flatMap(\.choices).compactMap(\.tag))
    }

    private static func value(of choice: FontFeatureGroup.Choice, in control: FontFeatureGroup.Control) -> (tag: String, value: Int)? {
        if control.isSwitch {
            guard let tag = control.choices[1].tag ?? control.choices[0].tag else { return nil }
            return (tag, choice.id == control.choices[0].id ? 0 : 1)
        }
        guard let tag = choice.tag else { return nil }
        if case .tag = choice.setting?.feature, let value = choice.setting?.selector { return (tag, value) }
        return (tag, 1)
    }

    static func code(_ values: [String: Int], known: Set<String>) -> String? {
        var rest = values.filter { tag, _ in tag.utf8.count == 4 && tag.utf8.allSatisfy { (0x20...0x7E).contains($0) && $0 != 0x22 && $0 != 0x5C } }
        var lines: [String] = []

        func take(_ tags: [String], value: Int = 1) -> Bool {
            guard tags.allSatisfy({ rest[$0] == value }) else { return false }
            tags.forEach { rest[$0] = nil }
            return true
        }
        func add(_ property: String, _ keywords: [String]) {
            if !keywords.isEmpty { lines.append("\(property): \(keywords.joined(separator: " "));") }
        }
        func keywords(_ sets: [[(tag: String, keyword: String)]]) -> [String] {
            sets.compactMap { set in set.first { take([$0.tag]) }?.keyword }
        }

        var ligatures: [String] = []
        // The common-ligatures keywords always set liga and clig together.
        let common = ["liga", "clig"].filter { known.contains($0) || rest[$0] != nil }
        let chosen = common.compactMap { rest[$0] }
        if !common.isEmpty, take(common, value: 0) {
            ligatures.append("no-common-ligatures")
        } else if !chosen.isEmpty, chosen.allSatisfy({ $0 == 1 }) {
            common.forEach { rest[$0] = nil }
            ligatures.append("common-ligatures")
        }
        for (tag, keyword) in [("dlig", "discretionary-ligatures"), ("hlig", "historical-ligatures"), ("calt", "contextual")] {
            if take([tag]) { ligatures.append(keyword) } else if take([tag], value: 0) { ligatures.append("no-\(keyword)") }
        }
        add("font-variant-ligatures", ligatures)

        let caps = [(["smcp", "c2sc"], "all-small-caps"), (["pcap", "c2pc"], "all-petite-caps"), (["smcp"], "small-caps"), (["pcap"], "petite-caps"),
                    (["unic"], "unicase"), (["titl"], "titling-caps")]
        add("font-variant-caps", caps.first { take($0.0) }.map { [$0.1] } ?? [])
        add("font-variant-numeric", keywords([
            [("lnum", "lining-nums"), ("onum", "oldstyle-nums")], [("pnum", "proportional-nums"), ("tnum", "tabular-nums")],
            [("frac", "diagonal-fractions"), ("afrc", "stacked-fractions")], [("ordn", "ordinal")], [("zero", "slashed-zero")],
        ]))
        add("font-variant-position", keywords([[("sups", "super"), ("subs", "sub")]]))
        add("font-variant-alternates", keywords([[("hist", "historical-forms")]]))
        add("font-variant-east-asian", keywords([
            [("jp78", "jis78"), ("jp83", "jis83"), ("jp90", "jis90"), ("jp04", "jis04"), ("smpl", "simplified"), ("trad", "traditional")],
            [("fwid", "full-width"), ("pwid", "proportional-width")], [("ruby", "ruby")],
        ]))
        add("font-feature-settings", rest.isEmpty ? [] : [rest.sorted { $0.key < $1.key }.map { "\"\($0.key)\" \($0.value)" }.joined(separator: ", ")])
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }
}
