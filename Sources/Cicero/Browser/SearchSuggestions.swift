import AppKit
import CiceroCore
import SwiftUI

struct SearchSuggestions: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let query = SearchQuery(model.searchText)
        ForEach(model.placeSuggestions(for: query), id: \.section) { section in
            Section {
                ForEach(section.rows, id: \.id) { match in
                    let suggestion = SearchItem.place(match.row.item, isExcluded: match.isExcluded, title: match.row.title)
                    Label {
                        Text(suggestion.title)
                    } icon: {
                        PlaceIcon(row: match.row)
                            .frame(width: 28)
                            .padding(.trailing, 2)
                    }
                    .searchCompletion(suggestion)
                }
            } header: {
                SuggestionsHeader(title: section.section)
            }
        }
        let families = model.searchSuggestions(for: query)
        if !families.isEmpty {
            Section {
                ForEach(families) { family in
                    Label {
                        Text(family.name)
                    } icon: {
                        FontText(text: "Aa", face: family.regular.face, size: 14, weight: family.regular.face.styleWeight)
                            .frame(width: 28)
                            .padding(.trailing, 2)
                    }
                    .searchCompletion(SearchItem.family(id: family.id, name: family.name))
                }
            } header: {
                SuggestionsHeader(title: String(localized: "Families"))
            }
        }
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

private struct PlaceIcon: View {
    let row: SidebarRow

    var body: some View {
        if let color = row.color {
            Image(nsImage: color.menuImage)
        } else {
            Image(systemName: row.icon).font(.system(size: 13))
        }
    }
}
