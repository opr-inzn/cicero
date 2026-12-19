import AppKit
import SwiftUI

nonisolated struct GlyphHeading: Hashable, Sendable {
    let index: Int
    let category: String
    let name: String?
    let detail: String
    let startsCategory: Bool
    let lifts: Bool
    let previousIsBar: Bool?

    init(index: Int, category: String, name: String, detail: String, after previous: String?, previousIsBar: Bool?, labelFollows: Bool = false) {
        self.index = index
        self.category = category
        self.name = name == category ? nil : name
        self.detail = detail
        startsCategory = previous != category
        lifts = labelFollows
        self.previousIsBar = previousIsBar
    }
}

extension EnvironmentValues {
    @Entry var pinsHeadings = true
}

@Observable
final class GlyphsTitle {
    var y: CGFloat?
}

extension EnvironmentValues {
    @Entry var glyphsTitle: GlyphsTitle?
}

private struct WhenPinned: ViewModifier {
    @Environment(\.pinsHeadings) private var pins
    let always: Bool
    var below: CGFloat = 0

    func body(content: Content) -> some View {
        content.visualEffect { [pins, always, below] content, proxy in
            content.opacity(always || pins && proxy.frame(in: .scrollView).minY <= below + 1.5 ? 1 : 0)
        }
    }
}

struct GlyphHeader: View {
    static let line = NSLayoutManager().defaultLineHeight(for: .preferredFont(forTextStyle: .headline)).rounded(.up)
    static let barHeight = line + 4
    static let headingHeight = line + 8
    static let labelLift = headingHeight - line

    static func height(isBar: Bool) -> CGFloat {
        isBar ? barHeight + labelLift : barHeight + headingHeight
    }

    @Environment(\.pinsHeadings) private var pins
    let heading: GlyphHeading

    var body: some View {
        let height = Self.height(isBar: heading.name == nil)
        let above = heading.previousIsBar.map(Self.height) ?? 0
        let lift = heading.lifts ? Self.labelLift : 0
        let barHeight = Self.barHeight
        VStack(alignment: .leading, spacing: 0) {
            CategoryBar(heading: heading)
                .modifier(WhenPinned(always: heading.startsCategory || heading.name == nil))
            if let name = heading.name {
                HStack(spacing: 4) {
                    Text(name).font(.headline).foregroundStyle(.secondary)
                    Text(heading.detail).font(.callout).foregroundStyle(.secondary)
                    Spacer()
                }
                .padding(.horizontal, GlyphsSection.inset)
                .frame(height: Self.headingHeight, alignment: .top)
            }
        }
        .padding(.bottom, heading.name == nil ? Self.labelLift : 0)
        .visualEffect { [pins, lift, barHeight] content, proxy in
            content.offset(y: pins ? lift * min(1, max(0, proxy.frame(in: .scrollView).minY) / barHeight) : lift)
        }
        .background {
            Color.canvas.visualEffect { [pins, lift, height] content, proxy in
                content.scaleEffect(x: 1, y: pins && proxy.frame(in: .scrollView).minY <= 1.5 ? 1 : (height - lift) / height, anchor: .bottom)
            }
        }
        .mask(alignment: .top) {
            Color.black.frame(height: height + lift).visualEffect { [pins, above] content, proxy in
                let y = proxy.frame(in: .scrollView).minY
                return content.offset(y: pins && y > 0.5 ? max(0, above - y) : 0)
            }
        }
        .background(alignment: .top) {
            Color.canvas.frame(height: 200).alignmentGuide(.top) { $0[.bottom] }
                .modifier(WhenPinned(always: false, below: -200))
                // Invisible until pinned, but still in front of the 200 pt of glyph rows above the heading, where it took their clicks.
                .allowsHitTesting(false)
        }
        .overlay(alignment: .bottom) { Divider().modifier(WhenPinned(always: false, below: height - 1)) }
        .visualEffect { [pins, height] content, proxy in
            let y = proxy.frame(in: .scrollView).minY
            let pushed = pins && y < 0.5 && y > -height + 0.5
            return content.offset(y: pushed ? -y : 0).opacity(pins && y <= -height + 0.5 ? 0 : 1)
        }
        .zIndex(Double(1 + heading.index))
    }
}

private struct CategoryBar: View {
    let heading: GlyphHeading

    var body: some View {
        HStack(spacing: 4) {
            Text(heading.category).font(.headline).modifier(WindowTitleTint())
            if heading.name == nil {
                Text(heading.detail).font(.callout).modifier(WindowSubtitleTint())
            }
            Spacer()
        }
        .padding(.horizontal, GlyphsSection.inset)
        .frame(height: GlyphHeader.barHeight, alignment: .bottom)
    }
}
