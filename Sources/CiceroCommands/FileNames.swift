import CiceroCore
import CoreText
import Foundation

public struct FileNames: Sendable, Equatable {
    public var copyright: String?
    public var description: String?
    public var designerURL: String?
    public var manufacturerURL: String?
    public var license: String?
    public var licenseURL: String?

    init(copyright: String? = nil, description: String? = nil, designerURL: String? = nil, manufacturerURL: String? = nil,
         license: String? = nil, licenseURL: String? = nil) {
        self.copyright = copyright
        self.description = description
        self.designerURL = designerURL
        self.manufacturerURL = manufacturerURL
        self.license = license
        self.licenseURL = licenseURL
    }

    public static func read(_ face: FontFace) -> FileNames {
        // A file that's gone gives some other font: nothing, then.
        guard let font = FontLoader.shared.ownFont(face, size: 12) else { return FileNames() }
        func name(_ key: CFString) -> String? {
            guard let value = (CTFontCopyName(font, key) as String?)?.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
            return value.isEmpty ? nil : value
        }
        return FileNames(
            copyright: name(kCTFontCopyrightNameKey), description: name(kCTFontDescriptionNameKey), designerURL: name(kCTFontDesignerURLNameKey),
            manufacturerURL: name(kCTFontVendorURLNameKey), license: name(kCTFontLicenseNameKey), licenseURL: name(kCTFontLicenseURLNameKey)
        )
    }

    public static func read(_ faces: [FontFace]) -> [FaceID: FileNames] {
        let files = Dictionary(grouping: faces, by: \.path).map { $0 }
        let read = files.concurrentMap { path, faces in
            let file = NameTableFile(path: path)
            return faces.map { face in (face.id, file.flatMap { FileNames($0, of: face) } ?? FileNames.read(face)) }
        }
        return Dictionary(read.joined()) { first, _ in first }
    }

    private init?(_ file: NameTableFile, of face: FontFace) {
        // The names of a variable font's styles aren't its file's own PostScript name.
        guard !face.axes.isEmpty || file.name(6) == .some(face.postScriptName) else { return nil }
        guard let copyright = file.name(0), let description = file.name(10), let designerURL = file.name(12), let manufacturerURL = file.name(11),
              let license = file.name(13), let licenseURL = file.name(14) else { return nil }
        self.init(copyright: copyright, description: description, designerURL: designerURL, manufacturerURL: manufacturerURL,
                  license: license, licenseURL: licenseURL)
    }
}
