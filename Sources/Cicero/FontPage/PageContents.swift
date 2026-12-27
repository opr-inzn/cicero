import CiceroCore
import CoreText

nonisolated struct PageContent: Sendable {
    let ligatures: [LigatureGroup]
    let glyphs: [GlyphSection]
    let glyphCount: Int
    let alternateCount: Int
    let ligatureCharacters: [CGGlyph: UInt32]
    let alternates: [UInt32: [FeatureAlternate]]
    // Glyphs are by ID, and a new version of the file can give those IDs to other glyphs.
    let generation: Int

    init(ligatures: [LigatureGroup], glyphs: [GlyphSection], alternates: [UInt32: [FeatureAlternate]], font: CTFont, isOwnFont: Bool, generation: Int) {
        self.alternates = alternates
        self.generation = generation
        let made = Set(ligatures.flatMap { $0.ligatures.map(\.glyph) })
        var characters: [CGGlyph: UInt32] = [:]
        var listed: Set<UInt32> = []
        var ownGlyphs: Set<CGGlyph> = []
        for section in made.isEmpty ? [] : glyphs.reversed() {
            for scalar in section.scalars.reversed() {
                guard let character = Unicode.Scalar(scalar) else { continue }
                var units = Array(String(Character(character)).utf16)
                var glyph = [CGGlyph](repeating: 0, count: units.count)
                guard CTFontGetGlyphsForCharacters(font, &units, &glyph, units.count), made.contains(glyph[0]) else { continue }
                if section.group == .ligatures || character.properties.name?.contains("LIGATURE") == true || character.properties.generalCategory == .privateUse {
                    characters[glyph[0]] = scalar
                    listed.insert(scalar)
                } else {
                    ownGlyphs.insert(glyph[0])
                }
            }
        }
        let kept = ownGlyphs.subtracting(characters.keys)
        self.ligatures = kept.isEmpty ? ligatures : ligatures.compactMap { group in
            let left = group.ligatures.filter { !kept.contains($0.glyph) }
            return left.isEmpty ? nil : LigatureGroup(tag: group.tag, ligatures: left, script: group.script)
        }
        let sections = listed.isEmpty ? glyphs : glyphs.compactMap { section in
            let left = section.scalars.filter { !listed.contains($0) }
            return left.isEmpty && section.glyphs.isEmpty ? nil : GlyphSection(group: section.group, scalars: left, glyphs: section.glyphs)
        }
        ligatureCharacters = characters
        var shown = Set(self.ligatures.flatMap { $0.ligatures.map(\.glyph) }), choices = 0
        for section in sections {
            for run in section.runs(alternates: { alternates[$0] ?? [] }) {
                for cell in run {
                    switch cell {
                    case .character(let scalar):
                        if let glyph = Self.glyph(of: scalar, in: font) { shown.insert(glyph) }
                    case .feature(let glyph):
                        shown.insert(glyph.glyph)
                        if glyph.featureTags.contains(where: Self.isChoice) { choices += 1 }
                    case .alternate(let alternate):
                        shown.insert(alternate.glyph)
                        if alternate.allFeatures.contains(where: Self.isChoice) { choices += 1 }
                    case .glyph(let glyph):
                        shown.insert(glyph)
                    }
                }
            }
        }
        let others = !isOwnFont ? [] : (0 ..< CTFontGetGlyphCount(font)).compactMap { CGGlyph(exactly: $0) }.filter { !shown.contains($0) }
        self.glyphs = others.isEmpty ? sections : sections + [GlyphSection(group: .otherGlyphs, scalars: [], others: others)]
        glyphCount = shown.count + others.count
        alternateCount = choices
    }

    private static func glyph(of scalar: UInt32, in font: CTFont) -> CGGlyph? {
        guard let character = Unicode.Scalar(scalar) else { return nil }
        var units = Array(String(Character(character)).utf16)
        var glyphs = [CGGlyph](repeating: 0, count: units.count)
        return CTFontGetGlyphsForCharacters(font, &units, &glyphs, units.count) ? glyphs[0] : nil
    }

    private static func isChoice(_ tag: String) -> Bool {
        FeatureAlternates.setRank(of: tag) != nil
    }

    func isCurrent(for face: FontFace) -> Bool {
        generation == FontLoader.shared.generation(of: face.path)
    }
}

final class PageContents {
    private let coverage: CoverageIndex
    private var ready: [FaceID: PageContent] = [:]
    private var recent: [FaceID] = []
    private var loading: [FaceID: (generation: Int, task: Task<PageContent, Never>)] = [:]
    private static let kept = 24

    init(coverage: CoverageIndex) {
        self.coverage = coverage
    }

    func content(of face: FontFace) -> PageContent? {
        ready[face.id].flatMap { $0.isCurrent(for: face) ? $0 : nil }
    }

    func prepare(_ face: FontFace) {
        if content(of: face) == nil { _ = task(for: face) }
    }

    func content(loading face: FontFace) async -> PageContent {
        if let content = content(of: face) {
            keep(content, for: face.id)
            return content
        }
        return await task(for: face).value
    }

    private func task(for face: FontFace) -> Task<PageContent, Never> {
        let version = FontLoader.shared.generation(of: face.path)
        if let under = loading[face.id], under.generation == version { return under.task }
        loading[face.id]?.task.cancel()
        let coverage = coverage
        let task = Task {
            let content = await Self.read(face, version: version, coverage: coverage)
            guard !Task.isCancelled, loading[face.id]?.generation == version else { return content }
            loading[face.id] = nil
            keep(content, for: face.id)
            return content
        }
        loading[face.id] = (version, task)
        return task
    }

    func forget(paths: Set<String>) {
        guard !paths.isEmpty else { return }
        for (id, entry) in loading where paths.contains(id.path) {
            entry.task.cancel()
            loading[id] = nil
        }
        for id in recent where paths.contains(id.path) { ready[id] = nil }
        recent.removeAll { paths.contains($0.path) }
    }

    private func keep(_ content: PageContent, for id: FaceID) {
        guard !FontLoader.shared.failedPaths.contains(id.path) else { return }
        ready[id] = content
        recent.removeAll { $0 == id }
        recent.append(id)
        if recent.count > Self.kept { ready[recent.removeFirst()] = nil }
    }

    @concurrent
    private static func read(_ face: FontFace, version: Int, coverage: CoverageIndex) async -> PageContent {
        let ownFont = FontLoader.shared.ownFont(face, size: 12)
        let font = ownFont ?? FontLoader.shared.font(face, size: 12)
        let empty = EmptyGlyphs(font: font)
        async let coverageScalars = coverage.coverage(computing: face).scalars
        let gsub = PageSubstitutions.readGSUB(ownFont: ownFont)
        let scalars = await coverageScalars
        let substitutions = PageSubstitutions.resolve(gsub, ownFont: ownFont, font: font, coverage: scalars)
        let (featureGlyphs, listed) = FeatureAlternates.listed(features: substitutions.features, alternates: substitutions.alternates, leavingOut: empty.contains)
        // Small capitals an older font keeps in private use too are listed as small capitals, not again as characters.
        let smallCaps = GlyphSection.privateUse(in: font, coverage: scalars,
                                                drawing: Set(featureGlyphs.filter { $0.group == .smallCaps }.map(\.glyph)))
        let drawn = LigatureGroup.byScript(substitutions.ligatures).compactMap { group in
            let left = group.ligatures.filter { !empty.contains($0.glyph) }
            return left.isEmpty ? nil : LigatureGroup(tag: group.tag, ligatures: left, script: group.script)
        }
        let sections = GlyphSection.sections(for: scalars, features: featureGlyphs,
                                             privateUse: substitutions.privateUse,
                                             leavingOut: { smallCaps.contains($0) || EmptyGlyphs.isInvisible($0) && empty.drawsNothing(for: $0) })
        return PageContent(ligatures: drawn, glyphs: sections, alternates: listed, font: font, isOwnFont: ownFont != nil, generation: version)
    }
}

final class PageFeatures {
    private var ready: [FileFace: [FontFeatureGroup]] = [:]
    private var recent: [FileFace] = []
    private var loading: [FileFace: Task<[FontFeatureGroup], Never>] = [:]
    private static let kept = 64

    func features(of face: FontFace) -> [FontFeatureGroup]? {
        ready[FileFace(face)]
    }

    func features(ensuring face: FontFace) -> [FontFeatureGroup]? {
        let key = FileFace(face)
        if let groups = ready[key] {
            if recent.last != key { keep(groups, for: key) }
            return groups
        }
        guard !FontLoader.shared.wouldWait(for: face.path) else { return nil }
        loading[key]?.cancel()
        loading[key] = nil
        let groups = FontFeatureGroup.load(for: face)
        keep(groups, for: key)
        return groups
    }

    func prepare(_ face: FontFace) {
        if features(of: face) == nil { _ = task(for: face) }
    }

    func features(loading face: FontFace) async -> [FontFeatureGroup] {
        if let groups = features(of: face) { return groups }
        return await task(for: face).value
    }

    private func task(for face: FontFace) -> Task<[FontFeatureGroup], Never> {
        let key = FileFace(face)
        if let under = loading[key] { return under }
        let task = Task {
            let features = await Task.detached(priority: .userInitiated) { FontFeatureGroup.load(for: face) }.value
            if !Task.isCancelled, loading[key] != nil {
                loading[key] = nil
                keep(features, for: key)
            }
            return features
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
        for key in recent where paths.contains(key.id.path) { ready[key] = nil }
        recent.removeAll { paths.contains($0.id.path) }
    }

    private func keep(_ groups: [FontFeatureGroup], for key: FileFace) {
        guard !FontLoader.shared.failedPaths.contains(key.id.path) else { return }
        guard !groups.isEmpty || !FontLoader.shared.wouldWait(for: key.id.path) else { return }
        ready[key] = groups
        recent.removeAll { $0 == key }
        recent.append(key)
        if recent.count > Self.kept { ready[recent.removeFirst()] = nil }
    }
}
