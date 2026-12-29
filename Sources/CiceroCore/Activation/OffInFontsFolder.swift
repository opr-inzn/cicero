import Foundation
import Synchronization

extension ActivationEngine {
    static let offBatchSize = 20

    @discardableResult
    func cancelTurningOff(_ paths: some Sequence<String>, untilQuit: Bool = false) async -> Bool {
        let targets = Set(paths.filter(isInsideFontsFolder))
        importWatch.files.withLock { files in
            for path in targets { files[path] = nil }
        }
        return dropTurningOffNotes(targets, untilQuit: untilQuit)
    }

    func dropNotesOfOff(_ paths: some Sequence<String>) {
        let ending = notedToEndOff(Set(paths))
        let answered = ending.subtracting((registrar as? CoreTextRegistrar)?.stillWaiting(ending) ?? [])
        dropTurningOffNotes(listedOff(answered.sorted()).filter { !registrar.isActive(Self.url($0)) })
    }

    @discardableResult
    private func dropTurningOffNotes(_ paths: some Sequence<String>, untilQuit: Bool = false, keepingImports: Bool = false) -> Bool {
        let targets = Set(paths)
        guard !targets.isEmpty else { return true }
        let fm = FileManager.default
        var ok = true
        for list in turningOffLists {
            if keepingImports && list.lastPathComponent.hasPrefix("turning-off-import-") { continue }
            guard let data = try? Data(contentsOf: list) else {
                if !Self.isAbsent(list.path) { ok = false }
                continue
            }
            let remaining: Data?
            if let entries = try? JSONDecoder().decode([TurningOffEntry].self, from: data) {
                // A note that a file must end up off holds until it's turned on for good.
                let kept = entries.filter { !targets.contains($0.path) || untilQuit && $0.disableOnly }
                guard kept.count != entries.count else { continue }
                remaining = kept.isEmpty ? nil : try? JSONEncoder().encode(kept)
            } else { continue }
            if let remaining {
                if !UserDataStore.writeAtomically(remaining, to: list, in: locations.support, syncDirectory: true) { ok = false }
            } else if (try? fm.removeItem(at: list)) == nil {
                if !Self.isAbsent(list.path) { ok = false }
            } else if !UserDataStore.syncDirectory(locations.support) { ok = false }
        }
        return ok
    }

    var turningOffList: URL { locations.support.appendingPathComponent("turning-off.json", isDirectory: false) }

    private func newTurningOffList(importID: UUID? = nil) -> URL {
        let prefix = importID.map { "turning-off-import-\($0)-" } ?? "turning-off-"
        return locations.support.appendingPathComponent("\(prefix)\(UUID().uuidString).json", isDirectory: false)
    }

    var turningOffLists: [URL] {
        let names = (try? Reachability.listing({ try FileManager.default.contentsOfDirectory(atPath: locations.support.path) })) ?? []
        return names.filter { $0 == "turning-off.json" || $0.hasPrefix("turning-off-") && $0.hasSuffix(".json") }
            .map { locations.support.appendingPathComponent($0, isDirectory: false) }
    }

    struct TurningOffEntry: Codable, Equatable, Sendable {
        enum DiskMatch: Equatable { case matches, absent, replaced, unreadable }

        var path: String
        var inode: UInt64
        var volume: Int64
        var volumeUUID: String?
        var digest: Data
        var crossVolume: Bool

        init(path: String, inode: UInt64, volume: Int64, volumeUUID: String? = nil, digest: Data, crossVolume: Bool = false) {
            self.path = path; self.inode = inode; self.volume = volume
            self.volumeUUID = volumeUUID; self.digest = digest; self.crossVolume = crossVolume
        }

        private var legacy = false
        var disableOnly = false
        private enum CodingKeys: CodingKey { case path, inode, volume, volumeUUID, digest, crossVolume, disableOnly }

        func encode(to encoder: Encoder) throws {
            if legacy {
                var value = encoder.singleValueContainer()
                try value.encode(path)
                return
            }
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(path, forKey: .path)
            try c.encode(inode, forKey: .inode)
            try c.encode(volume, forKey: .volume)
            try c.encodeIfPresent(volumeUUID, forKey: .volumeUUID)
            try c.encode(digest, forKey: .digest)
            try c.encode(crossVolume, forKey: .crossVolume)
            if disableOnly { try c.encode(true, forKey: .disableOnly) }
        }

        var needsCapture: Bool { legacy }

        init(from decoder: Decoder) throws {
            if let text = try? decoder.singleValueContainer().decode(String.self) {
                path = text
                inode = 0
                volume = 0
                digest = Data()
                crossVolume = false
                legacy = true
                return
            }
            let c = try decoder.container(keyedBy: CodingKeys.self)
            path = try c.decode(String.self, forKey: .path)
            inode = try c.decode(UInt64.self, forKey: .inode)
            volume = try c.decode(Int64.self, forKey: .volume)
            volumeUUID = try c.decodeIfPresent(String.self, forKey: .volumeUUID)
            digest = try c.decode(Data.self, forKey: .digest)
            crossVolume = try c.decodeIfPresent(Bool.self, forKey: .crossVolume) ?? false
            disableOnly = try c.decodeIfPresent(Bool.self, forKey: .disableOnly) ?? false
        }

        static func volumeUUID(for path: String) -> String? {
            try? URL(fileURLWithPath: path, isDirectory: false).resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString
        }

        static func capture(_ path: String) -> TurningOffEntry? {
            guard let stamp = SharedFontStamp(path) else { return nil }
            return TurningOffEntry(path: path, inode: stamp.attributes.inode, volume: stamp.attributes.volume,
                                   volumeUUID: volumeUUID(for: path), digest: stamp.digest)
        }

        func diskMatch() -> DiskMatch {
            var info = stat()
            if lstat(path, &info) != 0 { return errno == ENOENT ? .absent : .unreadable }
            guard info.st_mode & S_IFMT == S_IFREG else { return .replaced }
            guard !legacy, let stamp = SharedFontStamp(path) else { return .unreadable }
            guard stamp.digest == digest else { return .replaced }
            if crossVolume {
                guard let volumeUUID else { return volume == stamp.attributes.volume ? .matches : .replaced }
                return Self.volumeUUID(for: path) == volumeUUID ? .matches : .unreadable
            }
            if let volumeUUID {
                guard let currentUUID = Self.volumeUUID(for: path) else { return .unreadable }
                return (currentUUID == volumeUUID && inode == stamp.attributes.inode) ? .matches : .replaced
            }
            return (volume == stamp.attributes.volume && inode == stamp.attributes.inode) ? .matches : .replaced
        }

    }

    public func moveIntoFontsFolderOff(_ moves: [String: String], exactly: Bool = false, staysOn: Set<String> = [],
                                       preservingDateAdded: Bool = true, cancellable: Bool = false, importID: UUID? = nil)
        async -> (placed: [String: String], failed: [String]) {
        guard !moves.isEmpty else { return ([:], []) }
        let fm = FileManager.default
        var placed: [String: String] = [:]
        var failed: [String] = []
        let all = moves.sorted { $0.key < $1.key }
        let recoveryList = newTurningOffList()
        var unsettledAll: [TurningOffEntry] = []
        var createdFolders = Set<String>()
        for start in stride(from: 0, to: all.count, by: Self.offBatchSize) {
            if cancellable && Task.isCancelled { break }
            let list = importID == nil ? recoveryList : newTurningOffList(importID: importID)
            var planned: [(from: String, to: URL, entry: TurningOffEntry?)] = []
            var reserved = Set<String>()
            for (from, to) in all[start..<min(start + Self.offBatchSize, all.count)] {
                let target = Self.url(to), parent = target.deletingLastPathComponent()
                let destination = Self.uniqueURL(for: target.lastPathComponent, in: parent, taken: reserved)
                guard !exactly || destination.path == target.path else { failed.append(from); continue }
                if !createdFolders.contains(parent.path) {
                    guard (try? fm.createDirectory(at: parent, withIntermediateDirectories: true)) != nil else { failed.append(from); continue }
                    createdFolders.insert(parent.path)
                }
                let entry: TurningOffEntry?
                if !staysOn.contains(from) {
                    guard let stamp = SharedFontStamp(from) else { failed.append(from); continue }
                    let fromUUID = TurningOffEntry.volumeUUID(for: from), destUUID = TurningOffEntry.volumeUUID(for: parent.path)
                    let crosses = fromUUID != nil && destUUID != nil ? fromUUID != destUUID : Self.disk(of: from) != Self.disk(of: parent.path)
                    guard let destinationDisk = Self.disk(of: parent.path) else { failed.append(from); continue }
                    entry = TurningOffEntry(path: destination.path, inode: stamp.attributes.inode, volume: Int64(destinationDisk),
                                            volumeUUID: crosses ? destUUID : fromUUID, digest: stamp.digest, crossVolume: crosses)
                } else { entry = nil }
                reserved.insert(destination.path.lowercased())
                planned.append((from, destination, entry))
            }
            guard !planned.isEmpty else { continue }
            let goingOff = planned.compactMap(\.entry)
            if !goingOff.isEmpty {
                do {
                    // Written down before any file in the batch moves in, so a stop halfway leaves none of them on.
                    try noteTurningOff(unsettledAll + goingOff, in: list)
                } catch { failed.append(contentsOf: planned.map(\.from)); continue }
            }
            var moved: [(from: String, to: String, entry: TurningOffEntry?)] = []
            for (from, destination, entry) in planned {
                do {
                    try move(Self.url(from), to: destination, preservingDateAdded: preservingDateAdded)
                    moved.append((from, destination.path, entry != nil ? (TurningOffEntry.capture(destination.path) ?? entry) : nil))
                } catch { failed.append(from) }
            }
            guard !moved.isEmpty else {
                if unsettledAll.isEmpty { try? fm.removeItem(at: list) } else { try? noteTurningOff(unsettledAll, in: list) }
                continue
            }
            let paths = moved.map(\.to)
            let on = Set(moved.filter { staysOn.contains($0.from) }.map(\.to))
            // Turned off only once macOS shows it on: before that, turning it off wouldn't stick.
            let untaken = await registerAndConfirm(paths, scope: .persistent)
            let disabling = paths.filter { !untaken.contains($0) && !on.contains($0) }
            var stillOn = await registrar.setEnabled(disabling.map(Self.url), false)
            let disabled = registrar.offFontPaths()
            let aliases = LibraryScanner.linkedPaths(locations.userFonts.path).map { $0 + "/" }
            for path in disabling where !isListedOff(path, in: disabled, prefix: locations.userFonts.path + "/", aliases: aliases)
                || registrar.isActive(Self.url(path), scope: .persistent) { stillOn.insert(path) }
            // macOS would turn on one it didn't take as soon as it noticed it, and one that won't go off is on.
            let toUnregister = moved.filter { stillOn.contains($0.to) }.map { Self.url($0.to) }
            if !toUnregister.isEmpty { _ = await registrar.unregister(toUnregister, scope: .persistent) }
            for (from, to, entry) in moved {
                guard untaken.contains(to) || stillOn.contains(to) else {
                    placed[from] = to
                    if let importID, let entry {
                        let file = ImportWatch.File(id: importID, entry: entry, attributes: SharedFontStamp.Attributes(to))
                        importWatch.files.withLock { $0[to] = file }
                    }
                    continue
                }
                try? move(Self.url(to), to: Self.url(from), preservingDateAdded: preservingDateAdded)
                if let entry, fm.fileExists(atPath: to) { unsettledAll.append(entry) }
                failed.append(from)
            }
            let acceptedOn = on.subtracting(untaken)
            (registrar as? ImportWaiting)?.confirmed(on: acceptedOn, off: Set(paths).subtracting(acceptedOn))
            if importID != nil { continue }
            if unsettledAll.isEmpty { try? fm.removeItem(at: list) }
            else { try? noteTurningOff(unsettledAll, in: list) }
        }
        return (placed, failed)
    }

    public struct CopyPlan: Sendable {
        public struct FileStamp: Equatable, Sendable {
            public var inode: UInt64; public var volume, size: Int64; public var modifiedSeconds, modifiedNanoseconds: Int

            static func read(_ path: String) -> FileStamp? {
                var info = stat()
                guard stat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_flags & UInt32(SF_DATALESS) == 0 else { return nil }
                return FileStamp(inode: info.st_ino, volume: Int64(info.st_dev), size: Int64(info.st_size),
                                 modifiedSeconds: info.st_mtimespec.tv_sec, modifiedNanoseconds: info.st_mtimespec.tv_nsec)
            }
        }

        public var destinationRoot = "", destinationVolume = ""
        public var toCopy: [(path: String, folder: URL)] = [], inAlready: [String: String] = [:], sameAs: [String: String] = [:]
        public var stamps: [String: FileStamp] = [:], onlineOnly: Set<String> = []
    }

    public static func destinationIdentity(for folder: URL) -> (root: String, volume: String) {
        let resolved = LibraryScanner.realPath(folder.standardizedFileURL.path)
        var probe = URL(fileURLWithPath: resolved, isDirectory: true), info = stat()
        while stat(probe.path, &info) != 0 {
            let parent = probe.deletingLastPathComponent()
            if parent.path == probe.path { return (resolved, "") }
            probe = parent
        }
        let uuid = (try? probe.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString) ?? String(info.st_dev)
        return (resolved, uuid)
    }

    private var copyDestinationRoot: URL { usesLibraryForImports ? (fontLibrary ?? locations.defaultFontLibrary) : locations.userFonts }

    public func copyPlan(_ files: [String]) -> CopyPlan {
        var seen = Set<String>()
        let unique = files.filter { seen.insert($0).inserted }
        guard !unique.isEmpty else { return CopyPlan() }
        let fixedFolders = comparesOnlyLibrary ? [] : [locations.userFonts] + locations.inactiveFolders + appFontFolders
        let inventory = FolderInventory(fixedFolders: fixedFolders, fontLibrary: usesLibraryForImports ? fontLibrary : nil)
        let cancelled = Mutex(false), placeholderFolder = copyDestinationRoot, destID = Self.destinationIdentity(for: placeholderFolder)
        struct Analyzed: Sendable {
            var path: String; var folder: URL; var inAlready: String?; var size: Int64
            var sourceStamp, destStamp: CopyPlan.FileStamp?; var onlineOnly: Bool
        }
        let analyzed: [Analyzed?] = unique.concurrentMap { path in
            if cancelled.withLock({ $0 }) || Task.isCancelled { cancelled.withLock { $0 = true }; return nil }
            var info = stat()
            let hasStat = stat(path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG
            if hasStat ? (info.st_flags & UInt32(SF_DATALESS) != 0) : Reachability.isOnlineOnly(path) {
                return Analyzed(path: path, folder: placeholderFolder, inAlready: nil, size: hasStat ? Int64(info.st_size) : -1, sourceStamp: nil, destStamp: nil, onlineOnly: true)
            }
            let size: Int64 = hasStat ? Int64(info.st_size) : -1
            let sourceStamp = hasStat ? CopyPlan.FileStamp(inode: info.st_ino, volume: Int64(info.st_dev), size: size,
                                                           modifiedSeconds: info.st_mtimespec.tv_sec, modifiedNanoseconds: info.st_mtimespec.tv_nsec) : nil
            let (folder, legacy) = installFolders(for: path, family: nil)
            let there = inventory.identicalFile(to: path, folder: folder, legacy: legacy, fixedFolders: fixedFolders, support: locations.support)
            return Analyzed(path: path, folder: folder, inAlready: there, size: size, sourceStamp: sourceStamp, destStamp: there.flatMap(CopyPlan.FileStamp.read), onlineOnly: false)
        }
        var plan = CopyPlan()
        plan.destinationRoot = destID.root; plan.destinationVolume = destID.volume
        var named: [String: [(path: String, size: Int64)]] = [:]
        for item in analyzed {
            guard let item else { break }
            if let stamp = item.sourceStamp { plan.stamps[item.path] = stamp }
            if item.onlineOnly { plan.onlineOnly.insert(item.path); plan.toCopy.append((item.path, item.folder)); continue }
            if let there = item.inAlready {
                plan.inAlready[item.path] = there
                if let destStamp = item.destStamp { plan.stamps[there] = destStamp }
                continue
            }
            let name = (item.path as NSString).lastPathComponent
            let key = item.folder.path + "/" + Self.nameKey(usesLibraryForImports ? Self.libraryName(name) : name)
            if let original = named[key]?.first(where: { $0.size == item.size && Self.isIdenticalCopy(item.path, of: $0.path) }) {
                plan.sameAs[item.path] = original.path; continue
            }
            named[key, default: []].append((item.path, item.size))
            plan.toCopy.append((item.path, item.folder))
        }
        return plan
    }

    public func revalidatePlan(_ precomputed: CopyPlan, files: [String]) -> CopyPlan {
        let currentDest = Self.destinationIdentity(for: copyDestinationRoot)
        guard precomputed.destinationRoot == currentDest.root,
              precomputed.destinationVolume == currentDest.volume else { return copyPlan(files) }
        let sources = Set(precomputed.inAlready.keys).union(precomputed.sameAs.keys).union(precomputed.toCopy.map(\.path))
        guard precomputed.onlineOnly.isEmpty, sources == Set(files) else { return copyPlan(files) }
        let paths = sources.union(precomputed.inAlready.values).union(precomputed.sameAs.values)
        let unchanged = Array(paths).concurrentMap { path in
            guard let stamp = precomputed.stamps[path] else { return false }
            return CopyPlan.FileStamp.read(path) == stamp
        }
        return unchanged.contains(false) ? copyPlan(files) : precomputed
    }

    static func numberedStemKey(for name: String) -> String? {
        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        guard let space = base.lastIndex(of: " "), space > base.startIndex,
              let number = Int(base[base.index(after: space)...]), number >= 2 else { return nil }
        let stem = String(base[..<space])
        return nameKey(ext.isEmpty ? stem : "\(stem).\(ext)")
    }

    private final class FolderInventory: Sendable {
        private let fixed: [String: [String: [String]]]
        private let fontLibraryPath: String?
        private let librarySubfolders: [String: String]
        private let subfolderCache = Mutex<[String: [String: [String]]]>([:])

        init(fixedFolders: [URL], fontLibrary: URL?) {
            var fixed: [String: [String: [String]]] = [:]
            for folder in fixedFolders where fixed[folder.path] == nil {
                fixed[folder.path] = Self.list(folder.path)
            }
            self.fixed = fixed
            self.fontLibraryPath = fontLibrary?.path
            var subs: [String: String] = [:]
            if let path = fontLibrary?.path,
               let names = try? Reachability.listing({ try FileManager.default.contentsOfDirectory(atPath: path) }) {
                for name in names where !name.hasPrefix(".") {
                    subs[ActivationEngine.nameKey(name)] = name
                }
            }
            self.librarySubfolders = subs
        }

        private static func list(_ folderPath: String) -> [String: [String]] {
            guard let names = try? Reachability.listing({ try FileManager.default.contentsOfDirectory(atPath: folderPath) }) else { return [:] }
            var map: [String: [String]] = [:]
            map.reserveCapacity(names.count)
            for name in names where !name.hasPrefix(".") {
                let exact = ActivationEngine.nameKey(name)
                map[exact, default: []].append(name)
                if let stem = ActivationEngine.numberedStemKey(for: name), stem != exact {
                    map[stem, default: []].append(name)
                }
            }
            return map
        }

        private func entries(in folder: URL) -> (path: String, names: [String: [String]])? {
            if let entries = fixed[folder.path] {
                return entries.isEmpty ? nil : (folder.path, entries)
            }
            guard let root = fontLibraryPath, folder.path.hasPrefix(root + "/") else {
                let entries = Self.list(folder.path)
                return entries.isEmpty ? nil : (folder.path, entries)
            }
            let key = ActivationEngine.nameKey(folder.lastPathComponent)
            guard let actual = librarySubfolders[key] else { return nil }
            let actualPath = (root as NSString).appendingPathComponent(actual)
            if let cached = subfolderCache.withLock({ $0[actualPath] }) {
                return cached.isEmpty ? nil : (actualPath, cached)
            }
            let listed = Self.list(actualPath)
            subfolderCache.withLock { $0[actualPath] = listed }
            return listed.isEmpty ? nil : (actualPath, listed)
        }

        func identicalFile(to path: String, folder: URL, legacy: URL?, fixedFolders: [URL], support: URL) -> String? {
            let name = (path as NSString).lastPathComponent
            let key = ActivationEngine.nameKey(name)
            let safe = ActivationEngine.nameKey(ActivationEngine.libraryName(name))
            let looked = fixed[folder.path] != nil ? fixedFolders : [folder, legacy].compactMap { $0 } + fixedFolders
            for dir in looked {
                guard let (dirPath, names) = entries(in: dir) else { continue }
                var actuals = names[key] ?? []
                if key != safe, fixed[dir.path] == nil { actuals += names[safe] ?? [] }
                for actual in actuals {
                    let candidatePath = (dirPath as NSString).appendingPathComponent(actual)
                    if ActivationEngine.isIdenticalCopy(candidatePath, of: path), OfficeCopy.recover(candidatePath, support: support) == nil { return candidatePath }
                }
            }
            return nil
        }
    }

    public struct FirstImport: Sendable {
        let file: URL
        let source: String
        let note: URL
    }

    @concurrent
    public func stageFirstImport(_ source: String) async throws -> FirstImport {
        let token = UUID().uuidString
        let file = locations.support.appendingPathComponent("Staging", isDirectory: true).appendingPathComponent(Self.movingPrefix + token)
        let note = movingNotes.appendingPathComponent(token + ".json")
        let fm = FileManager.default
        try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Self.writeStagingNote(StagingNote(file: file.path, source: source, token: token), to: note, dir: movingNotes)
        do {
            try fm.copyItem(at: Self.realFile(Self.url(source)), to: file)
            Self.unlock(file)
            guard Self.writeXattr(file.path, name: Self.stagingSourceAttribute, value: "\(token):\(source)"),
                  Self.isIdenticalCopy(file.path, of: source) else { throw CocoaError(.fileReadCorruptFile) }
            try firstImportHook?(.staged)
            return FirstImport(file: file, source: source, note: note)
        } catch let stop as SettleHookAbort { throw stop }
        catch {
            try? fm.removeItem(at: file)
            try? fm.removeItem(at: note)
            throw error
        }
    }

    @concurrent
    public func discardFirstImport(_ first: FirstImport) async {
        discardStagingCopy(first.file.path, keeping: first.source)
        if Self.isAbsent(first.file.path) { try? FileManager.default.removeItem(at: first.note) }
    }

    @concurrent
    public func publishFirstImport(_ first: FirstImport) async throws -> String {
        try firstImportHook?(.saved)
        do { return try publish(first) }
        catch let stop as SettleHookAbort { throw stop }
        catch {
            await discardFirstImport(first)
            throw error
        }
    }

    private func publish(_ first: FirstImport) throws -> String {
        guard usesLibraryForImports, let fontLibrary, Self.isIdenticalCopy(first.file.path, of: first.source) else {
            throw CocoaError(.fileReadUnknown)
        }
        let folder = installFolder(for: first.source, family: nil)
        try FileManager.default.createDirectory(at: fontLibrary, withIntermediateDirectories: true)
        let created = mkdir(folder.path, 0o755) == 0
        if !created && errno != EEXIST { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let destination = Self.uniqueURL(for: Self.libraryName(Self.url(first.source).lastPathComponent), in: folder)
        removexattr(first.file.path, "com.apple.quarantine", 0)
        do { try move(first.file, to: destination, preservingDateAdded: false) }
        catch {
            if created { _ = rmdir(folder.path) }
            throw error
        }
        try firstImportHook?(.published)
        removexattr(destination.path, Self.stagingSourceAttribute, XATTR_NOFOLLOW)
        try? FileManager.default.removeItem(at: first.note)
        return destination.path
    }

    private func copyIntoFontsFolder(sources: ArraySlice<String>, importID: UUID) async -> [String: String] {
        let fm = FileManager.default
        var origins: [String: String] = [:], moves: [String: String] = [:]
        defer { for staged in origins.keys { Self.removeStaged(Self.url(staged)) } }
        for source in sources {
            let name = Self.url(source).lastPathComponent
            guard let staged = try? newStagedFile(named: name) else { continue }
            origins[staged.path] = source
            do {
                try fm.copyItem(at: Self.realFile(Self.url(source)), to: staged)
                Self.unlock(staged)
                removexattr(staged.path, "com.apple.quarantine", 0)
                moves[staged.path] = locations.userFonts.appendingPathComponent(name).path
            } catch { continue }
        }
        var result = await moveIntoFontsFolderOff(moves, preservingDateAdded: false, importID: importID)
        if !result.failed.isEmpty {
            var patient = self
            patient.confirmationWait = max(confirmationWait, .seconds(10))
            let retry = moves.filter { result.failed.contains($0.key) && Self.exists($0.key) }
            let retried = await patient.moveIntoFontsFolderOff(retry, preservingDateAdded: false, importID: importID)
            result.placed.merge(retried.placed) { first, _ in first }
        }
        var placed: [String: String] = [:]
        for (stage, path) in result.placed {
            if let source = origins[stage] { placed[source] = path }
        }
        return placed
    }

    @concurrent
    public func installOff(_ files: [String], plan precomputed: CopyPlan? = nil, first: String? = nil, importID: UUID = UUID(),
                           recheck: (@Sendable () async -> Void)? = nil, progress: @escaping @Sendable (Int, Int) -> Void) async
        -> (placed: [String: String], new: [String], failed: [String]) {
        // Without it, macOS slows an app it can't see (App Nap) and lets the Mac sleep, and every wait for fontd here takes far longer.
        let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled],
                                                             reason: "Copying fonts in")
        defer { ProcessInfo.processInfo.endActivity(activity) }
        let fm = FileManager.default
        guard !usesLibraryForImports || fontLibrary != nil else { return ([:], [], files) }
        var plan = precomputed.map { revalidatePlan($0, files: files) } ?? copyPlan(files)
        if let first, let source = precomputed?.toCopy.first?.path,
           plan.toCopy.first?.path == source, Self.isIdenticalCopy(first, of: source) {
            plan.toCopy.removeFirst()
            plan.inAlready[source] = first
        }
        let total = plan.toCopy.count
        var placed = plan.inAlready
        var new = first.map { [$0] } ?? []
        var done = 0
        var lastProgress = ContinuousClock.now
        if total > 0 { progress(0, total) }

        if !usesLibraryForImports {
            let sources = plan.toCopy.map(\.path)
            for start in stride(from: 0, to: total, by: Self.offBatchSize) {
                if Task.isCancelled { break }
                let end = min(start + Self.offBatchSize, total)
                let batch = await Task.detached(priority: .userInitiated) {
                    await copyIntoFontsFolder(sources: sources[start..<end], importID: importID)
                }.value
                placed.merge(batch) { first, _ in first }
                new.append(contentsOf: batch.values)
                progress(end, total)
                if ContinuousClock.now - lastProgress >= .seconds(10) {
                    if let recheck { await recheck() }
                    else { await disableImportedFonts(missingImportedFonts(), records: ActivationRecords()) }
                    lastProgress = .now
                }
            }
        } else if let libraryRoot = fontLibrary, !plan.toCopy.isEmpty, !Task.isCancelled {
            let libStaging = libraryRoot.appendingPathComponent(Self.movingPrefix + UUID().uuidString, isDirectory: true)
            let libNote = movingNotes.appendingPathComponent(UUID().uuidString + ".json", isDirectory: false)
            let token = UUID().uuidString
            var stagingDir: URL?
            if (try? fm.createDirectory(at: libStaging, withIntermediateDirectories: true)) != nil,
               Self.writeXattr(libStaging.path, name: Self.stagingTokenAttribute, value: token),
               (try? Self.writeStagingNote(StagingNote(directory: libStaging.path, token: token), to: libNote, dir: movingNotes)) != nil {
                stagingDir = libStaging
            } else { _ = Self.removeIfEmpty(libStaging.path) }
            defer { if let stagingDir { cleanStagingDirectory(stagingDir.path, token: token, note: libNote) } }
            var groups: [(folder: URL, paths: [String])] = [], groupIndex: [String: Int] = [:]
            for (path, folder) in plan.toCopy {
                let key = Self.nameKey(folder.path)
                if let idx = groupIndex[key] { groups[idx].paths.append(path) }
                else { groupIndex[key] = groups.count; groups.append((folder, [path])) }
            }
            let workers = min(8, max(2, ProcessInfo.processInfo.activeProcessorCount))
            await withTaskGroup(of: (copied: [(source: String, destination: String)], count: Int).self) { group in
                var pending = groups.makeIterator()
                func addNext() {
                    guard !Task.isCancelled, let entry = pending.next() else { return }
                    let sharedStaging = stagingDir, stageToken = token
                    group.addTask {
                        let fm = FileManager.default
                        guard (try? fm.createDirectory(at: entry.folder, withIntermediateDirectories: true)) != nil else { return ([], entry.paths.count) }
                        var copied: [(String, String)] = [], reserved = Set<String>(), processed = 0
                        copied.reserveCapacity(entry.paths.count)
                        for path in entry.paths {
                            if Task.isCancelled { break }
                            processed += 1
                            let destination = Self.uniqueURL(for: Self.libraryName((path as NSString).lastPathComponent), in: entry.folder, taken: reserved)
                            let temp = (sharedStaging ?? entry.folder).appendingPathComponent(Self.movingPrefix + UUID().uuidString, isDirectory: false)
                            do {
                                try fm.copyItem(at: Self.realFile(Self.url(path)), to: temp)
                                // Without the original's quarantine tag: with it, fontworker opens the quarantine database for each file it reads (and fails), so slowly that fontd reads the Fonts folder again and again.
                                removexattr(temp.path, "com.apple.quarantine", 0)
                                Self.unlock(temp)
                                if sharedStaging != nil { _ = Self.writeXattr(temp.path, name: Self.stagingSourceAttribute, value: "\(stageToken):\(path)") }
                                guard Self.renameExclusively(temp.path, to: destination.path) else {
                                    _ = Self.removeVerifiedDuplicate(temp.path, keeping: path)
                                    continue
                                }
                                if sharedStaging != nil { removexattr(destination.path, Self.stagingSourceAttribute, XATTR_NOFOLLOW) }
                                reserved.insert(destination.path.lowercased())
                                copied.append((path, destination.path))
                            } catch { _ = Self.removeVerifiedDuplicate(temp.path, keeping: path) }
                        }
                        if copied.isEmpty { _ = Self.removeIfEmpty(entry.folder.path) }
                        return (copied, processed)
                    }
                }
                for _ in 0..<workers { addNext() }
                for await batch in group {
                    for item in batch.copied { placed[item.source] = item.destination; new.append(item.destination) }
                    done += batch.count
                    if ContinuousClock.now - lastProgress >= .milliseconds(50) { lastProgress = .now; progress(done, total) }
                    addNext()
                }
            }
        }

        for (path, original) in plan.sameAs { if let copy = placed[original] { placed[path] = copy } }
        if total > 0 { progress(total, total) }
        var seen = Set<String>()
        let failed = Task.isCancelled ? [] : files.filter { placed[$0] == nil && seen.insert($0).inserted }
        return (placed, new, failed)
    }

    func isListedOff(_ path: String, in off: Set<String>, prefix: String, aliases: [String]) -> Bool {
        if off.contains(path) { return true }
        if path.hasPrefix(prefix) {
            let tail = path.dropFirst(prefix.count)
            return aliases.contains { off.contains($0 + tail) }
        }
        return LibraryScanner.linkedPaths(path).contains(where: off.contains)
    }

    func identicalFile(to path: String, named name: String, in folder: URL) -> String? {
        guard let names = try? Reachability.listing({ try FileManager.default.contentsOfDirectory(atPath: folder.path) }) else { return nil }
        let key = Self.nameKey(name)
        for entry in names where !entry.hasPrefix(".") {
            guard Self.nameKey(entry) == key || Self.numberedStemKey(for: entry) == key else { continue }
            let candidate = folder.appendingPathComponent(entry, isDirectory: false).path
            if Self.isIdenticalCopy(candidate, of: path), OfficeCopy.recover(candidate, support: locations.support) == nil { return candidate }
        }
        return nil
    }

    private func noteTurningOff(_ entries: [TurningOffEntry], in list: URL) throws {
        let encoded = try JSONEncoder().encode(entries)
        guard UserDataStore.writeAtomically(encoded, to: list, in: locations.support, syncDirectory: true) else {
            throw CocoaError(.fileWriteUnknown)
        }
    }

    // macOS keeps the session registration of a file turned off in a Fonts folder, refuses to register it again or to end it, and gives it up only while the file is on.
    func registerMuted(_ paths: [String]) async -> Set<String> {
        let entries = paths.compactMap { path in
            TurningOffEntry.capture(path).map { entry in
                var entry = entry
                entry.disableOnly = true
                return entry
            }
        }
        let list = newTurningOffList(), noted = entries.map(\.path), urls = noted.map(Self.url)
        // Noted first: between these steps the file is on for good, and stays so if Cicero stops.
        guard !entries.isEmpty, (try? noteTurningOff(entries, in: list)) != nil else { return Set(paths) }
        var failed = Set(paths).subtracting(noted)
        let stayedOff = await registrar.setEnabled(urls, true)
        failed.formUnion(stayedOff)
        failed.formUnion(await registrar.unregister(noted.filter { !stayedOff.contains($0) }.map(Self.url), scope: .session))
        var stayedOn = await registrar.setEnabled(urls, false)
        if !stayedOn.isEmpty { stayedOn = await registrar.setEnabled(stayedOn.sorted().map(Self.url), false) }
        failed.formUnion(stayedOn)
        let off = listedOff(noted)
        failed.formUnion(Set(noted).subtracting(off))
        let ready = noted.filter { !failed.contains($0) }
        if !ready.isEmpty { failed.formUnion(await registrar.register(ready.map(Self.url), scope: .session)) }
        // One macOS answered too late for may still come on, so it stays noted.
        let waiting = (registrar as? CoreTextRegistrar)?.stillWaiting(Set(noted)) ?? []
        let unsure = entries.filter { stayedOff.contains($0.path) || stayedOn.contains($0.path) || !off.contains($0.path) || waiting.contains($0.path) }
        if unsure.isEmpty {
            try? FileManager.default.removeItem(at: list)
            _ = UserDataStore.syncDirectory(locations.support)
        } else {
            try? noteTurningOff(unsure, in: list)
        }
        return failed
    }

    @concurrent
    public func finishInterruptedImports(_ records: ActivationRecords = ActivationRecords()) async {
        await finishTurningOff(records)
        recoverStagingLeftovers()
    }

    private func turningOffEntries(in list: URL) -> [TurningOffEntry]? {
        guard let data = try? Data(contentsOf: list) else { return nil }
        guard let saved = try? JSONDecoder().decode([TurningOffEntry].self, from: data) else { return nil }
        guard saved.contains(where: \.needsCapture) else { return saved }
        let written = try? list.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        var seen = Set<String>()
        var entries = [TurningOffEntry]()
        for entry in saved where isInsideFontsFolder(entry.path) && seen.insert(entry.path).inserted {
            if !entry.needsCapture { entries.append(entry); continue }
            switch entry.diskMatch() {
            case .absent, .replaced: continue
            case .unreadable, .matches:
                if let written, let added = Self.dateAdded(of: Self.url(entry.path)), added.timeIntervalSince(written) > 600 { continue }
                if var captured = TurningOffEntry.capture(entry.path) {
                    captured.disableOnly = true
                    entries.append(captured)
                } else { entries.append(entry) }
            }
        }
        if entries != saved, (try? noteTurningOff(entries, in: list)) == nil { return nil }
        return entries
    }

    func pendingTurnOffs(_ paths: Set<String>) async -> Set<String> {
        var pending = Set<String>()
        for list in turningOffLists {
            guard let entries = turningOffEntries(in: list) else { continue }
            for entry in entries where paths.contains(entry.path) && isInsideFontsFolder(entry.path) {
                if entry.diskMatch() == .matches { pending.insert(entry.path) }
            }
        }
        let done = listedOff(Array(pending)).filter { !registrar.isActive(Self.url($0)) }
        if !done.isEmpty { _ = dropTurningOffNotes(done, untilQuit: true, keepingImports: true) }
        return pending
    }

    func notedToEndOff(_ paths: Set<String>) -> Set<String> {
        guard !paths.isEmpty else { return [] }
        var ending = Set<String>(), placing = Set<String>()
        for list in turningOffLists {
            for entry in turningOffEntries(in: list) ?? [] where paths.contains(entry.path) && isInsideFontsFolder(entry.path) && entry.diskMatch() == .matches {
                if entry.disableOnly { ending.insert(entry.path) } else { placing.insert(entry.path) }
            }
        }
        return ending.subtracting(placing)
    }

    private func importLists(_ id: UUID) -> [URL] {
        turningOffLists.filter { $0.lastPathComponent.hasPrefix("turning-off-import-\(id)-") }
    }

    @concurrent
    public func importedOffPaths(_ id: UUID, records: ActivationRecords) async -> Set<String> {
        var paths = Set<String>()
        for list in importLists(id) {
            for item in turningOffEntries(in: list) ?? [] where isInsideFontsFolder(item.path) &&
                !records.wantsImportedFontOn(item.path) && item.diskMatch() == .matches {
                paths.insert(item.path)
            }
        }
        return paths
    }

    @concurrent
    public func finishImport(_ id: UUID, confirmedOn: Set<String>, wantedOn: Set<String> = [], records: ActivationRecords) async {
        limitImportWatch(id, confirmedOn: confirmedOn.union(wantedOn), records: records)
        for list in importLists(id) { removeImportList(list) }
    }

    public func limitImportWatch(_ id: UUID, confirmedOn: Set<String> = [], records: ActivationRecords = ActivationRecords()) {
        let now = ContinuousClock.now
        importWatch.files.withLock { files in
            for path in Array(files.keys) where files[path]?.id == id {
                if confirmedOn.contains(path) || records.wantsImportedFontOn(path) { files[path] = nil }
                else if files[path]?.until == nil {
                    files[path]?.until = now + .seconds(180)
                    files[path]?.next = now + .seconds(10)
                }
            }
        }
    }

    private func removeImportList(_ list: URL) {
        if unlink(list.path) == 0 { _ = UserDataStore.syncDirectory(locations.support) }
    }

    public var watchingImportedFonts: Bool { importWatch.files.withLock { !$0.isEmpty } }

    public func stopImportWatch() {
        importWatch.files.withLock { $0.removeAll() }
    }

    @concurrent
    public func missingImportedFonts(records: ActivationRecords = ActivationRecords()) async -> [String] {
        let now = ContinuousClock.now
        let due = importWatch.files.withLock { files in
            files = files.filter { !records.wantsImportedFontOn($0.key) && ($0.value.until.map { $0 > now } ?? true) }
            return files.filter { $0.value.next <= now }
        }
        var paths: [String] = []
        for (path, file) in due {
            let attributes = SharedFontStamp.Attributes(path)
            if attributes == nil || attributes != file.attributes {
                importHashHook?()
                let match = file.entry.diskMatch()
                guard match == .matches else {
                    if match != .unreadable { importWatch.remove(path, id: file.id) }
                    continue
                }
                importWatch.files.withLock { files in
                    if files[path]?.id == file.id { files[path]?.attributes = attributes }
                }
            }
            paths.append(path)
        }
        guard !paths.isEmpty else { return [] }
        let off = registrar.offFontPaths()
        if off.isEmpty {
            return Array(paths.lazy.filter { registrar.isActive(Self.url($0), scope: .persistent) }.prefix(500))
        }
        let prefix = locations.userFonts.path + "/"
        let aliases = LibraryScanner.linkedPaths(locations.userFonts.path).map { $0 + "/" }
        return Array(paths.lazy.filter { !isListedOff($0, in: off, prefix: prefix, aliases: aliases) }.prefix(500))
    }

    @concurrent
    public func disableImportedFonts(_ paths: [String], records: ActivationRecords) async {
        var active: [String] = [], missing: [String] = []
        for path in paths {
            guard let file = importWatch.files.withLock({ $0[path] }), file.next <= .now else { continue }
            let entry = file.entry
            guard !records.wantsImportedFontOn(path), file.until.map({ $0 > .now }) ?? true else {
                importWatch.remove(path, id: file.id)
                continue
            }
            importHashHook?()
            let match = entry.diskMatch()
            guard match == .matches else {
                if match == .unreadable {
                    importWatch.files.withLock { files in
                        if files[path]?.id == file.id { files[path]?.attributes = nil }
                    }
                } else { importWatch.remove(path, id: file.id) }
                continue
            }
            if registrar.isActive(Self.url(path), scope: .persistent) { active.append(path) }
            else { missing.append(path) }
        }
        let failed = missing.isEmpty ? Set<String>() : await registerAndConfirm(missing, scope: .persistent)
        let ready = importWatch.files.withLock { files in
            let ready = (active + missing).filter { files[$0] != nil && !failed.contains($0) }
            for path in active + missing {
                guard var file = files[path] else { continue }
                file.tries += 1
                file.next = .now + .seconds(file.tries == 1 ? 20 : 60)
                files[path] = file.tries < 3 ? file : nil
            }
            return ready
        }
        if !ready.isEmpty { _ = await registrar.setEnabled(ready.map(Self.url), false) }
        (registrar as? ImportWaiting)?.confirmed(on: [], off: Set(ready).union(failed))
    }

    public func finishTurningOff(_ records: ActivationRecords = ActivationRecords()) async {
        let lists = turningOffLists
        let fm = FileManager.default, session = Self.currentSession()
        let prefix = locations.userFonts.path + "/", aliases = LibraryScanner.linkedPaths(locations.userFonts.path).map { $0 + "/" }
        guard !lists.isEmpty else { return }
        let offBefore = registrar.offFontPaths()
        for list in lists {
            let imported = list.lastPathComponent.hasPrefix("turning-off-import-")
            defer { if imported { removeImportList(list) } }
            if let entries = turningOffEntries(in: list) {
                var unreadable: [TurningOffEntry] = [], active: [TurningOffEntry] = [], unregistered: [TurningOffEntry] = []
                var inUse: [TurningOffEntry] = []
                func partition(_ items: [TurningOffEntry]) -> [TurningOffEntry] {
                    var matching: [TurningOffEntry] = []
                    for entry in items {
                        switch entry.diskMatch() {
                        case .matches: matching.append(entry)
                        case .unreadable: unreadable.append(entry)
                        case .absent, .replaced: break
                        }
                    }
                    return matching
                }
                for entry in partition(entries.filter { isInsideFontsFolder($0.path) }) {
                    if imported && records.wantsImportedFontOn(entry.path) { continue }
                    if entry.disableOnly, let record = records.temporary[entry.path], record.scope == .whileAppsRun, record.session == session { inUse.append(entry) }
                    else if registrar.isActive(Self.url(entry.path), scope: .persistent) || entry.disableOnly && registrar.isActive(Self.url(entry.path), scope: .session) { active.append(entry) }
                    else if !entry.disableOnly && !isListedOff(entry.path, in: offBefore, prefix: prefix, aliases: aliases) { unregistered.append(entry) }
                }
                var regFailed = Set<String>(), registeredNow: [TurningOffEntry] = []
                if !unregistered.isEmpty {
                    let matching = partition(unregistered)
                    regFailed = await registerAndConfirm(matching.map(\.path), scope: .persistent)
                    registeredNow = matching.filter { !regFailed.contains($0.path) }
                }
                let toDisable = partition(active + registeredNow)
                let stillOn = toDisable.isEmpty ? Set<String>() : await registrar.setEnabled(toDisable.map { Self.url($0.path) }, false)
                let attempted = regFailed.union(registeredNow.map(\.path)).union(toDisable.map(\.path))
                (registrar as? ImportWaiting)?.confirmed(on: [], off: attempted)
                let offAfter = toDisable.isEmpty && regFailed.isEmpty ? offBefore : registrar.offFontPaths()
                var remaining = unreadable + inUse
                for entry in unregistered where regFailed.contains(entry.path) {
                    let match = entry.diskMatch()
                    if match == .unreadable { unreadable.append(entry) }
                    if match == .unreadable || (match == .matches && !isListedOff(entry.path, in: offAfter, prefix: prefix, aliases: aliases)) {
                        remaining.append(entry)
                    }
                }
                for entry in toDisable where stillOn.contains(entry.path) || registrar.isActive(Self.url(entry.path), scope: .persistent)
                    || !isListedOff(entry.path, in: offAfter, prefix: prefix, aliases: aliases) { remaining.append(entry) }
                if imported {
                    let id = UUID(), now = ContinuousClock.now, unverified = Set(unreadable.map(\.path))
                    for entry in remaining where !records.wantsImportedFontOn(entry.path) {
                        let attributes = unverified.contains(entry.path) ? nil : SharedFontStamp.Attributes(entry.path)
                        let file = ImportWatch.File(id: id, entry: entry, attributes: attributes,
                                                    until: now + .seconds(180), next: now + .seconds(10))
                        importWatch.files.withLock { $0[entry.path] = file }
                    }
                    continue
                }
                if remaining.isEmpty { try? fm.removeItem(at: list); _ = UserDataStore.syncDirectory(locations.support) }
                else { try? noteTurningOff(remaining, in: list) }
            }
        }
    }

    private func recoverTransferStages() {
        let fm = FileManager.default
        let identity = locations.support.appendingPathComponent("office-id")
        guard Self.isAbsent(locations.support.appendingPathComponent("font-transfer.json").path),
              let text = try? String(contentsOf: identity, encoding: .utf8), let owner = UUID(uuidString: text) else { return }
        let prefix = ".cicero-\(owner)-"
        let roots = [locations.userFonts, fontLibrary].compactMap { $0 }
        var stages = [URL: String]()
        for root in roots {
            guard let files = try? Reachability.listing({ try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) }) else { continue }
            for file in files where file.lastPathComponent.hasPrefix(prefix) {
                let base = ["copy", "new"].contains(file.pathExtension) ? file.deletingPathExtension() : file
                let original = base.deletingPathExtension()
                guard base.pathExtension == "tmp", FontFormat.isFontFile(original.path),
                      UUID(uuidString: String(original.deletingPathExtension().lastPathComponent.dropFirst(prefix.count))) != nil,
                      SharedFontStamp.Attributes(file.path) != nil else { continue }
                stages[file] = original.pathExtension
            }
        }
        guard !stages.isEmpty else { return }
        let shared = fontLibrary.flatMap { SyncPlace.isShared($0, ownFile: nil) ? $0 : nil }
        let cutoff = Int64(Date().addingTimeInterval(-86400).timeIntervalSince1970) * 1_000_000_000
        for (stage, ext) in stages {
            guard let attributes = SharedFontStamp.Attributes(stage.path),
                  shared?.path != stage.deletingLastPathComponent().path || attributes.changed < cutoff,
                  let stamp = SharedFontStamp(stage.path), stamp.attributes == attributes, !hasTransfer else { continue }
            if let source = OfficeCopy.recover(stage.path, support: locations.support)?.origin?.path,
               roots.contains(where: { root in
                   source.hasPrefix(root.path + "/") && LibraryScanner.realPath(source).hasPrefix(LibraryScanner.realPath(root.path) + "/") &&
                       !source.dropFirst(root.path.count).split(separator: "/").contains(where: { $0.hasPrefix(".") })
               }), (try? Self.url(source).resourceValues(forKeys: [.isHiddenKey]).isHidden) == false,
               Self.isIdenticalCopy(source, of: stage.path), SharedFontStamp.Attributes(stage.path) == stamp.attributes {
                try? fm.removeItem(at: stage)
            } else {
                let title = (FontFileReader.faces(atPath: stage.path).first?.postScriptName ?? "Font").replacingOccurrences(of: "/", with: "-")
                if SharedFontStamp.Attributes(stage.path) == stamp.attributes { try? recoverFont(stage.path, named: title + "." + ext) }
            }
        }
    }

    public func recoverStagingLeftovers() {
        recoverTransferStages()
        Trash.recover(in: locations.support)
        finishReplacing()
        removeHalfCopiesOfMoves()
        let fm = FileManager.default
        let staging = locations.support.appendingPathComponent("Staging", isDirectory: true)
        for name in (try? Reachability.listing({ try fm.contentsOfDirectory(atPath: staging.path) })) ?? [] where name != ".DS_Store" {
            let item = staging.appendingPathComponent(name)
            if Self.isFolder(item.path), Self.removeIfEmpty(item.path) { continue }
            try? recoverFont(item.path, named: name)
        }
    }

    var inactiveFolderMovesList: URL { locations.support.appendingPathComponent("moving-inactive.json", isDirectory: false) }

    public var hasInactiveFolderMoves: Bool { Self.exists(inactiveFolderMovesList.path) }

    public var hasFormerInactiveFolders: Bool {
        let fm = FileManager.default
        return fm.fileExists(atPath: inactiveFolderMovesList.path) || locations.formerInactiveFolders.contains { fm.fileExists(atPath: $0.path) }
    }

    @concurrent
    public func moveFormerInactiveFolders(_ records: ActivationRecords, recoveringOnly: Bool = false) async -> (records: ActivationRecords, moves: [String: String]) {
        let fm = FileManager.default
        let folder = locations.inactiveFolder
        var moves: [String: String] = [:]
        if let data = try? Data(contentsOf: inactiveFolderMovesList), let listed = try? JSONDecoder().decode([String: String].self, from: data) {
            for (from, to) in listed where Self.exists(to) {
                if Self.exists(from), !(Self.isIdenticalCopy(to, of: from) && (try? fm.removeItem(atPath: from)) != nil) { continue }
                moves[from] = to
            }
        }
        if recoveringOnly { return (Self.records(records, following: moves), moves) }
        Self.removeHalfCopies(in: folder.path, except: [])
        for former in locations.formerInactiveFolders where Self.exists(former.path) {
            let names = ((try? Reachability.listing({ try fm.contentsOfDirectory(atPath: former.path) })) ?? []).filter { $0 != ".DS_Store" }.sorted()
            let staying = Set(names.filter { name in
                let path = former.appendingPathComponent(name).path
                return records.temporary.keys.contains { $0 == path || $0.hasPrefix(path + "/") }
                    || FontFormat.isFontFile(name) && registrar.isActive(Self.url(path))
            })
            let movable = names.filter { !staying.contains($0) }
            if movable.isEmpty {
                if names.isEmpty { _ = Self.removeIfEmpty(former.path) }
                continue
            }
            if staying.isEmpty, !Self.exists(folder.path) || Self.removeIfEmpty(folder.path),
               (try? fm.createDirectory(at: folder.deletingLastPathComponent(), withIntermediateDirectories: true)) != nil {
                let planned = Dictionary(uniqueKeysWithValues: names.map { (former.appendingPathComponent($0).path, folder.appendingPathComponent($0).path) })
                if (try? noteInactiveFolderMoves(moves.merging(planned) { first, _ in first })) != nil,
                   Self.renameExclusively(former.path, to: folder.path) {
                    moves.merge(planned) { first, _ in first }
                    continue
                }
            }
            guard (try? fm.createDirectory(at: folder, withIntermediateDirectories: true)) != nil else { continue }
            var taken = Set(((try? Reachability.listing({ try fm.contentsOfDirectory(atPath: folder.path) })) ?? []).map(Self.nameKey))
            let otherDisk = Self.disk(of: folder.path) != Self.disk(of: former.path)
            var items: [(from: URL, to: URL)] = []
            for name in movable {
                let unique = Self.uniqueName(for: name, taken: &taken)
                items.append((former.appendingPathComponent(name), folder.appendingPathComponent(unique)))
            }
            let planned = otherDisk ? items.flatMap { Self.fileMoves($0.from, to: $0.to) } : items
            let all = moves.merging(planned.map { ($0.from.path, $0.to.path) }) { first, _ in first }
            guard (try? noteInactiveFolderMoves(all)) != nil else { continue }
            for (from, to) in planned {
                guard (try? fm.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)) != nil,
                      (try? move(from, to: to)) != nil
                else { continue }
                moves[from.path] = to.path
            }
            for item in items {
                Self.removeEmptyFolders(item.from.path)
                Self.removeEmptyFolders(item.to.path)
            }
            _ = Self.removeIfEmpty(former.path)
        }
        return (Self.records(records, following: moves), moves)
    }

    public func forgetInactiveFolderMoves() {
        try? FileManager.default.removeItem(at: inactiveFolderMovesList)
    }

    private func noteInactiveFolderMoves(_ moves: [String: String]) throws {
        try FileManager.default.createDirectory(at: locations.support, withIntermediateDirectories: true)
        try JSONEncoder().encode(moves).write(to: inactiveFolderMovesList, options: .atomic)
        // On the disk itself before anything moves, so a power cut can't leave the moves without it.
        guard UserDataStore.syncToDisk(inactiveFolderMovesList) else { throw POSIXError(.EIO) }
    }

    static func records(_ records: ActivationRecords, following moves: [String: String]) -> ActivationRecords {
        guard !moves.isEmpty else { return records }
        let moved = movedPath(following: moves)
        var records = records
        records.installedCopies = Dictionary(records.installedCopies.map { (moved($0.key), moved($0.value)) }, uniquingKeysWith: { first, _ in first })
        records.inPlace = Set(records.inPlace.map(moved))
        records.appFolderOrigins = Dictionary(records.appFolderOrigins.map { (moved($0.key), $0.value) }, uniquingKeysWith: { first, _ in first })
        records.temporary = Dictionary(records.temporary.map { (moved($0.key), $0.value) }, uniquingKeysWith: { first, _ in first })
        return records
    }

    public static func paths(_ paths: [String], following moves: [String: String]) -> [String] {
        guard !moves.isEmpty else { return paths }
        return paths.map(movedPath(following: moves))
    }

    private static func movedPath(following moves: [String: String]) -> (String) -> String {
        { path in
            var item = path, rest = ""
            while item.count > 1 {
                // A name in another Unicode form finds its move too, as Swift's strings compare equal across forms, like the disk.
                if let to = moves[item] { return to + rest }
                rest = "/" + (item as NSString).lastPathComponent + rest
                item = (item as NSString).deletingLastPathComponent
            }
            return path
        }
    }

    // Letter case ignored, as on the Mac's own disk. Swift's strings already count every Unicode form of a name as one.
    private static func nameKey(_ name: String) -> String { name.lowercased() }

    static func uniqueName(for name: String, taken: inout Set<String>) -> String {
        let base = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
        var candidate = name, number = 2
        while taken.contains(nameKey(candidate)) {
            candidate = ext.isEmpty ? "\(base) \(number)" : "\(base) \(number).\(ext)"
            number += 1
        }
        taken.insert(nameKey(candidate))
        return candidate
    }

    static let movingPrefix = ".cicero-moving-"
    static let stagingTokenAttribute = "com.maximilianinzinger.Cicero.staging"
    static let stagingSourceAttribute = "com.maximilianinzinger.Cicero.stagingSource"

    struct StagingNote: Codable, Equatable, Sendable { var directory, file, source: String?; var token: String }

    static func isAbsent(_ path: String) -> Bool { var info = stat(); return lstat(path, &info) != 0 && errno == ENOENT }

    static func writeXattr(_ path: String, name: String, value: String) -> Bool {
        value.withCString { setxattr(path, name, $0, value.utf8.count, 0, XATTR_NOFOLLOW) == 0 }
    }

    static func readXattr(_ path: String, name: String) -> String? {
        let size = getxattr(path, name, nil, 0, 0, XATTR_NOFOLLOW)
        guard size > 0, size <= 8192 else { return nil }
        var bytes = [UInt8](repeating: 0, count: size)
        return getxattr(path, name, &bytes, bytes.count, 0, XATTR_NOFOLLOW) == size ? String(bytes: bytes, encoding: .utf8) : nil
    }

    static func writeStagingNote(_ note: StagingNote, to url: URL, dir: URL) throws {
        guard UserDataStore.writeAtomically(try JSONEncoder().encode(note), to: url, in: dir, syncDirectory: true) else {
            throw CocoaError(.fileWriteUnknown)
        }
    }

    // Some disks (exFAT, FAT, some file servers) can't rename exclusively: there, a plain rename, once nothing is at the destination.
    static func renameExclusively(_ from: String, to: String, allowInvalidArgument: Bool = true,
                                  attempt: (String, String) -> Int32 = { renamex_np($0, $1, UInt32(RENAME_EXCL)) }) -> Bool {
        if attempt(from, to) == 0 { return true }
        let error = errno
        guard error == ENOTSUP || allowInvalidArgument && error == EINVAL else { return false }
        var info = stat()
        if lstat(to, &info) == 0 {
            errno = EEXIST
            return false
        }
        guard errno == ENOENT else { return false }
        return rename(from, to) == 0
    }

    private var movingNotes: URL { locations.support.appendingPathComponent("Moving", isDirectory: true) }

    func move(_ from: URL, to: URL, preservingDateAdded: Bool = true) throws {
        try Self.moveItem(from, to: to, notes: movingNotes, preservingDateAdded: preservingDateAdded)
    }

    private func removeVerifiedStagedFile(_ path: String, token: String, expectedSource: String?) -> Bool {
        let fm = FileManager.default
        let url = Self.url(path)
        let holding = url.deletingLastPathComponent().appendingPathComponent(".cicero-hold-\(UUID().uuidString)", isDirectory: false).path
        guard Self.renameExclusively(path, to: holding) else { return false }
        var info = stat()
        let prefix = token + ":"
        if lstat(holding, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
           let sourceAttr = Self.readXattr(holding, name: Self.stagingSourceAttribute),
           sourceAttr.hasPrefix(prefix) {
            let sourcePath = String(sourceAttr.dropFirst(prefix.count))
            if (expectedSource == nil || expectedSource == sourcePath), OfficeCopy.volumeUUID(for: holding) != nil,
               OfficeCopy.volumeUUID(for: sourcePath) != nil, Self.isIdenticalCopy(holding, of: sourcePath) {
                Self.unlock(Self.url(holding))
                if (try? fm.removeItem(atPath: holding)) != nil { return true }
            }
        }
        _ = Self.renameExclusively(holding, to: path)
        return false
    }

    func cleanStagingDirectory(_ dir: String, token: String, note: URL) {
        let fm = FileManager.default
        if Self.isAbsent(dir) { try? fm.removeItem(at: note); return }
        guard Self.isFolder(dir), Self.readXattr(dir, name: Self.stagingTokenAttribute) == token,
              let children = try? fm.contentsOfDirectory(atPath: dir) else { return }
        for child in children where child != ".DS_Store" {
            let childPath = (dir as NSString).appendingPathComponent(child)
            if removeVerifiedStagedFile(childPath, token: token, expectedSource: nil) { continue }
            removexattr(childPath, Self.stagingSourceAttribute, XATTR_NOFOLLOW)
            try? recoverFont(childPath, named: child)
        }
        Self.unlock(Self.url(dir))
        _ = Self.removeIfEmpty(dir)
        if Self.isAbsent(dir) { try? fm.removeItem(at: note) }
    }

    func removeHalfCopiesOfMoves() {
        let fm = FileManager.default
        for name in (try? Reachability.listing({ try fm.contentsOfDirectory(atPath: movingNotes.path) })) ?? [] {
            let note = movingNotes.appendingPathComponent(name, isDirectory: false)
            if name.hasSuffix(".json") {
                guard let data = try? Data(contentsOf: note), let staging = try? JSONDecoder().decode(StagingNote.self, from: data) else { continue }
                if let dir = staging.directory, (dir as NSString).lastPathComponent.hasPrefix(Self.movingPrefix), Self.diskIsThere(dir) {
                    cleanStagingDirectory(dir, token: staging.token, note: note)
                } else if let file = staging.file, (file as NSString).lastPathComponent.hasPrefix(Self.movingPrefix), Self.diskIsThere(file) {
                    if Self.isAbsent(file) || (removeVerifiedStagedFile(file, token: staging.token, expectedSource: staging.source) && Self.isAbsent(file)) {
                        try? fm.removeItem(at: note)
                    }
                }
            } else if name.hasSuffix(".txt"), let copy = try? String(contentsOf: note, encoding: .utf8),
                      (copy as NSString).lastPathComponent.hasPrefix(Self.movingPrefix), Self.diskIsThere(copy), Self.isAbsent(copy) {
                try? fm.removeItem(at: note)
            }
        }
    }

    static func moveItem(_ from: URL, to: URL, notes: URL? = nil, preservingDateAdded: Bool = true) throws {
        let fm = FileManager.default
        // macOS sets a file's Date Added anew when it moves into another folder.
        let added = preservingDateAdded ? dateAdded(of: from) : nil
        if !renameExclusively(from.path, to: to.path) {
            let error = errno
            // Never a folder onto another disk: deleting one could stop partway, and taking the copy back out would then lose the files only it has.
            guard error == EXDEV, !isFolder(from.path) else { throw POSIXError(POSIXErrorCode(rawValue: error) ?? .EIO) }
            // Under a hidden name until it's whole, so a copy that stops halfway is never taken for a font.
            let copy = to.deletingLastPathComponent().appendingPathComponent(movingPrefix + UUID().uuidString)
            let token = UUID().uuidString
            // Noted, so a half copy left by a Cicero that stopped is verified and taken away at its next launch.
            let note = notes?.appendingPathComponent(UUID().uuidString + ".json", isDirectory: false)
            if let notes, let note {
                try? writeStagingNote(StagingNote(file: copy.path, source: from.path, token: token), to: note, dir: notes)
            }
            defer {
                if let note, isAbsent(copy.path) { try? fm.removeItem(at: note) }
            }
            do {
                try fm.copyItem(at: from, to: copy)
                // copyItem gives the copy its original's flags, and a Locked copy could be neither named nor taken back out.
                unlock(copy)
                _ = writeXattr(copy.path, name: stagingSourceAttribute, value: "\(token):\(from.path)")
                guard renameExclusively(copy.path, to: to.path) else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
                removexattr(to.path, stagingSourceAttribute, XATTR_NOFOLLOW)
            } catch {
                _ = removeVerifiedDuplicate(copy.path, keeping: from.path)
                throw error
            }
            guard removeVerifiedDuplicate(from.path, keeping: to.path) else {
                _ = removeVerifiedDuplicate(to.path, keeping: from.path)
                throw CocoaError(.fileWriteUnknown)
            }
        }
        if let added { setDateAdded(added, of: to) }
    }

    static func unlock(_ url: URL) {
        let locked = UInt32(UF_IMMUTABLE | UF_APPEND)
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_flags & locked != 0 else { return }
        lchflags(url.path, info.st_flags & ~locked)
    }

    static func fileMoves(_ from: URL, to: URL, unread: (URL) -> Void = { _ in }) -> [(from: URL, to: URL)] {
        guard isFolder(from.path) else { return [(from, to)] }
        guard let names = try? Reachability.listing({ try FileManager.default.contentsOfDirectory(atPath: from.path) }) else {
            unread(from)
            return []
        }
        return names.filter { $0 != ".DS_Store" }.sorted().flatMap {
            fileMoves(from.appendingPathComponent($0), to: to.appendingPathComponent($0), unread: unread)
        }
    }

    static func isFolder(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
    }

    static func disk(of path: String) -> dev_t? {
        var info = stat()
        return stat(path, &info) == 0 ? info.st_dev : nil
    }

    public static func exists(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0
    }
}

final class ImportWatch: Sendable {
    struct File: Sendable {
        let id: UUID
        let entry: ActivationEngine.TurningOffEntry
        var attributes: SharedFontStamp.Attributes?
        var until: ContinuousClock.Instant?
        var next = ContinuousClock.now
        var tries = 0
    }

    let files = Mutex<[String: File]>([:])

    func remove(_ path: String, id: UUID) {
        files.withLock { files in
            if files[path]?.id == id { files[path] = nil }
        }
    }
}

private extension ActivationRecords {
    func wantsImportedFontOn(_ path: String) -> Bool {
        unsettled[path]?.wantOn == true || temporary[path] != nil || inPlace.contains(path)
    }
}
