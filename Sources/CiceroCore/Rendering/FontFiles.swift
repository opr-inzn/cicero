import CoreText
import Foundation
import Synchronization

enum FontFiles {
    static func ownFont(for face: FontFace, in list: [CTFontDescriptor]) -> (CTFont, CTFontDescriptor)? {
        let fromFile = descriptor(for: face, in: list)
        let descriptor = fromFile ?? installedDescriptor(named: face.postScriptName)
        let font = CTFontCreateWithFontDescriptor(descriptor, 0, nil)
        guard isOwn(font, for: face, file: ownFile(of: fromFile, for: face, in: list)) else { return nil }
        return (font, descriptor)
    }

    private static let remounted = Mutex([String: UUID]())

    static func volumeReturned(_ paths: Set<String>) {
        let event = UUID()
        remounted.withLock { pending in
            for path in paths { pending[path] = event }
        }
    }

    static func needsValidation(_ path: String) -> Bool {
        remounted.withLock { $0[path] != nil }
    }

    static func descriptors(at path: String) -> [CTFontDescriptor] {
        let event = remounted.withLock { $0[path] }
        let url = URL(fileURLWithPath: path, isDirectory: false)
        let list = CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor] ?? []
        guard let event else { return list }
        // After a forced unmount Core Text can return a descriptor for the old file with no readable glyphs.
        if let first = list.first, CTFontCopyTable(CTFontCreateWithFontDescriptor(first, 12, nil), CTFontTableTag(kCTFontTableCmap), []) != nil {
            remounted.withLock { pending in
                if pending[path] == event { pending[path] = nil }
            }
            return list
        }
        guard !Thread.isMainThread, Reachability.canReadFile(path), let data = try? Data(contentsOf: url) else { return [] }
        return CTFontManagerCreateFontDescriptorsFromData(data as CFData) as? [CTFontDescriptor] ?? []
    }

    static func descriptor(for face: FontFace, in descriptors: [CTFontDescriptor]) -> CTFontDescriptor? {
        guard !descriptors.isEmpty else { return nil }
        let index = face.id.index
        if index < descriptors.count, postScriptName(of: descriptors[index]) == face.postScriptName {
            return descriptors[index]
        }
        if let named = descriptors.first(where: { postScriptName(of: $0) == face.postScriptName }) {
            return named
        }
        return index < descriptors.count ? descriptors[index] : descriptors[0]
    }

    static func postScriptName(of descriptor: CTFontDescriptor) -> String? {
        CTFontDescriptorCopyAttribute(descriptor, kCTFontNameAttribute) as? String
    }

    static func fileURL(of descriptor: CTFontDescriptor) -> URL? {
        CTFontDescriptorCopyAttribute(descriptor, kCTFontURLAttribute) as? URL
    }

    static func ownFile(of descriptor: CTFontDescriptor?, for face: FontFace, in descriptors: [CTFontDescriptor]) -> URL? {
        guard let descriptor, face.id.index < descriptors.count else { return nil }
        return fileURL(of: descriptor)
    }

    static func isOwn(_ font: CTFont, for face: FontFace, file: URL?) -> Bool {
        CTFontCopyPostScriptName(font) as String == face.postScriptName
            // Fonts without a PostScript name get a made-up CoreText name that changes on each launch, so matching the file URL still finds them.
            || file != nil && CTFontCopyAttribute(font, kCTFontURLAttribute) as? URL == file
    }

    static func installedDescriptor(named postScriptName: String) -> CTFontDescriptor {
        CTFontCopyFontDescriptor(CTFontCreateWithName(postScriptName as CFString, 0, nil))
    }
}

extension CTFont {
    func glyph(for character: Character) -> CGGlyph? {
        var units = Array(String(character).utf16)
        var glyphs = [CGGlyph](repeating: 0, count: units.count)
        return CTFontGetGlyphsForCharacters(self, &units, &glyphs, units.count) && glyphs[0] != 0 ? glyphs[0] : nil
    }

    func glyph(for scalar: UInt32) -> CGGlyph? {
        Unicode.Scalar(scalar).flatMap { glyph(for: Character($0)) }
    }
}
