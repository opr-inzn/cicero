import Foundation

extension ActivationEngine {
    @concurrent
    public func replace(_ replacements: [FileReplacement], moving: Bool, records: ActivationRecords) async -> ActivationResult {
        let fm = FileManager.default
        let olds = replacements.map(\.old)
        guard !syncing || replacements.allSatisfy({ !isInFontLibrary($0.old) || $0.stamp != nil }),
              replacements.allSatisfy({ $0.stamp == nil || SharedFontStamp($0.old, previous: $0.stamp) == $0.stamp }) else {
            return ActivationResult(records: records, succeeded: 0, failed: olds, message: String(localized: "A font file changed. Check it before replacing it."))
        }
        let spareCopies = spareCopies(among: replacements, records: records)
        let session = olds.filter { records.temporary[$0] != nil }
        if !session.isEmpty { _ = await endSessionRegistrations(session, records: records) }
        let off = Set(olds.filter { isInsideFontsFolder($0) && !registrar.isActive(Self.url($0), scope: .persistent) })
        let persistent = olds.filter { records.inPlace.contains($0) && records.office[$0] == nil || isInsideUserFonts($0) && !off.contains($0) }
        var records = records
        if !persistent.isEmpty { _ = await registrar.unregister(persistent.map(Self.url), scope: .persistent) }

        var stagedFiles: [URL] = []
        defer { for staged in stagedFiles { Self.removeStaged(staged) } }
        var done: [FileReplacement] = []
        var failed: [String] = []
        var placed: [String: String] = [:]
        var replacedOriginals: [String: String] = [:]
        var renameLater: [String: String] = [:]
        var leftInTrash = 0
        var keptAside = 0
        var goingInOff: [String: FileReplacement] = [:]
        var intoLibrary: [String: FileReplacement] = [:]
        var spare: [(replacement: FileReplacement, original: String)] = []
        let copied = Set(olds).intersection(records.office.keys)
        for replacement in replacements {
            if let original = spareCopies[replacement.old] {
                spare.append((replacement, original))
                continue
            }
            let old = Self.url(replacement.old)
            if off.contains(replacement.old) {
                let staged: URL
                do {
                    staged = try newStagedFile(named: Self.replacementName(of: old, by: Self.url(replacement.added)))
                    stagedFiles.append(staged)
                    try fm.copyItem(at: Self.realFile(Self.url(replacement.added)), to: staged)
                } catch {
                    failed.append(replacement.old)
                    continue
                }
                if installsIntoFontLibrary, fontLibrary != nil { intoLibrary[staged.path] = replacement } else { goingInOff[staged.path] = replacement }
                continue
            }
            if let (new, trashed) = replaceInPlace(old, with: Self.url(replacement.added), expected: replacement.stamp, leftInTrash: { leftInTrash += 1 }) {
                done.append(replacement)
                if let trashed { replacedOriginals[new] = trashed.path }
                if new != replacement.old { placed[replacement.old] = new }
            } else {
                failed.append(replacement.old)
            }
        }

        if !goingInOff.isEmpty {
            let off = await replaceOff(goingInOff)
            done += off.done
            failed += off.failed
            placed.merge(off.placed) { first, _ in first }
            renameLater = off.renameLater
            keptAside = off.keptAside
            for replacement in off.done { records.installedCopies[replacement.old] = nil }
        }
        if !intoLibrary.isEmpty {
            let library = replaceIntoLibrary(intoLibrary)
            done += library.done
            failed += library.failed
            placed.merge(library.placed) { first, _ in first }
            for replacement in library.done { records.installedCopies[replacement.old] = nil }
        }
        for (replacement, original) in spare {
            guard done.contains(where: { $0.old == original }), replacement.stamp == nil || SharedFontStamp(replacement.old, previous: replacement.stamp) == replacement.stamp, didTrash(Self.url(replacement.old)) else {
                failed.append(replacement.old)
                continue
            }
            done.append(replacement)
            placed[replacement.old] = placed[original] ?? original
            records.installedCopies[replacement.old] = nil
        }

        for (old, new) in placed {
            if records.inPlace.remove(old) != nil { records.inPlace.insert(new) }
            if let copy = records.office.removeValue(forKey: old) { records.office[new] = copy }
            if let temp = records.temporary.removeValue(forKey: old) { records.temporary[new] = temp }
            if let origin = records.installedCopies.removeValue(forKey: old) { records.installedCopies[new] = origin }
            if let origin = records.appFolderOrigins.removeValue(forKey: old) { records.appFolderOrigins[new] = origin }
        }
        for (copy, origin) in records.installedCopies where placed[origin] != nil {
            records.installedCopies[copy] = placed[origin]
        }

        let back = { (paths: [String]) -> [String] in
            var seen = Set<String>()
            return paths.map { placed[$0] ?? $0 }.filter { fm.fileExists(atPath: $0) && seen.insert($0).inserted }
        }
        let persistentBack = back(persistent)
        let refreshCopies = Set(done.filter { copied.contains($0.old) }.map { placed[$0.old] ?? $0.old })
        let permanent = Set(persistentBack)
        for path in permanent { records.temporary[path] = nil }
        let sessionBack = back(session).filter { !permanent.contains($0) }
        var notReactivated: [String] = []
        if !persistentBack.isEmpty {
            let stuck = await registerAndConfirm(persistentBack, scope: .persistent, originals: true)
            records.inPlace.subtract(stuck)
            notReactivated += persistentBack.filter(stuck.contains)
        }
        if !sessionBack.isEmpty {
            let stuck = await registerAndConfirm(sessionBack, scope: .session)
            for path in stuck { records.temporary[path] = nil }
            verifyDisabledSessions(sessionBack, records: &records)
            notReactivated += sessionBack.filter(stuck.contains)
        }

        func new(_ replacement: FileReplacement) -> String { placed[replacement.old] ?? replacement.old }
        if moving {
            for (added, copies) in Dictionary(grouping: done, by: \.added) where !Self.isProtected(added) {
                let meant = replacements.filter { $0.added == added }.count
                guard copies.count == meant, copies.allSatisfy({ Self.isIdenticalCopy(new($0), of: added) }) else { continue }
                if let copy = copies.first { _ = Self.removeVerifiedDuplicate(added, keeping: new(copy)) }
            }
        }

        var message: String
        if done.isEmpty {
            message = Self.message("Replaced", "replace", succeeded: 0, failed: failed.count,
                                   undone: FontNames.describe(FontNames.fonts(inFiles: failed)))
        } else {
            let names = FontNames.describe(FontNames.fonts(inFiles: done.map(new))) ?? (done.count == 1 ? String(localized: "1 file") : String(localized: "\(done.count.plain) files"))
            let trashed = done.count - keptAside
            let whereOld: String
            if keptAside == 0 {
                whereOld = done.count == 1 ? String(localized: "The old file is in the Trash") : String(localized: "The old files are in the Trash")
            } else if trashed == 0 {
                whereOld = done.count == 1 ? String(localized: "The old file is in Cicero’s Inactive folder") : String(localized: "The old files are in Cicero’s Inactive folder")
            } else if trashed == 1 {
                whereOld = keptAside == 1 ? String(localized: "1 old file is in the Trash and 1 is in Cicero’s Inactive folder") : String(localized: "1 old file is in the Trash and \(keptAside.plain) are in Cicero’s Inactive folder")
            } else {
                whereOld = keptAside == 1 ? String(localized: "\(trashed.plain) old files are in the Trash and 1 is in Cicero’s Inactive folder") : String(localized: "\(trashed.plain) old files are in the Trash and \(keptAside.plain) are in Cicero’s Inactive folder")
            }
            message = String(localized: "Replaced \(names). \(whereOld)")
            if !failed.isEmpty {
                let undone = FontNames.describe(FontNames.fonts(inFiles: failed.filter { fm.fileExists(atPath: $0) }))
                    ?? (failed.count == 1 ? String(localized: "1 file") : String(localized: "\(failed.count.plain) files"))
                message += String(localized: ". Couldn’t replace \(undone)")
            }
            if !notReactivated.isEmpty {
                let stayedOff = FontNames.describe(FontNames.fonts(inFiles: notReactivated))
                    ?? (notReactivated.count == 1 ? String(localized: "1 file") : String(localized: "\(notReactivated.count.plain) files"))
                message += String(localized: ". Couldn’t turn \(stayedOff) back on")
            }
            message += "."
        }
        if leftInTrash > 0 {
            if !message.hasSuffix(".") { message += "." }
            message += " " + (leftInTrash == 1 ? String(localized: "The old file is in the Trash") : String(localized: "The old files are in the Trash")) + "."
        }
        var result = ActivationResult(records: records, succeeded: done.count, failed: failed, message: message)
        result.placed = placed
        result.renameLater = renameLater
        return await completingOffice(result, only: refreshCopies, keepingCopies: true, replacedOriginals: replacedOriginals)
    }

    public func spareCopies(among replacements: [FileReplacement], records: ActivationRecords) -> [String: String] {
        guard installsIntoFontLibrary else { return [:] }
        let olds = Set(replacements.map(\.old))
        var spare: [String: String] = [:]
        for old in olds where isInsideFontsFolder(old) && records.temporary[old] == nil && !registrar.isActive(Self.url(old)) {
            guard let original = records.installedCopies[old], isInFontLibrary(original), olds.contains(original) else { continue }
            spare[old] = original
        }
        return spare
    }

    static func replacementName(of old: URL, by added: URL) -> String {
        let ext = added.pathExtension.isEmpty ? old.pathExtension : added.pathExtension
        let base = old.deletingPathExtension().lastPathComponent
        return ext.isEmpty ? base : base + "." + ext
    }

    struct Replacing: Codable {
        var staged: String
        var old: String
        var new: String?
        var original: Data?
        var ready: Data?
        var trashed: String?
        var source: String?
        var incoming: Data?

        func save(_ note: URL, holding lock: inout Int32) throws {
            let data = try JSONEncoder().encode(self)
            let folder = note.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let temp = folder.appendingPathComponent("." + UUID().uuidString)
            let fd = open(temp.path, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC | O_EXLOCK, 0o600)
            guard fd >= 0 else { throw CocoaError(.fileWriteUnknown) }
            guard UserDataStore.writeAll(data, to: fd), UserDataStore.syncDescriptor(fd),
                  rename(temp.path, note.path) == 0 else {
                unlink(temp.path)
                close(fd)
                throw CocoaError(.fileWriteUnknown)
            }
            if lock >= 0 { close(lock) }
            lock = fd
            guard UserDataStore.syncDirectory(folder) else { throw CocoaError(.fileWriteUnknown) }
        }

        @discardableResult
        func complete(_ note: URL) -> Bool {
            var recovered = false
            if !staged.isEmpty, !ActivationEngine.isAbsent(staged) {
                guard let stage = SharedFontStamp(staged) else { return false }
                let digest = ready ?? incoming
                let token = note.deletingPathExtension().lastPathComponent
                let ours = UUID(uuidString: token) != nil && (staged as NSString).lastPathComponent == ActivationEngine.replacementPrefix + token
                if ready == nil, let incoming, incoming != stage.digest, ours {
                    guard stage.unchanged(at: staged), unlink(staged) == 0 else { return false }
                } else if digest == stage.digest || original == nil {
                    let current = SharedFontStamp(old)
                    guard current != nil || ActivationEngine.isAbsent(old) else { return false }
                    let duplicate = current == stage || [source, new].compactMap { $0 }.contains { $0 != staged && SharedFontStamp($0) == stage }
                    let unchanged = original != nil && current?.digest == original
                    if unchanged && !duplicate {
                        guard let date = try? note.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                              date.timeIntervalSinceNow <= -7 * 86400,
                              current?.unchanged(at: old) == true else { return false }
                    }
                    guard stage.unchanged(at: staged) else { return false }
                    if duplicate || unchanged {
                        guard unlink(staged) == 0 else { return false }
                    } else {
                        let folder = ActivationEngine.url(old).deletingLastPathComponent()
                        let name = (new ?? old) as NSString
                        let target = ActivationEngine.uniqueURL(for: name.lastPathComponent, in: folder)
                        guard (try? Trash.exclusive(ActivationEngine.url(staged), target)) != nil else { return false }
                        recovered = true
                    }
                }
            }
            try? FileManager.default.removeItem(at: note)
            return recovered
        }

        func rollback() -> Bool {
            guard let trashed, let original, SharedFontStamp(trashed)?.digest == original,
                  ActivationEngine.isAbsent(old) else { return false }
            try? Trash.restore(ActivationEngine.url(trashed), to: ActivationEngine.url(old))
            return SharedFontStamp(old)?.digest == original
        }
    }

    private static let replacementPrefix = ".cicero-replacing-"

    private var replacingNotes: URL { locations.support.appendingPathComponent("Replacing", isDirectory: true) }

    func replaceInPlace(_ old: URL, with added: URL, expected: SharedFontStamp? = nil,
                        leftInTrash: () -> Void = {}, checkpoint: (Trash.Step) throws -> Void = { _ in }) -> (String, URL?)? {
        let fm = FileManager.default
        let name = Self.replacementName(of: old, by: added)
        let new = name.compare(old.lastPathComponent, options: .caseInsensitive) == .orderedSame
            ? old : Self.uniqueURL(for: isInFontLibrary(old.path) ? Self.libraryName(name) : name, in: old.deletingLastPathComponent())
        let source = Self.realFile(added)
        guard let original = SharedFontStamp(old.path), expected == nil || original == expected,
              let incoming = SharedFontStamp(source.path) else { return nil }
        let token = UUID().uuidString
        let staged = old.deletingLastPathComponent().appendingPathComponent(Self.replacementPrefix + token, isDirectory: false)
        let note = replacingNotes.appendingPathComponent(token + ".json", isDirectory: false)
        var lock: Int32 = -1
        defer { if lock >= 0 { close(lock) } }
        var change = Replacing(staged: staged.path, old: old.path, new: new.path, original: original.digest,
                               source: source.path, incoming: incoming.digest)
        do {
            try change.save(note, holding: &lock)
            try checkpoint(.staging)
            try fm.copyItem(at: source, to: staged)
            Self.unlock(staged)
            guard UserDataStore.syncToDisk(staged), let copy = SharedFontStamp(staged.path), copy == incoming else { throw POSIXError(.EIO) }
            change.ready = incoming.digest
            try change.save(note, holding: &lock)
            try checkpoint(.ready)
            guard original.unchanged(at: old.path) else { throw POSIXError(.ESTALE) }
            let trashed = try trash(old)
            change.trashed = trashed?.path
            try change.save(note, holding: &lock)
            try checkpoint(.trashed)
            guard Self.isAbsent(old.path), copy.unchanged(at: staged.path), SharedFontStamp(staged.path) == incoming else { throw POSIXError(.ESTALE) }
            try Trash.exclusive(staged, new)
            try checkpoint(.published)
            guard SharedFontStamp(new.path) == incoming else { throw POSIXError(.EIO) }
            try? fm.removeItem(at: note)
            return (new.path, trashed)
        } catch is Trash.Interruption {
            return nil
        } catch {
            if change.ready == nil || SharedFontStamp(old.path) == original || (Self.exists(staged.path) && (new == old || Self.isAbsent(new.path)) && change.rollback()) {
                change.complete(note)
            } else if let saved = change.trashed, SharedFontStamp(saved) == original {
                leftInTrash()
            }
            return nil
        }
    }

    @concurrent public func replacementPaths() async -> Set<String> {
        var paths = Set<String>()
        for folder in [replacingNotes, locations.support.appendingPathComponent("Held Fonts", isDirectory: true)] {
            for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] where name.hasSuffix(".json") {
                let note = folder.appendingPathComponent(name, isDirectory: false)
                let fd = open(note.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
                guard fd >= 0 else { continue }
                defer { close(fd) }
                var info = stat()
                guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
                      let data = try? FileHandle(fileDescriptor: fd, closeOnDealloc: false).readToEnd() else { continue }
                if folder == replacingNotes, let change = try? JSONDecoder().decode(Replacing.self, from: data) {
                    paths.formUnion([change.old, change.source, change.trashed].compactMap { $0 })
                } else if let held = try? JSONDecoder().decode(Trash.HeldFile.self, from: data), name == held.token.uuidString + ".json" {
                    paths.insert(held.original)
                }
            }
        }
        return Set(paths.map { ($0 as NSString).deletingLastPathComponent })
    }

    @concurrent public func recoverReplacements() async -> Bool {
        let recovered = Trash.recover(in: locations.support)
        return finishReplacing() || recovered
    }

    @discardableResult
    func finishReplacing() -> Bool {
        let fm = FileManager.default
        var changed = false
        for name in (try? fm.contentsOfDirectory(atPath: replacingNotes.path)) ?? [] where name.hasSuffix(".json") {
            let note = replacingNotes.appendingPathComponent(name, isDirectory: false)
            let fd = open(note.path, O_RDONLY | O_NOFOLLOW | O_EXLOCK | O_NONBLOCK | O_CLOEXEC)
            guard fd >= 0 else { continue }
            defer { close(fd) }
            var held = stat(), named = stat()
            guard fstat(fd, &held) == 0, held.st_mode & S_IFMT == S_IFREG,
                  lstat(note.path, &named) == 0, held.st_dev == named.st_dev, held.st_ino == named.st_ino,
                  let data = try? Data(contentsOf: note), let change = try? JSONDecoder().decode(Replacing.self, from: data),
                  Self.diskIsThere(change.old), FolderAvailability.of((change.old as NSString).deletingLastPathComponent) == nil else { continue }
            if change.staged.isEmpty {
                if change.rollback() {
                    changed = true
                    change.complete(note)
                } else if Self.exists(change.old) || change.trashed.map({ Self.diskIsThere($0) && Self.isAbsent($0) }) == true {
                    change.complete(note)
                }
                continue
            }
            let prefix = change.original == nil ? Self.movingPrefix : Self.replacementPrefix
            guard (change.staged as NSString).lastPathComponent.hasPrefix(prefix),
                  (change.staged as NSString).deletingLastPathComponent == (change.old as NSString).deletingLastPathComponent else { continue }
            let target = change.new ?? change.old
            if Self.exists(change.old) || Self.exists(target) || (change.original != nil && change.ready == nil)
                || (change.original == nil && Self.isAbsent(change.staged)) {
                if change.complete(note) { changed = true }
                continue
            }
            guard Self.isAbsent(change.old) else { continue }
            if let stage = SharedFontStamp(change.staged), change.ready == nil || stage.digest == change.ready,
               stage.unchanged(at: change.staged),
               (try? Trash.exclusive(Self.url(change.staged), Self.url(target))) != nil {
                if SharedFontStamp(target) == stage {
                    changed = true
                    try? fm.removeItem(at: note)
                }
            } else if (target == change.old || Self.isAbsent(target)), change.rollback() {
                changed = true
                change.complete(note)
            }
        }
        return changed
    }

    func replaceOff(_ staged: [String: FileReplacement]) async
        -> (done: [FileReplacement], failed: [String], placed: [String: String], renameLater: [String: String], keptAside: Int) {
        let fm = FileManager.default
        var done: [FileReplacement] = []
        var failed: [String] = []
        var placed: [String: String] = [:]
        var renameLater: [String: String] = [:]
        var keptAside = 0
        func name(_ replacement: FileReplacement) -> String {
            Self.replacementName(of: Self.url(replacement.old), by: Self.url(replacement.added))
        }
        func sameName(_ replacement: FileReplacement) -> Bool {
            name(replacement).compare(Self.url(replacement.old).lastPathComponent, options: .caseInsensitive) == .orderedSame
        }
        var waiting: [String: String] = [:]
        var moves: [String: String] = [:]
        for (path, replacement) in staged.sorted(by: { $0.key < $1.key }) {
            let old = Self.url(replacement.old)
            guard sameName(replacement) else {
                moves[path] = Self.uniqueURL(for: name(replacement), in: old.deletingLastPathComponent()).path
                continue
            }
            do {
                // The old file waits in the Inactive folder, where it stays in the library, off, should Cicero stop.
                let aside = Self.uniqueURL(for: old.lastPathComponent, in: try locations.inactiveFolderForNewFiles())
                try move(old, to: aside)
                waiting[replacement.old] = aside.path
            } catch {
                try? fm.removeItem(atPath: path)
                failed.append(replacement.old)
            }
        }
        // macOS keeps a font off by its file's path and PostScript name, and lets go of a gone file's entry a moment later: a new file at that path would come on as it does.
        let remembered = await registrar.waitUntilForgotten(waiting.keys.sorted(), timeout: forgetWait, every: .milliseconds(100))
        for (path, replacement) in staged where waiting[replacement.old] != nil {
            let old = Self.url(replacement.old)
            if remembered.contains(replacement.old) {
                let name = old.deletingPathExtension().lastPathComponent + " 2" + (old.pathExtension.isEmpty ? "" : "." + old.pathExtension)
                moves[path] = Self.uniqueURL(for: name, in: old.deletingLastPathComponent()).path
            } else {
                moves[path] = old.path
            }
        }
        let moved = await moveIntoFontsFolderOff(moves)
        for (path, replacement) in staged.sorted(by: { $0.key < $1.key }) where moves[path] != nil {
            let aside = waiting[replacement.old]
            guard let new = moved.placed[path] else {
                try? fm.removeItem(atPath: path)
                if let aside { await putBack(aside, at: replacement.old, remembered: remembered.contains(replacement.old)) }
                failed.append(replacement.old)
                continue
            }
            let trashed = didTrash(Self.url(aside ?? replacement.old))
            guard trashed || aside != nil else {
                _ = await registrar.unregister([Self.url(new)], scope: .persistent)
                try? fm.removeItem(atPath: new)
                failed.append(replacement.old)
                continue
            }
            if !trashed { keptAside += 1 }
            done.append(replacement)
            if new != replacement.old { placed[replacement.old] = new }
            if aside != nil, new != replacement.old { renameLater[new] = replacement.old }
        }
        return (done, failed, placed, renameLater, keptAside)
    }

    func replaceIntoLibrary(_ staged: [String: FileReplacement]) -> (done: [FileReplacement], failed: [String], placed: [String: String]) {
        let fm = FileManager.default
        var done: [FileReplacement] = []
        var failed: [String] = []
        var placed: [String: String] = [:]
        for (path, replacement) in staged.sorted(by: { $0.key < $1.key }) {
            let old = Self.url(replacement.old)
            let folder = installFolder(for: replacement.added, family: nil)
            let new = Self.uniqueURL(for: Self.libraryName(Self.replacementName(of: old, by: Self.url(replacement.added))), in: folder)
            do {
                try fm.createDirectory(at: folder, withIntermediateDirectories: true)
                try fm.moveItem(at: Self.url(path), to: new)
            } catch {
                try? fm.removeItem(atPath: path)
                removeEmptyFolders(around: new.path)
                failed.append(replacement.old)
                continue
            }
            do {
                _ = try trash(old)
                done.append(replacement)
                placed[replacement.old] = new.path
            } catch {
                try? fm.removeItem(at: new)
                removeEmptyFolders(around: new.path)
                failed.append(replacement.old)
            }
        }
        return (done, failed, placed)
    }

    @concurrent
    public func waitUntilForgotten(_ paths: [String], timeout: Duration, every: Duration) async -> Set<String> {
        await registrar.waitUntilForgotten(paths, timeout: timeout, every: every)
    }

    private var renamesLaterList: URL { locations.support.appendingPathComponent("renaming-later.json", isDirectory: false) }

    public var renamesLater: [String: String] {
        (try? Data(contentsOf: renamesLaterList)).flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } ?? [:]
    }

    public func noteRenamesLater(_ pending: [String: String]) {
        writeRenamesLater(renamesLater.merging(pending) { _, new in new })
    }

    public func forgetRenamesLater(_ interims: some Sequence<String>) {
        var list = renamesLater
        for interim in interims { list[interim] = nil }
        writeRenamesLater(list)
    }

    private func writeRenamesLater(_ list: [String: String]) {
        guard !list.isEmpty else {
            try? FileManager.default.removeItem(at: renamesLaterList)
            return
        }
        try? FileManager.default.createDirectory(at: locations.support, withIntermediateDirectories: true)
        try? JSONEncoder().encode(list).write(to: renamesLaterList, options: .atomic)
    }

    @concurrent
    public func renameBack(_ pending: [String: String], records: ActivationRecords) async -> (renamed: [String: String], settled: Set<String>) {
        let fm = FileManager.default
        let never = Set(pending.filter { interim, original in
            fm.fileExists(atPath: original) || !fm.fileExists(atPath: interim) || !isInsideFontsFolder(interim)
                || Self.url(interim).deletingLastPathComponent() != Self.url(original).deletingLastPathComponent()
        }.keys)
        let ready = pending.filter { interim, _ in
            !never.contains(interim) && records.temporary[interim] == nil && !registrar.isActive(Self.url(interim))
        }
        guard !ready.isEmpty else { return ([:], never) }
        let remembered = await registrar.waitUntilForgotten(ready.values.sorted(), timeout: .zero, every: .zero)
        let matching = (lastActive?.entries ?? []).filter { ready[$0.path] != nil && $0.matches(SharedFontStamp.Attributes($0.path)) }
        var waiting: [String: (interim: String, original: String)] = [:]
        for (interim, original) in ready.sorted(by: { $0.key < $1.key }) where !remembered.contains(original) {
            // Renamed where it is, a file would lose being off, so it leaves for the Inactive folder and goes in again.
            guard let folder = try? locations.inactiveFolderForNewFiles() else { continue }
            let aside = Self.uniqueURL(for: Self.url(interim).lastPathComponent, in: folder)
            guard (try? move(Self.url(interim), to: aside)) != nil else { continue }
            waiting[aside.path] = (interim, original)
        }
        guard !waiting.isEmpty else { return ([:], never) }
        let moved = await moveIntoFontsFolderOff(waiting.mapValues(\.original), exactly: true)
        var renamed: [String: String] = [:]
        var back: [String: String] = [:]
        for (aside, file) in waiting {
            if let path = moved.placed[aside] { renamed[file.interim] = path } else { back[aside] = file.interim }
        }
        let returned = back.isEmpty ? [:] : await moveIntoFontsFolderOff(back, exactly: true).placed
        let places = renamed.merging(returned.values.map { ($0, $0) }) { first, _ in first }
        lastActive?.update { saved in
            for index in saved.indices where matching.contains(saved[index]) {
                guard let path = places[saved[index].path], let file = SharedFontStamp.Attributes(path) else { continue }
                saved[index] = .init(key: saved[index].key, path: path, attributes: file)
            }
        }
        return (renamed, never.union(renamed.keys))
    }

    private func putBack(_ aside: String, at old: String, remembered: Bool) async {
        // One macOS still remembers stays in the Inactive folder: put back, it would come on as macOS lets go of the entry.
        guard !remembered else { return }
        _ = await moveIntoFontsFolderOff([aside: old])
    }
}
