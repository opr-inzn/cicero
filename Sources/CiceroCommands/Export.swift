import CiceroCore
import Foundation

public enum ExportCommand {
    public struct Options: Sendable {
        public var targets: ActivationTargets
        public var to: String
        public var zip: Bool

        public init(targets: ActivationTargets, to: String, zip: Bool) {
            self.targets = targets
            self.to = to
            self.zip = zip
        }
    }

    public static func run(_ options: Options, confirmed: Bool, in context: LibraryContext) async throws -> JSON {
        guard !options.to.isEmpty else { throw CommandError.invalid("--to needs a folder’s path.") }
        let (families, faces, name, onlineOnly, missing) = try find(options.targets, in: context)
        let chosen = Set(faces.map(\.id))
        let plan = FontExportPlan(families: families, including: { chosen.contains($1.id) })
        guard !plan.isEmpty else {
            throw CommandError(.failed, plan.protectedCount > 0 ? "Fonts that come with macOS or an app can’t be exported." : "There are no fonts to export.")
        }
        let folder = URL(fileURLWithPath: (options.to as NSString).expandingTildeInPath, isDirectory: true).standardizedFileURL
        var isFolder: ObjCBool = false
        if FileManager.default.fileExists(atPath: folder.path, isDirectory: &isFolder), !isFolder.boolValue {
            throw CommandError.invalid("\(folder.path) is a file. --to is the folder to put the fonts in.")
        }
        try refuseOwnFolders(folder, in: context)
        let destination = folder.appendingPathComponent(ActivationEngine.folderName(forFamily: name) + (options.zip ? ".zip" : ""), isDirectory: !options.zip)
        if !ActivationEngine.exists(destination.path) { try refuseOwnFolders(destination, in: context) }
        let kept = FontExporter.keptPaths(in: context.library, data: context.data, locations: context.environment.locations)
        do {
            try FontExporter.checkReplacing(destination, with: plan, keeping: kept, appFolders: context.environment.appFontFolders)
        } catch let refusal as KeptItemError {
            throw CommandError(.failed, refusal.message)
        }
        let online = Reachability.onlineOnly(among: plan.items.flatMap(\.paths))
        if !confirmed {
            let replaces = ActivationEngine.exists(destination.path)
            let size = online.bytes.formatted(.byteCount(style: .file))
            let download = online.paths.isEmpty ? nil : "Cicero downloads \(size) of font files that are online only."
            if replaces {
                throw CommandError(.needsConfirmation, "\(destination.path) already exists. Add --yes to replace it.",
                                   question: .init(kind: "replace", title: "Replace “\(destination.lastPathComponent)”?",
                                                   message: ["It’s already in \(folder.path). The one there now goes to the Trash.", download].compactMap(\.self).joined(separator: " ")))
            }
            if let download {
                throw CommandError(.needsConfirmation, "Some font files are online only. Add --yes to download \(size).",
                                   question: .init(kind: "onlineOnly", title: "Download \(size)?", message: download))
            }
        }
        if !online.paths.isEmpty {
            let failed = await Reachability.download(online.paths, progress: { _ in })
            FontLoader.shared.invalidate(paths: Set(online.paths).subtracting(failed))
            guard failed.isEmpty else { throw CommandError(.failed, "Couldn’t download \(failed.count.plain) of \(online.paths.count.plain) font files, so nothing was exported.") }
        }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            _ = try await FontExporter(support: context.environment.locations.support).export(plan, to: destination, format: options.zip ? .zip : .folder, keeping: kept,
                                                appFolders: context.environment.appFontFolders)
        } catch let refusal as KeptItemError {
            throw CommandError(.failed, refusal.message)
        } catch {
            throw CommandError(.failed, "Couldn’t export the fonts: \(error.localizedDescription)")
        }
        var answer = JSONObject.answer()
        answer.set("path", destination.path)
        answer.set("families", plan.exportedFamilies)
        answer.set("fileCount", Set(plan.items.flatMap(\.paths)).count)
        answer.set("failed", onlineOnly.sorted().map { failure($0, "Its font files are online only.") } + missing.map { failure($0, "It isn’t in the library.") }
            + (plan.protectedCount > 0 ? [failure(nil, "\(plan.protectedCount.plain) font files come with macOS or an app.")] : []))
        return answer.json
    }

    private static func failure(_ family: String?, _ reason: String) -> JSON {
        var object = JSONObject()
        object.set("family", family)
        object.set("reason", reason)
        return object.json
    }

    private static func find(_ targets: ActivationTargets, in context: LibraryContext) throws
        -> (families: [Family], faces: [LibraryFace], name: String, onlineOnly: [String], missing: [String]) {
        try targets.check()
        if let folder = try targets.folder.map({ try Names.folder($0, in: context.data) }), folder.isSmart {
            let families = context.listedFamilies.filter(context.filters.filter(for: folder.item))
            return (families, families.flatMap(\.faces), folder.name, [], [])
        }
        let found = try targets.find(in: context, allowingOnlineOnly: false)
        let ids = Set(found.faces.map(\.id))
        let families = context.library.families.filter { family in family.faces.contains { ids.contains($0.id) } }
        let name: String
        if let folder = targets.folder {
            name = try Names.folder(folder, in: context.data).name
        } else if let tag = targets.tag {
            name = try Names.tag(tag, in: context.data)
        } else if let document = targets.document {
            name = "Fonts of " + (document.name as NSString).deletingPathExtension
        } else {
            name = found.title
        }
        return (families, found.faces, name, Array(found.onlineOnly.keys), found.missing)
    }

    private static func refuseOwnFolders(_ folder: URL, in context: LibraryContext) throws {
        let locations = context.environment.locations
        let own = [locations.userFonts, locations.allUsersFonts, locations.support] + locations.allInactiveFolders
            + (context.data.scannedFolders(appFolders: []) + context.environment.appFontFolders).map(\.url)
        if let place = own.first(where: { isIn($0, folder) }) {
            throw CommandError.invalid("\(folder.path) is in a folder Cicero reads fonts from (\(place.path)). Choose another folder.")
        }
    }

    private static func isIn(_ place: URL, _ folder: URL) -> Bool {
        let (existing, missing) = splitAtMissing(folder)
        let (placeExisting, placeMissing) = splitAtMissing(place)
        let placeResolved = placeExisting.resolvingSymlinksInPath()
        // getRelationship calls a link and the folder it leads to unrelated.
        return [existing, existing.resolvingSymlinksInPath()].contains { url in
            switch url.path == placeResolved.path ? .same : FolderPath.relationship(between: placeResolved, and: url) {
            case .same:
                missing.count >= placeMissing.count
                    && zip(missing, placeMissing).allSatisfy { $0.compare($1, options: .caseInsensitive) == .orderedSame }
            case .contains: placeMissing.isEmpty
            default: false
            }
        }
    }

    private static func splitAtMissing(_ url: URL) -> (existing: URL, missing: [String]) {
        var existing = url.standardizedFileURL
        var missing: [String] = []
        while !ActivationEngine.exists(existing.path), existing.path != "/" {
            missing.insert(existing.lastPathComponent, at: 0)
            existing.deleteLastPathComponent()
        }
        return (existing, missing)
    }
}
