import CiceroCore
import SwiftUI

struct SmartSetEditor: View {
    let original: SmartSet
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var draft: SmartSet
    @State private var openedAsNew: Bool?
    @State private var summaryCache = MatchSummaryCache()

    private final class MatchSummaryCache {
        var key: (matchAll: Bool, rules: [SmartRule], fingerprint: Int, revision: Int, coverageRevision: Int, guessRevision: Int)?
        var summary = ""
    }

    init(original: SmartSet) {
        self.original = original
        _draft = State(initialValue: original)
    }

    private var isNew: Bool { openedAsNew ?? !model.data.smartSets.contains { $0.id == original.id } }
    private var name: String { draft.name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                TextField("Name", text: $draft.name, prompt: Text("Smart Folder"))
                Picker("Match", selection: $draft.matchAll) {
                    Text("All of the rules").tag(true)
                    Text("Any of the rules").tag(false)
                }
                Section {
                    RuleList(rules: $draft.rules)
                } header: {
                    Text("Rules")
                } footer: {
                    HStack {
                        Spacer()
                        Button("Add Rule", systemImage: "plus") { draft.rules.append(SmartRule()) }
                        Button("Add Group", systemImage: "plus.rectangle.on.rectangle") {
                            draft.rules.append(.group(matchAll: false, rules: [SmartRule(), SmartRule()]))
                        }
                        .help("Add rules of which all or any must match, like Tag is A or Tag is B")
                    }
                }
            }
            .formStyle(.grouped)
            Divider()
            HStack {
                Text(matchSummary).foregroundStyle(.secondary).monospacedDigit()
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
        .onAppear { openedAsNew = isNew }
    }

    private var matchSummary: String {
        let key = (draft.matchAll, draft.rules, model.library.fingerprint, model.dataRevision, model.coverageRevision, model.guessRevision)
        if let cached = summaryCache.key, cached.matchAll == key.0, cached.rules == key.1,
           cached.fingerprint == key.2, cached.revision == key.3,
           cached.coverageRevision == key.4, cached.guessRevision == key.5 {
            return summaryCache.summary
        }
        let test = model.matcher(for: draft)
        let data = model.data
        let count = model.library.families.count { data.lists($0) && test($0) }
        let summary = count == 1 ? "1 family matches" : "\(count.plain) families match"
        summaryCache.key = key
        summaryCache.summary = summary
        return summary
    }
}

struct RuleList: View {
    @Binding var rules: [SmartRule]
    var minimum = 1

    var body: some View {
        ForEach(rules) { rule in
            if rule.field == .group {
                GroupRow(matchAll: matchAll(of: rule), canRemove: rules.count > minimum) {
                    rules.removeAll { $0.id == rule.id }
                }
                ForEach(rule.rules) { inner in
                    RuleRow(rule: binding(to: inner, in: rule), canRemove: rule.rules.count > 1 || rules.count > minimum) {
                        remove(inner, from: rule)
                    } add: {
                        add(after: inner, in: rule)
                    }
                    .padding(.leading, 28)
                }
            } else {
                RuleRow(rule: binding(to: rule), canRemove: rules.count > minimum) {
                    rules.removeAll { $0.id == rule.id }
                } add: {
                    let position = rules.firstIndex { $0.id == rule.id } ?? rules.count - 1
                    rules.insert(SmartRule(), at: position + 1)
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
        rules[index].rules.insert(SmartRule(), at: position + 1)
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
            Picker("Match", selection: $matchAll) {
                Text("Any").tag(false)
                Text("All").tag(true)
            }
            .labelsHidden()
            .fixedSize()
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
    let remove: () -> Void
    let add: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Picker("Field", selection: field) {
                ForEach(fields, id: \.self) { Text($0.title).tag($0) }
            }
            .fixedSize()
            Picker("Comparison", selection: comparison) {
                ForEach(rule.field.comparisons, id: \.self) { Text($0.title(for: rule.field)).tag($0) }
            }
            .fixedSize()
            value
            Spacer(minLength: 0)
            rowButton("Remove Rule", icon: "minus.circle", action: remove)
                .fixedSize()
                .disabled(!canRemove)
            rowButton("Add Rule", icon: "plus.circle", action: add)
                .fixedSize()
        }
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

    private var folderOptions: [(id: String, title: String)] {
        let own = (model.data.showAdobeAppFolders ? [WatchedFolder.adobeAppsID] : [])
            + (model.ownFoldersWithFonts.contains(WatchedFolder.adobeFontsID) ? [WatchedFolder.adobeFontsID] : [])
            + (model.data.fontFiles.isEmpty ? [] : [WatchedFolder.addedFilesID])
            + (rule.value == WatchedFolder.fontLibraryID.uuidString ? [WatchedFolder.fontLibraryID] : [])
        var result: [(id: String, title: String)] = []
        for folder in model.data.namedFolders {
            result.append((folder.id.uuidString, folder.displayName))
            if model.data.showsSubfolders(for: folder), let tree = model.library.folderTree(for: folder.id) {
                func appendNodes(_ paths: [String], depth: Int) {
                    for rel in paths {
                        guard let node = tree.nodes[rel] else { continue }
                        let indent = String(repeating: "    ", count: depth)
                        result.append(("\(folder.id.uuidString)/\(rel)", indent + node.name))
                        if depth < UserData.folderLevels - 1 { appendNodes(node.children, depth: depth + 1) }
                    }
                }
                appendNodes(tree.rootChildren, depth: 1)
            }
        }
        result += own.map { ($0.uuidString, model.folderName($0)) }
        if rule.value.contains("/"), !result.contains(where: { $0.id == rule.value }),
           let slash = rule.value.firstIndex(of: "/"), let id = UUID(uuidString: String(rule.value[..<slash])) {
            result.append((rule.value, "\(model.folderName(id)) / \(rule.value[rule.value.index(after: slash)...].replacingOccurrences(of: "/", with: " / "))"))
        }
        return result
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
            }
        })
    }

    private var field: Binding<SmartRule.Field> {
        Binding(get: { rule.field }, set: { new in
            guard new != rule.field else { return }
            rule = SmartRule(id: rule.id, field: new, value: defaultValue(for: new))
        })
    }

    private func defaultValue(for field: SmartRule.Field) -> String {
        switch field {
        case .name: ""
        case .foundry: model.foundryNames.first ?? ""
        case .designer: ""
        case .classification: model.classificationNames[0]
        case .tag: model.data.tags.first ?? ""
        case .rating: "5"
        case .note, .hasNote: ""
        case .set: model.data.sets.first?.id.uuidString ?? ""
        case .folder: folderOptions.first?.id ?? ""
        case .status: SmartRuleValue.statuses[0]
        case .kind: SmartRuleValue.kinds[0]
        case .weight: "700"
        case .width: SmartRuleValue.widths[0]
        case .figures: SmartRuleValue.figures[0]
        case .format: FontFormat.openTypePostScript.rawValue
        case .styles: "2"
        case .feature: OpenTypeFeature.smallCaps.rawValue
        case .embedding: Embedding.installable.rawValue
        case .added, .lastActivated: "30"
        case .timesActivated: "0"
        case .language: model.languages.preferredLanguageID
        case .characterSet: model.characterSetCatalog.builtIn.first?.id ?? ""
        case .group: ""
        }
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
                options((model.foundryNames + gone).map { ($0, $0) }, empty: "No foundries yet")
            }
        case .designer:
            text
        case .note:
            text
        case .hasNote:
            EmptyView()
        case .classification:
            options(model.classificationNames.map { ($0, $0) })
        case .tag:
            options(model.data.orderedTags.map { ($0, $0) }, empty: "No tags yet", colors: model.data.tagColors)
        case .rating:
            options([("0", "No Rating")] + (1...5).reversed().map { (String($0), Rating.stars($0)) })
        case .set:
            options(setOptions, empty: "No folders yet")
        case .folder:
            options(folderOptions, empty: "No locations yet")
        case .status:
            options(SmartRuleValue.statuses.map { ($0, Self.statusTitle($0)) })
        case .kind:
            options(SmartRuleValue.kinds.map { ($0, Self.kindTitle($0)) })
        case .weight, .width, .figures:
            options(Self.styleOptions(for: rule.field))
        case .format:
            options(FontFormat.allCases.filter { $0 != .other }.map { ($0.rawValue, Self.formatTitle($0)) })
        case .styles:
            number(in: 0...999)
        case .feature:
            options(OpenTypeFeature.allCases.map { ($0.rawValue, $0.title) })
        case .embedding:
            options(Embedding.allCases.map { ($0.rawValue, $0.title) })
        case .added, .lastActivated:
            number(unit: Int(rule.value) == 1 ? "day" : "days", in: 1...3650)
        case .timesActivated:
            number(in: 0...99_999)
        case .language:
            LanguagePicker(selection: $rule.value, catalog: model.languages)
        case .characterSet:
            characterSets
        case .group:
            EmptyView()
        }
    }

    private var text: some View {
        TextField("Text", text: $rule.value, prompt: Text("Text"))
            .textFieldStyle(.roundedBorder)
            .frame(minWidth: 140, maxWidth: 260)
    }

    private static func formatTitle(_ format: FontFormat) -> String {
        let extensions = FontFormat.fileExtensions.filter { FontFormat.of(path: "x.\($0)") == format }.sorted()
        return "\(format.rawValue) (\(extensions.map { "." + $0 }.joined(separator: ", ")))"
    }

    @ViewBuilder
    private func options(_ options: [(id: String, title: String)], empty: String = "", colors: [String: TagColor] = [:]) -> some View {
        if options.isEmpty {
            Text(empty).foregroundStyle(.secondary)
        } else {
            Picker("Value", selection: $rule.value) {
                ForEach(options, id: \.id) { option in
                    if let color = colors[option.id] {
                        Label { Text(option.title) } icon: { Image(nsImage: color.menuImage) }
                            .labelStyle(.titleAndIcon)
                            .tag(option.id)
                    } else {
                        Text(option.title).tag(option.id)
                    }
                }
            }
            .frame(maxWidth: 260, alignment: .leading)
        }
    }

    private func number(unit: String? = nil, in range: ClosedRange<Int>) -> some View {
        let number = Binding<Int>(
            get: { Int(rule.value) ?? range.lowerBound },
            set: { rule.value = String(min(max($0, range.lowerBound), range.upperBound)) }
        )
        return HStack(spacing: 6) {
            TextField("Number", value: number, format: .number.grouping(.never))
                .textFieldStyle(.roundedBorder)
                .frame(width: 80)
            if let unit {
                Text(unit)
            }
        }
    }

    private var characterSets: some View {
        Picker("Coverage Set", selection: $rule.value) {
            ForEach(model.characterSetCatalog.groups) { group in
                Section(group.name) {
                    ForEach(group.sets) { Text($0.name).tag($0.id) }
                }
            }
            let custom = model.customCharacterSets
            if !custom.isEmpty {
                Section("Your Coverage Sets") {
                    ForEach(custom) { Text($0.name).tag($0.id) }
                }
            }
        }
        .frame(maxWidth: 260, alignment: .leading)
    }

    private static func statusTitle(_ value: String) -> String {
        switch value {
        case "active": "Active"
        case "partial": "Partly Active"
        case "hasActive": "Has Active Styles"
        case "inactive": "Inactive"
        case "hasInactive": "Has Inactive Styles"
        case "appOnly": "Active in Adobe Apps Only"
        default: "Installed with macOS"
        }
    }

    static func styleOptions(for field: SmartRule.Field) -> [(id: String, title: String)] {
        let values = switch field {
        case .weight: SmartRuleValue.weights
        case .width: SmartRuleValue.widths
        default: SmartRuleValue.figures
        }
        return values.compactMap { value in
            SearchToken(rule: SmartRule(field: field, comparison: .is, value: value)).map { (value, $0.title.replacingOccurrences(of: " Figures", with: "")) }
        }
    }

    private static func kindTitle(_ value: String) -> String {
        switch value {
        case "variable": "Variable"
        case "monospaced": "Monospaced"
        default: "Italic"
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
                Text(catalog.language(selection)?.name ?? "Choose Language")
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
        let found = query.isEmpty ? all : all.filter {
            $0.name.localizedCaseInsensitiveContains(query) || ($0.autonym?.localizedCaseInsensitiveContains(query) ?? false)
        }
        return found.sorted { a, b in
            a.speakers == b.speakers ? a.name.localizedStandardCompare(b.name) == .orderedAscending : a.speakers > b.speakers
        }
    }
}

private extension SmartRule.Field {
    var title: String {
        switch self {
        case .name: "Name"
        case .foundry: "Foundry"
        case .designer: "Designer"
        case .classification: "Classification"
        case .tag: "Tag"
        case .rating: "Rating"
        case .note: "Note"
        case .hasNote: "Has Note"
        case .set: "Folder"
        case .folder: "Location"
        case .status: "Status"
        case .kind: "Kind"
        case .weight: "Weight"
        case .width: "Width"
        case .figures: "Figures"
        case .format: "Format"
        case .styles: "Number of Styles"
        case .feature: "OpenType Feature"
        case .embedding: "Embedding"
        case .language: "Language"
        case .characterSet: "Coverage"
        case .added: "Date Added"
        case .timesActivated: "Times Activated"
        case .lastActivated: "Last Activated"
        case .group: "Group"
        }
    }
}

private extension SmartRule.Comparison {
    func title(for field: SmartRule.Field) -> String {
        switch (field, self) {
        case (.set, .is), (.folder, .is): "is in"
        case (.set, .isNot), (.folder, .isNot): "isn’t in"
        case (.language, .is), (.feature, .is), (.characterSet, .is): "includes"
        case (.language, .isNot), (.feature, .isNot), (.characterSet, .isNot): "doesn’t include"
        case (.hasNote, .is): "Yes"
        case (.hasNote, .isNot): "No"
        case (_, .contains): "contains"
        case (_, .doesNotContain): "doesn’t contain"
        case (_, .beginsWith): "begins with"
        case (_, .is): "is"
        case (_, .isNot): "isn’t"
        case (_, .greaterThan): "is more than"
        case (_, .lessThan): "is less than"
        case (_, .inLast): "is in the last"
        case (_, .notInLast): "isn’t in the last"
        }
    }
}
