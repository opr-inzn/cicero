import AppKit
import CiceroCore
import SwiftUI

struct SearchSuggestions: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let tokens = model.tokenSuggestions(for: model.searchText)
        if !tokens.isEmpty {
            Section {
                ForEach(tokens) { token in
                    Label {
                        Text(token.title)
                    } icon: {
                        TokenSample(token: token)
                            .frame(width: 28)
                            .padding(.trailing, 2)
                    }
                    .searchCompletion(SearchItem.filter(token, title: token.title))
                }
            } header: {
                SuggestionsHeader(title: "Filters")
            }
        }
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
                SuggestionsHeader(title: "Families")
            }
        }
    }
}

enum SearchItem: Hashable, Identifiable {
    case filter(SearchToken, title: String)
    case place(SidebarItem, isExcluded: Bool, title: String)
    case family(id: String, name: String)

    var id: Self { self }

    var filter: SearchToken? {
        if case .filter(let token, _) = self { token } else { nil }
    }

    var title: String {
        switch self {
        case .filter(_, let title): title
        case .place(_, let isExcluded, let title): isExcluded ? "Not \(title)" : title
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

private struct TokenSample: View {
    let token: SearchToken

    var body: some View {
        switch token {
        case .italic: Text("Aa").font(.system(size: 14)).italic()
        case .weight(let weight): Text("Aa").font(.system(size: 14, weight: Self.weight(weight)))
        case .condensed: Text("Aa").font(.system(size: 14)).fontWidth(.condensed)
        case .extended: Text("Aa").font(.system(size: 14)).fontWidth(.expanded)
        case .tabularFigures: Text("123").font(.system(size: 14)).monospacedDigit()
        case .oldStyleFigures: Text("123").font(Self.oldStyle)
        case .variable: Image(systemName: "slider.horizontal.3").font(.system(size: 14))
        }
    }

    private static func weight(_ weight: Int) -> Font.Weight {
        [.ultraLight, .thin, .light, .regular, .medium, .semibold, .bold, .heavy, .black][min(max(weight / 100, 1), 9) - 1]
    }

    private static let oldStyle: Font = {
        let system = NSFont.systemFont(ofSize: 14)
        let serif = system.fontDescriptor.withDesign(.serif) ?? system.fontDescriptor
        let descriptor = serif.addingAttributes([.featureSettings: [[
            NSFontDescriptor.FeatureKey.typeIdentifier: kNumberCaseType, .selectorIdentifier: kLowerCaseNumbersSelector,
        ]]])
        return Font(NSFont(descriptor: descriptor, size: 14) ?? system)
    }()
}
