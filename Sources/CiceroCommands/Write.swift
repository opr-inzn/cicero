import CiceroCore
import Foundation

public enum WriteCommand: Codable, Sendable, Equatable {
    // tag is only read from requests an older cicero sends, so that WriteRunner refuses them and never turns on or off the whole folder or the families.
    case activate(families: [String], folder: String?, untilQuit: Bool, tag: String? = nil)
    case deactivate(families: [String], folder: String?, tag: String? = nil)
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
    case rate(families: [String], stars: Int)
    case note(family: String, text: String, append: Bool)
    case rescan

    public var activates: Bool {
        switch self {
        case .activate, .deactivate: true
        default: false
        }
    }

    public var needsLibrary: Bool {
        switch self {
        case .tagCreate, .tagRename, .tagDelete, .folderCreate, .folderRename, .folderDelete, .rescan: false
        default: true
        }
    }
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
    func activate(_ faces: [LibraryFace], untilQuit: Bool) async throws -> ActivationResult
    func deactivate(_ faces: [LibraryFace]) async throws -> ActivationResult
    @discardableResult func rescan(shown: ShownFonts) async -> Library?
    func download(_ paths: [String]) async throws -> [String]
    var isApp: Bool { get }
    func renameTag(_ old: String, to new: String)
    func deleteTags(_ names: Set<String>)
    func renameFolder(_ id: UUID, to name: String)
    func deleteFolders(_ ids: Set<UUID>)
}

public extension Writer {
    func renameTag(_ old: String, to new: String) { update { $0.renameTag(old, to: new) } }
    func deleteTags(_ names: Set<String>) { update { $0.deleteTags(names) } }
    func renameFolder(_ id: UUID, to name: String) { update { $0.renameSet(id, to: name) } }
    func deleteFolders(_ ids: Set<UUID>) { update { $0.deleteSets(ids) } }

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
            if tag != nil { throw tagGone }
            if untilQuit, !writer.isApp {
                throw CommandError(.appNotOpen, "--until-quit needs Cicero open: Cicero turns those fonts off when it quits. Open Cicero, or leave out --until-quit.")
            }
            guard [!families.isEmpty, folder != nil].count(where: \.self) == 1 else {
                throw CommandError.invalid("Give families or --folder: one of them.")
            }
            var context = context
            var unlisted: [String] = [], listed: [LibraryFace] = []
            var turningOn = Set<String>()
            for name in families {
                let offMac = Names.onlineOnlyPaths(name, in: context)
                unlisted += offMac
                let family: Family?
                do {
                    family = try Names.family(name, in: context)
                } catch let error as CommandError where error.code == .notFound && !offMac.isEmpty {
                    family = nil
                }
                listed += family?.faces ?? []
                if !offMac.isEmpty || family?.faces.contains(where: { untilQuit ? $0.canActivateTemporarily : $0.canActivate }) == true {
                    turningOn.insert(family?.id ?? Names.fold(name))
                }
            }
            if families.isEmpty {
                for (id, paths) in try onlineOnlyMembers(folder: folder, in: context) {
                    unlisted += paths
                    turningOn.insert(id)
                }
                if !unlisted.isEmpty {
                    listed = try targets(families: [], folder: folder, in: context).faces
                    turningOn.formUnion(listed.filter(untilQuit ? \.canActivateTemporarily : \.canActivate).map(\.face.familyName))
                }
            }
            if !unlisted.isEmpty {
                let cloud = Reachability.onlineOnly(among: unlisted + listed.map(\.face.path))
                if !request.confirmed, !cloud.paths.isEmpty {
                    let count = turningOn.count
                    throw onlineOnlyQuestion(cloud, also: writer.data.asksBeforeActivatingMany && count > UserData.manyFamilies ? manyNote(count) : "")
                }
                try await download(cloud.paths, writer: writer)
                let library = await writer.rescan(shown: request.shown)
                if Task.isCancelled { throw CommandError(.failed, "The command stopped, so nothing changed.") }
                if let library { context = LibraryContext(library: library, data: writer.data, shown: request.shown, environment: context.environment) }
            }
            let (faces, title) = try targets(families: families, folder: folder, in: context)
            let wanted = faces.filter(untilQuit ? \.canActivateTemporarily : \.canActivate)
            let online = Reachability.onlineOnly(among: wanted.map(\.face.path))
            let many = ActivationQuestions.many(for: wanted, title: title, temporarily: untilQuit, data: writer.data)
            if !request.confirmed, !online.paths.isEmpty {
                throw onlineOnlyQuestion(online, also: many.map { manyNote($0.families) } ?? "")
            }
            if !request.confirmed, let prompt = many {
                throw CommandError(.needsConfirmation, "Turning on \(prompt.families.plain) families asks first. Add --yes to turn them on.",
                                   question: .init(kind: "manyFamilies", title: "Activate \(prompt.families.plain) Families?",
                                                   message: "Apps load every font that’s on as they open, so this many at once can slow them down."))
            }
            try await download(online.paths, writer: writer)
            if Task.isCancelled { throw CommandError(.failed, "The command stopped, so nothing changed.") }
            let records = writer.data.records
            let result = wanted.isEmpty ? nil : try await writer.activate(wanted, untilQuit: untilQuit)
            return answer(faces: faces, wanted: wanted, result: result, records: records, on: true)
        case .deactivate(let families, let folder, let tag):
            if tag != nil { throw tagGone }
            let (faces, _) = try targets(families: families, folder: folder, in: context)
            let wanted = faces.filter(\.canDeactivate)
            let records = writer.data.records
            let kept = ActivationEngine.inSharedAppFolders(wanted, records: records)
            let turning = wanted.filter { !kept.contains($0.face.path) || $0.position != .app }
            let result = turning.isEmpty ? nil : try await writer.deactivate(turning)
            return answer(faces: faces, wanted: wanted, result: result, records: records, on: false, kept: kept)
        case .tagCreate(let name, let color):
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { throw CommandError.invalid("A tag needs a name.") }
            var tagColor: TagColor?
            if let color {
                guard let known = TagColor(rawValue: color.lowercased()) else {
                    throw CommandError.invalid("“\(color)” isn’t a tag colour. Use one of: \(TagColor.allCases.map(\.rawValue).joined(separator: ", ")).")
                }
                tagColor = known
            }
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
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { throw CommandError.invalid("A folder needs a name.") }
            let parent = try typedParent.map { try Names.folder($0, in: writer.data) }
            if let parent, !parent.apps.isEmpty {
                throw CommandError.invalid("“\(parent.name)” is an app folder, which can’t hold folders. Nothing changed.")
            }
            if let parent, !writer.data.canHoldFolders(parent.id) {
                throw CommandError.invalid("“\(writer.data.path(ofSet: parent.id))” is \(UserData.folderLevels) levels deep, the most there can be. Nothing changed.")
            }
            if let existing = writer.data.sets.first(where: { $0.parentID == parent?.id && Names.fold($0.name) == Names.fold(trimmed) }) {
                return changes(changed: [], unchanged: [writer.data.path(ofSet: existing.id)])
            }
            writer.update { $0.addSet(named: trimmed, parentID: parent?.id) }
            return changes(changed: [parent.map { "\(writer.data.path(ofSet: $0.id)) / \(trimmed)" } ?? trimmed], unchanged: [])
        case .folderRename(let typed, let name):
            let set = try Names.folder(typed, in: writer.data)
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { throw CommandError.invalid("A folder needs a name.") }
            if trimmed == set.name { return changes(changed: [], unchanged: [set.name]) }
            if let other = writer.data.sets.first(where: { $0.id != set.id && $0.parentID == set.parentID && Names.fold($0.name) == Names.fold(trimmed) }) {
                throw CommandError.invalid("There’s already a folder called “\(other.name)”. Nothing changed.")
            }
            writer.renameFolder(set.id, to: trimmed)
            return changes(changed: [trimmed], unchanged: [])
        case .folderDelete(let typed):
            guard !typed.isEmpty else { throw CommandError.invalid("Give at least one folder.") }
            var seen = Set<UUID>()
            let sets = try typed.map { try Names.folder($0, in: writer.data) }.filter { seen.insert($0.id).inserted }
            writer.deleteFolders(Set(sets.map(\.id)))
            return changes(changed: sets.map(\.name), unchanged: [])
        case .folderAdd(let typed, let families), .folderRemove(let typed, let families):
            let adding = if case .folderAdd = request.command { true } else { false }
            let set = try Names.folder(typed, in: writer.data)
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

    static let tagGone = CommandError.invalid("activate and deactivate no longer take --tag, so nothing changed. List the tagged families with cicero find --tag, then name them.")

    static func onlineOnlyMembers(folder: String?, in context: LibraryContext) throws -> [String: [String]] {
        guard let folder else { return [:] }
        let members = context.data.members(ofSet: try Names.folder(folder, in: context.data).id)
        return context.library.onlineOnlyPaths(ofMembers: members.families, styles: members.styles)
    }

    static func targets(families: [String], folder: String?, in context: LibraryContext) throws -> (faces: [LibraryFace], title: String) {
        guard [!families.isEmpty, folder != nil].count(where: \.self) == 1 else {
            throw CommandError.invalid("Give families or --folder: one of them.")
        }
        if let folder {
            let set = try Names.folder(folder, in: context.data)
            let members = context.data.members(ofSet: set.id).families
            let families = context.listedFamilies.filter { members.contains($0.id) }
            let lookup = context.data.lookup(ofSetSubtree: set.id)
            return (families.flatMap { family in family.faces.filter { lookup.contains(style: $0.face.postScriptName, of: family.id) } }, "“\(set.name)”")
        }
        let ids = try familyIDs(families, in: context)
        let found = ids.compactMap { id in context.listedFamilies.first { $0.id == id } }
        return (found.flatMap(\.faces), found.count == 1 ? found[0].name : "\(found.count.plain) families")
    }

    static func answer(faces: [LibraryFace], wanted: [LibraryFace], result: ActivationResult?, records: ActivationRecords, on: Bool,
                       kept: Set<String> = []) -> JSON {
        let failedFiles = result.map { FailedFiles($0, faces: wanted, records: records) }
        var order: [String] = []
        var seen = Set<String>()
        for face in faces where seen.insert(face.face.familyName).inserted { order.append(face.face.familyName) }
        var changed: [String] = [], unchanged: [String] = []
        var failed: [JSON] = []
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
                var object = JSONObject()
                object.set("family", family)
                object.set("path", path)
                object.set("reason", on ? "macOS didn’t turn it on." : "It couldn’t be turned off.")
                failed.append(object.json)
            }
            for face in turned where kept.contains(face.face.path) && paths.insert(face.face.path).inserted {
                var object = JSONObject()
                object.set("family", family)
                object.set("path", face.face.path)
                object.set("reason", "Its folder is shared, so it stays on in \(face.app.map(FaceState.appDescription) ?? "its app").")
                failed.append(object.json)
            }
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
