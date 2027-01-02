import CiceroCore
import Foundation

public enum WriteCommand: Codable, Sendable, Equatable {
    case activate(families: [String], folder: String?, untilQuit: Bool, tag: String? = nil)
    case deactivate(families: [String], folder: String?, tag: String? = nil)
    // Cases of their own: an open Cicero from before them must refuse the change, as it would leave out the styles and turn the whole family on or off.
    case turnOn(ActivationTargets, untilQuit: Bool)
    case turnOff(ActivationTargets)
    case tagColor(tag: String, color: String)
    case smartFolderCreate(name: String, parent: String?, matchAll: Bool, rules: [SmartRule])
    case folderMove(folder: String, parent: String?)
    case locationAdd(path: String)
    case trash(families: [String])
    case showConflicts
    case importFrom(ImportApp)
    case tagCreate(name: String, color: String?)
    case tagAdd(tag: String, families: [String])
    case tagRemove(tag: String, families: [String])
    case tagRename(tag: String, name: String)
    case tagDelete(tags: [String])
    case folderCreate(name: String, parent: String?)
    case folderAdd(folder: String, families: [String])
    case folderRemove(folder: String, families: [String])
    case folderRename(folder: String, name: String)
    case folderDelete(folders: [String])
    // Not folderRename and folderDelete: an open Cicero from before smart folders had names here would take another folder of that name and delete it.
    case anyFolderRename(folder: String, name: String)
    case anyFolderDelete(folders: [String])
    case rate(families: [String], stars: Int)
    case note(family: String, text: String, append: Bool)
    case rescan

    public var activates: Bool {
        switch self {
        case .activate, .deactivate, .turnOn, .turnOff: true
        default: false
        }
    }

    public var needsApp: Bool {
        switch self {
        case .trash, .showConflicts, .importFrom: true
        default: false
        }
    }

    public var needsLibrary: Bool {
        switch self {
        case .tagCreate, .tagRename, .tagDelete, .tagColor, .folderCreate, .smartFolderCreate, .folderMove, .folderRename, .folderDelete, .anyFolderRename, .anyFolderDelete, .locationAdd, .rescan, .showConflicts, .importFrom: false
        default: true
        }
    }
}

public enum ImportApp: String, Codable, CaseIterable, Sendable {
    case fontExplorer = "FontExplorer"
    case fontBase = "FontBase"
    case fontBook = "FontBook"
}

public struct WriteRequest: Codable, Sendable, Equatable {
    public var command: WriteCommand
    public var confirmed: Bool
    public var shown: ShownFonts
    public var sender: Requests.Sender?

    public init(_ command: WriteCommand, confirmed: Bool = false, shown: ShownFonts = ShownFonts()) {
        self.command = command
        self.confirmed = confirmed
        self.shown = shown
    }
}

@MainActor
public protocol Writer: AnyObject {
    var data: UserData { get }
    func update(_ change: (inout UserData) -> Void)
    func versionsToTurnOn(_ faces: [LibraryFace]) async -> [LibraryFace]
    func activate(_ faces: [LibraryFace], untilQuit: Bool, checked: Set<String>) async throws -> ActivationResult
    func deactivate(_ faces: [LibraryFace]) async throws -> ActivationResult
    @discardableResult func rescan(shown: ShownFonts) async -> Library?
    func download(_ paths: [String]) async throws -> [String]
    var isApp: Bool { get }
    func renameTag(_ old: String, to new: String)
    func deleteTags(_ names: Set<String>)
    func renameFolder(_ id: UUID, to name: String)
    func deleteFolders(_ ids: Set<UUID>)
    func deleteSmartFolders(_ ids: Set<UUID>)
    func moveFolder(_ item: SidebarItem, to parent: UUID?)
    func addLocation(_ url: URL) async throws -> [JSON]
    func askToTrash(_ families: [Family]) throws
    func showConflicts() throws
    func startImport(from app: ImportApp) throws
}

public extension Writer {
    func renameTag(_ old: String, to new: String) { update { $0.renameTag(old, to: new) } }
    func deleteTags(_ names: Set<String>) { update { $0.deleteTags(names) } }
    func renameFolder(_ id: UUID, to name: String) { update { $0.renameSet(id, to: name) } }
    func deleteFolders(_ ids: Set<UUID>) { update { $0.deleteSets(ids) } }
    func deleteSmartFolders(_ ids: Set<UUID>) { update { $0.deleteSmartSets(ids) } }

    func moveFolder(_ item: SidebarItem, to parent: UUID?) {
        update { data in
            switch item {
            case .set(let id): data.moveSets([id], to: parent)
            case .smartSet(let id): data.moveSmartSets([id], to: parent)
            default: break
            }
        }
    }

    func askToTrash(_ families: [Family]) throws { throw WriteRunner.needsApp }
    func showConflicts() throws { throw WriteRunner.needsApp }
    func startImport(from app: ImportApp) throws { throw WriteRunner.needsApp }

    func download(_ paths: [String]) async throws -> [String] {
        let failed = await Reachability.download(paths, progress: { _ in })
        FontLoader.shared.invalidate(paths: Set(paths).subtracting(failed))
        return failed
    }
}

@MainActor
public enum WriteRunner {
    public static func run(_ request: WriteRequest, in context: LibraryContext, writer: Writer) async throws -> JSON {
        switch request.command {
        case .rescan:
            await writer.rescan(shown: ShownFonts())
            return changes(changed: [], unchanged: [])
        case .activate(let families, let folder, let untilQuit, let tag):
            return try await turnOn(ActivationTargets(families: families, folder: folder, tag: tag), untilQuit: untilQuit, request, in: context, writer: writer)
        case .deactivate(let families, let folder, let tag):
            return try await turnOff(ActivationTargets(families: families, folder: folder, tag: tag), in: context, writer: writer)
        case .turnOn(let targets, let untilQuit):
            return try await turnOn(targets, untilQuit: untilQuit, request, in: context, writer: writer)
        case .turnOff(let targets):
            return try await turnOff(targets, in: context, writer: writer)
        case .tagCreate(let name, let color):
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { throw CommandError.invalid("A tag needs a name.") }
            let tagColor = try color.map(Self.color)
            if let existing = writer.data.tags.first(where: { Names.fold($0) == Names.fold(trimmed) }) {
                return changes(changed: [], unchanged: [existing])
            }
            let made = tagColor ?? TagColor.next(after: writer.data.tagColors.values)
            writer.update { $0.addTag(named: trimmed, color: made) }
            return changes(changed: [trimmed], unchanged: [])
        case .tagAdd(let typed, let families), .tagRemove(let typed, let families):
            let adding = if case .tagAdd = request.command { true } else { false }
            let tag = try Names.tag(typed, in: writer.data)
            let ids = try familyIDs(families, in: context)
            let has = Set(writer.data.families(tagged: tag))
            let changed = ids.filter { has.contains($0) != adding }
            if !changed.isEmpty { writer.update { $0.setTag(tag, adding, for: changed) } }
            return changes(changed: changed, unchanged: ids.filter { has.contains($0) == adding })
        case .tagColor(let typed, let color):
            let tag = try Names.tag(typed, in: writer.data)
            let color = try Self.color(color)
            if writer.data.tagColors[tag] == color { return changes(changed: [], unchanged: [tag]) }
            writer.update { $0.tagColors[tag] = color }
            return changes(changed: [tag], unchanged: [])
        case .tagRename(let typed, let name):
            let tag = try Names.tag(typed, in: writer.data)
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { throw CommandError.invalid("A tag needs a name.") }
            if trimmed == tag { return changes(changed: [], unchanged: [tag]) }
            if let other = writer.data.tags.first(where: { $0 != tag && Names.fold($0) == Names.fold(trimmed) }) {
                throw CommandError.invalid("There’s already a tag called “\(other)”. Nothing changed.")
            }
            writer.renameTag(tag, to: trimmed)
            return changes(changed: [trimmed], unchanged: [])
        case .tagDelete(let typed):
            guard !typed.isEmpty else { throw CommandError.invalid("Give at least one tag.") }
            var seen = Set<String>()
            let tags = try typed.map { try Names.tag($0, in: writer.data) }.filter { seen.insert($0).inserted }
            writer.deleteTags(Set(tags))
            return changes(changed: tags, unchanged: [])
        case .folderCreate(let name, let typedParent):
            let (trimmed, parent) = try newFolder(name, parent: typedParent, in: writer.data)
            if let existing = clash(trimmed, in: parent?.id, writer.data) {
                if existing.isSmart { throw CommandError.invalid("There’s already a smart folder called “\(existing.name)”. Nothing changed.") }
                return changes(changed: [], unchanged: [existing.path])
            }
            writer.update { $0.addSet(named: trimmed, parentID: parent?.id) }
            return changes(changed: [parent.map { "\($0.path) / \(trimmed)" } ?? trimmed], unchanged: [])
        case .smartFolderCreate(let name, let typedParent, let matchAll, let rules):
            guard !rules.isEmpty else { throw CommandError.invalid("A smart folder needs at least one --rule.") }
            let (trimmed, parent) = try newFolder(name, parent: typedParent, in: writer.data)
            if let existing = clash(trimmed, in: parent?.id, writer.data) {
                throw CommandError.invalid("There’s already a folder called “\(existing.name)”. Nothing changed.")
            }
            writer.update { $0.addSmartSet(SmartSet(name: trimmed, parentID: parent?.id, matchAll: matchAll, rules: rules)) }
            return changes(changed: [parent.map { "\($0.path) / \(trimmed)" } ?? trimmed], unchanged: [])
        case .folderMove(let typed, let typedParent):
            let folder = try Names.folderToChange(typed, among: Names.folders(in: writer.data))
            let parent = try typedParent.map { try parentFolder($0, in: writer.data) }
            if folder.parentID == parent?.id { return changes(changed: [], unchanged: [folder.path]) }
            if let other = clash(folder.name, in: parent?.id, writer.data) {
                throw CommandError.invalid("There’s already a folder called “\(other.name)” there. Nothing changed.")
            }
            let fits = folder.isSmart ? parent.map { writer.data.canHoldFolders($0.id) } ?? true : writer.data.canMove(set: folder.id, into: parent?.id)
            guard fits else {
                throw CommandError.invalid("“\(folder.name)” can’t go there: an app folder can’t hold folders or be in one, a folder can’t be in itself, and folders go \(UserData.folderLevels) levels deep. Nothing changed.")
            }
            writer.moveFolder(folder.item, to: parent?.id)
            return changes(changed: [Names.folders(in: writer.data).first { $0.id == folder.id }?.path ?? folder.name], unchanged: [])
        case .folderRename(let typed, let name), .anyFolderRename(let typed, let name):
            let smartToo = if case .anyFolderRename = request.command { true } else { false }
            let folder = try Names.folderToChange(typed, among: Names.folders(in: writer.data).filter { smartToo || !$0.isSmart })
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { throw CommandError.invalid("A folder needs a name.") }
            if trimmed == folder.name { return changes(changed: [], unchanged: [folder.name]) }
            if let other = clash(trimmed, in: folder.parentID, writer.data, besides: folder.id) {
                throw CommandError.invalid("There’s already a folder called “\(other.name)”. Nothing changed.")
            }
            if folder.isSmart {
                writer.update { data in
                    if let index = data.smartSets.firstIndex(where: { $0.id == folder.id }) { data.smartSets[index].name = trimmed }
                }
            } else {
                writer.renameFolder(folder.id, to: trimmed)
            }
            return changes(changed: [trimmed], unchanged: [])
        case .folderDelete(let typed), .anyFolderDelete(let typed):
            let smartToo = if case .anyFolderDelete = request.command { true } else { false }
            guard !typed.isEmpty else { throw CommandError.invalid("Give at least one folder.") }
            var seen = Set<UUID>()
            let known = Names.folders(in: writer.data).filter { smartToo || !$0.isSmart }
            let folders = try typed.map { try Names.folderToChange($0, among: known) }.filter { seen.insert($0.id).inserted }
            let smart = Set(folders.filter(\.isSmart).map(\.id)), plain = Set(folders.filter { !$0.isSmart }.map(\.id))
            if !smart.isEmpty { writer.deleteSmartFolders(smart) }
            if !plain.isEmpty { writer.deleteFolders(plain) }
            return changes(changed: folders.map(\.name), unchanged: [])
        case .locationAdd(let path):
            let exists = await FolderRelations.asking {
                var isFolder: ObjCBool = false
                return path.hasPrefix("/") && FileManager.default.fileExists(atPath: path, isDirectory: &isFolder) && isFolder.boolValue
            }
            guard let exists else { throw stopped }
            guard exists else {
                throw CommandError(.notFound, "There’s no folder at \(path).")
            }
            if WatchedFolder.detectAppName(forPath: path) != nil {
                throw CommandError.invalid("Adobe apps load the fonts in that folder. To see them, turn on “Show fonts installed for proofing in Adobe apps” in Cicero’s settings.")
            }
            let url = URL(fileURLWithPath: path, isDirectory: true)
            guard let relations = await FolderRelations.current(of: [path], among: { writer.data.folders + [writer.data.fontLibrary].compactMap(\.self) }) else { throw stopped }
            if let library = writer.data.fontLibrary, let place = relations.relationship(between: library.path, and: path), place != .other {
                return changes(changed: [], unchanged: [library.path])
            }
            let library = writer.data.fontLibraryLocation?.id
            if let existing = writer.data.folders.first(where: { folder in
                let relationship = relations.relationship(between: folder.path, and: path)
                return relationship == .same || (relationship == .contains && folder.id != library)
            }) {
                return changes(changed: [], unchanged: [existing.path])
            }
            let failed = try await writer.addLocation(url)
            return changes(changed: [path], unchanged: [], failed: failed)
        case .trash(let families):
            let ids = try familyIDs(families, in: context)
            try writer.askToTrash(ids.compactMap { id in context.listedFamilies.first { $0.id == id } })
            return opened("trash", families: ids)
        case .showConflicts:
            try writer.showConflicts()
            return opened("conflicts")
        case .importFrom(let app):
            try writer.startImport(from: app)
            return opened("import")
        case .folderAdd(let typed, let families), .folderRemove(let typed, let families):
            let adding = if case .folderAdd = request.command { true } else { false }
            let set = try Names.plainFolder(typed, in: writer.data)
            let ids = try familyIDs(families, in: context)
            let changed = ids.filter { adding ? !set.families.contains($0) : (set.families.contains($0) || set.styles[$0] != nil) }
            if !changed.isEmpty { writer.update { $0.setMembership(adding, for: changed, in: set.id) } }
            return changes(changed: changed, unchanged: ids.filter { !changed.contains($0) })
        case .rate(let families, let stars):
            guard (0...5).contains(stars) else { throw CommandError.invalid("Stars go from 1 to 5, or 0 to take the rating away.") }
            let ids = try familyIDs(families, in: context)
            let rating = stars == 0 ? nil : stars
            let changed = ids.filter { writer.data.familyRatings[$0] != rating }
            if !changed.isEmpty { writer.update { data in for id in changed { data.familyRatings[id] = rating } } }
            return changes(changed: changed, unchanged: ids.filter { !changed.contains($0) })
        case .note(let typed, let text, let append):
            let id = try Names.family(typed, in: context).id
            let old = writer.data.familyNotes[id]
            let blank = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            let note: String?
            if append {
                note = blank ? old : old.map { $0 + "\n" + text } ?? text
            } else {
                note = blank ? nil : text
            }
            guard note != old else { return changes(changed: [], unchanged: [id]) }
            writer.update { $0.familyNotes[id] = note }
            return changes(changed: [id], unchanged: [])
        }
    }

    private static func onlineOnlyQuestion(_ online: (paths: [String], bytes: Int64), also note: String = "") -> CommandError {
        let count = online.paths.count, size = online.bytes.formatted(.byteCount(style: .file))
        return CommandError(.needsConfirmation, (count == 1 ? "1 font file is online only. Add --yes to download \(size) and turn it on."
                                                             : "\(count.plain) font files are online only. Add --yes to download \(size) and turn them on.") + note,
                            question: .init(kind: "onlineOnly", title: count == 1 ? "Download 1 Font File?" : "Download \(count.plain) Font Files?",
                                            message: (count == 1 ? "It’s online only, so it isn’t on this Mac. To turn it on" : "They’re online only, so they aren’t on this Mac. To turn them on")
                                                + ", Cicero downloads \(size)." + note))
    }

    private static func manyNote(_ families: Int) -> String {
        " Turning on \(families.plain) families at once can also slow apps down as they open."
    }

    private static func download(_ paths: [String], writer: Writer) async throws {
        guard !paths.isEmpty else { return }
        let failed = try await writer.download(paths)
        if Task.isCancelled { throw CommandError(.failed, "The command stopped, so nothing changed.") }
        guard failed.isEmpty else {
            throw CommandError(.failed, failed.count == 1 && paths.count == 1
                ? "Couldn’t download the font file, so nothing changed. Check your connection and try again."
                : "Couldn’t download \(failed.count.plain) of \(paths.count.plain) font files, so nothing changed. Check your connection and try again.")
        }
    }

    static func familyIDs(_ names: [String], in context: LibraryContext) throws -> [String] {
        guard !names.isEmpty else { throw CommandError.invalid("Give at least one family.") }
        var seen = Set<String>()
        return try names.map { try Names.family($0, in: context).id }.filter { seen.insert($0).inserted }
    }

    public static let stopped = CommandError(.failed, "The command stopped, so nothing changed.")
    static let needsApp = CommandError(.appNotOpen, "Cicero needs to be open for this. Open Cicero, then try again.")

    private static func opened(_ what: String, families: [String]? = nil) -> JSON {
        var answer = JSONObject.answer()
        answer.set("openedInCicero", what)
        if let families { answer.set("families", families) }
        return answer.json
    }

    private static func color(_ typed: String) throws -> TagColor {
        guard let known = TagColor(rawValue: typed.lowercased()) else {
            throw CommandError.invalid("“\(typed)” isn’t a tag colour. Use one of: \(TagColor.allCases.map(\.rawValue).joined(separator: ", ")).")
        }
        return known
    }

    private static func parentFolder(_ typed: String, in data: UserData) throws -> Names.Folder {
        let parent = try Names.folder(typed, in: data)
        guard !parent.isSmart else { throw CommandError.invalid("“\(parent.name)” is a smart folder, which can’t hold folders. Nothing changed.") }
        return parent
    }

    private static func newFolder(_ name: String, parent typed: String?, in data: UserData) throws -> (name: String, parent: Names.Folder?) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw CommandError.invalid("A folder needs a name.") }
        guard let typed else { return (trimmed, nil) }
        let parent = try parentFolder(typed, in: data)
        guard data.sets.first(where: { $0.id == parent.id })?.apps.isEmpty == true else {
            throw CommandError.invalid("“\(parent.name)” is an app folder, which can’t hold folders. Nothing changed.")
        }
        guard data.canHoldFolders(parent.id) else {
            throw CommandError.invalid("“\(parent.path)” is \(UserData.folderLevels) levels deep, the most there can be. Nothing changed.")
        }
        return (trimmed, parent)
    }

    private static func clash(_ name: String, in parent: UUID?, _ data: UserData, besides id: UUID? = nil) -> Names.Folder? {
        Names.folders(in: data).first { $0.id != id && $0.parentID == parent && Names.fold($0.name) == Names.fold(name) }
    }

    // MARK: On and off

    private static func turnOn(_ targets: ActivationTargets, untilQuit: Bool, _ request: WriteRequest, in context: LibraryContext, writer: Writer) async throws -> JSON {
        if untilQuit, !writer.isApp {
            throw CommandError(.appNotOpen, "--until-quit needs Cicero open: Cicero turns those fonts off when it quits. Open Cicero, or leave out --until-quit.")
        }
        func canTurnOn(_ face: LibraryFace) -> Bool { untilQuit ? face.canActivateTemporarily : face.canActivate }
        var context = context
        var found = try targets.find(in: context, allowingOnlineOnly: true)
        let folder = context.environment.locations.userFonts
        let listed = Set(found.faces.map(\.face.path))
        let unlisted = Set(found.onlineOnly.values.joined()).subtracting(listed)
        if !unlisted.isEmpty {
            let versions = await writer.versionsToTurnOn(found.faces).map(\.face.path)
            let copies = untilQuit ? [:] : writer.data.records.office.filter { !unlisted.contains($0.key) }
            let cloud = await Task.detached { Reachability.onlineOnly(among: unlisted.union(versions), copies: copies, in: folder) }.value
            if !request.confirmed, !cloud.paths.isEmpty {
                let count = Set(found.faces.filter(canTurnOn).map(\.face.familyName)).union(found.onlineOnlyFamilies ?? Set(found.onlineOnly.keys)).count
                throw onlineOnlyQuestion(cloud, also: writer.data.asksBeforeActivating(count) ? manyNote(count) : "")
            }
            try await download(cloud.paths, writer: writer)
            let library = await writer.rescan(shown: request.shown)
            if Task.isCancelled { throw CommandError(.failed, "The command stopped, so nothing changed.") }
            if let library { context = LibraryContext(library: library, data: writer.data, shown: request.shown, environment: context.environment) }
            found = try targets.find(in: context, allowingOnlineOnly: false)
        }
        let wanted = found.faces.filter(canTurnOn)
        var checked = Set<String>()
        func online() async -> (paths: [String], bytes: Int64) {
            let copies = untilQuit ? [:] : writer.data.records.office
            let paths = await writer.versionsToTurnOn(wanted).map(\.face.path)
            let (cloud, read) = await Task.detached { (Reachability.onlineOnly(among: paths, copies: copies, in: folder), Set(paths)) }.value
            checked = read
            return cloud
        }
        let cloud = await online()
        let many = ActivationQuestions.many(for: wanted, temporarily: untilQuit, data: writer.data)
        if !request.confirmed, !cloud.paths.isEmpty {
            throw onlineOnlyQuestion(cloud, also: many.map { manyNote($0.families) } ?? "")
        }
        if !request.confirmed, let prompt = many {
            throw CommandError(.needsConfirmation, "Turning on \(prompt.families.plain) families asks first. Add --yes to turn them on.",
                               question: .init(kind: "manyFamilies", title: "Activate \(prompt.families.plain) Families?",
                                               message: "Apps load every font that’s on as they open, so this many at once can slow them down."))
        }
        try await download(cloud.paths, writer: writer)
        if Task.isCancelled { throw CommandError(.failed, "The command stopped, so nothing changed.") }
        let records = writer.data.records
        var result = wanted.isEmpty ? nil : try await writer.activate(wanted, untilQuit: untilQuit, checked: checked)
        if result?.onlineOnly.isEmpty == false {
            let cloud = await online()
            guard request.confirmed || cloud.paths.isEmpty else { throw onlineOnlyQuestion(cloud) }
            try await download(cloud.paths, writer: writer)
            if Task.isCancelled { throw CommandError(.failed, "The command stopped, so nothing changed.") }
            result = try await writer.activate(wanted, untilQuit: untilQuit, checked: checked)
            guard result?.onlineOnly.isEmpty != false else {
                throw CommandError(.failed, "Couldn’t download the font files, so nothing changed. Check your connection and try again.")
            }
        }
        return answer(faces: found.faces, wanted: wanted, result: result, records: records, on: true, missing: found.missing)
    }

    private static func turnOff(_ targets: ActivationTargets, in context: LibraryContext, writer: Writer) async throws -> JSON {
        try targets.check(takesDocument: false)
        let found = try targets.find(in: context, allowingOnlineOnly: false)
        let wanted = found.faces.withActiveCopies().filter(\.canDeactivate)
        let records = writer.data.records
        let kept = ActivationEngine.inSharedAppFolders(wanted, records: records)
        let turning = wanted.filter { !kept.contains($0.face.path) || $0.position != .app }
        let result = turning.isEmpty ? nil : try await writer.deactivate(turning)
        return answer(faces: found.faces, wanted: wanted, result: result, records: records, on: false, kept: kept)
    }

    static func answer(faces: [LibraryFace], wanted: [LibraryFace], result: ActivationResult?, records: ActivationRecords, on: Bool,
                       kept: Set<String> = [], missing: [String] = []) -> JSON {
        let failedFiles = result.map { FailedFiles($0, faces: wanted, records: records) }
        var order: [String] = []
        var seen = Set<String>()
        for face in faces where seen.insert(face.face.familyName).inserted { order.append(face.face.familyName) }
        var changed: [String] = [], unchanged: [String] = []
        var failed: [JSON] = []
        let reason = on ? "macOS didn’t turn it on." : result?.heldByOtherApp == true ? "Another app turned it on. Turn it off there, or log out." : "It couldn’t be turned off."
        for family in order {
            let turned = wanted.filter { $0.face.familyName == family }
            if turned.isEmpty {
                unchanged.append(family)
                continue
            }
            let failedPaths = turned.map { failedFiles?.paths(of: $0) ?? [] }
            if zip(turned, failedPaths).contains(where: { face, paths in paths.isEmpty && (!kept.contains(face.face.path) || face.position != .app) }) {
                changed.append(family)
            }
            var paths = Set<String>()
            for path in failedPaths.joined() where paths.insert(path).inserted {
                failed.append(JSONObject.failure(family, reason, path: path))
            }
            for face in turned where kept.contains(face.face.path) && paths.insert(face.face.path).inserted {
                failed.append(JSONObject.failure(family, "Its folder is shared, so it stays on in \(face.app.map { $0 == "Adobe" ? "Adobe apps" : $0 } ?? "its app").", path: face.face.path))
            }
        }
        for name in missing {
            failed.append(JSONObject.failure(name, "It isn’t in the library."))
        }
        return changes(changed: changed, unchanged: unchanged, failed: failed)
    }

    static func changes(changed: [String], unchanged: [String], failed: [JSON] = []) -> JSON {
        var answer = JSONObject.answer()
        answer.set("changed", changed)
        answer.set("unchanged", unchanged)
        answer.set("failed", failed)
        return answer.json
    }
}
