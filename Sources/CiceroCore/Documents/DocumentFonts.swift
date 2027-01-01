import CoreGraphics
import CoreText
import Foundation

public struct DocumentFont: Hashable, Codable, Sendable {
    public var postScriptName: String?
    public var family: String?
    public var style: String?
    public var isEmbedded: Bool?

    public init(postScriptName: String? = nil, family: String? = nil, style: String? = nil, isEmbedded: Bool? = nil) {
        self.postScriptName = postScriptName
        self.family = family
        self.style = style
        self.isEmbedded = isEmbedded
    }

    public var displayName: String {
        if let family, let style { return "\(family) \(style)" }
        return family ?? postScriptName ?? String(localized: "Unnamed Font")
    }
}

public enum DocumentFonts {
    public enum Failure: Error, Equatable {
        case unreadable
        case unsupported
    }

    public static let fileExtensions: Set<String> = ["pdf", "ai", "idml", "indd", "indt", "psd", "psb"]

    public static func read(_ url: URL) throws -> [DocumentFont] {
        let fonts: [DocumentFont]
        switch url.pathExtension.lowercased() {
        case "pdf":
            fonts = try pdf(url)
        case "ai":
            // An Illustrator file saved with PDF compatibility is a PDF. Its XMP lists the fonts either way.
            fonts = ((try? pdf(url)) ?? []) + xmp(try data(url))
        case "idml":
            fonts = try idml(url)
        case "indd", "indt":
            fonts = xmp(try data(url))
        case "psd", "psb":
            fonts = try photoshop(try data(url))
        default:
            throw Failure.unsupported
        }
        return unique(fonts)
    }

    private static func data(_ url: URL) throws -> Data {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { throw Failure.unreadable }
        return data
    }

    static func unique(_ fonts: [DocumentFont]) -> [DocumentFont] {
        var result: [DocumentFont] = []
        var index: [String: Int] = [:]
        for font in fonts {
            let key = (font.postScriptName ?? "\(font.family ?? "")|\(font.style ?? "")").lowercased()
            guard key != "|" else { continue }
            if let at = index[key] {
                result[at].family = result[at].family ?? font.family
                result[at].style = result[at].style ?? font.style
                if font.isEmbedded == true { result[at].isEmbedded = true }
            } else {
                index[key] = result.count
                result.append(font)
            }
        }
        return result
    }

    // MARK: PDF

    static func pdf(_ url: URL) throws -> [DocumentFont] {
        guard let document = CGPDFDocument(url as CFURL) else { throw Failure.unreadable }
        guard !document.isEncrypted || document.unlockWithPassword("") else { throw Failure.unreadable }
        var fonts: [DocumentFont] = []
        visitPDFFonts(in: document) { font in
            if let entry = PDFFontCollector.font(font) { fonts.append(entry) }
        }
        return fonts
    }

    static func visitPDFFonts(in document: CGPDFDocument, _ visit: (CGPDFDictionaryRef) -> Void) {
        var seen = Set<Int>()
        func visitResources(of first: CGPDFDictionaryRef) {
            var waiting = [first]
            while let owner = waiting.popLast() { waiting += visitFonts(of: owner).reversed() }
        }
        func visitFonts(of owner: CGPDFDictionaryRef) -> [CGPDFDictionaryRef] {
            var found: CGPDFDictionaryRef?
            guard CGPDFDictionaryGetDictionary(owner, "Resources", &found), let resources = found,
                  seen.insert(unsafeBitCast(resources, to: Int.self)).inserted, seen.count < 10_000
            else { return [] }
            var fontDictionary: CGPDFDictionaryRef?
            if CGPDFDictionaryGetDictionary(resources, "Font", &fontDictionary), let fontDictionary {
                var fontEntries: [CGPDFDictionaryRef] = []
                CGPDFDictionaryApplyBlock(fontDictionary, { _, object, _ in
                    var font: CGPDFDictionaryRef?
                    if CGPDFObjectGetValue(object, .dictionary, &font), let font { fontEntries.append(font) }
                    return true
                }, nil)
                for font in fontEntries { visit(font) }
            }
            var objects: CGPDFDictionaryRef?
            guard CGPDFDictionaryGetDictionary(resources, "XObject", &objects), let objects else { return [] }
            var forms: [CGPDFDictionaryRef] = []
            CGPDFDictionaryApplyBlock(objects, { _, object, _ in
                var stream: CGPDFStreamRef?, subtype: UnsafePointer<CChar>?
                if CGPDFObjectGetValue(object, .stream, &stream), let stream, let dictionary = CGPDFStreamGetDictionary(stream),
                   CGPDFDictionaryGetName(dictionary, "Subtype", &subtype), let subtype, String(cString: subtype) == "Form" {
                    forms.append(dictionary)
                }
                return true
            }, nil)
            return forms
        }
        for number in stride(from: 1, through: document.numberOfPages, by: 1) {
            guard let page = document.page(at: number)?.dictionary else { continue }
            visitResources(of: resourcesOwner(of: page))
            var annotations: CGPDFArrayRef?
            if CGPDFDictionaryGetArray(page, "Annots", &annotations), let annotations {
                for index in 0..<CGPDFArrayGetCount(annotations) {
                    var annotation: CGPDFDictionaryRef?, appearances: CGPDFDictionaryRef?, normal: CGPDFStreamRef?
                    if CGPDFArrayGetDictionary(annotations, index, &annotation), let annotation,
                       CGPDFDictionaryGetDictionary(annotation, "AP", &appearances), let appearances,
                       CGPDFDictionaryGetStream(appearances, "N", &normal), let normal,
                       let dictionary = CGPDFStreamGetDictionary(normal) {
                        visitResources(of: dictionary)
                    }
                }
            }
        }
    }

    static func resourcesOwner(of page: CGPDFDictionaryRef) -> CGPDFDictionaryRef {
        var owner = page
        var resources: CGPDFDictionaryRef?
        var parent: CGPDFDictionaryRef?
        // A page can leave out its Resources and inherit them from a Pages node above it.
        for _ in 0..<64 where !CGPDFDictionaryGetDictionary(owner, "Resources", &resources) {
            guard CGPDFDictionaryGetDictionary(owner, "Parent", &parent), let parent else { break }
            owner = parent
        }
        return owner
    }

    static func withoutSubsetTag(_ name: String) -> String {
        let parts = name.split(separator: "+", maxSplits: 1)
        guard parts.count == 2, parts[0].count == 6, parts[0].allSatisfy({ $0.isASCII && $0.isUppercase }) else { return name }
        return String(parts[1])
    }

    // MARK: IDML

    static func idml(_ url: URL) throws -> [DocumentFont] {
        let fonts = try unzip(url, ["Resources/Fonts.xml"])
        guard !fonts.isEmpty else { throw Failure.unreadable }
        // Fonts.xml lists every style of each family the document uses, not only the styles it applies.
        let applied = (try? unzip(url, ["Resources/Styles.xml", "Stories/*.xml", "Spreads/*.xml", "MasterSpreads/*.xml"])) ?? Data()
        return idmlFonts(fonts, applying: applied)
    }

    private static let unzipLimit = 32 * 1024 * 1024

    private static func unzip(_ url: URL, _ members: [String]) throws -> Data {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        let name = url.lastPathComponent.replacingOccurrences(of: "[", with: "[[]")
            .replacingOccurrences(of: "*", with: "[*]").replacingOccurrences(of: "?", with: "[?]")
        // To standard output, so nothing in the archive is written anywhere.
        process.arguments = ["-p", url.deletingLastPathComponent().appendingPathComponent(name, isDirectory: false).path] + members
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { throw Failure.unreadable }
        let reader = output.fileHandleForReading
        var data = Data()
        while let chunk = try? reader.read(upToCount: 65_536), !chunk.isEmpty {
            if data.count + chunk.count > Self.unzipLimit {
                try? reader.close()
                process.terminate()
                process.waitUntilExit()
                throw Failure.unreadable
            }
            data.append(chunk)
        }
        try? reader.close()
        process.waitUntilExit()
        guard process.terminationStatus == 0 || process.terminationStatus == 11 else { throw Failure.unreadable }
        return data
    }

    static func idmlFonts(_ fonts: Data, applying applied: Data) -> [DocumentFont] {
        let reader = ElementReader()
        reader.parse(fonts)
        let listed = reader.elements.compactMap { attributes -> DocumentFont? in
            let font = DocumentFont(
                postScriptName: attributes["PostScriptName"].flatMap(nonEmpty),
                family: attributes["FontFamily"].flatMap(nonEmpty),
                style: attributes["FontStyleName"].flatMap(nonEmpty)
            )
            return font.postScriptName == nil && font.family == nil ? nil : font
        }
        let usage = IDMLUsageReader.read(applied)
        guard !usage.families.isEmpty else { return listed }
        return listed.filter { font in
            guard let family = font.family, usage.families.contains(family) else { return false }
            if usage.wholeFamilies.contains(family) { return true }
            guard let style = font.style else { return true }
            return usage.pairs.contains(IDMLUsageReader.Pair(family: family, style: style))
                || usage.orphanStyles.contains(style)
        }
    }

    private final class IDMLUsageReader: NSObject, XMLParserDelegate {
        struct Pair: Hashable {
            var family: String
            var style: String
        }

        struct Frame {
            var inheritedFamily: String?
            var ownFamily: String?
            var ownStyle: String?
            var effectiveFamily: String? { ownFamily ?? inheritedFamily }
        }

        var families = Set<String>()
        var wholeFamilies = Set<String>()
        var pairs = Set<Pair>()
        var orphanStyles = Set<String>()
        private var stack: [Frame] = []
        private var inAppliedFont = false
        private var appliedText = ""

        static func read(_ data: Data) -> IDMLUsageReader {
            let reader = IDMLUsageReader()
            guard !data.isEmpty else { return reader }
            let raw = String(decoding: data, as: UTF8.self)
            // unzip -p concatenates multiple XML files, so parse each document on its own so one bad file doesn't stop the rest.
            let parts = raw.split(separator: "<?xml", omittingEmptySubsequences: true)
            for part in parts {
                let stripped = String(part).replacing(#/^[^>]*\?>/#, with: "").replacing(#/<\?[^?]*\?>/#, with: "")
                let wrapped = "<idml-root>\(stripped)</idml-root>"
                reader.stack.removeAll()
                reader.inAppliedFont = false
                reader.appliedText = ""
                let parser = XMLParser(data: Data(wrapped.utf8))
                parser.delegate = reader
                parser.parse()
            }
            return reader
        }

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                    qualifiedName qName: String?, attributes attributeDict: [String: String]) {
            if elementName == "AppliedFont" {
                inAppliedFont = true
                appliedText = ""
                return
            }
            let style = attributeDict["FontStyle"].flatMap { $0.isEmpty ? nil : $0 }
            stack.append(Frame(inheritedFamily: stack.last?.effectiveFamily, ownFamily: nil, ownStyle: style))
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if inAppliedFont { appliedText += string }
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
            if elementName == "AppliedFont" {
                inAppliedFont = false
                let family = appliedText.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !family.isEmpty else { return }
                families.insert(family)
                // AppliedFont sits inside <Properties>, whose parent carries the element's FontStyle attribute.
                let ownerIndex = stack.count >= 2 ? stack.count - 2 : stack.count - 1
                if ownerIndex >= 0 {
                    stack[ownerIndex].ownFamily = family
                    if let style = stack[ownerIndex].ownStyle {
                        pairs.insert(Pair(family: family, style: style))
                    } else {
                        wholeFamilies.insert(family)
                    }
                } else {
                    wholeFamilies.insert(family)
                }
                return
            }
            guard let frame = stack.popLast() else { return }
            if let style = frame.ownStyle, frame.ownFamily == nil {
                if let inherited = frame.inheritedFamily {
                    pairs.insert(Pair(family: inherited, style: style))
                } else {
                    orphanStyles.insert(style)
                }
            }
        }
    }

    // MARK: XMP

    static func xmp(_ data: Data) -> [DocumentFont] {
        let start = Data("<x:xmpmeta".utf8), end = Data("</x:xmpmeta>".utf8)
        var from = data.startIndex
        // The first packet with fonts: an InDesign file can hold others, from placed images, which don't list them.
        while let open = data.range(of: start, in: from..<data.endIndex),
              let close = data.range(of: end, in: open.upperBound..<data.endIndex) {
            let packet = data[open.lowerBound..<close.upperBound]
            from = close.upperBound
            guard packet.range(of: Data("xmpTPg:Fonts".utf8)) != nil else { continue }
            let fonts = xmpFonts(Data(packet))
            if !fonts.isEmpty { return fonts }
        }
        return []
    }

    static func xmpFonts(_ packet: Data) -> [DocumentFont] {
        let reader = XMPFontReader()
        reader.parse(packet)
        return reader.fonts.compactMap { fields in
            let font = DocumentFont(
                postScriptName: fields["fontName"].flatMap(nonEmpty),
                family: fields["fontFamily"].flatMap(nonEmpty),
                style: fields["fontFace"].flatMap(nonEmpty)
            )
            return font.postScriptName == nil && font.family == nil ? nil : font
        }
    }

    private static func nonEmpty(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

// MARK: - Readers

enum PDFFontCollector {
    static func details(_ font: CGPDFDictionaryRef) -> (String, CGPDFDictionaryRef, Bool, CGPDFDictionaryRef?)? {
        var name: UnsafePointer<CChar>?
        guard CGPDFDictionaryGetName(font, "BaseFont", &name), let name else { return nil }  // Type 3 fonts have none
        var base = DocumentFonts.withoutSubsetTag(String(cString: name))
        var descriptorOwner = font
        var isCID = false
        var descendants: CGPDFArrayRef?
        var descendant: CGPDFDictionaryRef?
        if CGPDFDictionaryGetArray(font, "DescendantFonts", &descendants), let descendants,
           CGPDFArrayGetDictionary(descendants, 0, &descendant), let descendant {
            descriptorOwner = descendant
            isCID = true
            // A composite font's name may end in its encoding: "MinionPro-Regular-Identity-H".
            for suffix in ["-Identity-H", "-Identity-V"] where base.hasSuffix(suffix) { base = String(base.dropLast(suffix.count)) }
        }
        var descriptor: CGPDFDictionaryRef?
        let found = CGPDFDictionaryGetDictionary(descriptorOwner, "FontDescriptor", &descriptor)
        return (base, descriptorOwner, isCID, found ? descriptor : nil)
    }

    static func font(_ font: CGPDFDictionaryRef) -> DocumentFont? {
        guard let (base, _, _, descriptor) = details(font) else { return nil }
        var embedded = false
        if let descriptor {
            var file: CGPDFStreamRef?
            for key in ["FontFile", "FontFile2", "FontFile3"] where CGPDFDictionaryGetStream(descriptor, key, &file) { embedded = true }
        }
        // "Arial,Bold", as some apps name fonts they don't embed: a family and a style.
        let parts = base.split(separator: ",", maxSplits: 1).map(String.init)
        if parts.count == 2 { return DocumentFont(postScriptName: base, family: parts[0], style: parts[1], isEmbedded: embedded) }
        return DocumentFont(postScriptName: base, isEmbedded: embedded)
    }
}

private final class ElementReader: NSObject, XMLParserDelegate {
    var elements: [[String: String]] = []

    func parse(_ data: Data) {
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.delegate = self
        parser.parse()
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
        if name == "Font" { elements.append(attributes) }
    }
}

private final class XMPFontReader: NSObject, XMLParserDelegate {
    var fonts: [[String: String]] = []
    private var inFonts = false
    private var current: [String: String]?
    private var field: String?
    private var text = ""

    func parse(_ data: Data) {
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.delegate = self
        parser.parse()
    }

    private static func field(_ name: String) -> String? {
        name.hasPrefix("stFnt:") ? String(name.dropFirst("stFnt:".count)) : nil
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
        if name == "xmpTPg:Fonts" { inFonts = true }
        guard inFonts else { return }
        if name == "rdf:li" {
            current = [:]
            for (key, value) in attributes { if let field = Self.field(key) { current?[field] = value } }
        } else if current != nil, let field = Self.field(name) {
            self.field = field
            text = ""
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if field != nil { text += string }
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        if let field, Self.field(name) == field {
            current?[field] = text
            self.field = nil
        } else if name == "rdf:li", let font = current {
            fonts.append(font)
            current = nil
        } else if name == "xmpTPg:Fonts" {
            inFonts = false
        }
    }
}

// MARK: - Matching

public struct DocumentFontMatch: Sendable, Identifiable {
    public let font: DocumentFont
    public let family: String?
    public let face: LibraryFace?
    public let isInstalled: Bool

    public var id: String { font.postScriptName ?? font.displayName }
}

extension DocumentFonts {
    public static func match(_ fonts: [DocumentFont], in library: Library) -> [DocumentFontMatch] {
        match(fonts, using: FontMatcher(library))
    }

    public static func match(_ fonts: [DocumentFont], using matcher: FontMatcher) -> [DocumentFontMatch] {
        fonts.map { font in
            let named = ImportedFont(postScriptName: font.postScriptName, family: font.family, style: font.style)
            let found = matcher.faces(named, defaultStyle: "Regular").first
            // macOS has some fonts under their PostScript name that the library doesn't list, like Times.
            let installed = found?.face.state.isActive ?? font.postScriptName.map(isInstalled) ?? false
            return DocumentFontMatch(font: font, family: found?.family.id, face: found?.face, isInstalled: installed)
        }
    }

    public static func onlineOnlyPaths(of matches: [DocumentFontMatch], in library: Library) -> [String: [String]] {
        let missing = matches.filter { $0.face == nil && !$0.isInstalled }
        guard !missing.isEmpty, !library.onlineOnlyFamilies.isEmpty else { return [:] }
        var families: [String: [String]] = [:]
        for (name, paths) in library.onlineOnlyFamilies { families[familyKey(name), default: []] += paths }
        var result: [String: [String]] = [:]
        for match in missing {
            if let key = familyKey(of: match.font), let paths = families[key] { result[match.id] = paths }
        }
        return result
    }

    public static func onlineOnlyFamilies(of matches: [DocumentFontMatch], in library: Library) -> Set<String> {
        let keys = Set(matches.filter { $0.face == nil && !$0.isInstalled }.compactMap { familyKey(of: $0.font) })
        return Set(library.onlineOnlyFamilies.keys.filter { keys.contains(familyKey($0)) })
    }

    private static func familyKey(_ name: String) -> String { FontMatcher.letters(name) }

    private static func familyKey(of font: DocumentFont) -> String? {
        // A PDF gives only PostScript names, whose part before the hyphen is mostly the family name without spaces.
        let name = font.family ?? font.postScriptName.map { String($0.split(separator: "-", maxSplits: 1).first ?? "") }
        return name.map(familyKey).flatMap { $0.isEmpty ? nil : $0 }
    }

    static func isInstalled(_ postScriptName: String) -> Bool {
        // Asking CoreText for a font it hasn't gives a stand-in.
        CTFontCopyPostScriptName(CTFontCreateWithName(postScriptName as CFString, 12, nil)) as String == postScriptName
    }
}
