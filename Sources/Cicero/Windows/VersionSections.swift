import CiceroCore
import SwiftUI

extension AppModel {
    var versionConflictCount: Int {
        libraryShared ? Set(versions.groups.lazy.filter { $0.chosen == nil }.map(\.family)).count : 0
    }

    func showsVersions(matching query: String) -> Bool {
        guard libraryShared else { return false }
        func matches(_ item: SharedVersions.Item, family: String) -> Bool {
            query.isEmpty || family.localizedCaseInsensitiveContains(query) ||
                item.path.localizedCaseInsensitiveContains(query) || sourceMac(item).localizedCaseInsensitiveContains(query)
        }
        return versionBlocks.values.contains { matches($0.item, family: $0.item.faces[0].face.familyName) } ||
            versions.groups.contains { group in
                group.items.contains { (group.chosen == nil || versions.hidden.contains($0.path)) && matches($0, family: group.family) }
            }
    }
}

struct ConflictScope: View {
    let shared: Bool

    var body: some View {
        Label(shared ? String(localized: "Sync") : String(localized: "This Mac"), systemImage: shared ? "cloud" : "desktopcomputer")
            .font(.caption.weight(.medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(.quaternary, in: Capsule())
    }
}

struct VersionSections: View {
    typealias Group = SharedVersions.Group
    typealias Item = SharedVersions.Item

    @Environment(AppModel.self) private var model
    @State private var sheet: Confirmation?
    let query: String

    private struct Row: Identifiable {
        let items: [Item]
        let answers: [String: String]
        let newest: Bool
        let waiting: WaitingVersion?
        var id: String { items[0].path }
        var name: String {
            items.count == 1 ? (id as NSString).lastPathComponent : String(localized: "\(items.count.plain) styles")
        }
    }

    private struct FamilyRows: Identifiable {
        let name: String
        let groups: [Group]
        let rows: [Row]
        var id: String { name }
        var eligible: Bool { groups.allSatisfy { $0.newest != nil } }
    }

    private enum Confirmation: Identifiable {
        case newest([FamilyRows]), trash([Item]), update(WaitingVersion)
        var id: String {
            switch self {
            case .newest: "newest"
            case .trash: "trash"
            case .update: "update"
            }
        }
    }

    private struct Split: Hashable {
        let version: String?
        let source: String
        let format: String
        let active: Bool
        let newest: Bool
    }

    private func families(unused: Bool) -> [FamilyRows] {
        let groups = model.versions.groups.filter { ($0.chosen != nil) == unused }
        return Dictionary(grouping: groups, by: \.family).compactMap { name, groups in
            var rows = [Row]()
            var bySplit = [Split: [(Group, Item)]]()
            var combine = groups.count > 1 && model.library.family(name)?.faces.count == groups.count
            for group in groups {
                let newest = group.newest?.digest
                var seen = Set<Split>()
                for item in group.items where !unused || model.versions.hidden.contains(item.path) {
                    let split = Split(version: item.version, source: model.sourceMac(item), format: item.faces[0].face.formatTitle,
                                      active: item.active, newest: newest == item.digest)
                    if !seen.insert(split).inserted || item.faces.count != 1 { combine = false }
                    bySplit[split, default: []].append((group, item))
                    rows.append(Row(items: [item], answers: [group.id: item.digest], newest: !unused && split.newest, waiting: nil))
                }
            }
            guard !rows.isEmpty else { return nil }
            if combine && bySplit.values.allSatisfy({ $0.count == groups.count }) {
                rows = bySplit.map { split, members in
                    Row(items: members.map { $0.1 }, answers: Dictionary(uniqueKeysWithValues: members.map { ($0.0.id, $0.1.digest) }),
                        newest: !unused && split.newest, waiting: nil)
                }
            }
            rows.sort { $0.newest != $1.newest ? $0.newest : $0.id < $1.id }
            return FamilyRows(name: name, groups: groups, rows: rows)
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private var updates: [FamilyRows] {
        Dictionary(grouping: model.versionBlocks.values, by: { $0.item.faces[0].face.familyName }).map { name, updates in
            FamilyRows(name: name, groups: [], rows: updates.sorted { $0.item.path < $1.item.path }.map {
                Row(items: [$0.item], answers: [:], newest: false, waiting: $0)
            })
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private func matches(_ family: FamilyRows) -> Bool {
        query.isEmpty || family.name.localizedCaseInsensitiveContains(query) || family.rows.contains { row in
            row.items.contains { $0.path.localizedCaseInsensitiveContains(query) || model.sourceMac($0).localizedCaseInsensitiveContains(query) }
        }
    }

    var body: some View {
        let choices = families(unused: false).filter(matches)
        let waiting = updates.filter(matches)
        let unused = families(unused: true).filter(matches)
        VStack(alignment: .leading, spacing: 0) {
            if !choices.isEmpty {
                heading("Different Versions", "Your Macs brought different versions of these fonts into the shared library. Choose the one all your Macs use. Until then, each Mac keeps its own.") {
                    Button("Use Newest for All") { sheet = .newest(choices) }
                }
                table(choices)
            }
            if !waiting.isEmpty {
                heading("Waiting to Update", "Close the apps shown to let Cicero update these fonts. If an update failed, try again. Text in open documents can move.") { EmptyView() }
                table(waiting)
            }
            if !unused.isEmpty {
                heading("Unused Versions", "You chose another version of these fonts. They stay in the shared library until you move them to the Trash on all your Macs.") {
                    Button("Move All to Trash") { sheet = .trash(unused.flatMap(\.rows).flatMap(\.items)) }
                }
                table(unused, unused: true)
            }
        }
        .disabled(model.isWorking)
        .sheet(item: $sheet) { choice in confirmation(choice) }
    }

    private func heading(_ title: LocalizedStringKey, _ detail: LocalizedStringKey, @ViewBuilder action: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 10) {
                Text(title).font(.title2.bold())
                ConflictScope(shared: true)
                Spacer()
                action()
            }
            Text(detail).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).frame(maxWidth: 720, alignment: .leading)
        }
        .padding(.horizontal, ConflictColumn.inset)
        .padding(.top, 24)
    }

    private func columns<A: View, B: View, C: View, D: View, E: View, F: View>(_ name: A, _ source: B, _ version: C, _ modified: D, _ detail: E, _ action: F) -> some View {
        HStack(spacing: ConflictColumn.spacing) {
            name.frame(maxWidth: .infinity, alignment: .leading)
            source.frame(maxWidth: .infinity, alignment: .leading)
            version.frame(width: 76, alignment: .leading)
            modified.frame(width: 106, alignment: .leading)
            detail.frame(maxWidth: .infinity, alignment: .leading)
            action.frame(width: 74, alignment: .trailing)
        }
        .lineLimit(1)
        .padding(.horizontal, ConflictColumn.inset)
    }

    private func table(_ families: [FamilyRows], unused: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            columns(Text("Name"), Text("From"), Text("Version"), Text("Modified"), Text("On This Mac"), EmptyView())
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
                .frame(height: 28)
                .overlay(alignment: .bottom) { Divider().padding(.horizontal, ListRowBackground.inset) }
                .padding(.top, 8)
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(families) { family in
                    HStack {
                        Text(family.name).fontWeight(.semibold)
                        Spacer()
                        if family.groups.contains(where: { $0.items.count == 1 }) {
                            Text("The chosen version is missing. Choose another version.").foregroundStyle(.secondary)
                        } else if !unused && !family.groups.isEmpty {
                            Button("Keep Both") {
                                model.chooseVersions(Dictionary(uniqueKeysWithValues: family.groups.map { ($0.id, "both") }))
                            }.controlSize(.small)
                        }
                    }
                    .padding(.horizontal, ConflictColumn.inset)
                    .padding(.top, 14)
                    .padding(.bottom, 5)
                    ForEach(Array(family.rows.enumerated()), id: \.offset) { index, row in
                        line(row, unused: unused)
                            .frame(minHeight: 26)
                            .background { ListRowBackground(isSelected: false, isStriped: index % 2 == 1, joinsAbove: false, joinsBelow: false) }
                    }
                }
            }
        }
        .padding(.bottom, 20)
    }

    private func line(_ row: Row, unused: Bool) -> some View {
        let item = row.items[0]
        let source = model.sourceMac(item)
        let date = row.items.map(\.modified).max() ?? item.modified
        let paths = row.items.map { String($0.path.dropFirst((model.sharedRoot?.count ?? 0) + 1)) }.joined(separator: "\n")
        let detail = row.waiting?.detail ?? (unused ? String(localized: "Not used") : item.active ? String(localized: "Active") : String(localized: "Inactive"))
        let name = HStack {
            Text(row.name).truncationMode(.middle)
            if row.newest { Text("Newest").font(.caption).foregroundStyle(.secondary) }
        }
        let action = Button(row.waiting.map { $0.failed ? String(localized: "Retry") : String(localized: "Update") } ?? String(localized: "Use")) {
            if let waiting = row.waiting { sheet = .update(waiting) }
            else { model.chooseVersions(row.answers) }
        }.controlSize(.small)
        return columns(name.help(paths), Label(source, systemImage: "desktopcomputer").help(source), Text(item.version ?? String(localized: "Unknown")),
                       Text(date, format: .dateTime.month().day().year()), Text(detail).foregroundStyle(.secondary).help(detail), action)
    }

    @ViewBuilder private func confirmation(_ choice: Confirmation) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            switch choice {
            case .newest(let families):
                let eligible = families.filter(\.eligible)
                Text(eligible.count == 1 ? String(localized: "Use the newest version of 1 font on all your Macs?") :
                    String(localized: "Use the newest version of \(eligible.count.plain) fonts on all your Macs?"))
                    .font(.title2.bold())
                if !eligible.isEmpty {
                    Text("Active fonts stay active and change to the new version. The older files stay in your library, unused.")
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(eligible) { family in
                            preview(family)
                        }
                        ForEach(families.filter { !$0.eligible }) { family in
                            Text(exclusion(family)).foregroundStyle(.secondary)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.frame(height: min(240, CGFloat(families.count) * 55 + 12))
                buttons("Use Newest", enabled: !eligible.isEmpty) {
                    var choices = [String: String]()
                    for family in eligible {
                        for group in family.groups { choices[group.id] = group.newest?.digest }
                    }
                    model.chooseVersions(choices)
                }
            case .trash(let items):
                Text("Move all unused versions to the Trash on all your Macs?").font(.title2.bold())
                Text("This removes these files from the shared library on every Mac.")
                if !model.sync.macs.isEmpty { Text(model.sync.macs.map(\.name).joined(separator: ", ")).foregroundStyle(.secondary) }
                ScrollView {
                    Text(items.map { String($0.path.dropFirst((model.sharedRoot?.count ?? 0) + 1)) }.joined(separator: "\n"))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }.frame(height: min(240, CGFloat(items.count) * 22 + 12))
                buttons("Move All to Trash", destructive: true) { model.trashUnused(items) }
            case .update(let waiting):
                Text("Update “\(waiting.item.faces[0].face.familyName)” now?").font(.title2.bold())
                Text("Text in open documents can move.")
                buttons("Update") { model.updateVersion(waiting) }
            }
        }
        .padding(24)
        .frame(width: 520)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func preview(_ family: FamilyRows) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(family.rows.filter(\.newest)) { row in
                let item = row.items[0]
                let previous = family.groups.filter { row.answers[$0.id] != nil }.flatMap { group in
                    group.items.filter { $0.digest != group.newest?.digest }.compactMap(\.version)
                }
                HStack {
                    Text("\(family.name) · \(row.name)").fontWeight(.semibold)
                    Spacer()
                    let old = Set(previous).sorted().joined(separator: ", ")
                    Text("\(old) → \(item.version ?? "") from \(model.sourceMac(item))").foregroundStyle(.secondary)
                }
            }
        }
        .padding(10)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
    }

    private func exclusion(_ family: FamilyRows) -> String {
        if family.groups.contains(where: { $0.items.count == 2 && $0.items[0].version != nil && $0.items[0].version == $0.items[1].version }) {
            return String(localized: "\(family.name) isn’t included: both files have the same version, so choose one yourself.")
        }
        return String(localized: "\(family.name) isn’t included: the styles, formats or version numbers can’t be compared safely.")
    }

    private func buttons(_ title: LocalizedStringKey, enabled: Bool = true, destructive: Bool = false, action: @escaping () -> Void) -> some View {
        HStack {
            Spacer()
            Button("Cancel") { sheet = nil }.keyboardShortcut(.cancelAction)
            Button(title, role: destructive ? .destructive : nil) {
                sheet = nil
                action()
            }
            .disabled(!enabled)
            .buttonStyle(.borderedProminent)
        }
    }
}
