import CiceroCore
import SwiftUI

extension AppModel {
    var shownSort: FontListColumn? { hasOwnOrder && keepsOwnOrder ? nil : sortColumn }

    func sort(by column: FontListColumn) {
        sortColumn = column
        sortsAscending = ![.added, .year, .rating, .styles].contains(column)
        keepsOwnOrder = false
    }

    func stopSorting(by column: FontListColumn) {
        guard sortColumn == column else { return }
        let keepsOwnOrder = shownSort == nil
        sort(by: .name)
        self.keepsOwnOrder = keepsOwnOrder
    }

    func stopSortingByGoneSet() {
        guard case .characterSet(let id) = sortColumn, id.hasPrefix("custom."), !data.customCharacterSets.contains(where: { $0.setID == id }) else { return }
        stopSorting(by: sortColumn)
    }

    func sortOrder(_ column: FontListColumn) -> [KeyPathComparator<FontRow>] {
        if column == .name, sortsAscending, listsInLibraryOrder { return [] }
        var comparator = column.comparator ?? KeyPathComparator(\FontRow.libraryPosition)
        comparator.order = sortsAscending ? .forward : .reverse
        return [comparator]
    }

    var sortedFamilies: [Family] {
        guard let column = shownSort, column != .name || !sortsAscending || !listsInLibraryOrder else { return visibleFamilies }
        let coverage = column.isCoverage ? [column] : []
        return fontRows(sortedBy: sortOrder(column), coverageColumns: coverage).families
    }
}

extension FontListColumn {
    static let sortable: [FontListColumn] = [.name, .added, .foundry, .year, .rating, .status, .styles, .format]
}

struct FamilyGroup: Identifiable {
    let title: String?
    let families: ArraySlice<Family>
    var temporary: Temporary?

    enum Temporary: String { case on, earlier }

    var id: String { temporary?.rawValue ?? title ?? "" }

    func itemID(of family: Family) -> String { temporary == .earlier ? AppModel.earlierID(family.id) : family.id }

    static func groups(_ families: ArraySlice<Family>, sort: FontListColumn?) -> [FamilyGroup] {
        guard !families.isEmpty else { return [FamilyGroup(title: nil, families: families)] }
        switch sort {
        case .added: return grouped(families, by: dateTitle())
        case .year: return grouped(families, by: yearTitle())
        default: return [FamilyGroup(title: nil, families: families)]
        }
    }

    static func recent(_ families: [Family], titles: [String: String]) -> [FamilyGroup] {
        families.isEmpty ? [] : grouped(families[...]) { titles[$0.id] ?? "" }
    }

    static func recentTitle(today: Date) -> (Date) -> String {
        let calendar = Calendar(identifier: .gregorian)
        let week = calendar.date(byAdding: .day, value: -6, to: today) ?? today
        let month = calendar.date(byAdding: .day, value: -29, to: today) ?? today
        let currentYear = calendar.component(.year, from: today)
        let todayTitle = String(localized: "Today"), weekTitle = String(localized: "Last 7 Days"), monthTitle = String(localized: "Last 30 Days")
        let thisYearTitle = String(localized: "Earlier in \(String(currentYear))")
        return { date in
            if date >= today { return todayTitle }
            if date >= week { return weekTitle }
            if date >= month { return monthTitle }
            let year = calendar.component(.year, from: date)
            return year == currentYear ? thisYearTitle : String(year)
        }
    }

    private static func yearTitle() -> (Family) -> String {
        var titles: [Int?: String] = [:]
        return { family in
            let start = family.year.map { $0 >= 2010 ? $0 : $0 / 10 * 10 }
            if let known = titles[start] { return known }
            let title = start.map { $0 >= 2010 ? String($0) : String(localized: "\($0.plain)s") } ?? String(localized: "Unknown Year")
            titles[start] = title
            return title
        }
    }

    private struct MonthKey: Hashable {
        var year: Int
        var month: Int
        var currentYear: Int
        var locale: String
    }

    private static var monthTitles: [MonthKey: String] = [:]

    private static func dateTitle() -> (Family) -> String {
        let calendar = Calendar.current, now = Date.now
        let today = calendar.startOfDay(for: now)
        let yesterday = calendar.date(byAdding: .day, value: -1, to: today) ?? today
        let week = calendar.date(byAdding: .day, value: -6, to: today) ?? today
        let currentYear = calendar.component(.year, from: now)
        let locale = Locale.current.identifier
        return { family in
            guard let date = family.dateAdded else { return String(localized: "Unknown Date") }
            if date >= today { return String(localized: "Today") }
            if date >= yesterday { return String(localized: "Yesterday") }
            if date >= week { return String(localized: "Previous 7 Days") }
            let components = calendar.dateComponents([.year, .month], from: date)
            let year = components.year ?? 0, month = components.month ?? 0
            let key = MonthKey(year: year, month: month, currentYear: currentYear, locale: locale)
            if let cached = monthTitles[key] { return cached }
            let title = year == currentYear
                ? date.formatted(.dateTime.month(.wide))
                : date.formatted(.dateTime.month(.wide).year())
            if monthTitles.count > 256 { monthTitles.removeAll(keepingCapacity: true) }
            monthTitles[key] = title
            return title
        }
    }

    private static func grouped(_ families: ArraySlice<Family>, by title: (Family) -> String) -> [FamilyGroup] {
        var groups: [FamilyGroup] = []
        var start = families.startIndex
        var current = title(families[start])
        for index in families.indices.dropFirst() {
            let next = title(families[index])
            if next != current {
                groups.append(FamilyGroup(title: current, families: families[start..<index]))
                start = index
                current = next
            }
        }
        groups.append(FamilyGroup(title: current, families: families[start...]))
        return groups
    }

    static func starts(_ groups: [FamilyGroup]) -> [Int] {
        guard let first = groups.first?.families.startIndex, groups.count > 1 else { return [] }
        return groups.map { $0.families.startIndex - first }
    }
}

struct FamilyGroupHeader: View {
    let group: FamilyGroup
    var isFirst = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider()
            FamilyGroupTitle(group: group)
                .padding(.leading, 2)
        }
        .padding(.top, isFirst ? 8 : 28)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct FamilyGroupTitle: View {
    let group: FamilyGroup
    @Environment(AppModel.self) private var model

    var body: some View {
        let count = group.families.count
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(group.title ?? "")
                    .font(.headline)
                    .modifier(WindowTitleTint())
                Text(count == 1 ? "1 Family" : "\(count.plain) Families")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                if group.temporary == .earlier, model.appliedSearch.isEmpty, model.searchRules.isEmpty {
                    let last = model.lastSessionFamilies.count
                    if last > 0 {
                        Spacer(minLength: 12)
                        Button("Activate Last Session (\(last.plain))") { model.activateLastSession() }
                            .controlSize(.small)
                            .fixedSize()
                            .help("Turn on the fonts that were on when Cicero last quit")
                    }
                }
            }
    }
}

struct SortMenuItems: View {
    let model: AppModel

    var body: some View {
        Picker("Sort By", selection: Binding(get: { model.shownSort }, set: { if let column = $0 { model.sort(by: column) } })) {
            ForEach(FontListColumn.sortable) { column in
                Text(column.title(model)).tag(Optional(column))
            }
        }
        .pickerStyle(.inline)
        .labelsHidden()
        Divider()
        let isDate = model.sortColumn == .added
        Picker("Order", selection: Binding(get: { model.sortsAscending }, set: { model.sortsAscending = $0 })) {
            Text(isDate ? "Oldest First" : "Ascending").tag(true)
            Text(isDate ? "Newest First" : "Descending").tag(false)
        }
        .pickerStyle(.inline)
        .labelsHidden()
        .disabled(model.shownSort == nil)
    }
}

struct SortButton: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Menu {
            Section("Sort By") { SortMenuItems(model: model) }
        } label: {
            Label("Sort", systemImage: "arrow.up.arrow.down")
        }
        .menuStyle(.button)
        .toolbarButtonStyle()
        .menuIndicator(.hidden)
        .help("Sort fonts")
    }
}
