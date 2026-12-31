import AppKit
import CiceroCore
import SwiftUI

struct SmartSetEditor: View {
    let original: SmartSet
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var draft: SmartSet
    @State private var openedAsNew: Bool?
    @State private var summaryCache = MatchSummaryCache()
    @FocusState private var isNameFocused: Bool

    private final class MatchSummaryCache {
        var key: (matchAll: Bool, rules: [SmartRule], fingerprint: Int, revision: Int, coverageRevision: Int, guessRevision: Int)?
        var summary = ""
    }

    init(original: SmartSet) {
        self.original = original
        var draft = original
        if draft.name.isEmpty { draft.name = String(localized: "Smart Folder") }
        _draft = State(initialValue: draft)
    }

    private var isNew: Bool { openedAsNew ?? !model.data.smartSets.contains { $0.id == original.id } }
    private var name: String { draft.name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                TextField("Name", text: $draft.name, prompt: Text("Smart Folder"))
                    .noAutoFill()
                    .focused($isNameFocused)
                LabeledContent("Match") {
                    RulePopUp(label: String(localized: "Match"), selection: $draft.matchAll,
                              items: [.option(true, title: String(localized: "All of the rules")), .option(false, title: String(localized: "Any of the rules"))])
                }
                Section {
                    RuleList(rules: $draft.rules)
                } header: {
                    Text("Rules")
                } footer: {
                    HStack {
                        Spacer()
                        Button("Add Rule", systemImage: "plus") { draft.rules.append(model.newRule(besides: draft.rules)) }
                        Button("Add Group", systemImage: "plus.rectangle.on.rectangle") {
                            let first = model.newRule(besides: draft.rules)
                            draft.rules.append(.group(matchAll: false, rules: [first, model.newRule(besides: draft.rules + [first])]))
                        }
                        .help("Add rules of which all or any must match, like Tag is A or Tag is B")
                    }
                }
            }
            .formStyle(.grouped)
            Divider()
            HStack {
                Text(matchSummary).foregroundStyle(.secondary)
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                Button(isNew ? "Create" : "Save") {
                    var saved = draft
                    saved.name = name
                    model.saveSmartSet(saved)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(name.isEmpty)
            }
            .padding()
        }
        .frame(width: 700, height: 480)
        .onAppear {
            openedAsNew = isNew
            if isNew { DispatchQueue.main.async { isNameFocused = true } }
        }
    }

    private var matchSummary: String {
        let key = (draft.matchAll, draft.rules, model.shownLibrary.fingerprint, model.dataRevision, model.coverageRevision, model.guessRevision)
        if let cached = summaryCache.key, cached.matchAll == key.0, cached.rules == key.1,
           cached.fingerprint == key.2, cached.revision == key.3,
           cached.coverageRevision == key.4, cached.guessRevision == key.5 {
            return summaryCache.summary
        }
        let test = model.matcher(for: draft)
        let data = model.data
        let count = model.shownLibrary.families.count { data.lists($0) && test($0) }
        let summary = count == 1 ? String(localized: "1 family matches") : String(localized: "\(count.plain) families match")
        summaryCache.key = key
        summaryCache.summary = summary
        return summary
    }
}

private extension AppModel {
    func newRule(besides rules: [SmartRule]) -> SmartRule {
        let used = Set(rules.flatMap { $0.field == .group ? $0.rules.map(\.field) : [$0.field] })
        let field = SmartRule.Field.offered.first { !used.contains($0) } ?? .name
        return SmartRule(field: field, value: defaultRuleValue(for: field))
    }
}

struct RuleFocus: Hashable {
    var ruleID: UUID
    var control: Int
}

struct RuleList: View {
    @Environment(AppModel.self) private var model
    @Binding var rules: [SmartRule]
    var minimum = 1
    var focusedRule: FocusState<RuleFocus?>.Binding?

    var body: some View {
        ForEach(rules) { rule in
            if rule.field == .group {
                GroupRow(matchAll: matchAll(of: rule), canRemove: rules.count > minimum) {
                    rules.removeAll { $0.id == rule.id }
                }
                ForEach(rule.rules) { inner in
                    RuleRow(rule: binding(to: inner, in: rule), canRemove: rule.rules.count > 1 || rules.count > minimum, focusedRule: focusedRule) {
                        remove(inner, from: rule)
                    } add: {
                        add(after: inner, in: rule)
                    }
                    .padding(.leading, 28)
                }
            } else {
                RuleRow(rule: binding(to: rule), canRemove: rules.count > minimum, focusedRule: focusedRule) {
                    rules.removeAll { $0.id == rule.id }
                } add: {
                    let position = rules.firstIndex { $0.id == rule.id } ?? rules.count - 1
                    rules.insert(model.newRule(besides: rules), at: position + 1)
                }
            }
        }
    }

    private func matchAll(of group: SmartRule) -> Binding<Bool> {
        Binding {
            rules.first { $0.id == group.id }?.matchAll ?? group.matchAll
        } set: { new in
            guard let index = rules.firstIndex(where: { $0.id == group.id }) else { return }
            rules[index].matchAll = new
        }
    }

    private func binding(to rule: SmartRule, in group: SmartRule) -> Binding<SmartRule> {
        Binding {
            rules.first { $0.id == group.id }?.rules.first { $0.id == rule.id } ?? rule
        } set: { new in
            guard let index = rules.firstIndex(where: { $0.id == group.id }),
                  let inner = rules[index].rules.firstIndex(where: { $0.id == rule.id }) else { return }
            rules[index].rules[inner] = new
        }
    }

    private func remove(_ rule: SmartRule, from group: SmartRule) {
        guard let index = rules.firstIndex(where: { $0.id == group.id }) else { return }
        rules[index].rules.removeAll { $0.id == rule.id }
        if rules[index].rules.isEmpty { rules.remove(at: index) }
    }

    private func add(after rule: SmartRule, in group: SmartRule) {
        guard let index = rules.firstIndex(where: { $0.id == group.id }) else { return }
        let position = rules[index].rules.firstIndex { $0.id == rule.id } ?? rules[index].rules.count - 1
        rules[index].rules.insert(model.newRule(besides: rules), at: position + 1)
    }

    // By id, not index: a number field commits its edit after a click on another row's − has removed its own row.
    private func binding(to rule: SmartRule) -> Binding<SmartRule> {
        Binding {
            rules.first { $0.id == rule.id } ?? rule
        } set: { new in
            guard let index = rules.firstIndex(where: { $0.id == rule.id }) else { return }
            rules[index] = new
        }
    }
}

private struct GroupRow: View {
    @Binding var matchAll: Bool
    let canRemove: Bool
    let remove: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            RulePopUp(label: String(localized: "Match"), selection: $matchAll, items: [.option(false, title: String(localized: "Any")), .option(true, title: String(localized: "All"))])
            Text("of these rules")
            Spacer(minLength: 0)
            Button("Remove Group", systemImage: "minus.circle", action: remove)
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .fixedSize()
                .disabled(!canRemove)
        }
    }
}

private struct RuleRow: View {
    @Environment(AppModel.self) private var model
    @Binding var rule: SmartRule
    let canRemove: Bool
    var focusedRule: FocusState<RuleFocus?>.Binding?
    let remove: () -> Void
    let add: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            RulePopUp(label: String(localized: "Field"), selection: field, items: fields.map { .option($0, title: $0.title) })
                .focusedRule(focusedRule, id: rule.id, control: 0)
            RulePopUp(label: String(localized: "Comparison"), selection: comparison,
                      items: rule.field.comparisons.map { .option($0, title: $0.title(for: rule.field)) })
                .focusedRule(focusedRule, id: rule.id, control: 1)
            value
            Spacer(minLength: 0)
            rowButton(String(localized: "Remove Rule"), icon: "minus.circle", action: remove)
                .fixedSize()
                .disabled(!canRemove)
                .focusedRule(focusedRule, id: rule.id, control: 3)
            rowButton(String(localized: "Add Rule"), icon: "plus.circle", action: add)
                .fixedSize()
                .focusedRule(focusedRule, id: rule.id, control: 4)
        }
        .frame(minHeight: 23)
        .labelsHidden()
    }

    private func rowButton(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(title, systemImage: icon, action: action)
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
    }

    private var setOptions: [(id: String, title: String)] {
        model.allRows(for: .sets).compactMap { row in
            guard case .set(let id) = row.item else { return nil }
            let indent = String(repeating: "    ", count: row.depth)
            return (id.uuidString, indent + row.title)
        }
    }

    private var fields: [SmartRule.Field] {
        SmartRule.Field.offered.contains(rule.field) ? SmartRule.Field.offered : SmartRule.Field.offered + [rule.field]
    }

    private var comparison: Binding<SmartRule.Comparison> {
        Binding(get: { rule.comparison }, set: { new in
            guard new != rule.comparison else { return }
            rule.comparison = new
            if rule.field == .foundry, new != .contains, !model.foundryNames.contains(rule.value) {
                rule.value = model.foundryNames.first ?? ""
            } else if rule.field == .width, new != .is, new != .isNot {
                if rule.value == "condensed" { rule.value = "3" }
                if rule.value == "extended" { rule.value = "7" }
            } else if rule.field == .kind, new == .isNot, rule.value.isEmpty {
                rule.value = SmartRuleValue.kinds[0]
            }
        })
    }

    private var field: Binding<SmartRule.Field> {
        Binding(get: { rule.field }, set: { new in
            guard new != rule.field else { return }
            rule = SmartRule(id: rule.id, field: new, value: model.defaultRuleValue(for: new))
        })
    }

    @ViewBuilder
    private var value: some View {
        switch rule.field {
        case .name:
            text
        case .foundry:
            if rule.comparison == .contains {
                text
            } else {
                let gone = rule.value.isEmpty || model.foundryNames.contains(rule.value) ? [] : [rule.value]
                options((model.foundryNames + gone).map { ($0, $0) }, empty: String(localized: "No foundries yet"))
            }
        case .designer:
            text
        case .note:
            text
        case .hasNote:
            EmptyView()
        case .classification:
            options(model.classificationNames.map { ($0, Classification.localizedName($0)) })
        case .tag:
            options(model.data.orderedTags.map { ($0, $0) }, empty: String(localized: "No tags yet"), colors: model.data.tagColors)
        case .rating:
            options([("0", String(localized: "No Rating"))] + (1...5).reversed().map { (String($0), Rating.stars($0)) })
        case .set:
            options(setOptions, empty: String(localized: "No folders yet"))
        case .folder:
            options(model.folderRuleOptions(including: rule.value), empty: String(localized: "No locations yet"))
        case .status:
            options(SmartRuleValue.statuses.map { ($0, SmartRuleValue.statusTitle($0)) })
        case .kind:
            options((rule.comparison == .is || rule.value.isEmpty ? [("", String(localized: "Any Kind", defaultValue: "Any"))] : []) + SmartRuleValue.kinds.map { ($0, SmartRuleValue.kindTitle($0)) })
        case .weight, .width, .figures:
            options(styleOptions(for: rule.field, including: rule.value))
        case .format:
            options(FontFormat.allCases.filter { $0 != .other }.map { ($0.rawValue, $0.title) })
        case .styles:
            number(in: 0...999)
        case .feature:
            options(OpenTypeFeature.allCases.map { ($0.rawValue, $0.title) })
        case .embedding:
            options(Embedding.allCases.map { ($0.rawValue, $0.title) })
        case .added, .lastActivated:
            number(unit: Int(rule.value) == 1 ? String(localized: "day") : String(localized: "days"), in: 1...3650)
        case .timesActivated:
            number(in: 0...99_999)
        case .language:
            LanguagePicker(selection: $rule.value, catalog: model.languages)
                .focusedRule(focusedRule, id: rule.id, control: 2)
        case .characterSet:
            characterSets
        case .group:
            EmptyView()
        }
    }

    private var text: some View {
        TextField("", text: $rule.value)
            .noAutoFill()
            .accessibilityLabel("Text")
            .textFieldStyle(.roundedBorder)
            .frame(minWidth: 140, maxWidth: 260)
            .focusedRule(focusedRule, id: rule.id, control: 2)
            .unfocusOnReturnAndEsc(focusedRule)
    }

    @ViewBuilder
    private func options(_ options: [(id: String, title: String)], empty: String = "", colors: [String: TagColor] = [:]) -> some View {
        if options.isEmpty {
            Text(empty).foregroundStyle(.secondary)
        } else {
            RulePopUp(
                label: String(localized: "Value"),
                selection: $rule.value,
                items: options.map { .option($0.id, title: $0.title, image: colors[$0.id]?.menuImage) },
                maxWidth: 320
            )
            .focusedRule(focusedRule, id: rule.id, control: 2)
        }
    }

    private func number(unit: String? = nil, in range: ClosedRange<Int>) -> some View {
        let number = Binding<Int>(
            get: { Int(rule.value) ?? range.lowerBound },
            set: { rule.value = String(min(max($0, range.lowerBound), range.upperBound)) }
        )
        return HStack(spacing: 6) {
            TextField("", value: number, format: .number.grouping(.never))
                .noAutoFill()
                .accessibilityLabel("Number")
                .textFieldStyle(.roundedBorder)
                .frame(width: 80)
                .focusedRule(focusedRule, id: rule.id, control: 2)
                .unfocusOnReturnAndEsc(focusedRule)
            if let unit {
                Text(unit)
            }
        }
    }

    private var characterSets: some View {
        var items: [RulePopUpItem<String>] = []
        for group in model.characterSetCatalog.groups {
            items.append(.header(group.name))
            items += group.sets.map { .option($0.id, title: $0.name) }
        }
        let custom = model.customCharacterSets
        if !custom.isEmpty {
            items.append(.header(String(localized: "Your Coverage Sets")))
            items += custom.map { .option($0.id, title: $0.name) }
        }
        return RulePopUp(label: String(localized: "Coverage Set"), selection: $rule.value, items: items, maxWidth: 260)
            .focusedRule(focusedRule, id: rule.id, control: 2)
    }

    private func styleOptions(for field: SmartRule.Field, including current: String = "") -> [(id: String, title: String)] {
        switch field {
        case .weight:
            var options = model.libraryWeightOptions
            if !current.isEmpty, !options.contains(where: { $0.value == current }), let extra = SearchToken.weightOption(for: current) {
                options = SearchToken.allWeights.filter { extra.value == $0.value || options.contains($0) }
            }
            var result = options.map { (id: $0.value, title: $0.title) }
            if let weight = Int(current), !options.contains(where: { $0.value == current }) {
                result.insert((current, current), at: options.firstIndex { $0.rank > weight } ?? options.count)
            }
            return result
        case .width:
            var options = model.libraryWidthOptions
            if !current.isEmpty, !options.contains(where: { $0.value == current }), let extra = SearchToken.widthOption(for: current) {
                options = SearchToken.allWidths.filter { extra.value == $0.value || options.contains($0) }
            }
            var result = options.map { (id: $0.value, title: $0.title) }
            if current == "condensed" {
                result.append(("condensed", String(localized: "Any Condensed")))
            }
            if current == "extended" {
                result.append(("extended", String(localized: "Any Extended")))
            }
            return result
        default:
            return SearchToken.figureOptions.map { ($0.value, $0.menuTitle) }
        }
    }
}

extension SmartRuleValue {
    static func statusTitle(_ value: String) -> String {
        switch value {
        case "active": String(localized: "Active")
        case "partial": String(localized: "Partly Active")
        case "hasActive": String(localized: "Has Active Styles")
        case "inactive": String(localized: "Inactive")
        case "hasInactive": String(localized: "Has Inactive Styles")
        case "appOnly": String(localized: "Active in Adobe Apps Only")
        default: String(localized: "Installed with macOS")
        }
    }

    static func kindTitle(_ value: String) -> String {
        switch value {
        case "color": String(localized: "Color")
        case "variable": String(localized: "Variable")
        case "monospaced": String(localized: "Monospaced")
        case "opticalSize": String(localized: "Optical Size")
        default: String(localized: "Italic")
        }
    }
}

private struct LanguagePicker: View {
    @Binding var selection: String
    let catalog: LanguageCatalog
    @State private var isPresented = false
    @State private var search = ""
    @State private var highlighted: String?

    var body: some View {
        Button {
            isPresented.toggle()
        } label: {
            HStack(spacing: 4) {
                Text(catalog.language(selection)?.name ?? String(localized: "Choose Language"))
                Image(systemName: "chevron.up.chevron.down").font(.caption2)
            }
        }
        .popover(isPresented: $isPresented, arrowEdge: .bottom) {
            VStack(spacing: 8) {
                TextField("Search", text: $search, prompt: Text("Search"))
                    .noAutoFill()
                    .textFieldStyle(.roundedBorder)
                    .onSubmit {
                        let shown = languages
                        if let id = shown.first(where: { $0.id == highlighted })?.id ?? shown.first?.id { selection = id }
                        isPresented = false
                    }
                List(languages, selection: $highlighted) { language in
                    HStack {
                        Text(language.name)
                        if let autonym = language.autonym, autonym != language.name {
                            Text(autonym).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(language.speakers, format: .number.notation(.compactName))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    .contentShape(.rect)
                    .onTapGesture {
                        selection = language.id
                        isPresented = false
                    }
                }
                .onKeyPress(.return) {
                    if let id = highlighted { selection = id }
                    isPresented = false
                    return .handled
                }
            }
            .onAppear { highlighted = selection }
            .padding(10)
            .frame(width: 340, height: 380)
        }
    }

    private var languages: [Language] {
        let query = search.trimmingCharacters(in: .whitespaces)
        let all = catalog.languages
        let found = query.isEmpty ? all : all.filter { $0.matches(query, includingScripts: false) }
        return found.sorted { a, b in
            a.speakers == b.speakers ? a.name.localizedStandardCompare(b.name) == .orderedAscending : a.speakers > b.speakers
        }
    }
}

struct RulePopUpItem<Value: Hashable> {
    var value: Value?
    var title: String
    var image: NSImage?

    static func option(_ value: Value, title: String, image: NSImage? = nil) -> Self {
        Self(value: value, title: title, image: image)
    }

    static func header(_ title: String) -> Self {
        Self(value: nil, title: title)
    }
}

struct RulePopUp<Value: Hashable>: View {
    @Environment(\.controlSize) private var controlSize
    let label: String
    @Binding var selection: Value
    let items: [RulePopUpItem<Value>]
    var maxWidth: CGFloat?

    var body: some View {
        let selected = items.first { $0.value == selection }
        Menu {
            ForEach(items.indices, id: \.self) { index in
                let item = items[index]
                if let value = item.value {
                    Toggle(isOn: Binding(get: { selection == value }, set: { _ in selection = value })) {
                        if let image = item.image {
                            Label { Text(item.title) } icon: { Image(nsImage: image) }
                                .labelStyle(.titleAndIcon)
                        } else {
                            title(item)
                        }
                    }
                } else {
                    Text(item.title).fontWeight(.semibold).disabled(true)
                }
            }
        } label: {
            let small = controlSize == .small || controlSize == .mini
            HStack(spacing: small ? 14 : 16) {
                Group {
                    if let selected {
                        title(selected)
                    } else {
                        Text(" ")
                    }
                }
                .font(.system(size: NSFont.systemFontSize(for: small ? .small : .regular)))
                Image(systemName: "chevron.down").font(.system(size: small ? 7 : 9, weight: .bold))
            }
            .padding(.leading, small ? 10 : 12)
            .padding(.trailing, small ? 8 : 9)
            .frame(height: small ? 19 : 24)
            .background(Color.primary.opacity(0.09), in: RoundedRectangle(cornerRadius: small ? 5 : 6))
            .contentShape(Rectangle())
        }
        // A button drawn here, not a bordered one: a grouped Form draws any menu button as text with a round chevron, whatever its button style.
        .menuStyle(.button)
        .buttonStyle(StillButtonStyle())
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel(Text(label))
        .accessibilityValue(Text(selected?.title ?? ""))
    }

    private func title(_ item: RulePopUpItem<Value>) -> some View {
        HStack(spacing: 4) {
            if let image = item.image { Image(nsImage: image) }
            Text(item.title).lineLimit(1).frame(maxWidth: maxWidth)
        }
    }
}

private extension View {
    @ViewBuilder
    func focusedRule(_ binding: FocusState<RuleFocus?>.Binding?, id: UUID, control: Int) -> some View {
        if let binding {
            focused(binding, equals: RuleFocus(ruleID: id, control: control))
        } else {
            self
        }
    }

    // Only with a binding: onSubmit and onExitCommand take Return and Esc from the Smart Folder sheet’s Create or Save and Cancel buttons.
    @ViewBuilder
    func unfocusOnReturnAndEsc(_ binding: FocusState<RuleFocus?>.Binding?) -> some View {
        if let binding {
            let unfocus = {
                binding.wrappedValue = nil
                NSApp.keyWindow?.makeFirstResponder(nil)
            }
            onSubmit(unfocus).onExitCommand(perform: unfocus)
        } else {
            self
        }
    }
}

extension SmartRule.Field {
    var title: String {
        switch self {
        case .name: String(localized: "Name")
        case .foundry: String(localized: "Foundry")
        case .designer: String(localized: "Designer")
        case .classification: String(localized: "Classification")
        case .tag: String(localized: "Tag")
        case .rating: String(localized: "Rating")
        case .note: String(localized: "Note")
        case .hasNote: String(localized: "Has Note")
        case .set: String(localized: "Folder")
        case .folder: String(localized: "Location")
        case .status: String(localized: "Status")
        case .kind: String(localized: "Kind")
        case .weight: String(localized: "Weight")
        case .width: String(localized: "Width")
        case .figures: String(localized: "Figures")
        case .format: String(localized: "Format")
        case .styles: String(localized: "Number of Styles")
        case .feature: String(localized: "OpenType Feature")
        case .embedding: String(localized: "Embedding")
        case .language: String(localized: "Language")
        case .characterSet: String(localized: "Coverage")
        case .added: String(localized: "Date Added")
        case .timesActivated: String(localized: "Times Activated")
        case .lastActivated: String(localized: "Last Activated")
        case .group: String(localized: "Group")
        }
    }
}

extension SmartRule.Comparison {
    func title(for field: SmartRule.Field) -> String {
        switch (field, self) {
        case (.set, .is), (.folder, .is): String(localized: "is in")
        case (.set, .isNot), (.folder, .isNot): String(localized: "isn’t in")
        case (.language, .is), (.feature, .is), (.characterSet, .is): String(localized: "includes")
        case (.language, .isNot), (.feature, .isNot), (.characterSet, .isNot): String(localized: "doesn’t include")
        case (.hasNote, .is): String(localized: "Yes")
        case (.hasNote, .isNot): String(localized: "No")
        case (.figures, .is): String(localized: "are")
        case (.figures, .isNot): String(localized: "aren’t")
        case (.weight, .lessThan): String(localized: "is lighter than")
        case (.weight, .notLessThan): String(localized: "isn’t lighter than")
        case (.weight, .greaterThan): String(localized: "is heavier than")
        case (.weight, .notGreaterThan): String(localized: "isn’t heavier than")
        case (.width, .lessThan): String(localized: "is narrower than")
        case (.width, .notLessThan): String(localized: "isn’t narrower than")
        case (.width, .greaterThan): String(localized: "is wider than")
        case (.width, .notGreaterThan): String(localized: "isn’t wider than")
        case (_, .contains): String(localized: "contains")
        case (_, .doesNotContain): String(localized: "doesn’t contain")
        case (_, .beginsWith): String(localized: "begins with")
        case (_, .is): String(localized: "is")
        case (_, .isNot): String(localized: "isn’t")
        case (_, .greaterThan): String(localized: "is more than")
        case (_, .notGreaterThan): String(localized: "isn’t more than")
        case (_, .lessThan): String(localized: "is less than")
        case (_, .notLessThan): String(localized: "isn’t less than")
        case (_, .inLast): String(localized: "is in the last")
        case (_, .notInLast): String(localized: "isn’t in the last")
        }
    }
}
