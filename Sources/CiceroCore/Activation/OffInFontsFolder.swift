import CoreText
import Foundation
import Synchronization

extension ActivationEngine {
    static let offBatchSize = 20

    private static let keptOff = Mutex<[String: Int]>([:])

    static func keepOff(_ paths: some Sequence<String>) {
        keptOff.withLock { kept in for path in paths { kept[path, default: 0] += 1 } }
    }

    static func letGoOfKeptOff(_ paths: some Sequence<String>) {
        keptOff.withLock { kept in
            for path in paths {
                if let count = kept[path] { kept[path] = count > 1 ? count - 1 : nil }
            }
        }
    }

    static func stopKeepingOff(_ paths: some Sequence<String>) {
        keptOff.withLock { kept in for path in paths { kept[path] = nil } }
    }

    static func isKeptOff(_ path: String) -> Bool {
        keptOff.withLock { $0[path] != nil }
    }

    static func keptOffSnapshot() -> Set<String> {
        keptOff.withLock { Set($0.keys) }
    }

    var turningOffList: URL { locations.support.appendingPathComponent("turning-off.json", isDirectory: false) }

    // One for each call: an import, a Replace and a Put Back can move files in at the same time.
    private func newTurningOffList() -> URL {
        locations.support.appendingPathComponent("turning-off-\(UUID().uuidString).json", isDirectory: false)
    }

    var turningOffLists: [URL] {
        let names = (try? Reachability.listing({ try FileManager.default.contentsOfDirectory(atPath: locations.support.path) })) ?? []
        return names.filter { $0 == "turning-off.json" || $0.hasPrefix("turning-off-") && $0.hasSuffix(".json") }
            .map { locations.support.appendingPathComponent($0, isDirectory: false) }
    }

    public func moveIntoFontsFolderOff(_ moves: [String: String], exactly: Bool = false, staysOn: Set<String> = [],
                                       preservingDateAdded: Bool = true, cancellable: Bool = false)
        async -> (placed: [String: String], failed: [String]) {
        guard !moves.isEmpty else { return ([:], []) }
        let fm = FileManager.default
        var placed: [String: String] = [:]
        var failed: [String] = []
        let all = moves.sorted { $0.key < $1.key }
        let list = newTurningOffList()
        var createdFolders = Set<String>()
        for start in stride(from: 0, to: all.count, by: Self.offBatchSize) {
            if cancellable && Task.isCancelled { break }
            var planned: [(from: String, to: URL)] = []
            var reserved = Set<String>()
            for (from, to) in all[start..<min(start + Self.offBatchSize, all.count)] {
                let target = Self.url(to)
                let parent = target.deletingLastPathComponent()
                let destination = Self.uniqueURL(for: target.lastPathComponent, in: parent, taken: reserved)
                guard !exactly || destination.path == target.path else {
                    failed.append(from)
                    continue
                }
                if !createdFolders.contains(parent.path) {
                    do {
                        try fm.createDirectory(at: parent, withIntermediateDirectories: true)
                        createdFolders.insert(parent.path)
                    } catch {
                        failed.append(from)
                        continue
                    }
                }
                reserved.insert(destination.path.lowercased())
                planned.append((from, destination))
            }
            guard !planned.isEmpty else { continue }
            let goingOff = planned.filter { !staysOn.contains($0.from) }.map(\.to.path)
            if !goingOff.isEmpty {
                do {
                    // Written down before any file in the batch moves in, so a stop halfway leaves none of them on.
                    try noteTurningOff(goingOff, in: list)
                } catch {
                    failed.append(contentsOf: planned.map(\.from))
                    continue
                }
            }
            var moved: [(from: String, to: String)] = []
            for (from, destination) in planned {
                do {
                    try move(Self.url(from), to: destination, preservingDateAdded: preservingDateAdded)
                    moved.append((from, destination.path))
                } catch {
                    failed.append(from)
                }
            }
            guard !moved.isEmpty else {
                try? fm.removeItem(at: list)
                continue
            }
            let paths = moved.map(\.to)
            let on = Set(moved.filter { staysOn.contains($0.from) }.map(\.to))
            // Turned off only once macOS shows it on: before that, turning it off wouldn't stick.
            let untaken = await registerAndConfirm(paths, scope: .persistent)
            let stillOn = await registrar.setEnabled(paths.filter { !untaken.contains($0) && !on.contains($0) }.map(Self.url), false)
            // macOS would turn on one it didn't take as soon as it noticed it, and one that won't go off is on.
            let toUnregister = moved.filter { stillOn.contains($0.to) }.map { Self.url($0.to) }
            if !toUnregister.isEmpty { _ = await registrar.unregister(toUnregister, scope: .persistent) }
            for (from, to) in moved {
                guard untaken.contains(to) || stillOn.contains(to) else {
                    placed[from] = to
                    continue
                }
                try? move(Self.url(to), to: Self.url(from), preservingDateAdded: preservingDateAdded)
                failed.append(from)
            }
            try? fm.removeItem(at: list)
        }
        return (placed, failed)
    }

    public struct CopyPlan: Sendable {
        public var toCopy: [(path: String, folder: URL)] = []
        public var inAlready: [String: String] = [:]
        public var sameAs: [String: String] = [:]
    }

    public func copyPlan(_ files: [String]) -> CopyPlan {
        var seen = Set<String>()
        var unique: [String] = []
        unique.reserveCapacity(files.count)
        for path in files where seen.insert(path).inserted { unique.append(path) }
        guard !unique.isEmpty else { return CopyPlan() }

        let fixedFolders = [locations.userFonts] + locations.inactiveFolders + appFontFolders
        let inventory = FolderInventory(fixedFolders: fixedFolders, fontLibrary: installsIntoFontLibrary ? fontLibrary : nil)
        let cancelled = Mutex(false)
        struct Analyzed: Sendable {
            var path: String
            var folder: URL
            var inAlready: String?
            var size: Int64
        }
        let analyzed: [Analyzed?] = unique.concurrentMap { path in
            if cancelled.withLock({ $0 }) || Task.isCancelled {
                cancelled.withLock { $0 = true }
                return nil
            }
            let folder = installFolder(for: path, family: nil)
            var info = stat()
            let hasStat = stat(path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG
            let size: Int64 = hasStat ? Int64(info.st_size) : -1
            let dataless = hasStat && (info.st_flags & UInt32(SF_DATALESS) != 0)
            let there: String? = dataless ? nil : inventory.identicalFile(to: path, folder: folder, fixedFolders: fixedFolders)
            return Analyzed(path: path, folder: folder, inAlready: there, size: size)
        }

        var plan = CopyPlan()
        var named: [String: [(path: String, size: Int64)]] = [:]
        for item in analyzed {
            guard let item else { break }
            if let there = item.inAlready {
                plan.inAlready[item.path] = there
                continue
            }
            let key = item.folder.path + "/" + Self.nameKey((item.path as NSString).lastPathComponent)
            if let original = named[key]?.first(where: { $0.size == item.size && Self.isIdenticalCopy(item.path, of: $0.path) }) {
                plan.sameAs[item.path] = original.path
                continue
            }
            named[key, default: []].append((item.path, item.size))
            plan.toCopy.append((item.path, item.folder))
        }
        return plan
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
                map[ActivationEngine.nameKey(name), default: []].append(name)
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

        func identicalFile(to path: String, folder: URL, fixedFolders: [URL]) -> String? {
            let name = (path as NSString).lastPathComponent
            let base = (name as NSString).deletingPathExtension
            let ext = (name as NSString).pathExtension
            let looked = fixed[folder.path] != nil ? fixedFolders : [folder] + fixedFolders
            for dir in looked {
                guard let (dirPath, names) = entries(in: dir) else { continue }
                var candidate = name
                var number = 2
                while let actuals = names[ActivationEngine.nameKey(candidate)] {
                    for actual in actuals {
                        let candidatePath = (dirPath as NSString).appendingPathComponent(actual)
                        if ActivationEngine.isIdenticalCopy(candidatePath, of: path) { return candidatePath }
                    }
                    candidate = ext.isEmpty ? "\(base) \(number)" : "\(base) \(number).\(ext)"
                    number += 1
                }
            }
            return nil
        }
    }

    @concurrent
    public func installOff(_ files: [String], on: Set<String> = [], keepOnWhenCancelled: Bool = false,
                           plan precomputed: CopyPlan? = nil,
                           progress: @escaping @Sendable (Int, Int) -> Void) async
        -> (placed: [String: String], new: [String], failed: [String]) {
        // Without it, macOS slows an app it can't see (App Nap) and lets the Mac sleep, and every wait for fontd here takes far longer.
        let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled],
                                                             reason: "Copying fonts in")
        defer { ProcessInfo.processInfo.endActivity(activity) }
        let fm = FileManager.default
        let plan = precomputed ?? copyPlan(files)
        let total = plan.toCopy.count
        var placed = plan.inAlready
        var new: [String] = []
        let onSources = on.union(plan.sameAs.filter { on.contains($0.key) }.map(\.value))
        var stagedOn = Set<String>()
        var onSoFar: [String] = []
        var intoFontsFolderSoFar: [String] = []
        var lookedAt = TurnOffAgain()
        var lastLook = ContinuousClock.now
        var again: [String: (destination: String, source: String)] = [:]
        var done = 0
        var lastProgress = ContinuousClock.now
        if total > 0 { progress(0, total) }

        let toLibrary = plan.toCopy.filter { $0.folder != locations.userFonts }
        let toFontsFolder = plan.toCopy.filter { $0.folder == locations.userFonts }

        if !toLibrary.isEmpty, !Task.isCancelled {
            let libraryRoot = fontLibrary ?? locations.defaultFontLibrary
            let libStaging = libraryRoot.appendingPathComponent(Self.movingPrefix + UUID().uuidString, isDirectory: true)
            let libNote = movingNotes.appendingPathComponent(UUID().uuidString + ".txt", isDirectory: false)
            var stagingDir: URL?
            if (try? fm.createDirectory(at: libStaging, withIntermediateDirectories: true)) != nil {
                try? fm.createDirectory(at: movingNotes, withIntermediateDirectories: true)
                try? libStaging.path.write(to: libNote, atomically: true, encoding: .utf8)
                stagingDir = libStaging
            }
            defer {
                if let stagingDir {
                    try? fm.removeItem(at: stagingDir)
                    try? fm.removeItem(at: libNote)
                }
            }
            var groups: [(folder: URL, paths: [String])] = []
            var groupIndex: [String: Int] = [:]
            for (path, folder) in toLibrary {
                let key = Self.nameKey(folder.path)
                if let idx = groupIndex[key] {
                    groups[idx].paths.append(path)
                } else {
                    groupIndex[key] = groups.count
                    groups.append((folder, [path]))
                }
            }
            let workers = min(8, max(2, ProcessInfo.processInfo.activeProcessorCount))
            await withTaskGroup(of: (copied: [(source: String, destination: String)], count: Int).self) { group in
                var pending = groups.makeIterator()
                func addNext() {
                    guard !Task.isCancelled, let entry = pending.next() else { return }
                    let sharedStaging = stagingDir
                    group.addTask {
                        let fm = FileManager.default
                        guard (try? fm.createDirectory(at: entry.folder, withIntermediateDirectories: true)) != nil else {
                            return ([], entry.paths.count)
                        }
                        var copied: [(String, String)] = []
                        copied.reserveCapacity(entry.paths.count)
                        var reserved = Set<String>()
                        var processed = 0
                        for path in entry.paths {
                            if Task.isCancelled { break }
                            processed += 1
                            let name = (path as NSString).lastPathComponent
                            let destination = Self.uniqueURL(for: name, in: entry.folder, taken: reserved)
                            let temp = (sharedStaging ?? entry.folder).appendingPathComponent(Self.movingPrefix + UUID().uuidString, isDirectory: false)
                            do {
                                try fm.copyItem(at: Self.realFile(Self.url(path)), to: temp)
                                // Without the original's quarantine tag: with it, fontworker opens the quarantine database for each file it reads (and fails), so slowly that fontd reads the Fonts folder again and again.
                                removexattr(temp.path, "com.apple.quarantine", 0)
                                Self.unlock(temp)
                                guard Self.renameExclusively(temp.path, to: destination.path) else {
                                    try? fm.removeItem(at: temp)
                                    continue
                                }
                                reserved.insert(destination.path.lowercased())
                                copied.append((path, destination.path))
                            } catch {
                                try? fm.removeItem(at: temp)
                            }
                        }
                        if copied.isEmpty { _ = Self.removeIfEmpty(entry.folder.path) }
                        return (copied, processed)
                    }
                }
                for _ in 0..<workers { addNext() }
                for await batch in group {
                    for item in batch.copied {
                        placed[item.source] = item.destination
                        new.append(item.destination)
                    }
                    done += batch.count
                    if ContinuousClock.now - lastProgress >= .milliseconds(50) {
                        lastProgress = .now
                        progress(done, total)
                    }
                    addNext()
                }
            }
        }

        var runStaging: URL?
        var extraStagingDirs: [URL] = []
        if !toFontsFolder.isEmpty, !Task.isCancelled {
            let folder = locations.support.appendingPathComponent("Staging", isDirectory: true)
                .appendingPathComponent(UUID().uuidString, isDirectory: true)
            let stagingReady = (try? fm.createDirectory(at: folder, withIntermediateDirectories: true)) != nil
            if stagingReady {
                runStaging = folder
                var usedInRun = Set<String>()
                var collisionIndex = 0
                var batchesSinceLook = 0
                for start in stride(from: 0, to: toFontsFolder.count, by: Self.offBatchSize) {
                    if Task.isCancelled { break }
                    if batchesSinceLook >= 2, ContinuousClock.now - lastLook > Self.lookAgainEvery {
                        await turnOffAgain(intoFontsFolderSoFar, state: &lookedAt)
                        lastLook = .now
                        batchesSinceLook = 0
                    }
                    if start > 0 || done > 0 { progress(done, total) }
                    let slice = Array(toFontsFolder[start..<min(start + Self.offBatchSize, toFontsFolder.count)])
                    var stagePlan: [(source: String, staged: URL, destination: String)] = []
                    stagePlan.reserveCapacity(slice.count)
                    for (path, dir) in slice {
                        let name = (path as NSString).lastPathComponent
                        let same = dir.appendingPathComponent(name, isDirectory: false).path
                        let key = Self.nameKey(name)
                        let staged: URL
                        if usedInRun.insert(key).inserted {
                            staged = folder.appendingPathComponent(name, isDirectory: false)
                        } else {
                            collisionIndex += 1
                            let sub = folder.appendingPathComponent(String(collisionIndex), isDirectory: true)
                            guard (try? fm.createDirectory(at: sub, withIntermediateDirectories: true)) != nil else { continue }
                            extraStagingDirs.append(sub)
                            staged = sub.appendingPathComponent(name, isDirectory: false)
                        }
                        stagePlan.append((path, staged, same))
                    }
                    // Copied into Cicero's staging folder first and moved in from there, so a Fonts folder never has half a file.
                    let stagedResults: [(source: String, staged: String, destination: String)?] = stagePlan.concurrentMap { item in
                        do {
                            try FileManager.default.copyItem(at: Self.realFile(Self.url(item.source)), to: item.staged)
                            // Without the original's quarantine tag: with it, fontworker opens the quarantine database for each file it reads (and fails), so slowly that fontd reads the Fonts folder again and again.
                            removexattr(item.staged.path, "com.apple.quarantine", 0)
                            return (item.source, item.staged.path, item.destination)
                        } catch {
                            try? FileManager.default.removeItem(at: item.staged)
                            return nil
                        }
                    }
                    var intoFontsFolder: [String: String] = [:]
                    var sources: [String: String] = [:]
                    for result in stagedResults {
                        guard let result else { continue }
                        intoFontsFolder[result.staged] = result.destination
                        sources[result.staged] = result.source
                        if onSources.contains(result.source) { stagedOn.insert(result.staged) }
                    }
                    let moved = await moveIntoFontsFolderOff(intoFontsFolder, staysOn: stagedOn, preservingDateAdded: false)
                    for (staged, destination) in moved.placed {
                        guard let source = sources[staged] else { continue }
                        placed[source] = destination
                        new.append(destination)
                        if stagedOn.contains(staged) {
                            onSoFar.append(destination)
                        } else {
                            intoFontsFolderSoFar.append(destination)
                            Self.keepOff([destination])
                        }
                    }
                    for staged in moved.failed {
                        if let source = sources[staged], let destination = intoFontsFolder[staged] { again[staged] = (destination, source) }
                    }
                    batchesSinceLook += 1
                    done += slice.count
                }
            }
        }
        if !again.isEmpty, !Task.isCancelled {
            var patient = self
            patient.confirmationWait = max(confirmationWait, Self.retryWait)
            let moved = await patient.moveIntoFontsFolderOff(again.mapValues(\.destination), staysOn: stagedOn, preservingDateAdded: false, cancellable: true)
            for (staged, destination) in moved.placed {
                guard let source = again[staged]?.source else { continue }
                placed[source] = destination
                new.append(destination)
                if stagedOn.contains(staged) {
                    onSoFar.append(destination)
                } else {
                    intoFontsFolderSoFar.append(destination)
                    Self.keepOff([destination])
                }
            }
        }
        for staged in again.keys { try? fm.removeItem(atPath: staged) }
        for dir in extraStagingDirs { _ = Self.removeIfEmpty(dir.path) }
        if let runStaging { _ = Self.removeIfEmpty(runStaging.path) }
        // In a task of its own, also once cancelled, as the copies stay: in a cancelled task the waits would be cut short.
        let cancelled = Task.isCancelled
        let turningOff = cancelled && !keepOnWhenCancelled ? onSoFar : []
        if !intoFontsFolderSoFar.isEmpty || !turningOff.isEmpty {
            let engine = self, paths = intoFontsFolderSoFar + turningOff, earlier = lookedAt
            Self.keepOff(turningOff)
            await Task {
                var lookedAt = earlier
                if !turningOff.isEmpty { _ = await engine.registrar.setEnabled(turningOff.map(Self.url), false) }
                await engine.turnOffAtLast(paths, state: &lookedAt, cancelled: cancelled)
            }.value
        }
        for (path, original) in plan.sameAs { if let copy = placed[original] { placed[path] = copy } }
        if total > 0 { progress(total, total) }
        var seen = Set<String>()
        let failed = Task.isCancelled ? [] : files.filter { placed[$0] == nil && seen.insert($0).inserted }
        return (placed, new, failed)
    }

    static let retryWait: Duration = .seconds(10)

    static let lookAgainEvery: Duration = .seconds(10)
    static let lookingAtMost = 500
    static let registeringAgainAtMost = 3
    static let lastLookAtMost: Duration = .seconds(120)
    static let cancelledLastLookAtMost: Duration = .seconds(15)
    static let watchAfterwards: Duration = .seconds(180)

    struct TurnOffAgain: Sendable {
        var settled = Set<String>()
        var confirmedOff = Set<String>()
        var tries: [String: Int] = [:]
    }

    func turnOffAtLast(_ paths: [String], state: inout TurnOffAgain, cancelled: Bool = false) async {
        state.confirmedOff.removeAll(keepingCapacity: true)
        let limit = cancelled ? Self.cancelledLastLookAtMost : Self.lastLookAtMost
        let deadline = ContinuousClock.now + limit
        while await turnOffAgain(paths, state: &state, atMost: .max) > 0, ContinuousClock.now < deadline, !Task.isCancelled {
            do { try await Task.sleep(for: .seconds(3)) } catch { break }
        }
        let engine = self, settled = state
        // A busy fontd can take a copy in after it was turned off and forget that it's off, also after a last look that found nothing.
        Task.detached(priority: .utility) {
            var state = settled
            let end = ContinuousClock.now + Self.watchAfterwards
            while ContinuousClock.now < end {
                try? await Task.sleep(for: .seconds(10))
                state.confirmedOff.removeAll(keepingCapacity: true)
                await engine.turnOffAgain(paths, state: &state, atMost: .max)
            }
            Self.letGoOfKeptOff(paths)
        }
    }

    @discardableResult
    func turnOffAgain(_ paths: [String], state: inout TurnOffAgain, atMost: Int = Self.lookingAtMost) async -> Int {
        let kept = Self.keptOffSnapshot()
        guard !kept.isEmpty else { return 0 }
        let off = registrar.offFontPaths()
        // An empty list means it couldn't be read: the files turned off are on it.
        guard !off.isEmpty else { return 0 }
        let userFontsPrefix = locations.userFonts.path + "/"
        let userFontsAliases = LibraryScanner.linkedPaths(locations.userFonts.path).map { $0 + "/" }
        func isListedOff(_ path: String) -> Bool {
            if off.contains(path) { return true }
            if path.hasPrefix(userFontsPrefix) {
                let tail = path.dropFirst(userFontsPrefix.count)
                return userFontsAliases.contains { off.contains($0 + tail) }
            }
            return LibraryScanner.linkedPaths(path).contains(where: off.contains)
        }
        var unlisted: [String] = []
        let fm = FileManager.default
        for path in paths {
            guard kept.contains(path), !state.settled.contains(path), !state.confirmedOff.contains(path) else { continue }
            if isListedOff(path) {
                state.confirmedOff.insert(path)
                continue
            }
            guard fm.fileExists(atPath: path) else {
                state.settled.insert(path)
                continue
            }
            unlisted.append(path)
            if unlisted.count >= atMost { break }
        }
        guard !unlisted.isEmpty else { return 0 }
        let on = unlisted.filter { registrar.isActive(Self.url($0)) }
        let onSet = Set(on)
        var unregistered: [String] = []
        for path in unlisted where !onSet.contains(path) {
            let tries = state.tries[path, default: 0]
            if tries < Self.registeringAgainAtMost {
                state.tries[path] = tries + 1
                unregistered.append(path)
            } else {
                state.settled.insert(path)
            }
        }
        // Turning off a file macOS doesn't have doesn't stick, so it's registered first.
        let taken = unregistered.isEmpty ? [] : await Set(unregistered).subtracting(registerAndConfirm(unregistered, scope: .persistent))
        let stillKept = Self.keptOffSnapshot()
        let turningOff = (on + unregistered.filter(taken.contains)).filter(stillKept.contains)
        guard !turningOff.isEmpty else { return unregistered.count }
        let stillOn = await registrar.setEnabled(turningOff.map(Self.url), false)
        state.settled.formUnion(unregistered.filter { taken.contains($0) && !stillOn.contains($0) })
        return on.count + unregistered.count
    }

    public func installedAlready(_ path: String, into folder: URL? = nil) -> String? {
        let folder = folder ?? installFolder(for: path, family: nil)
        let name = (path as NSString).lastPathComponent
        let installed = folder == locations.userFonts ? [folder] : [folder, locations.userFonts]
        let looked = installed + locations.inactiveFolders + appFontFolders
        return looked.lazy.compactMap { Self.identicalFile(to: path, named: name, in: $0) }.first
    }

    static func identicalFile(to path: String, named name: String, in folder: URL) -> String? {
        let base = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
        var candidate = folder.appendingPathComponent(name, isDirectory: false)
        var number = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            if isIdenticalCopy(candidate.path, of: path) { return candidate.path }
            candidate = folder.appendingPathComponent(ext.isEmpty ? "\(base) \(number)" : "\(base) \(number).\(ext)", isDirectory: false)
            number += 1
        }
        return nil
    }

    private func noteTurningOff(_ paths: [String], in list: URL) throws {
        try FileManager.default.createDirectory(at: locations.support, withIntermediateDirectories: true)
        try JSONEncoder().encode(paths).write(to: list, options: .atomic)
    }

    public func finishTurningOff() async {
        let fm = FileManager.default
        let lists = turningOffLists
        let paths = lists.flatMap { list in
            (try? Data(contentsOf: list)).flatMap { try? JSONDecoder().decode([String].self, from: $0) } ?? []
        }
        let on = paths.filter { isInsideFontsFolder($0) && fm.fileExists(atPath: $0) && registrar.isActive(Self.url($0)) }
        if !on.isEmpty { _ = await registrar.setEnabled(on.map(Self.url), false) }
        for list in lists { try? fm.removeItem(at: list) }
    }

    public func trashStagingLeftovers() {
        finishReplacing()
        removeHalfCopiesOfMoves()
        let fm = FileManager.default
        let staging = locations.support.appendingPathComponent("Staging", isDirectory: true)
        // To the Trash, not deleted: an import's originals may be gone since.
        for name in (try? Reachability.listing({ try fm.contentsOfDirectory(atPath: staging.path) })) ?? [] where name != ".DS_Store" {
            let item = staging.appendingPathComponent(name)
            if Self.isFolder(item.path), Self.removeIfEmpty(item.path) { continue }
            _ = try? trash(item)
        }
    }

    public func emptyInactiveFolder(_ records: ActivationRecords) async -> (records: ActivationRecords, moved: Int) {
        let fm = FileManager.default
        var records = records
        for path in records.appFolderOrigins.keys where isInInactiveFolder(path) && hasGoneAppFolder(path, records: records) {
            records.appFolderOrigins[path] = nil
        }
        let all = locations.inactiveFolders.flatMap { folder in
            ((try? Reachability.listing({ try fm.contentsOfDirectory(atPath: folder.path) })) ?? []).sorted().map { folder.appendingPathComponent($0, isDirectory: false).path }
        }
        let files = all.filter { path in
            var info = stat()
            return !(path as NSString).lastPathComponent.hasPrefix(".")
                && FontFormat.isFontFile(path)
                && lstat(path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG
                && records.appFolderOrigins[path] == nil && records.temporary[path] == nil
                && !registrar.isActive(Self.url(path)) && !FontFileReader.faces(atPath: path).isEmpty
        }
        guard !files.isEmpty else { return (records, 0) }
        var placed: [String: String] = [:]
        var intoFontsFolder: [String: String] = [:]
        for path in files {
            let destination = installFolder(for: path, family: nil)
            let same = destination.appendingPathComponent((path as NSString).lastPathComponent, isDirectory: false).path
            if Self.isIdenticalCopy(same, of: path) {
                // To the Trash, as the user may have put it there. One the Trash won't take stays, rather than going in twice.
                if didTrash(Self.url(path)) { placed[path] = same }
                continue
            }
            if destination == locations.userFonts {
                intoFontsFolder[path] = destination.appendingPathComponent((path as NSString).lastPathComponent, isDirectory: false).path
                continue
            }
            let target = Self.uniqueURL(for: (path as NSString).lastPathComponent, in: destination)
            do {
                try fm.createDirectory(at: destination, withIntermediateDirectories: true)
                try move(Self.url(path), to: target)
                placed[path] = target.path
            } catch {
                continue
            }
        }
        placed.merge(await moveIntoFontsFolderOff(intoFontsFolder).placed) { first, _ in first }
        for (copy, original) in records.installedCopies {
            if let moved = placed[original] { records.installedCopies[copy] = moved == copy ? nil : moved }
        }
        return (records, placed.count)
    }

    var inactiveFolderMovesList: URL { locations.support.appendingPathComponent("moving-inactive.json", isDirectory: false) }

    public var hasFormerInactiveFolders: Bool {
        let fm = FileManager.default
        return fm.fileExists(atPath: inactiveFolderMovesList.path) || locations.formerInactiveFolders.contains { fm.fileExists(atPath: $0.path) }
    }

    @concurrent
    public func moveFormerInactiveFolders(_ records: ActivationRecords) async -> (records: ActivationRecords, moves: [String: String]) {
        let fm = FileManager.default
        let folder = locations.inactiveFolder
        var moves: [String: String] = [:]
        if let data = try? Data(contentsOf: inactiveFolderMovesList), let listed = try? JSONDecoder().decode([String: String].self, from: data) {
            for (from, to) in listed where Self.exists(to) {
                if Self.exists(from), !(Self.isIdenticalCopy(to, of: from) && (try? fm.removeItem(atPath: from)) != nil) { continue }
                moves[from] = to
            }
        }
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

    // Some disks (exFAT, FAT, some file servers) can't rename exclusively: there, a plain rename, once nothing is at the destination.
    static func renameExclusively(_ from: String, to: String) -> Bool {
        if renamex_np(from, to, UInt32(RENAME_EXCL)) == 0 { return true }
        let error = errno
        guard error == ENOTSUP || error == EINVAL else { return false }
        guard !exists(to) else {
            errno = EEXIST
            return false
        }
        return rename(from, to) == 0
    }

    private var movingNotes: URL { locations.support.appendingPathComponent("Moving", isDirectory: true) }

    func move(_ from: URL, to: URL, preservingDateAdded: Bool = true) throws {
        try Self.moveItem(from, to: to, notes: movingNotes, preservingDateAdded: preservingDateAdded)
    }

    func removeHalfCopiesOfMoves() {
        let fm = FileManager.default
        for name in (try? Reachability.listing({ try fm.contentsOfDirectory(atPath: movingNotes.path) })) ?? [] where name.hasSuffix(".txt") {
            let note = movingNotes.appendingPathComponent(name, isDirectory: false)
            if let copy = try? String(contentsOf: note, encoding: .utf8), (copy as NSString).lastPathComponent.hasPrefix(Self.movingPrefix) {
                guard Self.diskIsThere(copy) else { continue }
                if Self.exists(copy) {
                    let url = Self.url(copy)
                    Self.unlock(url)
                    if Self.isFolder(copy) {
                        for child in (try? fm.contentsOfDirectory(atPath: copy)) ?? [] {
                            Self.unlock(url.appendingPathComponent(child, isDirectory: false))
                        }
                    }
                    try? fm.removeItem(atPath: copy)
                }
            }
            try? fm.removeItem(at: note)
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
            // Noted, so a half copy left by a Cicero that stopped is taken away at its next launch.
            let note = notes?.appendingPathComponent(UUID().uuidString + ".txt", isDirectory: false)
            if let notes, let note {
                try? fm.createDirectory(at: notes, withIntermediateDirectories: true)
                try? copy.path.write(to: note, atomically: true, encoding: .utf8)
            }
            defer { if let note { try? fm.removeItem(at: note) } }
            do {
                try fm.copyItem(at: from, to: copy)
                // copyItem gives the copy its original's flags, and a Locked copy could be neither named nor taken back out.
                unlock(copy)
                guard renameExclusively(copy.path, to: to.path) else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            } catch {
                try? fm.removeItem(at: copy)
                throw error
            }
            do {
                try fm.removeItem(at: from)
            } catch {
                try? fm.removeItem(at: to)
                throw error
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

    static func fileMoves(_ from: URL, to: URL) -> [(from: URL, to: URL)] {
        guard isFolder(from.path) else { return [(from, to)] }
        let names = ((try? Reachability.listing({ try FileManager.default.contentsOfDirectory(atPath: from.path) })) ?? []).filter { $0 != ".DS_Store" }.sorted()
        return names.flatMap { fileMoves(from.appendingPathComponent($0), to: to.appendingPathComponent($0)) }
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
