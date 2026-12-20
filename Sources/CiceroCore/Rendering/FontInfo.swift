import CoreText
import Foundation
import Synchronization

public struct FontInfo: Sendable {
    public let rows: [(label: String, value: String)]

    public init(rows: [(label: String, value: String)]) {
        self.rows = rows
    }

    private static let cache = Mutex<[CacheKey: FontInfo]>([:])

    private struct CacheKey: Hashable {
        let face: FaceID
        let generation: Int

        init(_ face: FontFace) {
            self.face = face.id
            generation = FontLoader.shared.generation(of: face.path)
        }
    }

    public static func cached(_ face: FontFace) -> FontInfo? {
        let key = CacheKey(face)
        return cache.withLock { $0[key] }
    }

    public static func read(_ face: FontFace) -> FontInfo {
        let cacheKey = CacheKey(face)
        // A file Core Text can't read, like one that's online only, gives the font it puts in its place.
        let font = FontLoader.shared.ownFont(face, size: 12)
        let names = font.flatMap { NameTable(CTFontCopyTable($0, CTFontTableTag(kCTFontTableName), []) as Data?) }
        func name(_ id: Int, _ key: CFString, else fallback: String? = nil) -> String? {
            guard let font else { return fallback }
            guard let names else { return (CTFontCopyName(font, key) as String?)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? fallback }
            return names.english(id)
        }
        func label(_ text: String, _ id: Int) -> String { names == nil ? text : String(localized: "\(text) (ID \(id))") }
        let axes = font == nil ? [] : FontLoader.shared.axes(of: face)
        func range(_ tag: String) -> String? {
            axes.first { $0.tag == tag && !$0.isHidden }.map { axis in
                [axis.minimum, axis.maximum].map { $0.formatted(.number.precision(.fractionLength(0...1)).grouping(.never)) }.joined(separator: "–")
            }
        }
        let rows: [(String, String?)] = [
            (label(String(localized: "Family"), 1), name(1, kCTFontFamilyNameKey, else: face.familyName)),
            (label(String(localized: "Style"), 2), name(2, kCTFontSubFamilyNameKey, else: face.styleName)),
            (String(localized: "Typographic Family (ID 16)"), names?.english(16)),
            (String(localized: "Typographic Style (ID 17)"), names?.english(17)),
            (label(String(localized: "Full Name"), 4), name(4, kCTFontFullNameKey, else: face.fullName)),
            (label(String(localized: "PostScript Name"), 6), name(6, kCTFontPostScriptNameKey, else: face.postScriptName)),
            (label(String(localized: "Version"), 5), name(5, kCTFontVersionNameKey, else: face.version).map(FontFace.displayVersion)),
            (label(String(localized: "Designer"), 9), name(9, kCTFontDesignerNameKey)),
            (label(String(localized: "Manufacturer"), 8), name(8, kCTFontManufacturerNameKey, else: face.manufacturer)),
            (String(localized: "Vendor ID"), face.vendorID),
            (String(localized: "Weight"), range("wght")),
            (String(localized: "Width"), range("wdth")),
            (String(localized: "Slant"), range("slnt")),
            (String(localized: "Italic"), range("ital")),
            (String(localized: "Optical Size"), range("opsz")),
            (String(localized: "Glyphs"), font.map { CTFontGetGlyphCount($0).plain }),
            (String(localized: "Format"), format(of: face, font: font)),
            (String(localized: "Embedding"), face.embedding?.title),
            (label(String(localized: "Copyright"), 0), name(0, kCTFontCopyrightNameKey)),
        ]
        let info = FontInfo(rows: rows.compactMap { label, value in
            guard let value, !value.isEmpty else { return nil }
            return (label, value)
        })
        guard font != nil, !Reachability.isOnlineOnly(face.path) else { return info }
        cache.withLock { cache in
            if cache.count >= 500 { cache.removeAll() }
            cache[cacheKey] = info
        }
        return info
    }

    private static func format(of face: FontFace, font: CTFont?) -> String {
        let format = FontFormat.of(path: face.path)
        guard let font, let list = CTFontCopyAvailableTables(font, []) else { return format.title }
        let tags = Set((0..<CFArrayGetCount(list)).map { index in
            let tag = UInt32(truncatingIfNeeded: UInt(bitPattern: CFArrayGetValueAtIndex(list, index)))
            return String(decoding: [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: tag >> $0) }, as: UTF8.self)
        })
        var outlines = [("glyf", FontFormat.openTypeTrueType.title), ("CFF ", FontFormat.openTypePostScript.title),
                        ("CFF2", "\(FontFormat.openTypePostScript.title) (CFF2)")].filter { tags.contains($0.0) }.map(\.1)
        if outlines.isEmpty, let bitmap = ["sbix", "CBDT", "EBDT", "bdat"].first(where: tags.contains) { outlines = ["Bitmap (\(bitmap))"] }
        guard !outlines.isEmpty else { return format.title }
        return (outlines + (format == .collection ? [format.title] : [])).joined(separator: ", ")
    }
}
