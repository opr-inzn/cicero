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
        let problems = ProblemDetector.detect(in: context.library, data: context.data, locations: context.environment.locations, syncing: SyncStore.isShared(support: context.environment.locations.support, data: context.savedData))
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
        answer.set("missing", missing.map { value -> JSON in
            var character = JSONObject()
            character.set("character", Unicode.Scalar(value).map { String(Character($0)) } ?? "")
            character.set("unicode", String(format: "U+%04X", value))
            return character.json
        })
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
            answer.set("folders", context.data.sets.map { set -> JSON in
                let members = context.data.members(ofSet: set.id).families
                var object = JSONObject()
                object.set("id", set.id.uuidString)
                object.set("name", set.name)
                object.set("parent", set.parentID?.uuidString)
                object.set("path", context.data.path(ofSet: set.id))
                object.set("familyCount", members.count(where: listed.contains))
                object.set("ownFamilyCount", set.memberFamilies.count(where: listed.contains))
                object.set("onlineOnlyFamilyCount", members.count(where: onlineOnly))
                object.set("smart", false)
                return object.json
            } + Names.folders(in: context.data).filter(\.isSmart).map { folder -> JSON in
                let count = context.listedFamilies.count(where: context.filters.filter(for: folder.item))
                var object = JSONObject()
                object.set("id", folder.id.uuidString)
                object.set("name", folder.name)
                object.set("parent", folder.parentID?.uuidString)
                object.set("path", folder.path)
                object.set("familyCount", count)
                object.set("ownFamilyCount", count)
                object.set("onlineOnlyFamilyCount", 0)
                object.set("smart", true)
                return object.json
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
