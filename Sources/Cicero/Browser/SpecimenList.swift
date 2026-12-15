import CiceroCore
import SwiftUI

struct SpecimenList: View {
    @Environment(AppModel.self) private var model
    @Environment(\.infoPanelShown) private var infoShown
    @Environment(\.displayScale) private var scale
    @Environment(\.ignoresStartFocus) private var ignoresStartFocus
    let families: [Family]
    @State private var anchor = SelectionAnchor()
    @State private var readAhead = ReadAhead()
    @FocusState private var focused: Bool
    @Binding var visibleHeight: CGFloat

    var body: some View {
        let pinned = model.similarFamilyID.flatMap { id in families.first?.id == id ? families.first : nil }
        let groups = FamilyGroup.groups(pinned == nil ? families[...] : families.dropFirst(), sort: model.shownSort)
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: FontGrid.spacing) {
                    ForEach(groups) { group in
                        Section {
                            ForEach(group.families) { family in
                                Specimen(family: family, model: model)
                                    .modifier(FamilyItem(family: family, order: FamilyOrder(families), model: model, anchor: $anchor) { focused = true })
                                    .onAppear { prefetchStyles(near: family) }
                            }
                        } header: {
                            if group.title != nil { FamilyGroupHeader(group: group, isFirst: group.id == groups.first?.id) }
                        }
                    }
                }
                .scrollTargetLayout()
                .cardsPadding(infoShown: infoShown, scale: scale, top: pinned == nil)
                .scrollTopAnchor()
                .modifier(DeselectsOnEmptyClick(model: model, height: visibleHeight) { focused = true })
            }
            .modifier(PinnedBar(isShown: pinned != nil, infoShown: infoShown, scale: scale) {
                if let pinned {
                    Specimen(family: pinned, model: model)
                        .modifier(FamilyItem(family: pinned, order: FamilyOrder(families), model: model, anchor: $anchor) { focused = true })
                }
            })
            .visibleHeight($visibleHeight)
            .modifier(KeepsTopOnResize(proxy: proxy, order: FamilyOrder(families)))
            .background(Color.canvas)
            .focusable(!ignoresStartFocus || focused)
            .focused($focused)
            .focusEffectDisabled()
            .modifier(TakesStartFocus(focused: $focused))
            .modifier(FamilyKeys(order: FamilyOrder(families), anchor: $anchor, proxy: proxy, layout: .specimens, pinned: pinned?.id))
        }
    }

    private func prefetchStyles(near family: Family) {
        readAhead.around(family, in: families, before: 4, after: 12) { near in
            near.flatMap { $0.faces.prefix(Specimen.styleLimit).map(\.face) }
        }
    }
}

private struct Specimen: View {
    @Environment(PreviewSettings.self) private var preview
    let family: Family
    let model: AppModel

    static let styleLimit = 14

    var body: some View {
        let isSelected = model.selectedIDs.contains(family.id)
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(family.name).font(.headline).lineLimit(1).truncationMode(.middle)
                    TagDots(dots: model.tagDots(of: family)).centredOnName()
                    StatusTag(family: family).centredOnName()
                    VariableTag(family: family).centredOnName()
                    NoteMark(note: model.note(of: family)).centredOnName()
                    RatingStars(rating: model.rating(of: family))
                }
                Spacer(minLength: 8)
                ActivationSwitch(family: family, model: model)
            }
            let (style, weight) = model.previewStyle(of: family)
            FontText(
                text: model.scriptSamples.text(preview.text(for: family, face: style.face), for: style.face, long: true), face: style.face,
                size: preview.size, weight: weight, variations: model.variations(for: family, face: style.id), features: model.searchFeatures,
                resolvesFigures: true, onCaps: true, showsPlaceholder: true
            )
            .foregroundStyle(Color.ink)
            .frame(maxWidth: .infinity, alignment: .leading)
            FlowLayout(spacing: 14, lineSpacing: 4) {
                ForEach(family.faces.prefix(Self.styleLimit)) { face in
                    FontText(text: face.face.styleName, face: face.face, size: 13, weight: face.face.styleWeight, onCaps: true)
                        .foregroundStyle(.secondary)
                }
                if family.faces.count > Self.styleLimit {
                    Text("+\((family.faces.count - Self.styleLimit).plain) more").font(.caption).foregroundStyle(.tertiary)
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(FamilyCard(isSelected: isSelected))
    }
}

private extension View {
    func centredOnName() -> some View {
        let middle = Self.nameMiddle
        return alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + middle }
    }

    static var nameMiddle: CGFloat {
        let font = NSFont.preferredFont(forTextStyle: .headline)
        return (font.ascender + font.descender) / 2
    }
}
