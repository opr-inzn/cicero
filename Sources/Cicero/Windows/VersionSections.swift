import CiceroCore
import SwiftUI

extension AppModel {
    var versionConflictCount: Int {
        syncOn ? Set(versions.groups.lazy.filter { $0.chosen == nil }.map(\.family)).count : 0
    }

    func showsVersions(matching query: String) -> Bool {
        guard syncOn else { return false }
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
    @State private var checkingTrash = false
    let query: String
    let widths: [ConflictColumn: CGFloat]

    private struct Row: Identifiable {
        let items: [Item]
        let answers: [String: String]
        let newest: Bool
        let waiting: WaitingVersion?
        var id: String { waiting?.id ?? items[0].path }
        var name: String {
            items.count == 1 ? (items[0].path as NSString).lastPathComponent : String(localized: "\(items.count.plain) styles")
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
        case newest([FamilyRows]), trash([FamilyRows], [String: String], TrashDrives), update(WaitingVersion)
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
            var combine = groups.count > 1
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
        }.sorted {
            let comparison = $0.name.localizedStandardCompare($1.name)
            return comparison == .orderedSame ? $0.name < $1.name : comparison == .orderedAscending
        }
    }

    private var updates: [FamilyRows] {
        Dictionary(grouping: model.versionBlocks.values, by: { $0.item.faces[0].face.familyName }).map { name, updates in
            FamilyRows(name: name, groups: [], rows: updates.sorted { $0.item.path < $1.item.path }.map {
                Row(items: [$0.item], answers: [:], newest: false, waiting: $0)
            })
        }.sorted {
            let comparison = $0.name.localizedStandardCompare($1.name)
            return comparison == .orderedSame ? $0.name < $1.name : comparison == .orderedAscending
        }
    }

    private func matches(_ family: FamilyRows) -> Bool {
        query.isEmpty || family.name.localizedCaseInsensitiveContains(query) || family.rows.contains { row in
            row.items.contains { $0.path.localizedCaseInsensitiveContains(query) || model.sourceMac($0).localizedCaseInsensitiveContains(query) }
        }
    }

    var body: some View {
        let choices = families(unused: false).filter(matches)
        let choosing = choices.contains { family in family.groups.contains { model.busyConflicts.contains($0.id) } }
        let waiting = updates.filter(matches)
        let unused = families(unused: true).filter(matches)
        VStack(alignment: .leading, spacing: 0) {
            if !choices.isEmpty {
                heading("Different Versions", "Your Macs brought different versions of these fonts into the shared library. Choose the one all your Macs use. Until then, each Mac keeps its own.") {
                    if query.isEmpty { Button("Use Newest for All") { sheet = .newest(choices) }.disabled(choosing || !choices.contains(where: \.eligible)) }
                }
                table(choices)
            }
            if !waiting.isEmpty {
                heading("Waiting to Update", model.versionBlocks.values.contains(where: \.failed) ? "Close the apps shown to let Cicero update these fonts. If an update failed, try again. Text in open documents can move." : "Another Mac has a new version, but an open app here may be using the font. It updates when you close the app. Text in open documents can move.") { EmptyView() }
                table(waiting)
            }
            if !unused.isEmpty {
                heading("Unused Versions", "You chose another version of these fonts. They stay in the shared library until you move them to the Trash on all your Macs.") {
                    if query.isEmpty { Button("Move All to Trash") { askToTrash(unused) }.disabled(!model.canTrashVersions || model.busyConflicts.contains("trashVersions")).help(model.canTrashVersions ? Text("") : Text("Available once your choice is uploaded.")) }
                }
                table(unused, unused: true)
            }
        }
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
            name.frame(width: widths[.name], alignment: .leading)
            source.frame(width: widths[.folder], alignment: .leading)
            version.frame(width: widths[.version], alignment: .leading)
            modified.frame(width: widths[.modified], alignment: .leading)
            detail.frame(width: widths[.details], alignment: .leading)
            action.frame(maxWidth: .infinity, alignment: .trailing)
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
                .frame(maxWidth: .infinity, alignment: .leading)
                .overlay(alignment: .bottom) { Divider().padding(.horizontal, ConflictColumn.inset) }
                .padding(.top, 8)
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(families) { family in
                    HStack {
                        Text(family.name).fontWeight(.semibold)
                        Spacer()
                        if !unused && !family.groups.isEmpty && family.groups.allSatisfy(\.canKeepBoth) {
                            Button("Keep Both") {
                                model.chooseVersions(Dictionary(uniqueKeysWithValues: family.groups.map { ($0.id, "both") }), expected: family.groups)
                            }.disabled(family.groups.contains { model.busyConflicts.contains($0.id) })
                        }
                    }
                    .padding(.horizontal, ConflictColumn.inset)
                    .padding(.top, 16)
                    .padding(.bottom, 6)
                    ForEach(Array(family.rows.enumerated()), id: \.element.id) { index, row in
                        line(row, unused: unused, groups: family.groups)
                            .frame(minHeight: 36)
                            .background { ListRowBackground(isSelected: false, isStriped: index % 2 == 1, joinsAbove: false, joinsBelow: false) }
                    }
                }
            }
        }
        .padding(.bottom, 20)
    }

    private func line(_ row: Row, unused: Bool, groups: [Group]) -> some View {
        let item = row.items[0]
        let source = model.sourceMac(item)
        let date = row.items.map(\.modified).max() ?? item.modified
        let paths = row.items.map { String($0.path.dropFirst((model.sharedRoot?.count ?? 0) + 1)) }.joined(separator: "\n")
        let detail = row.waiting?.detail ?? (unused ? String(localized: "Not used") : item.active ? String(localized: "Active") : String(localized: "Inactive"))
        let name = HStack {
            Text(row.name).truncationMode(.middle)
            if row.newest { Text("Newest").font(.caption).foregroundStyle(.green).padding(.horizontal, 6).background(.green.opacity(0.12), in: Capsule()) }
        }
        let busy = row.waiting.map { model.busyConflicts.contains($0.id) } ?? !model.busyConflicts.isDisjoint(with: row.answers.keys)
        let action = Button(row.waiting.map { $0.failed ? String(localized: "Retry") : String(localized: "Update") } ?? String(localized: "Use")) {
            if let waiting = row.waiting, waiting.failed { model.updateVersion(waiting) }
            else if let waiting = row.waiting { sheet = .update(waiting) }
            else { model.chooseVersions(row.answers, expected: groups.filter { row.answers[$0.id] != nil }) }
        }
        return columns(name.help(paths), Label(source, systemImage: "desktopcomputer").help(source), Text(item.version ?? String(localized: "Unknown")),
                       Text(date, format: .dateTime.month().day().year()), Text(detail).foregroundStyle(.secondary).help(detail), action.disabled(!item.available || busy))
    }

    @ViewBuilder private func confirmation(_ choice: Confirmation) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            switch choice {
            case .newest(let families):
                let eligible = families.filter(\.eligible)
                let count = eligible.reduce(0) { $0 + $1.groups.count }
                Text(count == 1 ? String(localized: "Use the newest version of 1 font on all your Macs?") :
                    String(localized: "Use the newest version of \(count.plain) fonts on all your Macs?"))
                    .font(.title2.bold())
                if !eligible.isEmpty {
                    Text("Active fonts stay active and change to the new version. The older files stay in your library, unused.")
                }
                VersionList {
                    ForEach(eligible) { family in
                        if family.id != eligible.first?.id { Divider() }
                        preview(family)
                    }
                    ForEach(families.filter { !$0.eligible }) { family in
                        Divider()
                        Text(exclusion(family)).foregroundStyle(.secondary).padding(10)
                    }
                }
                buttons("Use Newest", enabled: !eligible.isEmpty) {
                    var choices = [String: String]()
                    for family in eligible {
                        for group in family.groups { choices[group.id] = group.newest?.digest }
                    }
                    model.chooseVersions(choices, expected: families.flatMap(\.groups), all: true)
                }
            case .trash(let families, let before, let drives):
                let items = families.flatMap(\.rows).flatMap(\.items)
                let single = items.count == 1
                Text(single ? String(localized: "Move 1 unused version to the Trash?") :
                    String(localized: "Move \(items.count.plain) unused versions to the Trash?"))
                    .font(.title2.bold())
                Text(single ? String(localized: "It goes away on \(affectedMacs). The version you use stays.") :
                    String(localized: "They go away on \(affectedMacs). The versions you use stay."))
                VersionList {
                    ForEach(families) { family in
                        if family.id != families.first?.id { Divider() }
                        trashPreview(family)
                    }
                }
                Text(drives.changesTrash ? drives.notes(for: items.count).joined(separator: " ") :
                    single ? String(localized: "You can put it back from the Trash on this Mac.") :
                    String(localized: "You can put them back from the Trash on this Mac."))
                    .foregroundStyle(.secondary)
                buttons("Move to Trash", destructive: true) { model.trashUnused(items, before: before, drives: drives) }
            case .update(let waiting):
                Text("Update “\(waiting.item.faces[0].face.fullName)” now?").font(.title2.bold())
                Text("Text in open documents can move.")
                buttons("Update") { model.updateVersion(waiting) }
            }
        }
        .padding(24)
        .frame(width: 520)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func askToTrash(_ unused: [FamilyRows]) {
        let choices = model.decisions.choices
        guard !checkingTrash else { return }
        checkingTrash = true
        Task {
            let drives = await model.trashDrives(of: unused.flatMap(\.rows).flatMap(\.items).map(\.path))
            checkingTrash = false
            if sheet == nil { sheet = .trash(unused, choices, drives) }
        }
    }

    private var affectedMacs: String {
        let others = model.sync.macs
        guard !others.isEmpty else { return String(localized: "this Mac") }
        if others.count <= 3 { return ([String(localized: "\(AppModel.computer) (this Mac)")] + others.map(\.name)).listed() }
        return String(localized: "\(AppModel.computer) (this Mac) and \(others.count.plain) other Macs")
    }

    private func comparison(_ unused: [Item], keeping chosen: Item) -> String {
        let versions = unused + [chosen]
        func label(_ item: Item) -> String {
            var text = item.version ?? String(localized: "Unknown")
            let same = versions.filter { $0.path != item.path && $0.version == item.version }
            if !same.isEmpty {
                let kind = item.faces[0].face.kind
                text += " " + kind
                if same.contains(where: { $0.faces[0].face.kind == kind }) {
                    text += " " + item.modified.formatted(.dateTime.month().day().year())
                }
            }
            return text
        }
        let old = unused.map(label).sorted().joined(separator: ", ")
        return String(localized: "\(old) · you use \(label(chosen))")
    }

    private func trashPreview(_ family: FamilyRows) -> some View {
        let paths = Set(family.rows.flatMap(\.items).map(\.path))
        let rows = family.groups.compactMap { group -> (name: String, detail: String)? in
            let unused = group.items.filter { paths.contains($0.path) }
            guard let first = unused.first, let chosen = group.chosen else { return nil }
            return (first.faces[0].face.fullName, comparison(unused, keeping: chosen))
        }
        func line(_ name: String, _ detail: String) -> some View {
            HStack(spacing: 12) {
                Text(name)
                Spacer(minLength: 0)
                Text(detail).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(minHeight: 34)
        }
        return VStack(spacing: 0) {
            if rows.count > 1, rows.count == family.groups.count, let first = rows.first, rows.allSatisfy({ $0.detail == first.detail }) {
                line(String(localized: "\(family.name) · \(rows.count.plain) styles"), first.detail)
            } else {
                ForEach(rows.indices, id: \.self) { index in
                    if index > 0 { Divider() }
                    line(rows[index].name, rows[index].detail)
                }
            }
        }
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
                    let change = "\(old) → \(item.version ?? "")"
                    if model.decisions.origins[item.digest] != nil && model.sourceMac(item) != String(localized: "Unknown") {
                        Text("\(change) from \(model.sourceMac(item))").foregroundStyle(.secondary)
                    } else { Text(change).foregroundStyle(.secondary) }
                }
            }
        }
        .padding(10)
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
            let button = Button(title, role: destructive ? .destructive : nil) {
                sheet = nil
                action()
            }
            .disabled(!enabled)
            if destructive {
                button.buttonStyle(SyncDestructiveButtonStyle()).keyboardShortcut(nil)
            } else {
                button.buttonStyle(.borderedProminent)
            }
        }
    }
}

struct VersionList<Content: View>: View {
    @ViewBuilder let content: () -> Content
    @State private var height: CGFloat = 204

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 0, content: content)
                .onGeometryChange(for: CGFloat.self) { min(204, ceil($0.size.height)) } action: { height = $0 }
        }
        .frame(height: height)
        .scrollBounceBehavior(.basedOnSize)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(.quaternary) }
    }
}
