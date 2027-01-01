import AppKit
import CiceroCore
import SwiftUI

struct SearchSuggestions: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let query = SearchQuery(model.searchText)
        let places = model.placeSuggestions(for: query)
        let families = model.searchSuggestions(for: query)
        // Always the same ranges: when a list here gets shorter, SwiftUI can still ask for its old rows, and an array then crashes (index out of range).
        ForEach(0..<AppModel.placeSuggestionLimit, id: \.self) { list in
            if places.indices.contains(list) {
                Section {
                    ForEach(0..<AppModel.placeSuggestionLimit, id: \.self) { index in
                        if places[list].rows.indices.contains(index) { row(places[list].rows[index]) }
                    }
                } header: {
                    SuggestionsHeader(title: places[list].section)
                }
            }
        }
        if !families.isEmpty {
            Section {
                ForEach(0..<AppModel.familySuggestionLimit, id: \.self) { index in
                    if families.indices.contains(index) { row(families[index]) }
                }
            } header: {
                SuggestionsHeader(title: String(localized: "Families"))
            }
        }
    }

    private func row(_ match: AppModel.PlaceSuggestion) -> some View {
        let suggestion = SearchItem.place(match.row.item, isExcluded: match.isExcluded, title: match.row.title)
        return Label {
            Text(suggestion.title)
        } icon: {
            SidebarIcon(row: match.row).font(.system(size: 13))
                .frame(width: 28)
                .padding(.trailing, 2)
        }
        .searchCompletion(suggestion)
    }

    private func row(_ family: Family) -> some View {
        Label {
            Text(family.name)
        } icon: {
            FontText(text: "Aa", face: family.regular.face, size: 14, weight: family.regular.face.styleWeight)
                .frame(width: 28)
                .padding(.trailing, 2)
        }
        .searchCompletion(SearchItem.family(id: family.id, name: family.name))
    }
}

enum SearchItem: Hashable, Identifiable {
    case place(SidebarItem, isExcluded: Bool, title: String)
    case family(id: String, name: String)

    var id: Self { self }

    var title: String {
        switch self {
        case .place(_, let isExcluded, let title): isExcluded ? String(localized: "Not \(title)") : title
        case .family(_, let name): name
        }
    }
}

private struct SuggestionsHeader: View {
    let title: String

    var body: some View {
        Text(title)
            .padding(.top, 7)
            .padding(.bottom, -3)
    }
}
