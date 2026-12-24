import Foundation

public struct ImportChoices: Equatable, Sendable {
    public var fontFolder = true
    public var otherFiles = true
    public var sets: Set<String> = []
    public var smartSets: Set<String> = []
    public var tags = true
    public var ratings = true
    public var classifications = true
    public var comments = true
    public var history = true
    public var activate = false
    public var removeCopies = true

    public init(for library: ImportedLibrary) {
        sets = Set(library.sets.filter { !$0.isBuiltIn && !$0.isFolder }.map(\.id))
        smartSets = Set(library.smartSets.filter(\.unsupported.isEmpty).map(\.id))
        activate = !library.active.isEmpty
    }
}

public struct ImportSummary: Equatable, Sendable {
    public var fonts = 0
    public var notCopied = 0
    public var sets = 0
    public var applicationSets = 0
    public var smartSets = 0
    public var tags = 0
    public var ratedFamilies = 0
    public var classifiedFamilies = 0
    public var classifications = 0
    public var notedFamilies = 0
    public var activated = 0
    public var removedCopies = 0
    public var notFound = 0
    public var emptySets: [String] = []
    public var skippedSmartSets: [String] = []
    public var missingApps: [String] = []

    public init() {}
}

public enum LibraryImport {
    public static func fontFiles(_ imported: ImportedLibrary, choices: ImportChoices, data: inout UserData,
                                 locations: Locations) -> [(path: String, source: String)] {
        let isRead = readCheck(data: data, locations: locations)
        var files: [(path: String, source: String)] = []
        if choices.fontFolder, let folder = imported.fontFolder {
            if WatchedFolder.detectAppName(forPath: folder) != nil {
                data.showAdobeAppFolders = true
            } else if let bundled = imported.bundledFonts {
                let source = URL(fileURLWithPath: bundled.folder.resolvingSymlinksInPath().path)
                // A backup is a file anyone could have made: take only font files, and only from inside the unzipped backup, never through a symbolic link or out of it.
                for file in bundled.files where FontFormat.isFontFile(file) {
                    let parts = file.split(separator: "/", omittingEmptySubsequences: false)
                    guard !parts.isEmpty, parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else { continue }
                    let from = source.appendingPathComponent(file)
                    guard from.resolvingSymlinksInPath().path == from.path,
                          (try? from.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true,
                          !isRead(folder + "/" + file)
                    else { continue }
                    files.append((folder + "/" + file, from.path))
                }
            } else {
                files += imported.fontFolderFiles.filter { FontFormat.isFontFile($0) && !isRead($0) }.map { ($0, $0) }
            }
        }
        if choices.otherFiles {
            files += imported.otherFiles.filter { FontFormat.isFontFile($0) && !isRead($0) }.map { ($0, $0) }
        }
        return files
    }

    public static func filesAlreadyRead(_ imported: ImportedLibrary, choices: ImportChoices, data: UserData, locations: Locations) -> [String] {
        let isRead = readCheck(data: data, locations: locations)
        var files: [String] = []
        if choices.fontFolder, imported.bundledFonts == nil { files += imported.fontFolderFiles }
        if choices.otherFiles { files += imported.otherFiles }
        var referred = choices.activate ? imported.active : []
        for set in imported.sets where !set.isFolder && choices.sets.contains(set.id) { referred += set.fonts }
        if choices.tags { referred += imported.tags.flatMap(\.fonts) }
        if choices.ratings { referred += imported.ratings.map(\.font) }
        if choices.classifications { referred += imported.classifications.map(\.font) }
        if choices.comments { referred += imported.comments.flatMap(\.fonts) }
        if choices.history { referred += imported.history.flatMap(\.fonts) }
        files += referred.compactMap(\.path)
        return Array(Set(files.filter { FontFormat.isFontFile($0) && isRead($0) })).sorted()
    }

    private static func readCheck(data: UserData, locations: Locations) -> (String) -> Bool {
        let folders = [locations.userFonts.path, locations.allUsersFonts.path] + locations.inactiveFolders.map(\.path) + data.scannedFolders().map(\.path)
        let listed = Set(data.fontFiles)
        return { path in listed.contains(path) || folders.contains { path == $0 || path.hasPrefix($0 + "/") } }
    }

    public static func removeCopies(_ imported: ImportedLibrary, libraryPaths: (_ origin: String) -> [String]) -> Int {
        // Only the copies the reader found, verified eligible first, then moved to a private holding name and rechecked against an identical file elsewhere, may go to the Trash.
        imported.leftoverCopies.count { path in
            guard FontFormat.isFontFile(path), let origin = imported.leftoverCopyOrigins[path] else { return false }
            var info = stat()
            guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return false }
            let realCopy = LibraryScanner.realPath(path)
            let candidates = libraryPaths(origin)
            guard candidates.contains(where: { kept in
                LibraryScanner.realPath(kept) != realCopy && ActivationEngine.isIdenticalCopy(path, of: kept)
            }) else { return false }
            let url = URL(fileURLWithPath: path, isDirectory: false)
            let holding = url.deletingLastPathComponent().appendingPathComponent(".cicero-trash-\(UUID().uuidString)", isDirectory: false).path
            guard ActivationEngine.renameExclusively(path, to: holding) else { return false }
            var holdInfo = stat()
            let verified = lstat(holding, &holdInfo) == 0 && holdInfo.st_mode & S_IFMT == S_IFREG
                && candidates.contains { kept in
                    LibraryScanner.realPath(kept) != realCopy && ActivationEngine.isIdenticalCopy(holding, of: kept)
                }
            if verified && Trash.moves(URL(fileURLWithPath: holding, isDirectory: false)) { return true }
            _ = ActivationEngine.renameExclusively(holding, to: path)
            return false
        }
    }

    public static func apply(_ imported: ImportedLibrary, choices: ImportChoices, to data: inout UserData, library: Library,
                             paths: [String: String] = [:], appFolders: [URL] = AppFinder.defaultFolders, copiedInOn: Set<String> = [])
        -> (summary: ImportSummary, activate: [LibraryFace]) {
        let matcher = FontMatcher(library)
        var summary = ImportSummary()
        var notFound = Set<ImportedFont>()
        func faces(_ fonts: [ImportedFont], wholeFiles: Bool = false) -> [(family: Family, face: LibraryFace)] {
            fonts.flatMap { font in
                var copied = font
                if let path = font.path, let copy = paths[path] { copied.path = copy }
                let found = matcher.faces(copied, wholeFile: wholeFiles)
                if found.isEmpty { notFound.insert(font) }
                return found
            }
        }
        func families(_ fonts: [ImportedFont]) -> [Family] {
            var seen = Set<String>()
            return faces(fonts).map(\.family).filter { seen.insert($0.id).inserted }
        }

        var setIDs: [String: UUID] = [:]
        let foldersByID = Dictionary(imported.sets.filter(\.isFolder).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        func folderChain(_ id: String?) -> [ImportedSet] {
            var chain: [ImportedSet] = []
            var seen = Set<String>()
            var current = id
            while let key = current, seen.insert(key).inserted, let folder = foldersByID[key] {
                chain.append(folder)
                current = folder.parentID
            }
            return chain.reversed()
        }
        func ensureFolder(_ id: String?) -> UUID? {
            guard let id else { return nil }
            if let existing = setIDs[id] { return existing }
            let chain = folderChain(id)
            guard !chain.isEmpty else { return nil }
            let direct = chain.prefix(max(0, UserData.folderLevels - 1))
            var parent: UUID?
            for folder in direct {
                if let existing = setIDs[folder.id] {
                    parent = existing
                    continue
                }
                if let existing = data.sets.first(where: { $0.parentID == parent && $0.name == folder.name && $0.apps.isEmpty }) {
                    setIDs[folder.id] = existing.id
                    parent = existing.id
                } else {
                    let created = FontSet(name: folder.name, parentID: parent)
                    data.sets.append(created)
                    setIDs[folder.id] = created.id
                    parent = created.id
                }
            }
            if chain.count >= UserData.folderLevels {
                let tail = chain.dropFirst(UserData.folderLevels - 1).map(\.name).joined(separator: " / ")
                if let existing = data.sets.first(where: { $0.parentID == parent && $0.name == tail && $0.apps.isEmpty }) {
                    setIDs[id] = existing.id
                    return existing.id
                }
                let created = FontSet(name: tail, parentID: parent)
                data.sets.append(created)
                setIDs[id] = created.id
                return created.id
            }
            return parent
        }
        func placed(_ name: String, under parentID: String?) -> (parent: UUID?, name: String) {
            let chain = folderChain(parentID)
            if chain.count >= UserData.folderLevels {
                let keptParent = chain.count > 1 ? ensureFolder(chain[UserData.folderLevels - 2].id) : nil
                let prefix = chain.dropFirst(UserData.folderLevels - 1).map(\.name).joined(separator: " / ")
                return (keptParent, "\(prefix) / \(name)")
            }
            return (ensureFolder(parentID), name)
        }
        func existingSpot(_ name: String, under parentID: String?) -> (parent: UUID?, name: String)? {
            let chain = folderChain(parentID)
            let direct = chain.prefix(min(chain.count, UserData.folderLevels - 1))
            var parent: UUID?
            for folder in direct {
                if let known = setIDs[folder.id] {
                    parent = known
                } else if let existing = data.sets.first(where: { $0.parentID == parent && $0.name == folder.name && $0.apps.isEmpty }) {
                    parent = existing.id
                } else {
                    return nil
                }
            }
            if chain.count >= UserData.folderLevels {
                let prefix = chain.dropFirst(UserData.folderLevels - 1).map(\.name).joined(separator: " / ")
                return (parent, "\(prefix) / \(name)")
            }
            return (parent, name)
        }

        var cachedApps: AppFinder?
        func appFinder() -> AppFinder {
            if let cachedApps { return cachedApps }
            let finder = AppFinder(folders: appFolders)
            cachedApps = finder
            return finder
        }
        for set in imported.sets where !set.isFolder && choices.sets.contains(set.id) {
            var whole: [String] = []
            var styles: [String: [String]] = [:]
            var order: [String] = []
            var matched: [String: (family: Family, styles: Set<String>)] = [:]
            for (family, face) in faces(set.fonts, wholeFiles: true) {
                if matched[family.id] == nil { order.append(family.id) }
                matched[family.id, default: (family, [])].styles.insert(face.face.postScriptName)
            }
            for name in set.families {
                guard let family = matcher.family(named: name) else {
                    notFound.insert(ImportedFont(family: name))
                    continue
                }
                if matched[family.id] == nil { order.append(family.id) }
                let kept = family.faces.map(\.face.postScriptName).filter { !set.excluded.contains($0) }
                matched[family.id, default: (family, [])].styles.formUnion(kept)
            }
            for id in order {
                guard let entry = matched[id], !entry.styles.isEmpty else { continue }
                let all = entry.family.faces.map(\.face.postScriptName)
                if all.allSatisfy(entry.styles.contains) {
                    whole.append(id)
                } else {
                    styles[id] = all.filter(entry.styles.contains)
                }
            }
            var linked: [LinkedApp] = []
            if !set.apps.isEmpty {
                let apps = appFinder()
                for path in set.apps {
                    if let app = apps.app(at: path) {
                        if !linked.contains(where: { $0.bundleID == app.bundleID }) { linked.append(app) }
                    } else {
                        let name = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
                        if !summary.missingApps.contains(name) { summary.missingApps.append(name) }
                    }
                }
            }
            func takesApps(_ existing: FontSet) -> Bool {
                linked.isEmpty || !existing.apps.isEmpty || data.canLinkApps(toSet: existing.id)
            }
            let flatExistingIndex = set.path.flatMap { path in
                path != set.name ? data.sets.firstIndex(where: { $0.parentID == nil && $0.name == path && takesApps($0) }) : nil
            }
            func merge(into index: Int) -> Bool {
                let before = data.sets[index]
                data.sets[index].add(families: whole)
                data.sets[index].add(styles: styles)
                for app in linked where !data.sets[index].apps.contains(where: { $0.bundleID == app.bundleID }) {
                    data.sets[index].apps.append(app)
                }
                setIDs[set.id] = data.sets[index].id
                return data.sets[index] != before
            }
            let changed: Bool
            if let index = flatExistingIndex {
                changed = merge(into: index)
            } else if whole.isEmpty, styles.isEmpty, set.count > 0 {
                summary.emptySets.append(set.path ?? set.name)
                continue
            } else {
                let spot = set.isApplicationSet ? (parent: nil, name: set.path ?? set.name) : placed(set.name, under: set.parentID)
                let parent = spot.parent, name = spot.name
                if let index = data.sets.firstIndex(where: { $0.parentID == parent && $0.name == name && takesApps($0) }) {
                    changed = merge(into: index)
                } else {
                    let new = FontSet(name: name, parentID: parent, families: whole, styles: styles, apps: linked)
                    data.sets.append(new)
                    setIDs[set.id] = new.id
                    changed = true
                }
            }
            guard changed else { continue }
            if set.isApplicationSet { summary.applicationSets += 1 } else { summary.sets += 1 }
        }

        if choices.tags {
            for tag in imported.tags {
                var changed = false
                if !data.tags.contains(tag.name) {
                    data.tags.append(tag.name)
                    data.tagColors[tag.name] = tag.color
                    changed = true
                }
                for family in families(tag.fonts) {
                    var names = data.familyTags[family.id] ?? []
                    guard !names.contains(tag.name) else { continue }
                    names.append(tag.name)
                    data.familyTags[family.id] = names
                    changed = true
                }
                if changed { summary.tags += 1 }
            }
        }

        let setPaths = Dictionary(imported.sets.map { ($0.id, $0.path ?? $0.name) }, uniquingKeysWith: { first, _ in first })
        var existingSetByName: [String: UUID] = [:]
        var existingSetByPath: [String: UUID] = [:]
        for existing in data.sets {
            if existingSetByName[existing.name] == nil { existingSetByName[existing.name] = existing.id }
            let full = data.path(ofSet: existing.id)
            if existingSetByPath[full] == nil { existingSetByPath[full] = existing.id }
        }
        for smart in imported.smartSets where choices.smartSets.contains(smart.id) {
            let flatName = smart.path ?? smart.name
            if data.smartSets.contains(where: { $0.parentID == nil && $0.name == flatName }) { continue }
            var rules = smart.rules
            var complete = smart.unsupported.isEmpty
            for index in rules.indices {
                switch rules[index].field {
                case .set:
                    let id = rules[index].value
                    let existing = setPaths[id].flatMap { path in
                        existingSetByName[path] ?? existingSetByPath[path]
                    }
                    if let uuid = setIDs[id] ?? existing { rules[index].value = uuid.uuidString } else { complete = false }
                case .tag:
                    if !data.tags.contains(rules[index].value) { complete = false }
                default:
                    break
                }
            }
            guard complete else {
                summary.skippedSmartSets.append(smart.path ?? smart.name)
                continue
            }
            if let spot = existingSpot(smart.name, under: smart.parentID),
               data.smartSets.contains(where: { $0.parentID == spot.parent && $0.name == spot.name }) {
                continue
            }
            let spot = placed(smart.name, under: smart.parentID)
            guard !data.smartSets.contains(where: { $0.parentID == spot.parent && $0.name == spot.name }) else { continue }
            data.smartSets.append(SmartSet(name: spot.name, parentID: spot.parent, matchAll: smart.matchAll, rules: rules))
            summary.smartSets += 1
        }

        if choices.ratings {
            var stars: [String: Int] = [:]
            for rating in imported.ratings {
                for (family, _) in faces([rating.font]) { stars[family.id] = max(stars[family.id] ?? 0, rating.stars) }
            }
            for (family, value) in stars where data.familyRatings[family] == nil {
                data.familyRatings[family] = value
                summary.ratedFamilies += 1
            }
        }

        if choices.classifications {
            var votes: [String: [String: Int]] = [:]
            var families: [String: Family] = [:]
            var custom = Set<String>()
            for classification in imported.classifications {
                let name = classification.builtIn.map { data.classificationRenames[$0.rawValue] ?? $0.rawValue } ?? classification.name
                if classification.builtIn == nil { custom.insert(name) }
                for (family, _) in faces([classification.font]) {
                    votes[family.id, default: [:]][name, default: 0] += 1
                    families[family.id] = family
                }
            }
            for (id, counts) in votes.sorted(by: { $0.key < $1.key }) where data.classificationOverrides[id] == nil {
                guard let family = families[id],
                      let name = counts.max(by: { $0.value < $1.value || $0.value == $1.value && $0.key > $1.key })?.key else { continue }
                let suggested = data.classificationRenames[family.classification.rawValue] ?? family.classification.rawValue
                guard name != suggested || custom.contains(name) else { continue }
                if custom.contains(name), !data.classifications.contains(name),
                   !Classification.allCases.contains(where: { (data.classificationRenames[$0.rawValue] ?? $0.rawValue) == name }) {
                    data.classifications.append(name)
                    summary.classifications += 1
                }
                data.classificationOverrides[id] = name
                summary.classifiedFamilies += 1
            }
        }

        if choices.comments {
            var notes: [String: [String]] = [:]
            for comment in imported.comments {
                let text = comment.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { continue }
                for family in families(comment.fonts) where !(notes[family.id] ?? []).contains(text) { notes[family.id, default: []].append(text) }
            }
            for (family, texts) in notes where data.familyNotes[family] == nil {
                data.familyNotes[family] = texts.joined(separator: "\n")
                summary.notedFamilies += 1
            }
        }

        if choices.history {
            var histories: [String: ActivationHistory] = [:]
            for entry in imported.history {
                for family in families(entry.fonts) {
                    var history = histories[family.id] ?? ActivationHistory()
                    history.count = max(history.count, entry.count)
                    history.last = [history.last, entry.last].compactMap { $0 }.max()
                    histories[family.id] = history
                }
            }
            for (family, history) in histories {
                var merged = data.activations[family] ?? ActivationHistory()
                merged.count = max(merged.count, history.count)
                merged.last = [merged.last, history.last].compactMap { $0 }.max()
                data.activations[family] = merged
            }
        }

        var activate: [LibraryFace] = []
        if choices.activate {
            var seen = Set<FaceID>()
            activate = faces(imported.active).map(\.face)
                .filter { ($0.canActivate || copiedInOn.contains($0.face.path)) && seen.insert($0.face.id).inserted }
        }
        summary.notFound = notFound.count
        data.repairHierarchy()
        return (summary, activate)
    }
}

public struct AppFinder: Sendable {
    public static var defaultFolders: [URL] {
        [URL(fileURLWithPath: "/Applications"), URL(fileURLWithPath: "/System/Applications"),
         FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications")]
    }

    private let installed: [(name: String, url: URL)]

    public init(folders: [URL]) {
        let fm = FileManager.default
        var found: [(String, URL)] = []
        func look(in folder: URL, depth: Int) {
            let children = (try? Reachability.listing({ try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey], options: .skipsHiddenFiles) })) ?? []
            for child in children {
                if child.pathExtension == "app" {
                    found.append((child.deletingPathExtension().lastPathComponent, child))
                } else if depth > 0, (try? child.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
                    look(in: child, depth: depth - 1)
                }
            }
        }
        for folder in folders { look(in: folder, depth: 1) }
        installed = found
    }

    public func app(at path: String) -> LinkedApp? {
        let url = URL(fileURLWithPath: path)
        if let app = Self.linked(url) { return app }
        let name = url.deletingPathExtension().lastPathComponent
        if let same = installed.first(where: { $0.name == name }), let app = Self.linked(same.url) { return app }
        let base = Self.withoutYear(name)
        guard base != name else { return nil }
        let others = installed.filter { Self.withoutYear($0.name) == base }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedDescending }
        return others.lazy.compactMap { Self.linked($0.url) }.first
    }

    private static func linked(_ url: URL) -> LinkedApp? {
        guard let bundleID = Bundle(url: url)?.bundleIdentifier else { return nil }
        let name = (FileManager.default.displayName(atPath: url.path) as NSString).deletingPathExtension
        return LinkedApp(bundleID: bundleID, name: name, path: url.path)
    }

    private static func withoutYear(_ name: String) -> String {
        name.replacing(/\s(19|20)\d\d$/, with: "")
    }
}
