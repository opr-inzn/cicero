import Foundation

public enum FontBaseImport {
    public enum Failure: Error, Equatable {
        case notALibrary
    }

    public static let bundleIdentifier = "com.dominiklevitsky.fontbase"

    public static func folder(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL? {
        let url = home.appendingPathComponent("Library/Application Support/FontBase", isDirectory: true)
        return leveldb(in: url) != nil ? url : nil
    }

    public static func copiesFolder(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        home.appendingPathComponent("Library/Fonts/FontBase", isDirectory: true)
    }

    public static func leveldb(in url: URL) -> URL? {
        let name = "file__0.indexeddb.leveldb"
        let candidates = [url, url.appendingPathComponent(name), url.appendingPathComponent("IndexedDB").appendingPathComponent(name)]
        return candidates.first { candidate in
            candidate.lastPathComponent.hasSuffix(".indexeddb.leveldb")
                && FileManager.default.fileExists(atPath: candidate.appendingPathComponent("CURRENT").path)
        }
    }

    public static func read(_ url: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser) throws -> ImportedLibrary {
        guard let leveldb = leveldb(in: url) else { throw Failure.notALibrary }
        var values: [String: JSValue] = [:]
        var incomplete = false
        // FontBase writes while it's open, so a file read at that moment can end in half a record.
        for attempt in 1...3 {
            incomplete = false
            do {
                values = try ChromiumIndexedDB.values(in: leveldb, database: "fontbase", store: "fontbase_db") { key in
                    switch key {
                    case nil, "fontbase_settings", "fontbase_pathsAll", "fontbase_fontsAll", "fontbase_collectionsAll",
                         "fontbase_fontsTagsUser", "fontbase_fontsStatus": incomplete = true
                    default: break
                    }
                }
            } catch {
                guard attempt < 3 else { throw Failure.notALibrary }
                incomplete = true
            }
            guard incomplete, attempt < 3 else { break }
            Thread.sleep(forTimeInterval: 0.4)
        }
        guard values["fontbase_pathsAll"] != nil || values["fontbase_settings"] != nil else { throw Failure.notALibrary }
        var library = Reader(values: values, home: home.path).library(copies: isThisMacs(url, home: home) ? copiesFolder(home: home) : nil)
        if incomplete { library.notes.append(String(localized: "parts of FontBase’s library that Cicero couldn’t read")) }
        return library
    }

    public static func isThisMacs(_ url: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Bool {
        guard let leveldb = leveldb(in: url), let folder = folder(home: home) else { return false }
        return leveldb.standardizedFileURL.path.hasPrefix(folder.standardizedFileURL.path + "/")
    }

    struct Reader {
        let values: [String: JSValue]
        let home: String
        let fm = FileManager.default

        func library(copies: URL?) -> ImportedLibrary {
            var library = ImportedLibrary(source: .fontBase)
            let root = rootFolder()
            let realRoot = LibraryScanner.realPath(root)

            var pathOf: [String: String] = [:]
            var located: [String: String] = [:]
            var missing = 0
            var notDownloaded: [String: Int] = [:]
            var unreadable: [FontExplorerImport.UnreadableKind: Int] = [:]
            var other = Set<String>()
            var count = 0
            var inFolder: [String] = []
            for (relative, entry) in values["fontbase_pathsAll"]?.properties ?? [] {
                guard relative.hasPrefix("/"), !relative.split(separator: "/").contains("..") else { continue }
                if let id = entry["id"]?.string, pathOf[id] == nil { pathOf[id] = relative }
                let path = root + relative
                guard fm.fileExists(atPath: path) else {
                    let parts = relative.split(separator: "/")
                    if entry["url"]?.string != nil, parts.count > 2, parts[0] == "Providers" {
                        notDownloaded[String(parts[1]), default: 0] += 1
                    } else {
                        missing += 1
                    }
                    continue
                }
                let ext = (path as NSString).pathExtension
                guard FontFormat.fileExtensions.contains(ext.lowercased()) else {
                    unreadable[FontExplorerImport.UnreadableKind(extension: ext), default: 0] += 1
                    continue
                }
                let real = LibraryScanner.realPath(path)
                if real.hasPrefix(realRoot + "/") {
                    located[relative] = path
                    inFolder.append(path)
                    count += 1
                } else {
                    located[relative] = real
                    other.insert(real)
                }
            }
            if fm.fileExists(atPath: root) {
                library.fontFolder = root
                library.fontFolderCount = count
                library.fontFolderFiles = inFolder.sorted()
            } else if !(values["fontbase_pathsAll"]?.properties ?? []).isEmpty {
                library.notes.append(String(localized: "FontBase’s folder, \((root as NSString).abbreviatingWithTildeInPath), which isn’t on this Mac"))
            }
            library.otherFiles = other.sorted()

            let names = Dictionary((values["fontbase_fontsAll"]?.properties ?? []).map { ($0.key, $0.value) }, uniquingKeysWith: { first, _ in first })
            func font(_ id: String, at relative: String? = nil) -> ImportedFont {
                let path = (relative ?? pathOf[id]).map { located[$0] ?? root + $0 }
                return ImportedFont(path: path, postScriptName: id, family: names[id]?["fontFamilyName"]?.string,
                                    style: names[id]?["fontSubFamily"]?.string)
            }

            var otherCollections: [String] = []
            for (id, collection) in values["fontbase_collectionsAll"]?.properties ?? [] {
                let type = collection["type"]?.string ?? ""
                let ids = collection["query"]?["ids"]?.array?.compactMap(\.string) ?? []
                let name = collection["name"]?.string ?? id
                switch type {
                case "default":
                    continue
                case "favorites":
                    if !ids.isEmpty { library.sets.append(ImportedSet(id: id, name: name, fonts: ids.map { font($0) })) }
                case "":
                    library.sets.append(ImportedSet(id: id, name: name, fonts: ids.map { font($0) }))
                default:
                    otherCollections.append(name)
                }
            }

            var tagged: [String: [ImportedFont]] = [:]
            var tagOrder: [String] = []
            for (id, tags) in values["fontbase_fontsTagsUser"]?.properties ?? [] {
                for tag in tags.array?.compactMap(\.string) ?? [] {
                    let name = tag.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !name.isEmpty else { continue }
                    if tagged[name] == nil { tagOrder.append(name) }
                    tagged[name, default: []].append(font(id))
                }
            }
            library.tags = tagOrder.map { ImportedTag(name: $0, color: nil, fonts: tagged[$0] ?? []) }

            var active: [String: String] = [:]
            for (id, relative) in values["fontbase_fontsStatus"]?.properties ?? [] {
                guard let relative = relative.string, relative.hasPrefix("/"), !relative.split(separator: "/").contains("..") else { continue }
                library.active.append(font(id, at: relative))
                if let path = located[relative] { active[id] = path }
            }

            if let copies, let files = try? Reachability.listing({ try fm.contentsOfDirectory(at: copies, includingPropertiesForKeys: nil, options: .skipsHiddenFiles) }) {
                for file in files where FontFormat.fileExtensions.contains(file.pathExtension.lowercased()) {
                    guard let origin = active[file.deletingPathExtension().lastPathComponent] else { continue }
                    library.leftoverCopyOrigins[file.path] = origin
                }
                library.leftoverCopies = library.leftoverCopyOrigins.keys.sorted()
            }

            notes(&library, otherCollections: otherCollections, missing: missing, notDownloaded: notDownloaded, unreadable: unreadable)
            return library
        }

        private func notes(_ library: inout ImportedLibrary, otherCollections: [String], missing: Int, notDownloaded: [String: Int],
                           unreadable: [FontExplorerImport.UnreadableKind: Int]) {
            if !otherCollections.isEmpty {
                let names = otherCollections.map { String(localized: "“\($0)”") }.listed()
                library.notes.append(otherCollections.count == 1
                    ? String(localized: "the collection \(names)")
                    : String(localized: "the collections \(names)"))
            }
            let automatic = ["fontbase_fontsTagsSystem", "fontbase_fontsTagsCrowd"].contains { !(values[$0]?.properties ?? []).isEmpty }
            if automatic { library.notes.append(String(localized: "automatic FontBase tags, like Sans and Script")) }
            let edited = values["fontbase_fontsOverrides"]?.properties?.count ?? 0
            if edited > 0 {
                library.notes.append(edited == 1
                    ? String(localized: "your changes to 1 font’s details")
                    : String(localized: "your changes to \(edited.plain) fonts’ details"))
            }
            let licenses = values["fontbase_licensesAll"]?.properties?.count ?? 0
            if licenses > 0 {
                library.notes.append(licenses == 1 ? String(localized: "1 license you added") : String(localized: "\(licenses.plain) licenses you added"))
            }
            let activeFolders = (values["fontbase_foldersAll"]?.properties ?? []).filter { $0.value["status"]?.string == "active" && $0.value["virtual"]?.bool != true }
            if !activeFolders.isEmpty {
                library.notes.append(activeFolders.count == 1
                    ? String(localized: "automatically activating new fonts in the active folder")
                    : String(localized: "automatically activating new fonts in active folders"))
            }
            library.notes.append(String(localized: "sample texts and preview settings"))
            for kind in FontExplorerImport.UnreadableKind.allCases {
                if let count = unreadable[kind] { library.notes.append(kind.describe(count)) }
            }
            let total = notDownloaded.values.reduce(0, +)
            if total > 0 {
                let providers = notDownloaded.keys.sorted().listed()
                library.notes.append(total == 1
                    ? String(localized: "1 \(providers) font you haven’t downloaded")
                    : String(localized: "\(total.plain) \(providers) fonts you haven’t downloaded"))
            }
            if missing > 0 {
                library.notes.append(missing == 1
                    ? String(localized: "1 font file that isn’t on this Mac")
                    : String(localized: "\(missing.plain) font files that aren’t on this Mac"))
            }
        }

        private func rootFolder() -> String {
            var root = values["fontbase_settings"]?["rootFolder"]?.string ?? home + "/FontBase"
            while root.count > 1, root.hasSuffix("/") { root.removeLast() }
            let parts = root.split(separator: "/")
            if !fm.fileExists(atPath: root), root.hasPrefix("/Users/"), parts.count >= 2, parts[1] != "Shared" {
                let oldHome = "/Users/\(parts[1])"
                if oldHome != home { root = home + root.dropFirst(oldHome.count) }
            }
            return root
        }
    }
}
