import CoreText
import Foundation

enum LetterShapes {
    private static let serif: CGFloat = 0.3
    private static let plain: CGFloat = 0.12

    static func classification(of font: CTFont) -> Classification? {
        // Before the I and l: monospaced styles give both serifs to tell them apart.
        if isMonospaced(font) { return .monospaced }
        let slant = tan(-CTFontGetSlantAngle(font) * .pi / 180)
        switch (Reading(font, "I", slant: slant), Reading(font, "l", slant: slant)) {
        case (.measured(let i), .measured(let l)):
            // Both letters must agree: Verdana's I has serifs and its l none.
            if i.foot > serif && i.head > serif && l.foot > serif { return .serif }
            // A sans serif l may end in a tail to one side, but not in a foot to both.
            if i.reach < plain && l.foot < plain { return .sansSerif }
        case (.measured(let i), .missing):
            if i.foot > serif && i.head > serif { return .serif }
            if i.reach < plain { return .sansSerif }
        case (.missing, .measured(let l)):
            if l.foot > serif { return .serif }
            if l.reach < plain { return .sansSerif }
        case (.missing, .missing):
            if isSymbol(font) { return .symbol }
        default:
            break
        }
        return nil
    }

    private static func isSymbol(_ font: CTFont) -> Bool {
        var letters = 0
        var symbols = 0
        for range in CharacterMap.characters(of: font).ranges {
            if isPrivateUse(range) {
                symbols += Int(range.upperBound - range.lowerBound) + 1
                continue
            }
            for value in range {
                guard let scalar = Unicode.Scalar(value) else { continue }
                let properties = scalar.properties
                if properties.isWhitespace || properties.generalCategory == .control { continue }
                if properties.isAlphabetic {
                    letters += 1
                    if letters >= 10 { return false }
                } else {
                    switch properties.generalCategory {
                    case .mathSymbol, .currencySymbol, .modifierSymbol, .otherSymbol, .privateUse:
                        symbols += 1
                    default:
                        break
                    }
                }
            }
        }
        return symbols >= 10 && symbols >= letters * 3
    }

    private static func isPrivateUse(_ range: ClosedRange<UInt32>) -> Bool {
        range.lowerBound >= 0xE000 && range.upperBound <= 0xF8FF
            || range.lowerBound >= 0xF0000 && range.upperBound <= 0xFFFFD
            || range.lowerBound >= 0x100000 && range.upperBound <= 0x10FFFD
    }

    static func isMonospaced(_ font: CTFont) -> Bool {
        func drawn(_ characters: [Character]) -> [CGGlyph]? {
            let glyphs = characters.compactMap { character -> CGGlyph? in
                guard let glyph = font.glyph(for: character), let path = CTFontCreatePathForGlyph(font, glyph, nil),
                      !path.boundingBoxOfPath.isEmpty else { return nil }
                return glyph
            }
            return glyphs.count == characters.count ? glyphs : nil
        }
        // W too, as fonts in three widths have i and m alike, and drawn ones only, as an unfinished font's undrawn letters are all as wide.
        guard var glyphs = drawn(["i", "m", "W"]) ?? drawn(["I", "M", "W"]) else { return false }
        var advances = [CGSize](repeating: .zero, count: glyphs.count)
        CTFontGetAdvancesForGlyphs(font, .horizontal, &glyphs, &advances, glyphs.count)
        let widths = advances.map(\.width)
        return widths[0] > 0 && widths.max()! - widths.min()! < widths[0] * 0.001
    }

    private enum Reading {
        case measured(Letter)
        case missing
        case unclear

        init(_ font: CTFont, _ character: Character, slant: CGFloat) {
            if font.glyph(for: character) == nil {
                self = .missing
            } else if let letter = Letter(font, character, slant: slant) {
                self = .measured(letter)
            } else {
                self = .unclear
            }
        }
    }

    private struct Letter {
        var foot: CGFloat
        var head: CGFloat
        var reach: CGFloat

        init?(_ font: CTFont, _ character: Character, slant: CGFloat) {
            var scale = CGAffineTransform(scaleX: 1000 / CTFontGetSize(font), y: 1000 / CTFontGetSize(font))
            guard let glyph = font.glyph(for: character), let path = CTFontCreatePathForGlyph(font, glyph, &scale) else { return nil }
            let box = path.boundingBoxOfPath
            guard box.height > 50, box.width > 0 else { return nil }
            let outline = Outline(path.flattened(threshold: 1))
            // A stem, or a stem drawn in two overlapping parts. An outline or inline letter has more.
            guard outline.contours <= 2 else { return nil }
            func y(_ fraction: CGFloat) -> CGFloat { box.minY + box.height * fraction }

            guard let (stem, width, lean) = outline.straightStem(in: box) else { return nil }
            guard abs(lean - slant) < 0.12 else { return nil }

            func overhang(_ fractions: [CGFloat]) -> (left: CGFloat, right: CGFloat) {
                var left: CGFloat = 0, right: CGFloat = 0
                for fraction in fractions {
                    let shift = (y(fraction) - y(0.5)) * lean
                    let here = (stem.lowerBound + shift)...(stem.upperBound + shift)
                    guard let run = outline.runs(at: y(fraction)).first(where: { $0.overlaps(here) }) else { continue }
                    left = max(left, (here.lowerBound - run.lowerBound) / width)
                    right = max(right, (run.upperBound - here.upperBound) / width)
                }
                return (left, right)
            }
            let foot = overhang([0.01, 0.02, 0.035, 0.05])
            let head = overhang([0.99, 0.98, 0.965, 0.95])
            self.foot = min(foot.left, foot.right)
            self.head = min(head.left, head.right)
            reach = max(foot.left, foot.right, head.left, head.right)
        }
    }

    struct Outline {
        private struct Edge {
            var from: CGPoint
            var to: CGPoint
        }

        private var edges: [Edge] = []
        private(set) var contours = 0

        init(_ path: CGPath) {
            var start = CGPoint.zero, current = CGPoint.zero
            var edges: [Edge] = []
            var contours = 0
            func line(to point: CGPoint) {
                if point.y != current.y { edges.append(Edge(from: current, to: point)) }
                current = point
            }
            path.applyWithBlock { element in
                let element = element.pointee
                switch element.type {
                case .moveToPoint:
                    line(to: start)
                    start = element.points[0]
                    current = start
                    contours += 1
                case .addLineToPoint:
                    line(to: element.points[0])
                case .closeSubpath:
                    line(to: start)
                default:
                    break
                }
            }
            line(to: start)
            self.edges = edges
            self.contours = contours
        }

        func straightStem(in box: CGRect) -> (ClosedRange<CGFloat>, CGFloat, CGFloat)? {
            let stem = ([0.3, 0.5, 0.7] as [CGFloat]).compactMap { fraction -> ClosedRange<CGFloat>? in
                let runs = self.runs(at: box.minY + box.height * fraction)
                return runs.count == 1 ? runs[0] : nil
            }
            guard stem.count == 3 else { return nil }
            let widths = stem.map { $0.upperBound - $0.lowerBound }
            let width = widths[1]
            guard widths.min()! > 0, widths.max()! / widths.min()! < 1.3, width < box.height * 0.4 else { return nil }
            let centers = stem.map { ($0.lowerBound + $0.upperBound) / 2 }
            guard abs(centers[1] - (centers[0] + centers[2]) / 2) < width * 0.15 else { return nil }
            let lean = (centers[2] - centers[0]) / (box.height * 0.4)
            return (stem[1], width, lean)
        }

        func runs(at y: CGFloat) -> [ClosedRange<CGFloat>] {
            var crossings: [(x: CGFloat, winding: Int)] = []
            for edge in edges {
                let (low, high) = edge.from.y < edge.to.y ? (edge.from.y, edge.to.y) : (edge.to.y, edge.from.y)
                guard y >= low, y < high else { continue }
                let x = edge.from.x + (y - edge.from.y) * (edge.to.x - edge.from.x) / (edge.to.y - edge.from.y)
                crossings.append((x, edge.to.y > edge.from.y ? 1 : -1))
            }
            crossings.sort { $0.x < $1.x }
            var runs: [ClosedRange<CGFloat>] = []
            var winding = 0
            var begin: CGFloat = 0
            for crossing in crossings {
                let before = winding
                winding += crossing.winding
                if before == 0, winding != 0 { begin = crossing.x }
                guard before != 0, winding == 0 else { continue }
                // Overlapping contours can leave a hairline between their runs.
                if let last = runs.last, begin - last.upperBound < 1 {
                    runs[runs.count - 1] = last.lowerBound...crossing.x
                } else {
                    runs.append(begin...crossing.x)
                }
            }
            return runs
        }
    }
}
