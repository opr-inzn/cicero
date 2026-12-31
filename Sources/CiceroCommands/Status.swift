import CiceroCore
import Foundation

public enum StatusCommand {
    public static func library(in context: LibraryContext) -> JSON {
        let families = context.listedFamilies
        var answer = JSONObject.answer()
        answer.set("familyCount", families.count)
        answer.set("styleCount", families.reduce(0) { $0 + $1.faces.count })
        answer.set("onlineOnlyFileCount", Set(context.library.onlineOnlyFiles.values.joined()).count)
        answer.set("activeFamilyCount", families.count(where: \.hasActive))
        answer.set("lastScan", context.lastScan)
        answer.set("hidden", context.hidden)
        answer.set("locations", ListCommand.locations(context))
        let environment = context.environment, support = environment.locations.support
        var versions = SharedVersions()
        if let root = context.data.fontLibrary?.path, let decisions = SyncStore.decisions(for: context.savedData, support: support) {
            versions = LibraryScanner(locations: environment.locations, registrar: environment.registrar, saves: false)
                .versions(in: context.unfilteredLibrary, decisions: decisions, records: context.data.records, root: root)
        }
        let library = context.unfilteredLibrary.excludingVersions(versions.hidden, folders: context.data.folders)
        let problems = ProblemDetector.detect(in: library, data: context.data, locations: environment.locations,
                                              syncing: SyncStore.isShared(support: support, data: context.savedData), versions: versions.paths).filter { problem in
            ![.installedTwice, .sharedNames].contains(problem.kind) || !problem.files.contains { versions.paths.contains($0.path) }
        }
        answer.set("problems", problems.map { problem -> JSON in
            var object = JSONObject()
            object.set("kind", problem.kind.rawValue)
            object.set("message", problem.summary.isEmpty ? problem.title : "\(problem.title): \(problem.summary)")
            object.set("paths", problem.files.map(\.path))
            return object.json
        })
        return answer.json
    }

    public static func family(_ name: String, style: String?, allStyles: Bool, in context: LibraryContext) throws -> JSON {
        if style != nil, allStyles { throw CommandError.invalid("Use --style or --all-styles, not both.") }
        let family = try Names.family(name, in: context)
        let chosen = try style.map { try Names.style($0, of: family).id }
        var answer = JSONObject.answer()
        for field in Describer(context).familyStatus(family, details: { allStyles || $0.id == chosen }).fields {
            answer[field.key] = field.value
        }
        return answer.json
    }
}

public enum CoverageCommand {
    public static func run(family name: String, set id: String?, text: String?, in context: LibraryContext) async throws -> JSON {
        guard (id == nil) != (text == nil) else { throw CommandError.invalid("Give --set <id> or --text \"…\", one of them.") }
        try FindCommand.needsCoverage(context)
        let family = try Names.family(name, in: context)
        let face = family.regular.face
        var answer = JSONObject.answer()
        answer.set("family", family.id)
        answer.set("style", face.styleName)
        let wanted: [UInt32]
        if let id {
            let set = try FindCommand.characterSet(id, in: context)
            answer.set("set", set.id)
            wanted = set.scalars
        } else {
            let scalars = CoverageSearch.scalars(in: text!)
            guard !scalars.isEmpty else { throw CommandError.invalid("--text has no characters to check.") }
            answer.set("text", text!)
            wanted = scalars
        }
        let onlineOnly = CommandError(.failed, "The font file of \(family.id) \(face.styleName) is online only, so Cicero can’t read its characters. Download it in the Finder, then try again.")
        if Reachability.isOnlineOnly(face.path) { throw onlineOnly }
        guard let coverage = await context.faceCoverage(computing: face) else {
            throw CommandError(.failed, "Cicero can’t read the characters of \(family.id).")
        }
        if coverage.scalars.isEmpty, Reachability.isOnlineOnly(face.path) { throw onlineOnly }
        let missing = wanted.filter { !coverage.scalars.contains($0) }
        answer.set("covered", missing.isEmpty)
        answer.set("missingCount", missing.count)
        answer.set("missing", missing.map(JSONObject.missingCharacter))
        return answer.json
    }
}

public enum ListCommand {
    public enum What: String, CaseIterable, Sendable {
        case families, tags, folders, locations, foundries, coverage, languages
    }

    public static func run(_ what: What, options: FindOptions = FindOptions(), in context: LibraryContext) throws -> JSON {
        var answer = JSONObject.answer()
        switch what {
        case .families:
            return try FindCommand.run(options, in: context)
        case .tags:
            var counts: [String: Int] = [:], onlineCounts: [String: Int] = [:]
            for (id, tags) in context.data.familyTags {
                if let family = context.library.family(id) {
                    guard context.data.lists(family) else { continue }
                    for tag in Set(tags) { counts[tag, default: 0] += 1 }
                } else if context.library.onlineOnlyFamilies[id] != nil {
                    for tag in Set(tags) { onlineCounts[tag, default: 0] += 1 }
                }
            }
            answer.set("tags", context.data.orderedTags.map { tag -> JSON in
                var object = JSONObject()
                object.set("name", tag)
                object.set("color", context.data.tagColors[tag]?.rawValue)
                object.set("familyCount", counts[tag] ?? 0)
                object.set("onlineOnlyFamilyCount", onlineCounts[tag] ?? 0)
                return object.json
            })
        case .folders:
            func onlineOnly(_ id: String) -> Bool { context.library.onlineOnlyFamilies[id] != nil && context.library.family(id) == nil }
            let listed = Set(context.listedFamilies.map(\.id))
            func folder(id: UUID, name: String, parent: UUID?, path: String, count: Int, own: Int, online: Int, smart: Bool) -> JSON {
                var object = JSONObject()
                object.set("id", id.uuidString)
                object.set("name", name)
                object.set("parent", parent?.uuidString)
                object.set("path", path)
                object.set("familyCount", count)
                object.set("ownFamilyCount", own)
                object.set("onlineOnlyFamilyCount", online)
                object.set("smart", smart)
                return object.json
            }
            answer.set("folders", context.data.sets.map { set -> JSON in
                let members = context.data.members(ofSet: set.id).families
                return folder(id: set.id, name: set.name, parent: set.parentID, path: context.data.path(ofSet: set.id),
                              count: members.count(where: listed.contains), own: set.memberFamilies.count(where: listed.contains),
                              online: members.count(where: onlineOnly), smart: false)
            } + Names.folders(in: context.data).filter(\.isSmart).map { smart -> JSON in
                let count = context.listedFamilies.count(where: context.filters.filter(for: smart.item))
                return folder(id: smart.id, name: smart.name, parent: smart.parentID, path: smart.path, count: count, own: count, online: 0, smart: true)
            })
        case .locations:
            answer.set("locations", locations(context))
        case .foundries:
            let counts = Dictionary(grouping: context.listedFamilies.compactMap(context.foundryName), by: { $0 }).mapValues(\.count)
            answer.set("foundries", counts.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }.map { name -> JSON in
                var object = JSONObject()
                object.set("name", name)
                object.set("familyCount", counts[name]!)
                return object.json
            })
        case .coverage:
            try FindCommand.needsCoverage(context)
            answer.set("coverage", context.allSets.map { set -> JSON in
                var object = JSONObject()
                object.set("id", set.id)
                object.set("name", set.name)
                object.set("group", group(of: set))
                object.set("characterCount", set.scalars.count)
                return object.json
            })
        case .languages:
            try FindCommand.needsCoverage(context)
            let languages = (context.languages?.languages ?? []).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            answer.set("languages", languages.map { language -> JSON in
                var object = JSONObject()
                object.set("id", language.id)
                object.set("name", language.name)
                object.set("autonym", language.autonym)
                object.set("scripts", language.scripts)
                object.set("speakers", language.speakers)
                return object.json
            })
        }
        return answer.json
    }

    static func locations(_ context: LibraryContext) -> [JSON] {
        context.data.namedFolders.map { folder -> JSON in
            var object = JSONObject()
            object.set("id", folder.id.uuidString)
            object.set("name", folder.displayName)
            object.set("path", folder.path)
            return object.json
        }
    }

    static func group(of set: CharacterSetDefinition) -> String {
        switch set.groupID {
        case CharacterSetCatalog.latinSeriesID: "latin"
        case CharacterSetCatalog.adobeSeriesID: "adobeLatin"
        default: set.groupID
        }
    }
}
