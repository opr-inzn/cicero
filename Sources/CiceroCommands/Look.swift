import CiceroCore
import Foundation

public enum SimilarCommand {
    public static func run(family name: String, style: String?, in context: LibraryContext) throws -> JSON {
        let family = try Names.family(name, in: context)
        let face = try style.map { try Names.style($0, of: family) } ?? family.regular
        guard let index = context.measurements else { throw CommandError(.failed, "Cicero’s letter data can’t be found.") }
        let snapshot = index.snapshot()
        let unclassified = context.data.classificationRenames[Classification.unclassified.rawValue] ?? Classification.unclassified.rawValue
        let classificationName = context.classificationName
        let table = SimilarFonts(
            families: context.listedFamilies,
            measurements: { snapshot.measurements(of: $0.regular.face.id) },
            embeddings: { snapshot.embedding(of: $0.regular.face.id) },
            styleMeasurements: { snapshot.measurements(of: $0.id) },
            styleEmbeddings: { snapshot.embedding(of: $0.id) },
            tags: { snapshot.tags(of: $0.regular.face.id) },
            styleTags: { snapshot.tags(of: $0.id) },
            tagNames: index.tagNames,
            classification: { let name = classificationName($0); return name == unclassified ? nil : name },
            decorativeClassifications: [context.data.name(of: .script), context.data.name(of: .ornamental)]
        )
        let kind = face.id == family.regular.id ? nil : family.kind(of: face)
        guard table.contains(family.id, kind: kind) else {
            throw CommandError(.failed, "Cicero hasn’t measured the letters of \(family.id) \(face.face.styleName), or it has too few Latin letters to compare. Cicero measures new fonts while it’s open.")
        }
        let describer = Describer(context)
        var answer = JSONObject.answer()
        answer.set("family", family.id)
        answer.set("style", face.face.styleName)
        answer.set("families", table.nearest(to: family.id, kind: kind, limit: SimilarFonts.longestList)
            .compactMap(context.library.family).map { describer.family($0).json })
        return answer.json
    }
}

public enum FeaturesCommand {
    public static func run(family name: String, style: String?, in context: LibraryContext) throws -> JSON {
        let family = try Names.family(name, in: context)
        let face = try (style.map { try Names.style($0, of: family) } ?? family.regular).face
        if Reachability.isOnlineOnly(face.path) {
            throw CommandError(.failed, "The font file of \(family.id) \(face.styleName) is online only, so Cicero can’t read its features. Download it in the Finder, then try again.")
        }
        guard FontLoader.shared.ownFont(face, size: 12) != nil else {
            throw CommandError(.failed, "Cicero can’t read the font file of \(family.id) \(face.styleName).")
        }
        var answer = JSONObject.answer()
        answer.set("family", family.id)
        answer.set("style", face.styleName)
        answer.set("groups", FontFeatureGroup.load(for: face).map { group -> JSON in
            var object = JSONObject()
            object.set("name", group.name)
            object.set("features", group.controls.flatMap { control in
                let choices = control.isSwitch ? control.choices.suffix(1) : control.choices.filter { $0.tag != nil || !(["Off", "None", "Normal", "Default"].contains($0.name) || $0.name.hasPrefix("No ")) }[...]
                return choices.map { choice -> JSON in
                    var feature = JSONObject()
                    feature.set("name", control.isSwitch ? control.name : choice.name)
                    feature.set("tag", choice.tag)
                    return feature.json
                }
            })
            return object.json
        })
        return answer.json
    }
}

public enum DocumentCommand {
    public static func run(path: String, in context: LibraryContext) throws -> JSON {
        let (url, fonts) = try fonts(path)
        let matches = DocumentFonts.match(fonts, in: context.library)
        let online = DocumentFonts.onlineOnlyPaths(of: matches, in: context.library)
        var answer = JSONObject.answer()
        answer.set("path", url.path)
        answer.set("fonts", matches.map { match -> JSON in
            var object = JSONObject()
            object.set("name", match.font.displayName)
            object.set("family", match.family ?? match.font.family)
            object.set("style", match.face?.face.styleName ?? match.font.style)
            object.set("postScriptName", match.face?.face.postScriptName ?? match.font.postScriptName)
            object.set("status", match.isInstalled ? "active" : match.face != nil ? "inactive" : online[match.id] != nil ? "onlineOnly" : "missing")
            object.set("embedded", match.font.isEmbedded)
            return object.json
        })
        return answer.json
    }

    static func fonts(_ path: String) throws -> (url: URL, fonts: [DocumentFont]) {
        let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL
        guard FileManager.default.fileExists(atPath: url.path) else { throw CommandError(.notFound, "There’s no file at \(url.path).") }
        guard DocumentFonts.fileExtensions.contains(url.pathExtension.lowercased()) else {
            throw CommandError.invalid("Cicero reads the fonts of these files: \(DocumentFonts.fileExtensions.sorted().joined(separator: ", ")).")
        }
        if Reachability.isOnlineOnly(url.path) {
            throw CommandError(.failed, "“\(url.lastPathComponent)” is online only. Download it in the Finder, then try again.")
        }
        do {
            return (url, try DocumentFonts.read(url))
        } catch {
            throw CommandError(.failed, "Cicero can’t read the fonts in “\(url.lastPathComponent)”.")
        }
    }
}
