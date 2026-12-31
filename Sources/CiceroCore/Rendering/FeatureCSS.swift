public enum FeatureCSS {
    public static func code(for control: FontFeatureGroup.Control, _ choice: FontFeatureGroup.Choice, in groups: [FontFeatureGroup]) -> String? {
        code(values(of: choice, in: control), known: tags(of: groups))
    }

    public static func code(for settings: [FeatureSetting], in groups: [FontFeatureGroup]) -> String? {
        let controls = groups.flatMap(\.controls)
        var values: [String: Int] = [:]
        for setting in settings {
            guard let control = controls.first(where: { $0.settings.contains(setting) }), !control.isAlwaysNeutral(setting),
                  let choice = control.choices.first(where: { $0.setting == setting }) else { continue }
            values.merge(Self.values(of: choice, in: control)) { $1 }
        }
        return code(values, known: tags(of: groups))
    }

    private static func tags(of groups: [FontFeatureGroup]) -> Set<String> {
        Set(groups.flatMap(\.controls).flatMap { control in control.choices.dropFirst().compactMap { tag(of: $0, in: control) } })
    }

    private static func tag(of choice: FontFeatureGroup.Choice, in control: FontFeatureGroup.Control) -> String? {
        choice.tag ?? (choice.setting ?? control.resting).flatMap { appleTags[$0.key] }
    }

    private static func values(of choice: FontFeatureGroup.Choice, in control: FontFeatureGroup.Control) -> [String: Int] {
        let isOff = choice.id == control.choices[0].id
        if control.isSwitch {
            return tag(of: control.choices[1], in: control).map { [$0: isOff ? 0 : 1] } ?? [:]
        }
        if isOff {
            return control.choices.dropFirst().first { $0.setting == nil }.flatMap { tag(of: $0, in: control) }.map { [$0: 0] } ?? [:]
        }
        guard let tag = tag(of: choice, in: control) else { return [:] }
        if case .tag = choice.setting?.feature, let value = choice.setting?.selector { return [tag: value] }
        // CoreText applies pwid too for the selector it labels pkna.
        return tag == "pkna" ? ["pkna": 1, "pwid": 1] : [tag: 1]
    }

    // Only selectors that CoreText draws the same as their tag, unlike 1:20 and hlig in Baskerville.
    private static let appleTags = [
        "1:2": "liga", "1:4": "dlig", "6:0": "tnum", "6:1": "pnum", "10:1": "sups", "10:2": "subs", "10:3": "ordn",
        "11:1": "afrc", "11:2": "frac", "21:0": "onum", "21:1": "lnum", "22:0": "pwid", "22:1": "fwid", "37:1": "smcp",
    ]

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
        if !common.isEmpty, take(common, value: 0) {
            ligatures.append("no-common-ligatures")
        } else if !common.isEmpty, take(common) {
            ligatures.append("common-ligatures")
        }
        for (tag, keyword) in [("dlig", "discretionary-ligatures"), ("hlig", "historical-ligatures"), ("calt", "contextual")] where take([tag]) {
            ligatures.append(keyword)
        }
        // Not for dlig and hlig: Chrome doesn't turn them off for no-discretionary-ligatures and no-historical-ligatures.
        if take(["calt"], value: 0) { ligatures.append("no-contextual") }
        add("font-variant-ligatures", ligatures)

        // No petite-caps or unicase: a browser draws small caps instead where the font has none.
        if take(["smcp", "c2sc"]) || rest["smcp"] == 1 {
            add("font-variant-caps", [take(["smcp"]) ? "small-caps" : "all-small-caps"])
            add("font-synthesis-small-caps", ["none"])
        } else if take(["titl"]) {
            add("font-variant-caps", ["titling-caps"])
        }
        add("font-variant-numeric", keywords([
            [("lnum", "lining-nums"), ("onum", "oldstyle-nums")], [("pnum", "proportional-nums"), ("tnum", "tabular-nums")],
            [("frac", "diagonal-fractions"), ("afrc", "stacked-fractions")], [("ordn", "ordinal")], [("zero", "slashed-zero")],
        ]))
        // No font-variant-position for sups and subs: when one character has no such glyph, the browser raises or lowers the whole run itself.
        add("font-variant-alternates", keywords([[("hist", "historical-forms")]]))
        add("font-variant-east-asian", keywords([
            [("jp78", "jis78"), ("jp83", "jis83"), ("jp90", "jis90"), ("jp04", "jis04"), ("smpl", "simplified"), ("trad", "traditional")],
            [("fwid", "full-width"), ("pwid", "proportional-width")], [("ruby", "ruby")],
        ]))
        add("font-feature-settings", rest.isEmpty ? [] : [rest.sorted { $0.key < $1.key }.map { "\"\($0.key)\" \($0.value)" }.joined(separator: ", ")])
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }
}
