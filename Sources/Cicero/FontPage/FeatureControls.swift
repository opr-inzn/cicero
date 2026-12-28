import AppKit
import CiceroCore
import SwiftUI

struct FeatureChoices {
    let model: AppModel
    let family: Family
    let face: FontFace

    var settings: [FeatureSetting] { model.familyFeatures[family.id] ?? [] }

    private var search: [FeatureSetting] { model.searchFeatures(for: face) }

    func shown(_ control: FontFeatureGroup.Control) -> String? { control.shown(in: model.features(for: family, face: face)) }

    func figureFeatures(for choice: FontFeatureGroup.Choice, in control: FontFeatureGroup.Control, other: FontFeatureGroup.Control) -> [FeatureSetting] {
        let search = self.search
        let current = effective(with: settings, over: search)
        let features = control.shown(in: current) == choice.id || control.isDisabled(choice, in: current)
            ? current
            : effective(with: selecting(choice, in: control, over: search), over: search)
        return [control.chosen(in: features).setting, other.chosen(in: features).setting]
            .compactMap { $0 }
            .sorted { $0.key < $1.key }
    }

    func isDisabled(_ choice: FontFeatureGroup.Choice, in control: FontFeatureGroup.Control) -> Bool {
        control.isDisabled(choice, in: model.features(for: family, face: face))
    }

    func select(_ choice: FontFeatureGroup.Choice, in control: FontFeatureGroup.Control) {
        change(to: selecting(choice, in: control, over: search))
    }

    func toDefault(_ control: FontFeatureGroup.Control) {
        change(to: defaulting(control, over: search))
    }

    private func selecting(_ choice: FontFeatureGroup.Choice, in control: FontFeatureGroup.Control, over search: [FeatureSetting]) -> [FeatureSetting] {
        if control.defaultChoice == nil, choice.id == control.choices[0].id {
            return defaulting(control, over: search)
        }
        if control.choices[0].setting == nil, choice.id == control.defaultChoice {
            return unsetting(choice, in: control, over: search)
        }
        return choosing(choice, in: control, over: search)
    }

    private func unsetting(_ choice: FontFeatureGroup.Choice, in control: FontFeatureGroup.Control, over search: [FeatureSetting]) -> [FeatureSetting] {
        if let paired = control.choosing(choice, in: settings, over: search) { return paired }
        if isSearched(control, in: search), choice.setting != nil { return choosing(choice, in: control, over: search) }
        return choosingOverSearch(control.choices[0], in: control, over: search)
    }

    private func defaulting(_ control: FontFeatureGroup.Control, over search: [FeatureSetting]) -> [FeatureSetting] {
        if let paired = control.choosing(control.choices[0], in: settings, over: search) { return paired }
        return choosingOverSearch(control.choices[0], in: control, over: search)
    }

    private func isSearched(_ control: FontFeatureGroup.Control, in search: [FeatureSetting]) -> Bool {
        search.contains { control.settings.contains($0) && !control.isAlwaysNeutral($0) }
    }

    private func choosingOverSearch(_ choice: FontFeatureGroup.Choice, in control: FontFeatureGroup.Control, over search: [FeatureSetting]) -> [FeatureSetting] {
        let list = control.choosing(choice, in: settings)
        guard choice.setting == nil, isSearched(control, in: search), let resting = control.defaultSetting else { return list }
        return list + [resting]
    }

    private func choosing(_ choice: FontFeatureGroup.Choice, in control: FontFeatureGroup.Control, over search: [FeatureSetting]) -> [FeatureSetting] {
        control.choosing(choice, in: settings, over: search) ?? control.choosing(choice, in: settings)
    }

    private func effective(with saved: [FeatureSetting], over search: [FeatureSetting]) -> [FeatureSetting] {
        saved + search.filter { feature in !saved.contains { $0.feature == feature.feature } }
    }

    func hasEffect(in groups: [FontFeatureGroup]) -> Bool {
        let controls = groups.flatMap(\.controls)
        let search = self.search
        let searched = Set(search.map(\.feature))
        return settings.contains { setting in
            if let control = controls.first(where: { $0.settings.contains(setting) }) {
                return !control.isAlwaysNeutral(setting) || isSearched(control, in: search)
            }
            return !controls.contains { $0.resting == setting } || searched.contains(setting.feature)
        }
    }

    func isOn(_ control: FontFeatureGroup.Control) -> Bool {
        shown(control) == control.choices[1].id
    }

    func set(_ control: FontFeatureGroup.Control, on: Bool) {
        if on { change(to: choosingOverSearch(control.choices[1], in: control, over: search)) } else { toDefault(control) }
    }

    func turnOff(_ control: FontFeatureGroup.Control) {
        if !control.isSwitch, control.choices[0].setting != nil { choose(control.choices[0], in: control) } else { toDefault(control) }
    }

    func chosen(_ control: FontFeatureGroup.Control) -> String { control.chosen(in: settings).id }

    func choose(id: String, in control: FontFeatureGroup.Control) {
        if let choice = control.choices.first(where: { $0.id == id }) { choose(choice, in: control) }
    }

    func choose(_ choice: FontFeatureGroup.Choice, in control: FontFeatureGroup.Control) {
        change(to: choosing(choice, in: control, over: search))
    }

    func reset() { change(to: []) }

    private func change(to list: [FeatureSetting]) {
        let former = settings
        model.familyFeatures[family.id] = list.isEmpty ? nil : list
        if list != former { model.flashFeatures(of: family.id, from: former) }
    }
}

// MARK: - List

private struct FeatureList: View {
    @Environment(AppModel.self) private var model
    let family: Family
    let face: FontFace
    let groups: [FontFeatureGroup]
    let maxHeight: CGFloat
    let card: FeatureCard
    let panel: PopoverPanel

    var body: some View {
        let choices = FeatureChoices(model: model, family: family, face: face)
        let found = FeatureSampleStore.shared.samples(for: face, shown: Self.sampled(groups))
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                ForEach(groups) { group in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            header(group)
                            if group.id == groups.first?.id {
                                Spacer()
                                Button("Reset All") { choices.reset() }
                                    .buttonStyle(.borderless)
                                    .controlSize(.small)
                                    .disabled(!choices.hasEffect(in: groups))
                                    .help("Turn every feature back to the font’s default")
                            }
                        }
                        controls(group, choices, found)
                    }
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(OverlayScrollers())
        }
        .modifier(QuietScrollIndicators())
        .frame(maxHeight: maxHeight)
        .fixedSize(horizontal: false, vertical: true)
        .onDisappear { card.panelClosed() }
    }

    static func sampled(_ groups: [FontFeatureGroup]) -> [FeatureSamples.Shown] {
        groups.flatMap { group in
            checkboxed(group).flatMap { control in control.choices.dropFirst().map { FeatureSamples.Shown(control: control, choice: $0) } }
                + group.controls.filter(\.isSwitch).map { FeatureSamples.Shown(control: $0, choice: $0.choices[1]) }
        }
    }

    private func controls(_ group: FontFeatureGroup, _ choices: FeatureChoices, _ found: SamplePair.Found) -> some View {
        let samples = found.pairs
        let blocks = Self.checkboxed(group)
        let pickers = group.controls.filter { !$0.isSwitch && !blocks.map(\.id).contains($0.id) }
        let isFigures = group.kind == .figures
        let figurePairs = isFigures ? blocks.filter(\.isFigurePair) : []
        func pairs(_ controls: [FontFeatureGroup.Control]) -> [SamplePair.Images] {
            controls.flatMap { control in control.choices.dropFirst().compactMap { samples[FeatureSamples.key(control, $0)] } }
        }
        let figureColumn = SamplePair.columns(for: pairs(figurePairs) + (isFigures ? Array(found.figures.values) : []))?.afterOnly
        let column = SamplePair.columns(for: pairs(blocks.filter { !figurePairs.map(\.id).contains($0.id) } + group.controls.filter(\.isSwitch)))
        return VStack(alignment: .leading, spacing: 6) {
            ForEach(blocks) { control in
                let otherFigure = figurePairs.count == 2 && control.isFigurePair
                    ? figurePairs.first { $0.id != control.id }
                    : nil
                if control.id != blocks.first?.id { Divider() }
                if control.isFigurePair, control.defaultChoice == nil {
                    let defaultSample = otherFigure.flatMap { figureSample(for: control.choices[0], in: control, other: $0, choices: choices, found: found) }
                        ?? Self.plain(control.choices.dropFirst().compactMap { samples[FeatureSamples.key(control, $0)] })
                    Toggle(isOn: Binding { choices.shown(control) == control.choices[0].id } set: { if $0 { choices.select(control.choices[0], in: control) } }) {
                        label(String(localized: "Default"), tag: nil, sample: defaultSample, column: figureColumn)
                    }
                    .toggleStyle(.checkbox)
                    .disabled(choices.isDisabled(control.choices[0], in: control))
                }
                ForEach(control.choices.dropFirst().sorted { $0.id == control.defaultChoice && $1.id != control.defaultChoice }) { choice in
                    let isDefault = choice.id == control.defaultChoice
                    let sample = otherFigure.flatMap { figureSample(for: choice, in: control, other: $0, choices: choices, found: found) }
                        ?? samples[FeatureSamples.key(control, choice)]
                    Toggle(isOn: Binding {
                        choices.shown(control) == choice.id
                    } set: {
                        if $0 { choices.select(choice, in: control) } else { choices.turnOff(control) }
                    }) {
                        label(choice.checkboxName, tag: choice.tag, sample: sample, column: control.isFigurePair ? figureColumn : column, isDefault: isDefault)
                    }
                    .toggleStyle(.checkbox)
                    .disabled(choices.isDisabled(choice, in: control))
                    .modifier(row(control, choice))
                }
            }
            if !pickers.isEmpty {
                Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 6) {
                    ForEach(pickers) { control in
                        GridRow {
                            Text(FontFeatureGroup.shownName(control.name)).lineLimit(1).gridColumnAlignment(.trailing)
                            picker(control, choices)
                        }
                    }
                }
            }
            if !blocks.isEmpty, group.controls.contains(where: \.isSwitch) { Divider() }
            ForEach(group.controls.filter(\.isSwitch)) { row($0, choices, samples[FeatureSamples.key($0, $0.choices[1])], column: column) }
        }
    }

    private func figureSample(
        for choice: FontFeatureGroup.Choice,
        in control: FontFeatureGroup.Control,
        other: FontFeatureGroup.Control,
        choices: FeatureChoices,
        found: SamplePair.Found
    ) -> SamplePair.Images? {
        let template = found.figureSamples[FeatureSamples.key(control, choice)]
            ?? control.choices.dropFirst().compactMap { found.figureSamples[FeatureSamples.key(control, $0)] }.first
            ?? other.choices.dropFirst().compactMap { found.figureSamples[FeatureSamples.key(other, $0)] }.first
        guard let template else { return nil }
        let features = choices.figureFeatures(for: choice, in: control, other: other)
        let key = SamplePair.FigureKey(text: template.text, focus: template.focus, lead: template.lead, features: features)
        return found.figures[key]
    }

    private static func plain(_ pairs: [SamplePair.Images]) -> SamplePair.Images? {
        pairs.first(where: \.isBeforePlain).map { SamplePair.Images(before: $0.before, after: $0.before, baseline: $0.baseline, isBeforePlain: true) }
    }

    private func header(_ group: FontFeatureGroup) -> some View {
        Text(group.name).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
    }

    private func row(_ control: FontFeatureGroup.Control, _ choices: FeatureChoices, _ sample: SamplePair.Images?, column: SamplePair.Columns?) -> some View {
        Toggle(isOn: Binding { choices.isOn(control) } set: { choices.set(control, on: $0) }) {
            label(control.name, tag: control.choices[1].tag ?? control.choices[0].tag, sample: sample, column: column)
        }
        .toggleStyle(.checkbox)
        .modifier(row(control, control.choices[1]))
    }

    private func row(_ control: FontFeatureGroup.Control, _ choice: FontFeatureGroup.Choice) -> FeatureRow {
        FeatureRow(subject: .init(family: family, face: face, control: control, choice: choice), card: card, panel: panel)
    }

    private static func checkboxed(_ group: FontFeatureGroup) -> [FontFeatureGroup.Control] {
        group.controls.filter { !$0.isSwitch && $0.choices.contains { $0.setting == nil } }
    }

    private func picker(_ control: FontFeatureGroup.Control, _ choices: FeatureChoices) -> some View {
        Menu {
            Picker(FontFeatureGroup.shownName(control.name), selection: Binding { choices.chosen(control) } set: { choices.choose(id: $0, in: control) }) {
                ForEach(control.choices) { choice in
                    let name = FontFeatureGroup.shownName(choice.name)
                    Text(choice.tag.map { "\(name)  \($0)" } ?? name).tag(choice.id)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            Text(FontFeatureGroup.shownName(control.chosen(in: choices.settings).name))
        }
        .fixedSize()
    }

    private func label(_ name: String, tag: String?, sample: SamplePair.Images?, column: SamplePair.Columns?, isDefault: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            if let column {
                Color.clear
                    .frame(width: column.width, height: SamplePair.rowHeight)
                    .overlay(alignment: .top) {
                        if let sample {
                            SamplePair(images: sample, columns: column)
                                .offset(y: SamplePair.rowBaseline - sample.baseline)
                        }
                    }
                    .alignmentGuide(.firstTextBaseline) { _ in SamplePair.rowBaseline }
            }
            Text(FontFeatureGroup.shownName(name)).lineLimit(1)
            if let tag, tag != name { Text(tag).lineLimit(1).fixedSize().foregroundStyle(.secondary) }
            if isDefault, name != "Default" { Text("default").lineLimit(1).fixedSize().foregroundStyle(.tertiary) }
        }
        .frame(height: SamplePair.rowHeight)
    }
}

private struct FeatureRow: ViewModifier {
    @Environment(AppModel.self) private var model
    let subject: FeatureCard.Subject
    let card: FeatureCard
    let panel: PopoverPanel

    func body(content: Content) -> some View {
        let isShown = card.subject?.id == subject.id
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(isShown ? AnyShapeStyle(card.isPinned ? AnyShapeStyle(.tint.opacity(0.16)) : AnyShapeStyle(.quaternary.opacity(0.7))) : AnyShapeStyle(.clear),
                        in: .rect(cornerRadius: 6))
            .contentShape(.rect)
            .onHover { if $0 { card.enter(subject, model: model, panel: panel) } else { card.leave(subject.id) } }
            .padding(.horizontal, -6)
            .padding(.vertical, -3)
    }
}

struct SamplePair: View, Equatable {
    struct Columns: Equatable {
        let before: CGFloat
        let after: CGFloat
        var showsBefore = true
        var width: CGFloat { showsBefore ? before + after + SamplePair.arrow + 2 * SamplePair.gap : after }

        var afterOnly: Columns {
            var columns = self
            columns.showsBefore = false
            return columns
        }
    }

    nonisolated struct Images: Equatable, @unchecked Sendable {
        let before: NSImage
        let after: NSImage
        let baseline: CGFloat
        let isBeforePlain: Bool

        static func == (a: Images, b: Images) -> Bool {
            a.before === b.before && a.after === b.after && a.baseline == b.baseline && a.isBeforePlain == b.isBeforePlain
        }
    }

    nonisolated struct FigureKey: Hashable, Sendable {
        let text: String
        let focus: Range<Int>?
        let lead: String?
        let features: [FeatureSetting]
    }

    nonisolated struct Found: Sendable {
        var pairs: [String: Images] = [:]
        var figureSamples: [String: FeatureSample] = [:]
        var figures: [FigureKey: Images] = [:]
    }

    let images: Images
    let columns: Columns

    static let arrow: CGFloat = 9
    static let gap: CGFloat = 3
    nonisolated static let rowHeight: CGFloat = 18
    nonisolated static let rowBaseline: CGFloat = 13.5
    nonisolated static let height: CGFloat = 22
    nonisolated static let baseline: CGFloat = 16
    nonisolated private static let size: CGFloat = FeatureSamples.previewSize
    nonisolated private static let widest: CGFloat = 40

    var body: some View {
        HStack(spacing: Self.gap) {
            if columns.showsBefore {
                Image(nsImage: images.before).frame(width: columns.before)
                Image(systemName: "arrow.right")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(.tertiary)
                    .frame(width: Self.arrow)
            }
            Image(nsImage: images.after).frame(width: columns.after)
        }
    }

    nonisolated static func found(_ samples: [String: FeatureSample], shown: [FeatureSamples.Shown], face: FontFace) -> Found {
        let pairs = samples.compactMapValues { images(for: $0, face: face) }
        var figureControls: [FontFeatureGroup.Control] = []
        var seenControls = Set<String>()
        for item in shown where item.control.isFigurePair {
            if seenControls.insert(item.control.id).inserted { figureControls.append(item.control) }
        }
        guard figureControls.count == 2 else { return Found(pairs: pairs) }
        var figureSamples: [String: FeatureSample] = [:]
        var templates: [FigureKey] = []
        var seenTemplates = Set<FigureKey>()
        for control in figureControls {
            for choice in control.choices.dropFirst() {
                let key = FeatureSamples.key(control, choice)
                guard let sample = samples[key] else { continue }
                figureSamples[key] = sample
                let template = FigureKey(text: sample.text, focus: sample.focus, lead: sample.lead, features: [])
                if seenTemplates.insert(template).inserted { templates.append(template) }
            }
        }
        var figures: [FigureKey: Images] = [:]
        let firstSettings: [FeatureSetting?] = [nil] + figureControls[0].settings
        let secondSettings: [FeatureSetting?] = [nil] + figureControls[1].settings
        for template in templates {
            for first in firstSettings {
                for second in secondSettings {
                    let features = [first, second].compactMap { $0 }.sorted { $0.key < $1.key }
                    let key = FigureKey(text: template.text, focus: template.focus, lead: template.lead, features: features)
                    if figures[key] == nil,
                       let drawn = image(for: template.text, focus: template.focus, lead: template.lead, face: face, features: features) {
                        figures[key] = Images(before: drawn, after: drawn, baseline: baseline, isBeforePlain: features.isEmpty)
                    }
                }
            }
        }
        return Found(pairs: pairs, figureSamples: figureSamples, figures: figures)
    }

    static func columns(for pairs: [Images]) -> Columns? {
        guard !pairs.isEmpty else { return nil }
        let before = pairs.map(\.before.size.width).max() ?? 0
        let after = pairs.map(\.after.size.width).max() ?? 0
        return Columns(before: before, after: after)
    }

    private nonisolated static func images(for sample: FeatureSample, face: FontFace) -> Images? {
        guard let before = image(for: sample.text, focus: sample.focus, lead: sample.lead, face: face, features: sample.off),
              let after = image(for: sample.text, focus: sample.focus, lead: sample.lead, face: face, features: sample.on) else { return nil }
        return Images(before: before, after: after, baseline: baseline, isBeforePlain: sample.off.isEmpty)
    }

    private nonisolated static func image(for text: String, focus: Range<Int>?, lead: String?, face: FontFace, features: [FeatureSetting]) -> NSImage? {
        let leadLine = lead.map { line($0, face: face, features: []) }
        let leadWidth = leadLine.map { CGFloat(CTLineGetTypographicBounds($0, nil, nil, nil)) } ?? 0
        let leadInk = leadLine.map { CTLineGetBoundsWithOptions($0, .useGlyphPathBounds) } ?? .null
        let mainLine = line(text, face: face, features: features)
        let pieces = focus.map { glyphs(of: mainLine, in: $0) }
        let start = leadWidth - (pieces?.flatMap { $0.positions.map(\.x) }.min() ?? 0)
        let rawInk = leadInk.union((pieces.map(ink) ?? CTLineGetBoundsWithOptions(mainLine, .useGlyphPathBounds)).offsetBy(dx: start, dy: 0))
        let bounds = rawInk.isNull ? .zero : rawInk
        guard bounds.maxY > bounds.minY else { return nil }
        let width = min(widest, max(1, (bounds.width + 4).rounded(.up)))
        let baselineY = height - baseline
        let image = NSImage(size: NSSize(width: width, height: height), flipped: false) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.setFillColor(NSColor.black.cgColor)
            let x = (width - bounds.width) / 2 - bounds.minX
            if let leadLine {
                context.textPosition = CGPoint(x: x, y: baselineY)
                CTLineDraw(leadLine, context)
            }
            guard let pieces else {
                context.textPosition = CGPoint(x: x + start, y: baselineY)
                CTLineDraw(mainLine, context)
                return true
            }
            // CTLineDraw leaves the text position at the end of the line, and CTFontDrawGlyphs adds it to every position.
            context.textPosition = .zero
            for piece in pieces {
                let positions = piece.positions.map { CGPoint(x: $0.x + x + start, y: $0.y + baselineY) }
                CTFontDrawGlyphs(piece.font, piece.glyphs, positions, piece.glyphs.count, context)
            }
            return true
        }
        image.isTemplate = true
        return image
    }

    private nonisolated static func line(_ text: String, face: FontFace, features: [FeatureSetting]) -> CTLine {
        let font = FontLoader.shared.font(face, size: size, features: features, cached: features.isEmpty)
        return CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
            .font: font as NSFont, NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true,
        ]) as CFAttributedString)
    }

    private nonisolated static func glyphs(of line: CTLine, in focus: Range<Int>) -> [(font: CTFont, glyphs: [CGGlyph], positions: [CGPoint])] {
        (CTLineGetGlyphRuns(line) as? [CTRun] ?? []).compactMap { run in
            let count = CTRunGetGlyphCount(run)
            var glyphs = [CGGlyph](repeating: 0, count: count), positions = [CGPoint](repeating: .zero, count: count)
            var indices = [CFIndex](repeating: 0, count: count)
            CTRunGetGlyphs(run, CFRange(), &glyphs)
            CTRunGetPositions(run, CFRange(), &positions)
            CTRunGetStringIndices(run, CFRange(), &indices)
            let kept = (0..<count).filter { focus.contains(indices[$0]) }
            guard !kept.isEmpty, let font = (CTRunGetAttributes(run) as NSDictionary)[kCTFontAttributeName] else { return nil }
            return (font as! CTFont, kept.map { glyphs[$0] }, kept.map { positions[$0] })
        }
    }

    private nonisolated static func ink(of pieces: [(font: CTFont, glyphs: [CGGlyph], positions: [CGPoint])]) -> CGRect {
        pieces.reduce(CGRect.null) { ink, piece in
            var rects = [CGRect](repeating: .zero, count: piece.glyphs.count)
            CTFontGetBoundingRectsForGlyphs(piece.font, .default, piece.glyphs, &rects, piece.glyphs.count)
            return zip(rects, piece.positions).reduce(ink) { ink, placed in
                placed.0.isEmpty ? ink : ink.union(placed.0.offsetBy(dx: placed.1.x, dy: placed.1.y))
            }
        }
    }
}

@Observable
final class FeatureSampleStore {
    static let shared = FeatureSampleStore()
    private var ready: [FileFace: SamplePair.Found] = [:]
    @ObservationIgnored private var recent: [FileFace] = []
    @ObservationIgnored private var loading: [FileFace: Task<Void, Never>] = [:]
    private static let kept = 16

    func isReady(for face: FontFace) -> Bool {
        ready[FileFace(face)] != nil
    }

    func prepare(for face: FontFace, shown: [FeatureSamples.Shown]) {
        _ = start(for: face, shown: shown)
    }

    func wait(for face: FontFace, shown: [FeatureSamples.Shown], timeout: Duration) async {
        guard let task = start(for: face, shown: shown) else { return }
        let (ended, end) = AsyncStream.makeStream(of: Void.self)
        let done = Task {
            await task.value
            end.finish()
        }
        let timer = Task {
            try? await Task.sleep(for: timeout)
            end.finish()
        }
        for await _ in ended {}
        done.cancel()
        timer.cancel()
    }

    func samples(for face: FontFace, shown: [FeatureSamples.Shown]) -> SamplePair.Found {
        let key = FileFace(face)
        if let found = ready[key] { return found }
        _ = start(for: face, shown: shown)
        return SamplePair.Found()
    }

    private func start(for face: FontFace, shown: [FeatureSamples.Shown]) -> Task<Void, Never>? {
        let key = FileFace(face)
        if ready[key] != nil { return nil }
        if let task = loading[key] { return task }
        let task = Task {
            let work = Task.detached(priority: .userInitiated) { () -> SamplePair.Found? in
                guard let samples = FeatureSamples.find(shown, face: face), !Task.isCancelled else { return nil }
                return SamplePair.found(samples, shown: shown, face: face)
            }
            let found = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
            guard loading[key] != nil else { return }
            loading[key] = nil
            guard let found, key == FileFace(face) else { return }
            ready[key] = found
            recent.append(key)
            if recent.count > Self.kept { ready[recent.removeFirst()] = nil }
        }
        loading[key] = task
        return task
    }

    func forget(paths: Set<String>) {
        guard !paths.isEmpty else { return }
        for (key, task) in loading where paths.contains(key.id.path) {
            task.cancel()
            loading[key] = nil
        }
        for key in ready.keys where paths.contains(key.id.path) { ready[key] = nil }
        recent.removeAll { paths.contains($0.id.path) }
    }
}

// MARK: - Panel

struct QuietScrollIndicators: ViewModifier {
    @State private var scrolled = false

    func body(content: Content) -> some View {
        content
            .scrollIndicators(scrolled ? .automatic : .hidden)
            .scrollIndicatorsFlash(onAppear: false)
            .onScrollPhaseChange { _, phase in
                if phase != .idle { scrolled = true }
            }
            .onDisappear { scrolled = false }
    }
}

struct OverlayScrollers: NSViewRepresentable {
    final class Marker: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToSuperview() {
            super.viewDidMoveToSuperview()
            useOverlay()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            useOverlay()
        }

        private func useOverlay() {
            guard let scrollView = enclosingScrollView, scrollView.scrollerStyle != .overlay else { return }
            scrollView.scrollerStyle = .overlay
        }
    }

    func makeNSView(context: Context) -> Marker { Marker() }

    func updateNSView(_ view: Marker, context: Context) {}
}

struct FeaturesButton: View {
    @Environment(AppModel.self) private var model
    let family: Family
    let face: FontFace
    let groups: [FontFeatureGroup]
    let groupsID: AnyHashable
    @ObservedObject var panel: PopoverPanel
    @State private var opening: Task<Void, Never>?
    @State private var openingChanges = 0
    @State private var isFromHover = false
    @State private var card = FeatureCard()

    var body: some View {
        Button {
            toggle()
        } label: {
            HStack(spacing: 6) {
                Text("Features")
                Image(systemName: "chevron.down")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
        }
        .buttonStyle(StillPushButtonStyle())
        .background(PanelAnchor(panel: panel, id: Self.panelID))
        .help("Show the font’s OpenType features")
        .onHover { hover($0) }
        .onAppear { FeatureSampleStore.shared.prepare(for: face, shown: FeatureList.sampled(groups)) }
        .onChange(of: groupsID) {
            panel.cancelHover(Self.panelID)
            cancelOpening()
            FeatureSampleStore.shared.prepare(for: face, shown: FeatureList.sampled(groups))
            panel.update(Self.panelID, content)
            card.update(face: face, family: family, groups: groups)
        }
        .onChange(of: family.id) {
            panel.cancelHover(Self.panelID)
            cancelOpening()
            card.close()
            panel.close(Self.panelID)
        }
        .onDisappear {
            panel.cancelHover(Self.panelID)
            cancelOpening()
            card.close()
            panel.close(Self.panelID)
        }
    }

    private static let panelID = "features"

    private func hover(_ isInside: Bool) {
        if !isInside, isFromHover { cancelOpening() }
        panel.hover(Self.panelID, isInside) {
            guard opening == nil else { return }
            isFromHover = true
            open()
        }
    }

    private func toggle() {
        panel.cancelHover(Self.panelID)
        if isFromHover {
            isFromHover = false
            if opening != nil || panel.keepOpen(Self.panelID) { return }
        }
        if opening != nil {
            cancelOpening()
            if panel.changes == openingChanges { return }
        }
        open()
    }

    private func open() {
        if panel.isShown(Self.panelID) || FeatureSampleStore.shared.isReady(for: face) {
            panel.toggle(Self.panelID, content, fromHover: isFromHover) { card.holdsPointer }
            return
        }
        let face = face
        let shown = FeatureList.sampled(groups)
        let changes = panel.changes
        openingChanges = changes
        opening = Task {
            await FeatureSampleStore.shared.wait(for: face, shown: shown, timeout: .milliseconds(120))
            guard !Task.isCancelled else { return }
            opening = nil
            guard panel.changes == changes, !isFromHover || panel.canOpenOnHover(Self.panelID) else { return }
            panel.toggle(Self.panelID, content, fromHover: isFromHover) { card.holdsPointer }
        }
    }

    private func cancelOpening() {
        opening?.cancel()
        opening = nil
    }

    private var content: AnyView {
        AnyView(FeatureList(family: family, face: face, groups: groups, maxHeight: 460, card: card, panel: panel)
            .frame(width: 340)
            .environment(model))
    }
}

struct PanelAnchor: NSViewRepresentable {
    let panel: PopoverPanel
    let id: String

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        panel.setAnchor(view, for: id)
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        panel.setAnchor(view, for: id)
    }
}

final class PopoverPanel: NSObject, NSPopoverDelegate, ObservableObject {
    private let anchors = NSMapTable<NSString, NSView>.strongToWeakObjects()
    private var shownID: String?
    private var popover: NSPopover?
    private var host: NSHostingController<AnyView>?
    private var monitor: Any?
    private var observers: [NSObjectProtocol] = []
    private var isInMenu = false
    private static weak var latest: PopoverPanel?
    private var isFromHover = false
    private var hovering: (id: String, task: Task<Void, Never>)?
    private var watching: Task<Void, Never>?
    private(set) var changes = 0

    private var isShown: Bool { popover?.isShown == true }

    var window: NSWindow? { isShown ? host?.view.window : nil }

    var anchorWindow: NSWindow? { anchor?.window }

    private var anchor: NSView? { shownID.flatMap { anchors.object(forKey: $0 as NSString) } }

    func setAnchor(_ view: NSView, for id: String) {
        anchors.setObject(view, forKey: id as NSString)
    }

    func isShown(_ id: String) -> Bool { isShown && shownID == id }

    func hover(_ id: String, _ isInside: Bool, open: @escaping () -> Void) {
        guard isInside else { return cancelHover(id) }
        hovering?.task.cancel()
        hovering = (id, Task {
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            hovering = nil
            if canOpenOnHover(id) { open() }
        })
    }

    func cancelHover(_ id: String) {
        guard hovering?.id == id else { return }
        hovering?.task.cancel()
        hovering = nil
    }

    func keepOpen(_ id: String) -> Bool {
        guard isShown(id), isFromHover else { return false }
        isFromHover = false
        return true
    }

    private func closeOnLeave(_ id: String, unless isHeld: @escaping () -> Bool) {
        watching?.cancel()
        watching = Task {
            var misses = 0
            while misses < 4 {
                try? await Task.sleep(for: .milliseconds(100))
                guard !Task.isCancelled, isFromHover, isShown(id) else { return }
                misses = holdsPointer || isHeld() ? 0 : misses + 1
            }
            close(id)
        }
    }

    func canOpenOnHover(_ id: String) -> Bool {
        guard let page = anchors.object(forKey: id as NSString)?.window, page.attachedSheet == nil, !(page.firstResponder is NSWindow) || isShown else { return false }
        let isFree = isShown ? isFromHover && shownID != id && !isTyping && (page.isKeyWindow || window?.isKeyWindow == true) : page.isKeyWindow
        // Not while scrolling, which can bring the button under a pointer that stays still.
        return isFree && NSApp.isActive && NSEvent.pressedMouseButtons == 0
            && CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .scrollWheel) > 0.3
    }

    // Not only as the key window: a popover's window can edit text while the main window stays key.
    private var isTyping: Bool { window?.firstResponder is NSText }

    static func passTyping(_ event: NSEvent, from window: NSWindow) -> Bool { latest?.passTyping(event, from: window) ?? false }

    private func passTyping(_ event: NSEvent, from window: NSWindow) -> Bool {
        guard isFromHover, window === self.window, window.firstResponder === window, event.keyCode != 53,
              event.modifierFlags.isDisjoint(with: [.command, .control]), let page = anchorWindow else { return false }
        close()
        page.makeKey()
        page.sendEvent(event)
        return true
    }

    private var holdsPointer: Bool {
        guard let window else { return false }
        if isInMenu || isTyping || NSEvent.pressedMouseButtons != 0 { return true }
        let pointer = NSEvent.mouseLocation
        return window.frame.insetBy(dx: -8, dy: -8).contains(pointer)
            || anchors.objectEnumerator()?.contains { item in
                guard let view = item as? NSView, let page = view.window else { return false }
                return page.convertToScreen(view.convert(view.bounds, to: nil)).contains(pointer)
            } == true
    }

    func toggle(_ id: String, _ content: AnyView, fromHover: Bool = false, unless isHeld: @escaping () -> Bool = { false }) {
        isFromHover = fromHover
        guard !isShown(id) else { return close() }
        show(id, content)
        if fromHover { closeOnLeave(id, unless: isHeld) }
    }

    func update(_ id: String, _ content: @autoclosure () -> AnyView) {
        guard isShown(id) else { return }
        host?.rootView = content()
    }

    func close(_ id: String) {
        if shownID == id { close() }
    }

    private func show(_ id: String, _ content: AnyView) {
        guard let anchor = anchors.object(forKey: id as NSString), let window = anchor.window else { return }
        changes += 1
        Self.latest = self
        if isShown { host?.view.window?.makeFirstResponder(nil) }
        shownID = id
        let host = host ?? NSHostingController(rootView: content)
        host.rootView = content
        host.sizingOptions = .preferredContentSize
        self.host = host
        let popover = popover ?? NSPopover()
        // Not transient: a transient popover closes on the mouse-down on its own button, and the mouse-up then opens it again.
        popover.behavior = .applicationDefined
        popover.animates = false
        popover.contentViewController = host
        popover.delegate = self
        self.popover = popover
        host.view.layoutSubtreeIfNeeded()
        let size = host.view.fittingSize
        if size.width > 0, size.height > 0 {
            host.preferredContentSize = size
            popover.contentSize = size
        }
        popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: anchor.isFlipped ? .maxY : .minY)
        guard isShown else { return }
        host.view.window?.makeFirstResponder(nil)
        DispatchQueue.main.async { [weak host] in host?.view.window?.makeFirstResponder(nil) }
        if monitor == nil { watch(window) }
    }

    private func isOnAnchor(_ event: NSEvent) -> Bool {
        anchors.objectEnumerator()?.contains { item in
            guard let view = item as? NSView, let window = view.window, event.window === window else { return false }
            return view.bounds.contains(view.convert(event.locationInWindow, from: nil))
        } ?? false
    }

    private func watch(_ window: NSWindow) {
        let center = NotificationCenter.default
        observers = [NSApplication.didResignActiveNotification, NSWindow.willCloseNotification, NSWindow.willMiniaturizeNotification,
                     NSWindow.willBeginSheetNotification].map { name in
            center.addObserver(forName: name, object: name == NSApplication.didResignActiveNotification ? nil : window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.close() }
            }
        }
        observers.append(center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { [weak self] note in
            let key = note.object as? NSWindow
            MainActor.assumeIsolated {
                // Not for an untitled panel that can't be a main window, like the AutoFill window macOS shows beside a text field in the popover.
                guard let self, let key, key.canBecomeMain || key.styleMask.contains(.titled), key !== self.anchor?.window, key !== self.host?.view.window else { return }
                self.close()
            }
        })
        // Not bound to NSApp.mainMenu as an object: SwiftUI replaces the whole main menu when it rebuilds its commands.
        observers.append(center.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main) { [weak self] note in
            let menu = (note.object as? NSMenu).map(ObjectIdentifier.init)
            MainActor.assumeIsolated {
                if let menu, menu == NSApp.mainMenu.map(ObjectIdentifier.init) { self?.close() } else { self?.isInMenu = true }
            }
        })
        observers.append(center.addObserver(forName: NSMenu.didEndTrackingNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.isInMenu = false }
        })
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel, .keyDown]) { [weak self] event in
            guard let self, self.isShown, !self.isInMenu, !(event.window is FeatureCardWindow) else { return event }
            let own = event.window != nil && event.window === self.host?.view.window
            switch event.type {
            case .keyDown:
                if let window = event.window, self.passTyping(event, from: window) { return nil }
                guard event.keyCode == 53, event.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty,
                      let window = event.window ?? NSApp.keyWindow, own || window === self.anchor?.window,
                      !(window.firstResponder is NSText) else { return event }
                self.close()
                return nil
            case .scrollWheel:
                if !own, event.window === self.anchor?.window, event.scrollingDeltaX != 0 || event.scrollingDeltaY != 0 { self.close() }
                return event
            default:
                if own {
                    if let window = event.window, let editor = window.firstResponder as? NSTextView, let field = editor.delegate as? NSView,
                       !field.bounds.contains(field.convert(event.locationInWindow, from: nil)) {
                        window.makeFirstResponder(nil)
                    }
                    return event
                }
                if event.type == .leftMouseDown, !event.modifierFlags.contains(.control), self.isOnAnchor(event) { return event }
                self.close()
                return event
            }
        }
    }

    func close() {
        popover?.close()
        stopWatching()
    }

    func popoverDidClose(_ notification: Notification) {
        stopWatching()
    }

    private func stopWatching() {
        changes += 1
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        isInMenu = false
        if !isShown {
            popover?.contentViewController = nil
            host = nil
            shownID = nil
        }
    }
}
