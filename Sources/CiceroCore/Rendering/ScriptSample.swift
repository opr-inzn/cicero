import CoreText
import Foundation
import Synchronization

struct ScriptSample: Hashable, Sendable {
    let short: String
    let long: String

    static let minimumLetters = 20

    static func isNeeded(for text: String, has: (Unicode.Scalar) -> Bool) -> Bool {
        var hasLetters = false
        for scalar in text.unicodeScalars where scalar.properties.isAlphabetic {
            if has(scalar) { return false }
            hasLetters = true
        }
        return hasLetters
    }

    init?(characters: ScalarRanges, currentBySpeakers: [Language], drawsNothing: (UInt32) -> Bool) {
        var lettersByScript: [String: Int] = [:]
        for range in characters.ranges {
            for value in range {
                guard let scalar = Unicode.Scalar(value), Self.isLetter(scalar), let script = UnicodeScripts.script(of: value) else { continue }
                lettersByScript[script, default: 0] += 1
            }
        }
        guard lettersByScript.values.contains(where: { $0 >= Self.minimumLetters }) else {
            guard let symbols = Self.symbols(of: characters, drawsNothing: drawsNothing) else { return nil }
            short = String(String.UnicodeScalarView(symbols.prefix(4)))
            long = String(String.UnicodeScalarView(symbols))
            return
        }
        let scripts = lettersByScript.filter { $0.key != "Latin" && $0.value >= Self.minimumLetters }
        guard let script = scripts.max(by: { ($0.value, $1.key) < ($1.value, $0.key) })?.key else { return nil }
        var names: [String] = []
        for language in currentBySpeakers {
            // Without the comma some names end in, like Punjabi's "ਪੰਜਾਬੀ,".
            guard let name = language.autonym?.trimmingCharacters(in: .punctuationCharacters.union(.whitespaces)), !name.isEmpty,
                  !names.contains(name),
                  name.unicodeScalars.allSatisfy({ $0.properties.isWhitespace || characters.contains($0.value) }),
                  name.unicodeScalars.contains(where: { UnicodeScripts.script(of: $0.value) == script })
            else { continue }
            names.append(name)
            if names.count == 3 { break }
        }
        if let first = names.first {
            short = first
            long = names.joined(separator: " ")
            return
        }
        var letters: [Unicode.Scalar] = []
        for range in characters.ranges {
            for value in range where letters.count < 24 {
                guard let scalar = Unicode.Scalar(value), Self.isLetter(scalar), UnicodeScripts.script(of: value) == script else { continue }
                letters.append(scalar)
            }
        }
        guard !letters.isEmpty else { return nil }
        short = String(String.UnicodeScalarView(letters.prefix(4)))
        long = String(String.UnicodeScalarView(letters))
    }

    private static func isLetter(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .otherLetter: true
        default: false
        }
    }

    private static func symbols(of characters: ScalarRanges, drawsNothing: (UInt32) -> Bool) -> [Unicode.Scalar]? {
        let blocks = UnicodeBlock.all
        var block = 0
        var found: [(block: Int, count: Int, first: [Unicode.Scalar])] = []
        for range in characters.ranges {
            for value in range {
                // Placeholders, not symbols: fonts carry the dotted circle ◌ for marks to sit on.
                guard value != 0x25CC, value != 0xFFFC, value != 0xFFFD, let scalar = Unicode.Scalar(value) else { continue }
                switch scalar.properties.generalCategory {
                case .otherSymbol, .mathSymbol, .privateUse, .openPunctuation, .closePunctuation: break
                default: continue
                }
                guard !drawsNothing(value) else { continue }
                while block < blocks.count, blocks[block].range.upperBound < value { block += 1 }
                guard block < blocks.count, blocks[block].range.contains(value) else { continue }
                if found.last?.block != block { found.append((block, 0, [])) }
                found[found.count - 1].count += 1
                if found[found.count - 1].first.count < 24 { found[found.count - 1].first.append(scalar) }
            }
        }
        return found.filter { $0.count >= 4 && blocks[$0.block].range.lowerBound > 0xFF }
            .max(by: { ($0.count, $1.block) < ($1.count, $0.block) })?.first
    }
}

public final class ScriptSamples: Sendable {
    private let languages: LanguageCatalog
    private let samples = Mutex<[FaceID: (generation: Int, sample: ScriptSample?)]>([:])
    private static let cacheLimit = 4096

    public init(languages: LanguageCatalog) {
        self.languages = languages
    }

    public func text(_ text: String, for face: FontFace, long: Bool = false, cached: Bool = true, font: CTFont? = nil) -> String {
        guard !FontLoader.shared.wouldWait(for: face.path) else { return text }
        let generation = FontLoader.shared.generation(of: face.path)
        let font = font ?? FontLoader.shared.font(face, size: 12, cached: cached)
        guard ScriptSample.isNeeded(for: text, has: { font.glyph(for: Character($0)) != nil }),
              let sample = sample(for: face, generation: generation, font: font)
        else { return text }
        return long ? sample.long : sample.short
    }

    private func sample(for face: FontFace, generation: Int, font: CTFont) -> ScriptSample? {
        if let known = samples.withLock({ $0[face.id] }), known.generation == generation { return known.sample }
        let sample = ScriptSample(characters: CharacterMap.characters(of: font), currentBySpeakers: languages.currentBySpeakers,
                                  drawsNothing: EmptyGlyphs(font: font).contains(character:))
        samples.withLock {
            if $0.count >= Self.cacheLimit { $0.removeAll(keepingCapacity: true) }
            $0[face.id] = (generation, sample)
        }
        return sample
    }
}
