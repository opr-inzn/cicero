import CiceroCore
import SwiftUI

struct AxisControls: View {
    @Environment(AppModel.self) private var model
    @Environment(PreviewSettings.self) private var preview
    @AppStorage("axes.showsHidden") private var showsHidden = false
    let family: Family

    var body: some View {
        let (style, weight) = model.previewStyle(of: family)
        ReadingFonts(paths: [style.face.path]) {
            let axes = FontLoader.shared.axes(of: style.face)
            if axes.isEmpty {
                EmptyState("No Axes", systemImage: "slider.horizontal.3",
                           description: Text("\(style.face.styleName) isn’t a variable style."))
            } else {
                form(axes, style: style, weight: weight)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func form(_ axes: [AxisRange], style: LibraryFace, weight: Double) -> some View {
        let moved = model.variations(for: family, face: style.id)
        let drawn = FontLoader.variation(of: FontLoader.shared.font(style.face, size: preview.size, weight: weight, variations: moved))
        let shown = axes.filter { !$0.isHidden }
        let hidden = axes.filter(\.isHidden)
        return Form {
            if !shown.isEmpty {
                Section {
                    ForEach(shown) { row($0, axes: axes, style: style, weight: weight, moved: moved, drawn: drawn) }
                } header: {
                    HStack {
                        Text("Axes")
                        Spacer()
                        resetAllButton(disabled: moved.isEmpty)
                    }
                }
            }
            if !hidden.isEmpty {
                let isOpen = showsHidden || shown.isEmpty
                Section {
                    if isOpen {
                        ForEach(hidden) { row($0, axes: axes, style: style, weight: weight, moved: moved, drawn: drawn) }
                    }
                } header: {
                    HStack {
                        hiddenHeader(count: hidden.count, moved: hidden.count { moved[$0.tag] != nil }, isOpen: isOpen)
                            .disabled(shown.isEmpty)
                        if shown.isEmpty {
                            resetAllButton(disabled: moved.isEmpty)
                        }
                    }
                } footer: {
                    if isOpen {
                        Text("These axes are marked hidden by the font, but they still affect its glyphs.")
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
    }

    private func resetAllButton(disabled: Bool) -> some View {
        Button("Reset All") { model.familyAxes[family.id] = nil }
            .buttonStyle(.borderless)
            .disabled(disabled)
            .help("Reset all axes to the style’s default values")
    }

    private func hiddenHeader(count: Int, moved: Int, isOpen: Bool) -> some View {
        Button {
            showsHidden.toggle()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(isOpen ? 90 : 0))
                Text("Hidden Axes")
                Text(moved > 0 ? "\(count.plain) · \(moved.plain) adjusted" : count.plain).foregroundStyle(.secondary)
                Spacer()
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityValue(isOpen ? "Expanded" : "Collapsed")
        .help(isOpen ? "Collapse hidden axes" : "Show hidden axes")
    }

    private func row(_ axis: AxisRange, axes: [AxisRange], style: LibraryFace, weight: Double, moved: [String: Double],
                     drawn: [String: Double]) -> some View {
        let low = min(axis.minimum, axis.maximum)
        let high = max(axis.minimum, axis.maximum)
        let range = low...high
        let family = family
        let value = Binding {
            model.variations(for: family, face: style.id)[axis.tag] ?? drawn[axis.tag] ?? axis.defaultValue
        } set: {
            set(axis.tag, to: $0, axes: axes, on: style, weight: weight, moved: model.variations(for: family, face: style.id))
        }
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(axis.name).lineLimit(1)
                Text(axis.tag).foregroundStyle(.secondary)
                Spacer(minLength: 4)
                ValueField(axis.name, value: value, range: range, step: axis.step, scope: family.id)
            }
            ValueSlider(value: value, range: range, step: axis.step)
                .accessibilityLabel(axis.name)
        }
        .help("\(axis.name) (\(axis.tag)), from \(Self.number(low)) to \(Self.number(high)), \(Self.number(axis.defaultValue)) by default")
    }

    private static func number(_ value: Double) -> String {
        value.formatted(.number.grouping(.never))
    }

    private func set(_ tag: String, to value: Double, axes: [AxisRange], on style: LibraryFace, weight: Double, moved: [String: Double]) {
        var values = moved
        values[tag] = value
        let own = place(of: style, weight: weight)
        let position = axes.reduce(into: [String: Double]()) { $0[$1.tag] = values[$1.tag] ?? own[$1.tag] ?? $1.defaultValue }
        if Self.isSame(position, own, on: axes) {
            model.familyAxes[family.id] = nil
            return
        }
        let whole = model.library.family(family.id) ?? family
        let shown = StyleTesterStore.shared.shown(in: family, whole: whole)
        let taken = shown.isEmpty ? [] : Set(shown.dropFirst().compactMap { family.face(matching: $0.style)?.id })
            .union(Set(family.faces.filter { whole.face(matching: $0.id) == nil }.map(\.id)))
        if model.openFamilyID == family.id, let other = otherStyle(at: position, axes: axes, besides: style, taken: taken) {
            model.pageStyleID = other.id
            model.familyAxes[family.id] = nil
            return
        }
        model.familyAxes[family.id] = AdjustedAxes(face: (whole.face(matching: style.id) ?? style).id, values: values)
    }

    private func place(of style: LibraryFace, weight: Double) -> [String: Double] {
        FontLoader.variation(of: FontLoader.shared.font(style.face, size: preview.size, weight: weight))
    }

    private func otherStyle(at position: [String: Double], axes: [AxisRange], besides style: LibraryFace, taken: Set<FaceID>) -> LibraryFace? {
        let known = axes.filter { axis in style.face.axes.contains { $0.tag == axis.tag } }
        return family.faces.first { other in
            guard other.id != style.id, !taken.contains(other.id), other.id.path == style.id.path,
                  Self.isSame(position, other.face.axes.reduce(into: [:]) { $0[$1.tag] = $1.value }, on: known)
            else { return false }
            return Self.isSame(position, place(of: other, weight: other.face.styleWeight), on: axes)
        }
    }

    private static func isSame(_ a: [String: Double], _ b: [String: Double], on axes: [AxisRange]) -> Bool {
        axes.allSatisfy { axis in
            abs((a[axis.tag] ?? axis.defaultValue) - (b[axis.tag] ?? axis.defaultValue)) < axis.step / 2
        }
    }
}

extension AxisRange {
    var step: Double {
        let span = abs(maximum - minimum)
        return span > 20 ? 1 : span > 2 ? 0.1 : 0.01
    }
}
