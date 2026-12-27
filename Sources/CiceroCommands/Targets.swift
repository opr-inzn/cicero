import CiceroCore
import Foundation

public struct ActivationTargets: Codable, Sendable, Equatable {
    public struct Document: Codable, Sendable, Equatable {
        public var name: String
        public var fonts: [DocumentFont]

        public init(path: String) throws {
            let (url, fonts) = try DocumentCommand.fonts(path)
            name = url.lastPathComponent
            self.fonts = fonts
        }
    }

    public var families: [String]
    public var styles: [String]
    public var folder: String?
    public var tag: String?
    public var document: Document?

    public init(families: [String] = [], styles: [String] = [], folder: String? = nil, tag: String? = nil, document: Document? = nil) {
        self.families = families
        self.styles = styles
        self.folder = folder
        self.tag = tag
        self.document = document
    }

    struct Found {
        var faces: [LibraryFace] = []
        var title = ""
        var onlineOnly: [String: [String]] = [:]
        var onlineOnlyFamilies: Set<String>?
        var missing: [String] = []
    }

    func check(takesDocument: Bool = true) throws {
        guard [!families.isEmpty, folder != nil, tag != nil, document != nil].count(where: \.self) == 1 else {
            throw CommandError.invalid(takesDocument ? "Give families, --folder, --tag or --document: one of them." : "Give families, --folder or --tag: one of them.")
        }
        guard styles.isEmpty || families.count == 1 else { throw CommandError.invalid("--style goes with one family.") }
    }

    func find(in context: LibraryContext, allowingOnlineOnly: Bool) throws -> Found {
        try check()
        var found = Found()
        if let folder {
            let set = try Names.plainFolder(folder, in: context.data)
            let members = context.data.members(ofSet: set.id)
            let lookup = context.data.lookup(ofSetSubtree: set.id)
            found.faces = context.listedFamilies.filter { members.families.contains($0.id) }.flatMap { family in
                family.faces.filter { lookup.contains(style: $0.face.postScriptName, of: family.id) }
            }
            found.title = set.name
            found.onlineOnly = context.library.onlineOnlyPaths(ofMembers: members.families, styles: members.styles)
        } else if let tag {
            let name = try Names.tag(tag, in: context.data)
            let members = Set(context.data.families(tagged: name))
            found.faces = context.listedFamilies.filter { members.contains($0.id) }.flatMap(\.faces)
            found.title = name
            found.onlineOnly = context.library.onlineOnlyPaths(ofMembers: members)
        } else if let document {
            let matches = DocumentFonts.match(document.fonts, in: context.library)
            found.onlineOnly = DocumentFonts.onlineOnlyPaths(of: matches, in: context.library)
            found.onlineOnlyFamilies = DocumentFonts.onlineOnlyFamilies(of: matches, in: context.library)
            var seen = Set<FaceID>()
            found.faces = matches.compactMap(\.face).filter { seen.insert($0.id).inserted }
            found.missing = matches.filter { $0.face == nil && !$0.isInstalled && found.onlineOnly[$0.id] == nil }.map(\.font.displayName)
            found.title = "Fonts of " + (document.name as NSString).deletingPathExtension
        } else if !styles.isEmpty {
            let name = families[0]
            let offMac = allowingOnlineOnly ? Names.onlineOnlyPaths(name, in: context) : []
            let family: Family
            do {
                family = try Names.family(name, in: context)
            } catch let error as CommandError where error.code == .notFound && !offMac.isEmpty {
                found.onlineOnly[Names.fold(name)] = offMac
                return found
            }
            var seen = Set<FaceID>()
            for style in styles {
                do {
                    let face = try Names.style(style, of: family)
                    if seen.insert(face.id).inserted { found.faces.append(face) }
                } catch let error as CommandError where error.code == .notFound && !offMac.isEmpty {
                    found.onlineOnly[family.id] = offMac
                }
            }
            found.title = found.faces.count == 1 ? "\(family.name) \(found.faces[0].face.styleName)" : "\(found.faces.count.plain) styles of \(family.name)"
        } else {
            var seen = Set<String>()
            var names: [String] = []
            for name in families {
                let offMac = Names.onlineOnlyPaths(name, in: context)
                do {
                    let family = try Names.family(name, in: context)
                    if !offMac.isEmpty { found.onlineOnly[family.id] = offMac }
                    guard seen.insert(family.id).inserted else { continue }
                    names.append(family.name)
                    found.faces += family.faces
                } catch let error as CommandError where error.code == .notFound && !offMac.isEmpty && allowingOnlineOnly {
                    found.onlineOnly[Names.fold(name)] = offMac
                }
            }
            found.title = names.count == 1 ? names[0] : "\(names.count.plain) families"
        }
        return found
    }
}
