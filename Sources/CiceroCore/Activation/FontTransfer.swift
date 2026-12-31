import Foundation
import Synchronization

private struct FontTransfer: Codable {
    struct File: Codable {
        let source: OfficeCopy
        let holding: String
        let target: OfficeCopy
        let staged: String?
        let office: OfficeCopy?
        let previousCopy: OfficeCopy?
        let active: Bool
        var shared: Bool?
        var temporary: Bool?
        var adopted: Bool?
        var stagedOffice: String?
        var familyID: String?
        var targetWasOn: Bool?
        var refused: Bool?
        var staysOff: Bool { !active && temporary != true && (staged != nil || shared == true) && previousCopy == nil }
        var localStage: String { stagedOffice ?? holding + ".copy" }
    }

    var shareID: UUID?
    var stageSources: [String: SharedFontStamp.Attributes]?
    var staging: [String: String]?
    var group: URL?
    var identicalOnly: Bool?
    var former: String?
    var id = UUID()
    var files: [File] = []
    private var created: [Folder]? = []

    private struct Folder: Codable {
        let path: String
        let device: dev_t
        let inode: ino_t
    }

    mutating func prepare(_ url: URL) throws {
        if mkdir(url.path, 0o755) == 0 {
            var info = stat()
            if lstat(url.path, &info) == 0 {
                created?.append(Folder(path: url.path, device: info.st_dev, inode: info.st_ino))
            }
        } else {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }
    }

    func removeEmptyFolders() {
        for folder in (created ?? []).reversed() {
            var info = stat()
            if lstat(folder.path, &info) == 0, info.st_dev == folder.device, info.st_ino == folder.inode {
                _ = ActivationEngine.removeIfEmpty(folder.path)
            }
        }
    }
}

extension ActivationEngine {
    static func spacePerDisk(_ required: [String: Int64]) throws -> [String: Int64] {
        var roots = [dev_t: String]()
        var totals = [String: Int64]()
        for (path, bytes) in required {
            guard let disk = disk(of: path) else { throw CocoaError(.fileReadUnknown) }
            let root = roots[disk] ?? path
            roots[disk] = root
            totals[root, default: 0] += bytes
        }
        return totals
    }

    private var transferNote: URL { locations.support.appendingPathComponent("font-transfer.json", isDirectory: false) }

    private struct ReturnedOff {
        let id: UUID
        var entries = [String: TurningOffEntry]()
    }

    private static let returnedOff = Mutex<[URL: ReturnedOff]>([:])

    func forgetReturnedOff(_ paths: Set<String>) {
        let note = transferNote
        Self.returnedOff.withLock { transfers in
            guard transfers[note] != nil else { return }
            for path in paths { transfers[note]?.entries[path] = nil }
        }
    }

    public var hasTransfer: Bool { Self.exists(transferNote.path) }
    public var recoveredFonts: URL { locations.support.appendingPathComponent("Recovered Fonts", isDirectory: true) }

    func recoverFont(_ path: String, named name: String) throws {
        try FileManager.default.createDirectory(at: recoveredFonts, withIntermediateDirectories: true)
        let destination = Self.uniqueURL(for: name, in: recoveredFonts)
        try FileManager.default.moveItem(atPath: path, toPath: destination.path)
        OfficeCopy.unmark(destination.path)
    }

    @concurrent
    public func transferFonts(_ paths: Set<String>, intoLibrary: Bool, active: Set<String>, office: Bool,
                              records: ActivationRecords, returning: [String: String] = [:], offer: JoinOffer? = nil,
                              leaving: @escaping @Sendable () async -> Bool = { false },
                              progress: @escaping @Sendable (Int, Int) -> Void) async throws -> ActivationResult {
        guard let fontLibrary, await finishTransfer(records: records), await cancelTurningOff(paths.union(returning.values)) else { throw CocoaError(.fileWriteUnknown) }
        let owner = try OfficeCopy.identity(locations.support)
        let fm = FileManager.default
        let folder = intoLibrary ? fontLibrary : locations.userFonts
        try fm.createDirectory(at: locations.support, withIntermediateDirectories: true)
        var plan = FontTransfer()
        if let offer {
            guard intoLibrary, offer.root.path == folder.path, offer.paths == paths, !offer.waiting,
                  offer.stillCurrent(active: active) else { throw CocoaError(.fileReadUnknown) }
            plan.former = offer.former
            plan.shareID = offer.shareID
            if let former = offer.former, SyncPlace.isShared(URL(fileURLWithPath: former), ownFile: nil) { throw CocoaError(.fileReadUnknown) }
            plan.identicalOnly = offer.identicalOnly
            if offer.trashCount > 0 || offer.identicalOnly == true {
                let date = Date().ISO8601Format().prefix(10)
                plan.group = offer.group(in: locations.support) ?? locations.support.appendingPathComponent("Cicero Duplicates \(date) \(plan.id.uuidString.prefix(8))")
            }
        }
        var taken = Set<String>()
        let localCopies = Set(records.office.values.map(\.path))
        var localNames = Set(localCopies.map { $0.lowercased() })
        var installer = self
        installer.installsIntoFontLibrary = true
        installer.importsIntoLibrary = true
        for path in paths {
            var info = stat()
            guard lstat(path, &info) == 0, info.st_flags & UInt32(UF_IMMUTABLE | UF_APPEND | SF_IMMUTABLE | SF_APPEND) == 0 else {
                throw CocoaError(.fileWriteNoPermission, userInfo: [NSFilePathErrorKey: path])
            }
        }
        var result = ActivationResult(records: records, succeeded: 0, failed: [], message: "")
        var written = false
        defer {
            if !written {
                progress(0, 0)
                for file in plan.files {
                    if let staged = file.staged, file.target.matchesContents(staged) { discardStagingCopy(staged, keeping: file.source.path) }
                    if let copy = file.office, copy.owns(file.localStage) { discardStagingCopy(file.localStage, keeping: file.source.path) }
                }
                plan.removeEmptyFolders()
            }
        }
        if intoLibrary { try plan.prepare(folder) }
        else { try fm.createDirectory(at: folder, withIntermediateDirectories: true) }
        let local = intoLibrary && Self.disk(of: folder.path).map { $0 == Self.disk(of: locations.userFonts.path) } == true
        let staging = local ? locations.userFonts : folder
        let stagingNames = Dictionary(uniqueKeysWithValues: paths.map { path in
            (path, ".cicero-\(owner)-\(UUID()).\(Self.url(path).pathExtension).tmp")
        })
        if let offer {
            var required = [String: Int64]()
            var manifest = [String: String]()
            var originals = [String: SharedFontStamp.Attributes]()
            for (source, name) in stagingNames {
                guard let attributes = SharedFontStamp.Attributes(source) else { throw CocoaError(.fileReadUnknown) }
                originals[source] = attributes
                let size = attributes.size
                if offer.identicalOnly == true || !active.contains(source), offer.matches[source] != nil || offer.aliases[source] != nil,
                   Self.disk(of: source) != Self.disk(of: locations.support.path) {
                    required[locations.support.path, default: 0] += size
                }
                if offer.matches[source] == nil && offer.aliases[source] == nil {
                    required[staging.path, default: 0] += size
                    manifest[staging.appendingPathComponent(name + ".new").path] = source
                }
                if active.contains(source), records.temporary[source] == nil, records.office[source] == nil {
                    required[locations.userFonts.path, default: 0] += size
                    manifest[locations.userFonts.appendingPathComponent(name + ".copy").path] = source
                }
            }
            for (path, bytes) in try Self.spacePerDisk(required) {
                if let free = try Self.url(path).resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity,
                   bytes > Int64(free) { throw CocoaError(.fileWriteOutOfSpace) }
            }
            plan.stageSources = originals
            plan.staging = manifest
            try JSONEncoder().encode(plan).write(to: transferNote, options: .atomic)
            guard UserDataStore.syncToDisk(transferNote) else { throw CocoaError(.fileWriteUnknown) }
            try JoinOffer.checkpoint("manifest")
            plan.stageSources = nil
            plan.staging = nil
        }
        let total = paths.count * 2
        var published: [String: OfficeCopy] = [:]
        let ordered = paths.sorted()
        for path in ordered.filter({ offer?.aliases[$0] == nil }) + ordered.filter({ offer?.aliases[$0] != nil }) {
            try Task.checkCancellation()
            let former = offer?.former.flatMap { path.hasPrefix($0 + "/") ? URL(fileURLWithPath: $0, isDirectory: true) : nil }
            let temporary = records.temporary[path] != nil
            guard intoLibrary ? isInsideUserFonts(path) || former != nil : isInFontLibrary(path),
                  !temporary || offer != nil, !localCopies.contains(path),
                  let original = SharedFontStamp(path) else { throw CocoaError(.fileReadUnknown) }
            let source = Self.url(path)
            if let offer {
                if offer.identicalOnly == true {
                    guard former != nil, !isInsideUserFonts(path), offer.matches[path] != nil else { throw CocoaError(.fileReadUnknown) }
                }
                let from = former ?? locations.userFonts
                guard LibraryScanner.isListed(path, in: from, includingHidden: false),
                      offer.matches[path].map({ !active.contains(path) || records.office[$0] == nil }) ?? true else { throw CocoaError(.fileReadUnknown) }
            }
            let holding = source.deletingLastPathComponent().appendingPathComponent(stagingNames[path]!).path
            let topLevel = source.deletingLastPathComponent().path == locations.userFonts.path
            let localStage = topLevel ? holding + ".copy" : locations.userFonts.appendingPathComponent(Self.url(holding).lastPathComponent + ".copy").path
            let on = active.contains(path)
            if offer != nil, !on, isOn(path) { throw CocoaError(.fileReadUnknown) }
            let target: OfficeCopy
            var staged: String?
            var copy: OfficeCopy?
            let match = offer?.matches[path]
            let alias = offer?.aliases[path]
            if let alias {
                guard !on, let prepared = published[alias], prepared.digest == original.digest else { throw CocoaError(.fileReadUnknown) }
                target = prepared
            } else if let match {
                guard match.hasPrefix(folder.path + "/"), LibraryScanner.isListed(match, in: folder, includingHidden: false),
                      let stamp = SharedFontStamp(match), stamp == original else { throw CocoaError(.fileReadUnknown) }
                target = OfficeCopy(path: match, stamp: stamp)
            } else if !intoLibrary, let existing = records.office[path], returning[path] == nil || returning[path] == existing.path {
                guard existing.owns(existing.path), existing.digest == original.digest, isInsideUserFonts(existing.path) else { throw CocoaError(.fileReadUnknown) }
                target = existing
            } else {
                let parent = intoLibrary ? installer.installFolder(for: path, family: nil) : folder
                let name = intoLibrary ? Self.libraryName(source.lastPathComponent) : source.lastPathComponent
                let destination = returning[path].map(Self.url) ?? Self.uniqueURL(for: name, in: parent, taken: taken)
                guard destination.standardizedFileURL.path.hasPrefix(folder.path + "/"), !Self.exists(destination.path) else { throw CocoaError(.fileWriteFileExists) }
                let temp = staging.appendingPathComponent(stagingNames[path]! + ".new")
                do {
                    try fm.copyItem(at: source, to: temp)
                    Self.unlock(temp)
                    guard let stamp = SharedFontStamp(temp.path), stamp == original else { throw CocoaError(.fileWriteUnknown) }
                    target = (try? OfficeCopy.marked(temp.path, path: destination.path, stamp: stamp)) ?? OfficeCopy(path: destination.path, stamp: stamp)
                    staged = temp.path
                    if intoLibrary && on && office && !temporary && records.office[path] == nil {
                        let local = source.deletingLastPathComponent().path == locations.userFonts.path ? source : Self.uniqueURL(for: destination.lastPathComponent, in: locations.userFonts, taken: localNames)
                        localNames.insert(local.path.lowercased())
                        try fm.copyItem(atPath: path, toPath: localStage)
                        Self.unlock(Self.url(localStage))
                        guard let made = SharedFontStamp(localStage), made == original else { throw CocoaError(.fileWriteUnknown) }
                        copy = try OfficeCopy.marked(localStage, path: local.path, stamp: made, support: locations.support, source: target.path, stagedSource: temp.path)
                    }
                } catch {
                    discardStagingCopy(temp.path, keeping: path)
                    discardStagingCopy(localStage, keeping: path)
                    throw error
                }
            }
            if match != nil && on && !temporary && !topLevel && records.office[path] == nil {
                let local = Self.uniqueURL(for: source.lastPathComponent, in: locations.userFonts, taken: localNames)
                localNames.insert(local.path.lowercased())
                do {
                    try fm.copyItem(atPath: path, toPath: localStage)
                    guard let made = SharedFontStamp(localStage), made == original else { throw CocoaError(.fileWriteUnknown) }
                    copy = try OfficeCopy.marked(localStage, path: local.path, stamp: made, support: locations.support, source: target.path)
                } catch {
                    discardStagingCopy(localStage, keeping: path)
                    throw error
                }
            }
            published[path] = target
            taken.insert(target.path.lowercased())
            plan.files.append(.init(source: OfficeCopy(path: path, stamp: original), holding: holding, target: target, staged: staged, office: copy, previousCopy: staged == nil && !intoLibrary ? nil : records.office[path], active: on,
                                    shared: match != nil || alias != nil, temporary: temporary, adopted: match != nil && on && !temporary && topLevel, stagedOffice: localStage,
                                    familyID: former.flatMap { source.deletingLastPathComponent().path == $0.path ? nil : StoredSync.identity(source.deletingLastPathComponent().path) },
                                    targetWasOn: temporary && registrar.isActive(Self.url(target.path), scope: .session)))
            progress(plan.files.count, total)
        }
        try JoinOffer.checkpoint("staged")
        for file in plan.files where file.staged != nil {
            try Task.checkCancellation()
            try plan.prepare(Self.url(file.target.path).deletingLastPathComponent())
        }
        try JSONEncoder().encode(plan).write(to: transferNote, options: .atomic)
        written = true
        do {
            guard UserDataStore.syncToDisk(transferNote) else { throw CocoaError(.fileWriteUnknown) }
            try JoinOffer.checkpoint("journal")
            for file in plan.files {
                try Task.checkCancellation()
                let source = file.source.path, target = file.target.path
                guard file.source.owns(source) else { throw CocoaError(.fileReadUnknown) }
                if let staged = file.staged {
                    guard Self.renameExclusively(staged, to: target) else { throw CocoaError(.fileWriteUnknown) }
                }
                guard file.target.owns(target) else { throw CocoaError(.fileReadUnknown) }
                try JoinOffer.checkpoint("published")
                if file.adopted == true {
                    guard result.records.office[target] == nil, let stamp = SharedFontStamp(source), stamp.digest == file.target.digest else { throw CocoaError(.fileReadUnknown) }
                    result.records.office[target] = try OfficeCopy.marked(source, path: source, stamp: stamp, support: locations.support, source: target)
                } else if intoLibrary, let old = file.previousCopy {
                    guard old.owns(old.path), old.digest == file.target.digest else { throw CocoaError(.fileReadUnknown) }
                    result.records.office[target] = old.relocatingSource(to: target, in: locations.userFonts)
                } else if let copy = file.office {
                    let stagedCopy = file.localStage
                    if copy.path == source {
                        guard file.source.owns(source), copy.owns(stagedCopy),
                              renamex_np(source, stagedCopy, UInt32(RENAME_SWAP)) == 0,
                              Self.renameExclusively(stagedCopy, to: file.holding) else { throw CocoaError(.fileWriteUnknown) }
                    } else if !Self.renameExclusively(stagedCopy, to: copy.path) { throw CocoaError(.fileWriteUnknown) }
                    guard copy.owns(copy.path) else { throw CocoaError(.fileReadUnknown) }
                    result.records.office[target] = copy
                }
                result.records.office[source] = nil
                result.records.inPlace.remove(source)
                if file.temporary == true {
                    guard file.targetWasOn != true, await registerAndConfirm([target], scope: .session).isEmpty,
                          await registrar.unregister([Self.url(source)], scope: .session).isEmpty else { throw CocoaError(.fileWriteUnknown) }
                    result.records.temporary[target] = result.records.temporary.removeValue(forKey: source)
                } else if file.active {
                    if intoLibrary { result.records.inPlace.insert(target) }
                    let use = result.records.office[target]?.path ?? target
                    if !registrar.isActive(Self.url(use), scope: .persistent), !(await registerAndConfirm([use], scope: .persistent)).isEmpty { throw CocoaError(.fileWriteUnknown) }
                } else if !intoLibrary {
                    guard await registerAndConfirm([target], scope: .persistent).isEmpty,
                          await registrar.setEnabled([Self.url(target)], false).isEmpty else { throw CocoaError(.fileWriteUnknown) }
                }
                guard file.target.owns(target) else { throw CocoaError(.fileReadUnknown) }
                if file.office?.path != source && file.adopted != true {
                    if file.active && file.temporary != true && (file.staged != nil || file.shared == true) && file.previousCopy == nil {
                        guard await registrar.unregister([Self.url(source)], scope: .persistent).isEmpty,
                              !isOn(source) else { throw CocoaError(.fileWriteUnknown) }
                    }
                    guard file.source.owns(source), Self.renameExclusively(source, to: file.holding),
                          file.source.matchesContents(file.holding) else { throw CocoaError(.fileWriteUnknown) }
                }
                try JoinOffer.checkpoint("held")
                result.placed[source] = target
                result.succeeded += 1
                progress(paths.count + result.succeeded, total)
            }
            try Task.checkCancellation()
            let placed = result.placed
            result.records.installedCopies = Dictionary(records.installedCopies.map {
                (placed[$0.key] ?? $0.key, placed[$0.value] ?? $0.value)
            }, uniquingKeysWith: { first, _ in first })
            result.records.transfer = plan.id
            return result
        } catch is JoinOffer.Interrupted { throw JoinOffer.Interrupted() } catch {
            if !(await leaving()) {
                progress(0, 0)
                // In a task of its own: in this one, cancelled, every wait for macOS's answer would end at once.
                _ = await Task { await finishTransfer(records: records) }.value
            }
            throw error
        }
    }

    @discardableResult public func clearTransfer(_ records: inout ActivationRecords) -> Bool {
        guard records.transfer != nil, !hasTransfer else { return false }
        records.transfer = nil
        return true
    }

    private func recoverTransfer() throws {
        let fm = FileManager.default
        guard let fontLibrary else { throw CocoaError(.fileReadUnknown) }
        let roots = [locations.userFonts, fontLibrary]
        let prefix = ".cicero-\(try OfficeCopy.identity(locations.support))-"
        guard roots.allSatisfy({ Self.isFolder($0.path) && fm.isReadableFile(atPath: $0.path) }) else { throw CocoaError(.fileReadUnknown) }
        for root in roots {
            let names = try fm.subpathsOfDirectory(atPath: root.path)
            for name in names {
                let file = root.appendingPathComponent(name, isDirectory: false)
                guard file.lastPathComponent.hasPrefix(prefix) else { continue }
                let base = ["copy", "new"].contains(file.pathExtension) ? file.deletingPathExtension() : file
                let original = base.deletingPathExtension()
                guard base.pathExtension == "tmp", FontFormat.isFontFile(original.path),
                      UUID(uuidString: String(original.deletingPathExtension().lastPathComponent.dropFirst(prefix.count))) != nil else { continue }
                var info = stat()
                guard lstat(file.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { continue }
                let face = Reachability.isOnlineOnly(file.path) ? nil : FontFileReader.faces(atPath: file.path).first
                let title = (face?.postScriptName ?? "Font").replacingOccurrences(of: "/", with: "-")
                try recoverFont(file.path, named: title + "." + original.pathExtension)
            }
        }
        try fm.moveItem(at: transferNote, to: Self.uniqueURL(for: "Damaged font-transfer.json", in: locations.support))
    }

    @concurrent
    public func finishTransfer(records: ActivationRecords, departing roots: Set<String> = []) async -> Bool {
        let departing = !roots.isEmpty
        func shared(_ path: String) -> Bool { roots.contains { path.hasPrefix($0 + "/") } }
        let fm = FileManager.default
        let note = transferNote
        if Self.isAbsent(note.path) {
            Self.returnedOff.withLock { $0[note] = nil }
            return true
        }
        guard let data = try? Data(contentsOf: note) else { return false }
        guard var plan = try? JSONDecoder().decode(FontTransfer.self, from: data) else {
            if departing {
                let damaged = Self.uniqueURL(for: "Damaged font-transfer.json", in: locations.support)
                guard Self.renameExclusively(note.path, to: damaged.path) else { return false }
            } else if (try? recoverTransfer()) == nil { return false }
            Self.returnedOff.withLock { $0[note] = nil }
            return true
        }
        Self.returnedOff.withLock { transfers in
            if transfers[note]?.id != plan.id { transfers[note] = ReturnedOff(id: plan.id) }
        }
        if let staging = plan.staging {
            guard let owner = try? OfficeCopy.identity(locations.support) else { return false }
            for (temp, source) in staging where Self.exists(temp) {
                if shared(temp) { continue }
                guard Self.url(temp).lastPathComponent.hasPrefix(".cicero-\(owner)-"),
                      isInsideUserFonts(temp) || isInFontLibrary(temp) else { return false }
                if let original = plan.stageSources?[source], SharedFontStamp.Attributes(source) == original,
                   let stage = SharedFontStamp.Attributes(temp), stage.inode != original.inode || stage.volume != original.volume {
                    do { try fm.removeItem(atPath: temp) } catch { return false }
                } else { discardStagingCopy(temp, keeping: source) }
                if Self.exists(temp) { return false }
            }
        }
        let committed = records.transfer == plan.id
        var finished = true
        let offList = returningOffList(plan.id)
        var savedOff = [String: TurningOffEntry]()
        if !committed {
            do { savedOff = try returningOffEntries(in: offList) } catch { return false }
        }
        var stillToTurnOff = savedOff, turnedOff = [(path: String, retrying: Bool)]()
        func returnsOff(_ file: FontTransfer.File) -> Bool { file.staysOff && isInsideUserFonts(file.source.path) }
        func returningEntry(_ file: FontTransfer.File) -> TurningOffEntry? {
            var info = stat()
            guard lstat(file.holding, &info) == 0 else { return nil }
            return TurningOffEntry(path: file.source.path, inode: info.st_ino, volume: Int64(info.st_dev),
                                   volumeUUID: TurningOffEntry.volumeUUID(for: file.holding), digest: file.source.digest)
        }
        func confirmTurnedOff() {
            let off = confirmedOff(turnedOff.map(\.path))
            for (path, retrying) in turnedOff {
                if off.contains(path) { stillToTurnOff[path] = nil }
                else if !retrying { finished = false }
            }
            turnedOff.removeAll()
        }
        for (index, file) in plan.files.enumerated().reversed() {
            do {
                let path = file.source.path
                if shared(path) { continue }
                let sourceRoot = plan.former.flatMap { path.hasPrefix($0 + "/") ? $0 : nil } ?? (isInFontLibrary(path) ? fontLibrary?.path : locations.userFonts.path)
                guard let sourceRoot, Self.diskIsThere(path), fm.isReadableFile(atPath: sourceRoot) else { throw CocoaError(.fileReadUnknown) }
                if committed {
                    if !departing, file.shared != true { try? file.target.release() }
                    if let copy = file.previousCopy, records.office[file.target.path]?.path != copy.path, copy.owns(copy.path) {
                        try await takeOfficeCopy(copy, original: file.target.path)
                    }
                    defer {
                        let family = Self.url(path).deletingLastPathComponent().path
                        if let id = file.familyID, family.hasPrefix(sourceRoot + "/"), StoredSync.identity(family) == id {
                            _ = Self.removeIfEmpty(family)
                        }
                    }
                    guard Self.exists(file.holding) else { continue }
                    guard file.source.matchesContents(file.holding) else {
                        try recoverFont(file.holding, named: Self.url(path).lastPathComponent)
                        continue
                    }
                    let target = file.target.path
                    var info = stat()
                    let found = lstat(target, &info) == 0
                    let visible = file.shared != true || fontLibrary.map { LibraryScanner.isListed(target, in: $0, includingHidden: false) } == true
                    if visible && found && info.st_mode & S_IFMT == S_IFREG,
                       (try? Self.url(target).resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString) != nil,
                       (try? Self.url(file.holding).resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString) != nil,
                       Self.isIdenticalCopy(file.holding, of: target) {
                        if let group = plan.group, file.shared == true, plan.identicalOnly == true || !file.active && file.temporary != true {
                            let parent = group.deletingLastPathComponent()
                            if Self.exists(parent.path), try parent.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == true { return false }
                            try fm.createDirectory(at: group, withIntermediateDirectories: true)
                            guard try group.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else { return false }
                            let item = Self.uniqueURL(for: Self.url(path).lastPathComponent, in: group)
                            try fm.moveItem(atPath: file.holding, toPath: item.path)
                            try JoinOffer.checkpoint("grouped")
                        } else { try fm.removeItem(atPath: file.holding) }
                    } else {
                        guard found || errno == ENOENT, Self.diskIsThere(target), fm.isReadableFile(atPath: isInFontLibrary(target) ? fontLibrary?.path ?? "" : locations.userFonts.path) else {
                            throw CocoaError(.fileReadUnknown)
                        }
                        try recoverFont(file.holding, named: Self.url(path).lastPathComponent)
                    }
                    if !departing { removeEmptyFolders(around: path) }
                    continue
                }
                let held = Self.exists(file.holding)
                if file.adopted == true, let adopted = OfficeCopy.recover(path, support: locations.support), adopted.origin?.path == file.target.path {
                    try adopted.release()
                }
                if let copy = file.office, copy.path == path, copy.owns(path) {
                    let original = Self.exists(file.holding) ? file.holding : file.localStage
                    if file.source.matchesContents(original) {
                        guard renamex_np(original, path, UInt32(RENAME_SWAP)) == 0 else { throw CocoaError(.fileWriteUnknown) }
                        if !Self.removeHeldDuplicate(original, keeping: path) { try recoverFont(original, named: Self.url(path).lastPathComponent) }
                    } else { try copy.release() }
                }
                if Self.exists(file.holding) {
                    if Self.exists(path) {
                        try recoverFont(file.holding, named: Self.url(path).lastPathComponent)
                    } else {
                        if returnsOff(file) {
                            guard let entry = returningEntry(file) else { throw CocoaError(.fileReadUnknown) }
                            if savedOff[path] != entry {
                                confirmTurnedOff()
                                var next = stillToTurnOff
                                next[path] = entry
                                for other in plan.files[..<index].reversed().lazy.filter({ returnsOff($0) && !shared($0.source.path) && Self.exists($0.holding) }).prefix(Self.offBatchSize - 1) {
                                    if let entry = returningEntry(other) { next[other.source.path] = entry }
                                }
                                // Saved before the first of them is back: macOS can turn a file on as soon as it is, and it stays on if Cicero stops.
                                try saveReturningOff(next, in: offList)
                                (savedOff, stillToTurnOff) = (next, next)
                            }
                        }
                        guard Self.renameExclusively(file.holding, to: path) else { throw CocoaError(.fileWriteUnknown) }
                    }
                }
                let returned = SharedFontStamp(path)
                let restored = returned?.digest == file.source.digest
                if !restored, returned != nil || Self.isAbsent(path) { stillToTurnOff[path] = nil }
                if restored, let old = file.previousCopy, let current = OfficeCopy.recover(old.path, support: locations.support), current.origin?.path == file.target.path {
                    _ = current.relocatingSource(to: path, in: locations.userFonts)
                }
                for temp in [file.staged, file.office == nil ? nil : file.localStage].compactMap({ $0 }) where file.source.matchesContents(temp) {
                    if shared(temp) { continue }
                    if restored {
                        discardStagingCopy(temp, keeping: path)
                        if Self.exists(temp) { throw CocoaError(.fileWriteUnknown) }
                    } else { try recoverFont(temp, named: Self.url(path).lastPathComponent) }
                }
                guard restored, let returned else { continue }
                if file.temporary == true {
                    if file.targetWasOn != true, registrar.isActive(Self.url(file.target.path), scope: .session) {
                        if !registrar.isActive(Self.url(path), scope: .session), !(await registerAndConfirm([path], scope: .session)).isEmpty { throw CocoaError(.fileWriteUnknown) }
                        guard await registrar.unregister([Self.url(file.target.path)], scope: .session).isEmpty else { throw CocoaError(.fileWriteUnknown) }
                    }
                } else if returnsOff(file) {
                    switch stillToTurnOff[path]?.identity(of: returned.attributes) {
                    case .matches:
                        Self.returnedOff.withLock { $0[note]?.entries[path] = stillToTurnOff[path] }
                        if try await turnReturnedOff(path, attributes: returned.attributes) { turnedOff.append((path, !held)) }
                        // macOS can refuse a file for good. After a second try the move may finish, and the entry stays for the next launch.
                        else if held { throw CocoaError(.fileWriteUnknown) }
                    case .unreadable: throw CocoaError(.fileReadUnknown)
                    case .absent, .replaced: stillToTurnOff[path] = nil
                    case nil: break
                    }
                } else if file.active, held || file.adopted != true && (file.shared == true || file.refused == true || Self.exists(file.target.path)), (file.staged != nil || file.shared == true) && file.previousCopy == nil {
                    if !registrar.isActive(Self.url(path), scope: .persistent), !(await registerAndConfirm([path], scope: .persistent)).isEmpty {
                        if file.refused != true {
                            plan.files[index].refused = true
                            try JSONEncoder().encode(plan).write(to: note, options: .atomic)
                            _ = UserDataStore.syncToDisk(note)
                        }
                        throw CocoaError(.fileWriteUnknown)
                    }
                }
                if let copy = file.office, copy.owns(copy.path) {
                    try await takeOfficeCopy(copy, original: path)
                }
                if !departing, let staged = file.staged, file.target.owns(file.target.path) {
                    if file.temporary != true { _ = await registrar.unregister([Self.url(file.target.path)], scope: .persistent) }
                    guard file.target.owns(file.target.path), file.source.matchesContents(path) else { throw CocoaError(.fileWriteUnknown) }
                    if [file.target.path, path].contains(where: { OfficeCopy.volumeUUID(for: $0) == nil }) {
                        // Data loss: without a UUID on both disks nothing proves these are two files, so the copy is never deleted.
                        if isInsideUserFonts(file.target.path) { try recoverFont(file.target.path, named: Self.url(path).lastPathComponent) }
                        else { try? file.target.release() }
                    } else {
                        // A fresh name would hide the copy from recovery if Cicero stops after the rename.
                        guard Self.removeVerifiedDuplicate(file.target.path, keeping: path, holding: staged) else { throw CocoaError(.fileWriteUnknown) }
                    }
                }
            } catch is JoinOffer.Interrupted { return false } catch { finished = false }
        }
        if !committed {
            confirmTurnedOff()
            // macOS can lose a confirmed disable while later batches are still coming back.
            let returned = Self.returnedOff.withLock { $0[note]?.entries ?? [:] }
            let dropped = droppedDisables(returned.values.filter { stillToTurnOff[$0.path] == nil && !shared($0.path) })
            for entry in dropped { stillToTurnOff[entry.path] = entry }
            if finished, !dropped.isEmpty {
                do { try saveReturningOff(stillToTurnOff, in: offList) } catch { return false }
                savedOff = stillToTurnOff
                for entry in dropped {
                    let path = entry.path
                    guard let stamp = SharedFontStamp(path) else {
                        var info = stat()
                        if lstat(path, &info) == 0 ? info.st_mode & S_IFMT != S_IFREG : errno == ENOENT { stillToTurnOff[path] = nil }
                        continue
                    }
                    guard stamp.digest == entry.digest else { stillToTurnOff[path] = nil; continue }
                    switch entry.identity(of: stamp.attributes) {
                    case .matches:
                        do {
                            if try await turnReturnedOff(path, attributes: stamp.attributes) { turnedOff.append((path, true)) }
                        } catch { finished = false }
                    case .unreadable: continue
                    case .absent, .replaced: stillToTurnOff[path] = nil
                    }
                }
                confirmTurnedOff()
            }
            if stillToTurnOff != savedOff {
                do { try saveReturningOff(stillToTurnOff, in: offList) } catch { finished = false }
            }
        }
        if !departing && !committed { plan.removeEmptyFolders() }
        guard finished else { return false }
        do {
            if committed, plan.shareID == nil, let group = plan.group, Self.exists(group.path) {
                guard group.deletingLastPathComponent().standardizedFileURL.path == locations.support.standardizedFileURL.path,
                      group.lastPathComponent.hasPrefix("Cicero Duplicates "), group.lastPathComponent.hasSuffix(String(plan.id.uuidString.prefix(8))) else { return false }
                _ = try trash(group)
                try JoinOffer.checkpoint("trashed")
            }
            try fm.removeItem(at: note)
            Self.returnedOff.withLock { $0[note] = nil }
            try JoinOffer.checkpoint("finished")
            return true
        } catch { return false }
    }

    private func droppedDisables(_ entries: [TurningOffEntry]) -> [TurningOffEntry] {
        guard !entries.isEmpty else { return [] }
        let off = listedOff(entries.map(\.path))
        let active = Set(registrar.activeFontURLs().map { $0.path(percentEncoded: false) })
        let prefix = locations.userFonts.path + "/"
        let aliases = LibraryScanner.linkedPaths(locations.userFonts.path).map { $0 + "/" }
        return entries.filter { entry in
            let path = entry.path
            return !off.contains(path) || active.contains(path) || aliases.contains { active.contains($0 + path.dropFirst(prefix.count)) }
        }
    }

    @concurrent public func finishSharing(_ offer: JoinOffer, records: ActivationRecords) async -> Bool {
        guard await finishTransfer(records: records) else { return false }
        guard let group = offer.group(in: locations.support) else { return true }
        let fm = FileManager.default
        do {
            let parent = group.deletingLastPathComponent()
            if Self.exists(parent.path), try parent.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == true { return false }
            if Self.exists(group.path) {
                guard try group.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else { return false }
                _ = try fm.contentsOfDirectory(atPath: group.path)
                if let moved = try trash(group), moved.lastPathComponent != group.lastPathComponent,
                   moved.lastPathComponent.hasPrefix(group.lastPathComponent) {
                    let numbered = Self.uniqueURL(for: group.lastPathComponent, in: moved.deletingLastPathComponent())
                    try? fm.moveItem(at: moved, to: numbered)
                }
            }
            return true
        } catch { return false }
    }
}
