import CiceroCore
import SwiftUI

struct LanguagesRow: View {
    @Environment(AppModel.self) private var model
    let face: FontFace
    @State private var loaded: Loaded<Prepared>?
    @State private var showsAll = false

    private struct Prepared {
        let coverage: FaceCoverage
        let languages: [Language]
        var isOnlineOnly = false
    }

    private static let preferred: [String] = Locale.preferredLanguages.compactMap {
        Locale(identifier: $0).language.languageCode?.identifier(.alpha3)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Languages").font(.caption).foregroundStyle(.secondary)
            if let prepared = loaded?.value {
                let languages = prepared.languages
                if prepared.isOnlineOnly {
                    OnlineOnlyNote()
                } else if languages.isEmpty {
                    Text("None").font(.callout)
                } else {
                    Text(summary(languages)).font(.callout).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    Button("Show All") { showsAll = true }
                        .controlSize(.small)
                        .padding(.top, 2)
                        .popover(isPresented: $showsAll, arrowEdge: .leading) {
                            LanguageList(languages: languages, coverage: prepared.coverage)
                        }
                }
            } else {
                SamplePlaceholder(size: 13).frame(width: 180)
            }
        }
        .loading($loaded, for: model.fileFace(face), cached: { [face] in
            model.currentCoverage(of: face.id).map(prepare)
        }) { [face] in
            async let coverage = model.coverage.coverage(computing: face)
            await model.languages.load()
            var prepared = prepare(await coverage)
            prepared.isOnlineOnly = prepared.coverage.scalars.isEmpty && Reachability.isOnlineOnly(face.path)
            return prepared
        }
    }

    private func prepare(_ coverage: FaceCoverage) -> Prepared {
        Prepared(coverage: coverage, languages: ranked(coverage.supportedLanguages.compactMap(model.languages.language)))
    }

    private func ranked(_ languages: [Language]) -> [Language] {
        languages.sorted { a, b in
            let ra = Self.preferred.firstIndex(of: a.id) ?? .max
            let rb = Self.preferred.firstIndex(of: b.id) ?? .max
            if ra != rb { return ra < rb }
            if a.speakers != b.speakers { return a.speakers > b.speakers }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }

    private func summary(_ languages: [Language]) -> String {
        let sample = languages.prefix(5).map(\.name).listed()
        return languages.count <= 5 ? sample : String(localized: "\(languages.count.plain) languages, including \(sample)")
    }
}

private struct LanguageList: View {
    @Environment(AppModel.self) private var model
    let languages: [Language]
    let coverage: FaceCoverage
    @State private var query = ""
    @State private var showsMissing: String?
    @State private var cache = SearchCache()

    private struct Results {
        var scripts: [(name: String, languages: [Language])]
        var unsupported: [(language: Language, missingCount: Int)]
    }

    private final class SearchCache {
        var query: String?
        var results: Results?
        var missingCounts: [String: Int] = [:]
        var missingRare: [String: [UInt32]] = [:]
        var scalars: ScalarRanges?
        var unsupportedBySpeakers: [Language]?
        var hasRareGaps: Bool?
    }

    var body: some View {
        VStack(spacing: 0) {
            list
            if hasRareGaps {
                Divider()
                HStack(spacing: 14) {
                    HStack(spacing: 4) { Self.check(full: true); Text("All letters") }.foregroundStyle(.green)
                    HStack(spacing: 4) { Self.check(full: false); Text("Some rare letters missing") }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(nsColor: .controlBackgroundColor))
            }
        }
        .frame(width: 320, height: 420)
    }

    private var list: some View {
        let results = searchResults()
        return List {
            ForEach(results.scripts, id: \.name) { script in
                Section {
                    ForEach(script.languages) { language in
                        let rare = coverage.support(for: language.id) == .full ? [] : missingRare(language)
                        if rare.isEmpty {
                            HStack {
                                names(language)
                                Self.check(full: true)
                                MissingArrow().hidden()
                            }
                        } else {
                            gapRow(language, help: String(localized: "Show the rare letters the font lacks for \(language.name)")) { rare } trailing: {
                                Self.check(full: false)
                            }
                        }
                    }
                } header: {
                    PopoverSectionHeader(title: "\(script.name) (\(script.languages.count.plain))", isFirst: script.name == results.scripts.first?.name)
                }
            }
            if !results.unsupported.isEmpty {
                Section {
                    ForEach(results.unsupported, id: \.language.id) { entry in
                        gapRow(entry.language, help: String(localized: "Show the characters the font needs for \(entry.language.name)")) {
                            model.languages.missing(entry.language.id, in: coverage.scalars)
                        } trailing: {
                            Text("\(entry.missingCount.plain) missing").foregroundStyle(.secondary).fixedSize()
                        }
                    }
                } header: {
                    PopoverSectionHeader(title: String(localized: "Not Supported (\(results.unsupported.count.plain))"), isFirst: results.scripts.isEmpty)
                }
            }
        }
        .listStyle(.plain)
        .popoverListInsets(top: 0, bottom: 10)
        .topBar {
            TextField("Search", text: $query, prompt: Text("Search languages"))
                .textFieldStyle(.roundedBorder)
                .noAutoFill()
                .padding([.horizontal, .top], 10)
                .padding(.bottom, 6)
        }
    }

    private var hasRareGaps: Bool {
        if let has = cache.hasRareGaps { return has }
        let has = languages.contains { coverage.support(for: $0.id) == .base }
        cache.hasRareGaps = has
        return has
    }

    private func searchResults() -> Results {
        if cache.scalars != coverage.scalars {
            cache.query = nil
            cache.results = nil
            cache.missingCounts = [:]
            cache.missingRare = [:]
            cache.unsupportedBySpeakers = nil
            cache.hasRareGaps = nil
            cache.scalars = coverage.scalars
        }
        if cache.query == query, let results = cache.results { return results }
        let shown = query.isEmpty ? languages : languages.filter(matches)
        let grouped = Dictionary(grouping: shown) { $0.scripts.first ?? String(localized: "Other") }
        let scripts = grouped.map { (name: $0.key, languages: $0.value) }.sorted { a, b in
            if a.languages.count != b.languages.count { return a.languages.count > b.languages.count }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
        let unsupported: [(language: Language, missingCount: Int)]
        if query.isEmpty {
            unsupported = []
        } else {
            let candidates = cache.unsupportedBySpeakers ?? {
                let list = model.languages.languages.filter { coverage.support(for: $0.id) == nil }.sorted { $0.speakers > $1.speakers }
                cache.unsupportedBySpeakers = list
                return list
            }()
            unsupported = candidates.filter(matches).map { language in
                let missing = cache.missingCounts[language.id] ?? {
                    let count = model.languages.missingCount(language.id, in: coverage.scalars)
                    cache.missingCounts[language.id] = count
                    return count
                }()
                return (language, missing)
            }
        }
        let results = Results(scripts: scripts, unsupported: unsupported)
        cache.query = query
        cache.results = results
        return results
    }

    private func matches(_ language: Language) -> Bool {
        language.name.localizedCaseInsensitiveContains(query) || (language.autonym?.localizedCaseInsensitiveContains(query) ?? false)
            || language.scripts.contains { $0.localizedCaseInsensitiveContains(query) }
    }

    private func names(_ language: Language) -> some View {
        HStack {
            Text(language.name).lineLimit(1).layoutPriority(1)
            if let autonym = language.autonym, autonym != language.name {
                Text(autonym).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
    }

    private func missingRare(_ language: Language) -> [UInt32] {
        if let missing = cache.missingRare[language.id] { return missing }
        let missing = model.languages.missingRare(language.id, in: coverage.scalars)
        cache.missingRare[language.id] = missing
        return missing
    }

    private static func check(full: Bool) -> some View {
        Image(systemName: "checkmark")
            .foregroundStyle(full ? AnyShapeStyle(.green) : AnyShapeStyle(.secondary))
    }

    private func gapRow(_ language: Language, help: String, missing: @escaping () -> [UInt32], @ViewBuilder trailing: () -> some View) -> some View {
        let shows = Binding(get: { showsMissing == language.id }, set: { if !$0, showsMissing == language.id { showsMissing = nil } })
        return Button { showsMissing = language.id } label: {
            HStack {
                names(language)
                trailing()
                MissingArrow()
            }
            .contentShape(.rect)
        }
        .buttonStyle(StillButtonStyle())
        .help(help)
        .popover(isPresented: shows, arrowEdge: .trailing) {
            MissingCharacterList(missing: missing())
        }
    }
}

struct CharacterSetsRow: View {
    @Environment(AppModel.self) private var model
    let face: FontFace
    @State private var loaded: Loaded<Prepared>?
    @State private var showsSets = false

    private struct Key: Hashable {
        let face: FileFace
        let customSets: [CharacterSetDefinition]
    }

    private struct Prepared {
        let ranges: ScalarRanges
        let supported: [CharacterSetDefinition]
        let nextLatin: (name: String, missing: Int)?
        let incomplete: [(name: String, sets: [(set: CharacterSetDefinition, missing: Int)])]
        var isOnlineOnly = false
    }

    var body: some View {
        let key = Key(face: model.fileFace(face), customSets: model.customCharacterSets)
        VStack(alignment: .leading, spacing: 2) {
            Text("Coverage").font(.caption).foregroundStyle(.secondary)
            if let prepared = loaded?.value, prepared.isOnlineOnly {
                OnlineOnlyNote()
            } else if let prepared = loaded?.value {
                let has = prepared.supported
                Text(has.isEmpty ? String(localized: "None") : has.map(\.name).listed())
                    .font(.callout)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                if let next = prepared.nextLatin {
                    Text(next.missing == 1 ? "\(next.name) needs 1 more character" : "\(next.name) needs \(next.missing.plain) more characters")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if !prepared.incomplete.isEmpty {
                    Button("Show Missing") { showsSets = true }
                        .controlSize(.small)
                        .padding(.top, 2)
                        .popover(isPresented: $showsSets, arrowEdge: .leading) {
                            MissingSetList(ranges: prepared.ranges, groups: prepared.incomplete)
                        }
                }
            } else {
                SamplePlaceholder(size: 13).frame(width: 180)
            }
        }
        .loading($loaded, for: key, cached: { [face] in
            model.currentCoverage(of: face.id).map { prepare($0.scalars) }
        }) { [face] in
            let ranges = await model.coverage.coverage(computing: face).scalars
            var prepared = prepare(ranges)
            prepared.isOnlineOnly = ranges.isEmpty && Reachability.isOnlineOnly(face.path)
            return prepared
        }
    }

    private func prepare(_ ranges: ScalarRanges) -> Prepared {
        let has = supported(by: ranges)
        let next = nextLatin(after: has).map { (name: $0.name, missing: ranges.missingCount(sorted: $0.scalars)) }
        return Prepared(ranges: ranges, supported: has, nextLatin: next, incomplete: incompleteSets(in: ranges))
    }

    private func supported(by ranges: ScalarRanges) -> [CharacterSetDefinition] {
        var best: [String: CharacterSetDefinition] = [:]
        var order: [String] = []
        let seriesOf = Dictionary(model.characterSetCatalog.series.flatMap { series in series.sets.map { ($0.id, series.id) } }) { first, _ in first }
        for set in model.characterSets where set.groupID != Self.unicodeGroupID && ranges.missingCount(sorted: set.scalars) == 0 {
            let series = seriesOf[set.id] ?? set.id
            if best[series] == nil { order.append(series) }
            best[series] = set
        }
        return order.compactMap { best[$0] }
    }

    static let unicodeGroupID = "unicode"

    private func incompleteSets(in ranges: ScalarRanges) -> [(name: String, sets: [(set: CharacterSetDefinition, missing: Int)])] {
        let groups = model.characterSetCatalog.groups.filter { $0.id != Self.unicodeGroupID }.map { ($0.name, $0.sets) }
            + [(String(localized: "Your Coverage Sets"), model.customCharacterSets)]
        return groups.compactMap { name, sets in
            let incomplete = sets.compactMap { set in
                let missing = ranges.missingCount(sorted: set.scalars)
                return missing > 0 ? (set: set, missing: missing) : nil
            }
            return incomplete.isEmpty ? nil : (name: name, sets: incomplete)
        }
    }

    private func nextLatin(after has: [CharacterSetDefinition]) -> CharacterSetDefinition? {
        guard let series = model.characterSetCatalog.groups.first(where: { $0.id == CharacterSetCatalog.latinSeriesID })?.sets else { return nil }
        let level = has.first { $0.groupID == CharacterSetCatalog.latinSeriesID }?.level ?? -1
        return series.first { $0.level == level + 1 }
    }
}

private struct MissingSetList: View {
    let ranges: ScalarRanges
    let groups: [(name: String, sets: [(set: CharacterSetDefinition, missing: Int)])]
    @State private var showsMissing: String?

    var body: some View {
        List {
            ForEach(groups, id: \.name) { group in
                Section {
                    ForEach(group.sets, id: \.set.id) { entry in
                        row(entry.set, missing: entry.missing)
                    }
                } header: {
                    PopoverSectionHeader(title: group.name, isFirst: group.name == groups.first?.name)
                }
            }
        }
        .listStyle(.plain)
        .popoverListInsets(top: 0, bottom: 10)
        .frame(width: 320, height: 420)
    }

    private func row(_ set: CharacterSetDefinition, missing: Int) -> some View {
        let shows = Binding(get: { showsMissing == set.id }, set: { if !$0, showsMissing == set.id { showsMissing = nil } })
        return Button { showsMissing = set.id } label: {
            HStack {
                Text(set.name).lineLimit(1)
                Spacer(minLength: 0)
                Text("\(missing.plain) missing").foregroundStyle(.secondary).fixedSize()
                MissingArrow()
            }
            .contentShape(.rect)
        }
        .buttonStyle(StillButtonStyle())
        .help("Show the characters \(set.name) needs")
        .popover(isPresented: shows, arrowEdge: .trailing) {
            MissingCharacterList(missing: ranges.missing(sorted: set.scalars))
        }
    }
}

private struct PopoverSectionHeader: View {
    let title: String
    let isFirst: Bool

    var body: some View {
        Text(title).padding(.top, isFirst ? 0 : 12)
    }
}

private struct MissingArrow: View {
    var body: some View {
        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary).padding(.trailing, 8)
    }
}

private struct MissingCharacterList: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let missing: [UInt32]

    var body: some View {
        List(missing, id: \.self) { scalar in
            HStack(spacing: 8) {
                Text(Self.drawn(scalar))
                    .font(.system(size: 18))
                    .frame(width: 30, alignment: .leading)
                Text(GlyphSection.shownName(of: scalar) ?? String(localized: "Unnamed"))
                    .textSelection(.enabled)
                Spacer()
                Text(CharacterCodes.unicode(scalar))
                    .monospaced()
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            .padding(.trailing, 8)
        }
        .listStyle(.plain)
        .popoverListInsets(top: 2, bottom: 14)
        .bottomBar {
            // StillPushButtonStyle on the list's background, as the default button's fill is see-through and the rows showed through its label.
            Button(missing.count == 1 ? "Copy Character" : "Copy Characters", systemImage: "doc.on.doc", action: copy)
                .buttonStyle(StillPushButtonStyle())
                .background(Self.background, in: .rect(cornerRadius: 6))
                .help(missing.count == 1 ? "Copy the missing character" : "Copy the \(missing.count.plain) missing characters, separated by spaces")
                .padding(.bottom, Self.barBottom)
                .frame(maxWidth: .infinity)
                .background {
                    LinearGradient(gradient: Self.fade, startPoint: .top, endPoint: .bottom)
                        .padding(.top, -Self.fadeAbove)
                        .allowsHitTesting(false)
                }
        }
        .frame(width: 340, height: min(420, CGFloat(missing.count) * 30 + 2 + 14 + Self.buttonHeight + Self.barBottom))
    }

    private static let background = Color(nsColor: .controlBackgroundColor)
    private static let buttonHeight: CGFloat = 26
    private static let barBottom: CGFloat = 12
    private static let fadeAbove: CGFloat = 15
    private static let fadeIntoButton: CGFloat = 10
    private static let fadeAtEdge = 0.5
    private static let fadeUnder = 0.15
    private static let fade: Gradient = {
        let height = fadeAbove + buttonHeight + barBottom
        let edge = fadeAbove / height
        let under = (fadeAbove + fadeIntoButton) / height
        func eased(_ t: Double) -> Double { t * t * (3 - 2 * t) }
        let up = (0...10).map { step in
            let t = Double(step) / 10
            return Gradient.Stop(color: background.opacity(fadeAtEdge * eased(t)), location: edge * t)
        }
        let down = (1...6).map { step in
            let t = Double(step) / 6
            return Gradient.Stop(color: background.opacity(fadeAtEdge + (fadeUnder - fadeAtEdge) * eased(t)), location: edge + (under - edge) * t)
        }
        return Gradient(stops: up + down + [Gradient.Stop(color: background.opacity(fadeUnder), location: 1)])
    }()

    private static func drawn(_ scalar: UInt32) -> String {
        let text = GlyphsSection.text(scalar)
        switch Unicode.Scalar(scalar)?.properties.generalCategory {
        case .nonspacingMark, .enclosingMark, .spacingMark: return "\u{25CC}" + text
        default: return text
        }
    }

    private func copy() {
        // Spaced, so a combining mark doesn't stack on the letter before it.
        GlyphsSection.copy(missing.map(GlyphsSection.text).joined(separator: " "))
        dismiss()
        model.showToast(missing.count == 1 ? String(localized: "1 character copied to clipboard") : String(localized: "\(missing.count.plain) characters copied to clipboard"))
    }
}

struct UnicodeBlocksRow: View {
    @Environment(AppModel.self) private var model
    let face: FontFace
    @State private var loaded: Loaded<(ranges: ScalarRanges, blocks: [BlockCoverage], isOnlineOnly: Bool)>?
    @State private var showsAll = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Unicode Blocks").font(.caption).foregroundStyle(.secondary)
            if loaded?.value.isOnlineOnly == true {
                OnlineOnlyNote()
            } else if let (ranges, coverage, _) = loaded?.value {
                let complete = coverage.filter(\.isComplete).map(\.block.name)
                let partial = coverage.count { $0.has > 0 && !$0.isComplete }
                Text(complete.isEmpty ? String(localized: "None complete") : String(localized: "Complete: \(complete.listed())"))
                    .font(.callout)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                if partial > 0 {
                    Text(complete.isEmpty
                        ? partial == 1 ? "1 block partly covered" : "\(partial.plain) blocks partly covered"
                        : partial == 1 ? "1 more block partly covered" : "\(partial.plain) more blocks partly covered")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Button("Show All") { showsAll = true }
                    .controlSize(.small)
                    .padding(.top, 2)
                    .popover(isPresented: $showsAll, arrowEdge: .leading) { BlockList(ranges: ranges, coverage: coverage) }
            } else {
                SamplePlaceholder(size: 13).frame(width: 180)
            }
        }
        .loading($loaded, for: model.fileFace(face), cached: { [face] in model.currentCoverage(of: face.id).map { ($0.scalars, blocks(covered: $0.scalars), false) } }) { [face] in
            let ranges = await model.coverage.coverage(computing: face).scalars
            return (ranges, blocks(covered: ranges), ranges.isEmpty && Reachability.isOnlineOnly(face.path))
        }
    }

    private func blocks(covered ranges: ScalarRanges) -> [BlockCoverage] {
        let blocks = model.characterSetCatalog.groups.first { $0.id == CharacterSetsRow.unicodeGroupID }?.sets ?? []
        return blocks.map { BlockCoverage(block: $0, has: $0.scalars.count - ranges.missingCount(sorted: $0.scalars)) }
    }
}

private struct BlockCoverage {
    let block: CharacterSetDefinition
    let has: Int
    var isComplete: Bool { has == block.scalars.count }
}

private struct BlockList: View {
    let ranges: ScalarRanges
    let coverage: [BlockCoverage]
    @State private var showsMissing: CharacterSetDefinition?

    var body: some View {
        List(coverage, id: \.block.id) { entry in
            Button { if !entry.isComplete { showsMissing = entry.block } } label: {
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text(entry.block.name)
                        Spacer()
                        Text("\(entry.has.plain) of \(entry.block.scalars.count.plain)").monospacedDigit().foregroundStyle(.secondary)
                        MissingArrow().opacity(entry.isComplete ? 0 : 1)
                    }
                    ProgressView(value: Double(entry.has), total: Double(max(entry.block.scalars.count, 1)))
                        .progressViewStyle(.linear)
                        .controlSize(.mini)
                        .padding(.trailing, 8)
                }
                .contentShape(.rect)
            }
            .buttonStyle(StillButtonStyle())
            .help(entry.isComplete ? "" : "Show the missing characters")
            .popover(item: Binding(
                get: { showsMissing?.id == entry.block.id ? showsMissing : nil },
                set: { if $0 != nil || showsMissing?.id == entry.block.id { showsMissing = $0 } }
            ), arrowEdge: .leading) { block in
                MissingCharacterList(missing: ranges.missing(sorted: block.scalars))
            }
        }
        .listStyle(.plain)
        .popoverListInsets(top: 3)
        .frame(width: 320, height: 420)
    }
}

private extension View {
    func popoverListInsets(top: CGFloat = 5, bottom: CGFloat = 5) -> some View {
        safeAreaPadding(.top, top).safeAreaPadding(.bottom, bottom)
    }
}

private struct OnlineOnlyNote: View {
    var body: some View {
        Text("Unknown: the font file is online only").font(.callout).foregroundStyle(.secondary)
    }
}
