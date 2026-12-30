import CiceroCore
import Foundation

enum Names {
    static let suggestionCount = 5

    static func family(_ typed: String, in context: LibraryContext) throws -> Family {
        guard let family = try listedFamily(typed, in: context) else { throw notFound(typed, in: context) }
        return family
    }

    static func notFound(_ typed: String, in context: LibraryContext) -> CommandError {
        let key = fold(typed)
        if let hidden = context.familiesByFoldedName[key]?.first {
            let (why, flag) = hidden.state == .system ? ("comes with macOS", "--system-fonts") : ("is from Adobe Fonts", "--adobe-fonts")
            return CommandError(.notFound, "\(hidden.id) \(why), and Cicero is set to hide those fonts. Add \(flag) to see it here.")
        }
        if let online = context.onlineOnlyByFoldedName[key]?.min() {
            return CommandError(.notFound, "\(online) is online only: its font files aren’t on this Mac. Download them in the Finder, or turn it on with cicero activate --yes, which downloads them first.")
        }
        return CommandError(.notFound, "No family is called “\(typed)”.", suggestions: suggestions(for: typed, among: context.listedFamilies.flatMap { family in
            family.name == family.id ? [family.id] : [family.id, family.name]
        }))
    }

    static func listedFamily(_ typed: String, in context: LibraryContext) throws -> Family? {
        let key = fold(typed)
        let found = (context.familiesByFoldedName[key] ?? []).filter(context.data.lists)
        if found.count <= 1 { return found.first }
        if let own = found.first(where: { $0.id == typed }) { return own }
        let own = found.filter { fold($0.id) == key }
        if own.count == 1 { return own[0] }
        throw CommandError(.ambiguous, "“\(typed)” is the name of more than one family. Use one of these names.",
                           suggestions: found.map(\.id))
    }

    static func onlineOnlyPaths(_ typed: String, in context: LibraryContext) -> [String] {
        if let family = try? listedFamily(typed, in: context) { return context.library.onlineOnlyFamilies[family.id] ?? [] }
        return (context.onlineOnlyByFoldedName[fold(typed)] ?? []).flatMap { context.library.onlineOnlyFamilies[$0] ?? [] }
    }

    static func style(_ typed: String, of family: Family) throws -> LibraryFace {
        let key = fold(typed)
        let found = family.faces.filter { fold($0.face.styleName) == key || fold($0.face.postScriptName) == key }
        if found.count == 1 { return found[0] }
        if found.count > 1 {
            throw CommandError(.ambiguous, "More than one style of \(family.id) is called “\(typed)”. Use its PostScript name.",
                               suggestions: found.map(\.face.postScriptName))
        }
        throw CommandError(.notFound, "\(family.id) has no style called “\(typed)”.",
                           suggestions: suggestions(for: typed, among: family.faces.flatMap { [$0.face.styleName, $0.face.postScriptName] }))
    }

    static func tag(_ typed: String, in data: UserData) throws -> String {
        let key = fold(typed)
        let found = data.tags.filter { fold($0) == key }
        if let exact = found.first(where: { $0 == typed }) { return exact }
        if found.count == 1 { return found[0] }
        if found.count > 1 { throw CommandError(.ambiguous, "More than one tag is called “\(typed)”.", suggestions: found) }
        throw CommandError(.notFound, "No tag is called “\(typed)”.", suggestions: suggestions(for: typed, among: data.tags))
    }

    struct Folder {
        var id: UUID
        var name: String
        var parentID: UUID?
        var path: String
        var isSmart: Bool

        var item: SidebarItem { isSmart ? .smartSet(id) : .set(id) }
    }

    static func folders(in data: UserData) -> [Folder] {
        data.sets.map { Folder(id: $0.id, name: $0.name, parentID: $0.parentID, path: data.path(ofSet: $0.id), isSmart: false) }
            + data.smartSets.map { smart in
                Folder(id: smart.id, name: smart.name, parentID: smart.parentID,
                       path: (smart.parentID.map { data.path(ofSet: $0) + " / " } ?? "") + smart.name, isSmart: true)
            }
    }

    static func plainFolder(_ typed: String, in data: UserData) throws -> FontSet {
        let folder = try folder(typed, in: data)
        guard let set = data.sets.first(where: { $0.id == folder.id }) else {
            throw CommandError.invalid("“\(folder.name)” is a smart folder: its rules choose its fonts. List them with cicero find --folder, then name them.")
        }
        return set
    }

    static func folder(_ typed: String, in data: UserData, smartToo: Bool = true) throws -> Folder {
        try folder(typed, among: folders(in: data).filter { smartToo || !$0.isSmart })
    }

    static func folder(_ typed: String, among folders: [Folder]) throws -> Folder {
        if let id = UUID(uuidString: typed), let folder = folders.first(where: { $0.id == id }) { return folder }
        func folded(_ path: String) -> String { path.split(separator: "/").map { fold(String($0)) }.joined(separator: "/") }
        let key = fold(typed), path = folded(typed)
        let byPath = folders.filter { folded($0.path) == path }
        if byPath.count == 1 { return byPath[0] }
        if byPath.count > 1 {
            let exact = byPath.filter { $0.path == typed }
            if exact.count == 1 { return exact[0] }
        }
        let byName = folders.filter { fold($0.name) == key }
        if byPath.isEmpty, byName.count == 1 { return byName[0] }
        if byPath.isEmpty, byName.count > 1 {
            let exact = byName.filter { $0.name == typed }
            if exact.count == 1 { return exact[0] }
        }
        let ambiguous = !byPath.isEmpty ? byPath : byName
        if ambiguous.count > 1 {
            let paths = ambiguous.map(\.path)
            let unique = Set(paths.map(folded)).count == paths.count
            throw CommandError(.ambiguous, unique ? "More than one folder is called “\(typed)”. Use its full path." : "More than one folder is called “\(typed)”. Use its id.",
                               suggestions: unique ? paths : ambiguous.map { $0.id.uuidString })
        }
        throw CommandError(.notFound, "No folder is called “\(typed)”.", suggestions: suggestions(for: typed, among: folders.map(\.path)))
    }

    static func folderToChange(_ typed: String, among folders: [Folder]) throws -> Folder {
        let folder = try folder(typed, among: folders)
        guard folder.id != UUID(uuidString: typed), !typed.contains("/") else { return folder }
        let same = folders.filter { fold($0.name) == fold(typed) }
        guard Set(same.map(\.isSmart)).count > 1 else { return folder }
        throw CommandError(.ambiguous, "A folder and a smart folder are called “\(typed)”. Use the id: cicero list folders --json shows it.",
                           suggestions: same.map { $0.id.uuidString })
    }

    static func location(_ typed: String, in data: UserData) throws -> WatchedFolder {
        let folders = data.namedFolders
        if let id = UUID(uuidString: typed), let folder = folders.first(where: { $0.id == id }) { return folder }
        let path = URL(fileURLWithPath: (typed as NSString).expandingTildeInPath).standardizedFileURL.path
        if typed.contains("/"), let folder = folders.first(where: { URL(fileURLWithPath: $0.path).standardizedFileURL.path == path }) {
            return folder
        }
        let key = fold(typed)
        let found = folders.filter { fold($0.displayName) == key }
        if found.count == 1 { return found[0] }
        if found.count > 1 {
            throw CommandError(.ambiguous, "More than one location is called “\(typed)”. Use its path.", suggestions: found.map(\.path))
        }
        throw CommandError(.notFound, "No location is called “\(typed)”.", suggestions: suggestions(for: typed, among: folders.map(\.displayName)))
    }

    static func language(_ typed: String, in context: LibraryContext) throws -> Language {
        let languages = context.languages?.languages ?? []
        let key = fold(typed)
        if let language = languages.first(where: { $0.id == key }) { return language }
        let found = languages.filter { fold($0.name) == key || $0.autonym.map(fold) == key }
        if found.count == 1 { return found[0] }
        if found.count > 1 {
            throw CommandError(.ambiguous, "More than one language is called “\(typed)”. Use its id.", suggestions: found.map(\.id))
        }
        for word in ["modern", "standard"] {
            if let language = languages.first(where: { fold($0.name) == "\(word) \(key)" }) { return language }
        }
        throw CommandError(.notFound, "No language is called “\(typed)”. See cicero list languages.",
                           suggestions: suggestions(for: typed, among: languages.map(\.name)))
    }

    // MARK: Near names

    static func suggestions(for typed: String, among names: [String]) -> [String] {
        var seen = Set<String>()
        let unique = names.filter { seen.insert($0).inserted }
        let query = SearchQuery(typed)
        var ranked: [(name: String, rank: Int, distance: Int, part: Int)] = []
        let key = fold(typed)
        for name in unique {
            let folded = fold(name)
            if let rank = query.suggestionRank(of: name.lowercased()) ?? query.suggestionRank(of: folded) {
                ranked.append((name, rank, 0, 0))
            } else if let near = mistakes(key, in: folded) {
                ranked.append((name, 2, near.count, near.part))
            }
        }
        ranked.sort { a, b in
            if a.rank != b.rank { return a.rank < b.rank }
            if a.distance != b.distance { return a.distance < b.distance }
            if a.part != b.part { return a.part < b.part }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
        return Array(ranked.prefix(suggestionCount).map(\.name))
    }

    static func mistakes(_ typed: String, in name: String) -> (count: Int, part: Int)? {
        guard !typed.isEmpty else { return nil }
        var best: (count: Int, part: Int)?
        let wholeLimit = max(1, typed.count / 3)
        let whole = distance(typed, name, limit: wholeLimit)
        if whole <= wholeLimit { best = (whole, 0) }
        let partLimit = min(max(1, typed.count / 4), (best?.count ?? .max) - 1)
        guard partLimit >= 0 else { return best }
        let letters = Array(name)
        let shortest = max(1, typed.count - partLimit), longest = min(letters.count, typed.count + partLimit)
        var parts = shortest <= longest ? (shortest...longest).map { (String(letters.prefix($0)), 1) } : []
        for word in name.split(whereSeparator: { !$0.isLetter && !$0.isNumber }) where word.count < letters.count {
            parts.append((String(word), 2))
            if word.count > typed.count { parts.append((String(word.prefix(typed.count)), 2)) }
        }
        for (part, kind) in parts {
            let found = distance(typed, part, limit: partLimit)
            if found <= partLimit, found < (best?.count ?? .max) { best = (found, kind) }
        }
        return best
    }

    static func fold(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }

    static func distance(_ a: String, _ b: String, limit: Int) -> Int {
        let a = Array(a), b = Array(b)
        if abs(a.count - b.count) > limit { return limit &+ 1 }
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var before = [Int](repeating: 0, count: b.count + 1)
        var previous = Array(0...b.count)
        var current = [Int](repeating: 0, count: b.count + 1)
        for i in 1...a.count {
            current[0] = i
            var smallest = current[0]
            for j in 1...b.count {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                var value = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + cost)
                if i > 1, j > 1, a[i - 1] == b[j - 2], a[i - 2] == b[j - 1] { value = min(value, before[j - 2] + 1) }
                current[j] = value
                smallest = min(smallest, value)
            }
            if smallest > limit { return limit &+ 1 }
            (before, previous, current) = (previous, current, before)
        }
        return previous[b.count]
    }
}
