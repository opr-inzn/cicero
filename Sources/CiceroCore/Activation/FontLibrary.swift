import Foundation
import UniformTypeIdentifiers

extension ActivationEngine {
    public func isInFontLibrary(_ path: String) -> Bool {
        guard let fontLibrary else { return false }
        return path.hasPrefix(fontLibrary.path + "/") && !isInInactiveFolder(path)
    }

    public enum SyncLocation: Sendable { case local, synced, partial }

    public func syncLocation(_ faces: [LibraryFace], records: ActivationRecords, onlineOnly: [String] = []) -> SyncLocation? {
        guard syncing, fontLibrary != nil else { return nil }
        let office = Set(records.office.values.map(\.path))
        func own(_ path: String, _ state: FaceState, _ app: String?) -> Bool {
            if case .appOnly = state { return false }
            return app == nil && state.source != .macOS && state.source != .app && state.source != .adobeFonts
                && !office.contains(path) && !Self.isProtected(path) && records.appFolderOrigins[path] == nil
                && WatchedFolder.detectAppName(forPath: path) == nil
        }
        var shared = onlineOnly.contains(where: isInFontLibrary)
        var local = false
        for face in faces where !face.isMissingFile {
            var owned = own(face.face.path, face.state, face.app)
            var synced = owned && isInFontLibrary(face.face.path)
            for (index, path) in face.otherCopies.enumerated() where !synced {
                let copy = face.copies.isEmpty ? nil : face.copies[index]
                guard own(path, copy?.state ?? .inactive, copy?.app) else { continue }
                owned = true
                synced = isInFontLibrary(path)
            }
            if synced { shared = true }
            else if owned { local = true }
            if shared && local { return .partial }
        }
        return shared ? .synced : local ? .local : nil
    }

    func isInInactiveFolder(_ path: String) -> Bool {
        locations.isInInactiveFolder(path)
    }

    func installFolder(for path: String, family: String?) -> URL {
        installFolders(for: path, family: family).destination
    }

    func installFolders(for path: String, family: String?) -> (destination: URL, legacy: URL?) {
        guard usesLibraryForImports, let fontLibrary else { return (locations.userFonts, nil) }
        let family = family ?? FontFileReader.familyName(atPath: path) ?? ""
        let fallback = (Self.url(path).lastPathComponent as NSString).deletingPathExtension
        let original = Self.folderName(forFamily: family, fallback: fallback)
        let safe = Self.libraryName(original, folder: true)
        let name = safe == original ? original : Self.folderName(forFamily: safe)
        let legacy = name == original ? nil : fontLibrary.appendingPathComponent(original, isDirectory: true)
        return (fontLibrary.appendingPathComponent(name, isDirectory: true), legacy)
    }

    static func libraryName(_ original: String, folder: Bool = false) -> String {
        let ext = folder ? "" : (original as NSString).pathExtension
        let suffix = ext.isEmpty ? "" : "." + ext
        var stem = String(original.dropLast(suffix.count))
        stem = stem.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        if stem.isEmpty { stem = "Untitled" }
        if stem.hasPrefix("~$") { stem = "_" + stem.dropFirst() }
        while let range = stem.range(of: "_vti_", options: .caseInsensitive) {
            stem.replaceSubrange(stem.index(before: range.upperBound)..<range.upperBound, with: "-")
        }
        if folder && stem.caseInsensitiveCompare(SyncFolder.name) == .orderedSame { stem = "_" + stem }
        let base = stem.prefix { $0 != "." }.trimmingCharacters(in: .whitespaces).uppercased()
        let device = base.count == 4 && (base.hasPrefix("COM") || base.hasPrefix("LPT")) && "0123456789".contains(base.suffix(1))
        if device || ["CON", "PRN", "AUX", "NUL"].contains(base) || (stem + suffix).lowercased() == "desktop.ini" {
            stem = "_" + stem
        }
        if !folder, stem + suffix == original { return original }
        let limit = folder ? 200 : 240 - suffix.utf8.count
        while !stem.isEmpty && stem.utf8.count > limit { stem.removeLast() }
        while let last = stem.last, last == "." || last.isWhitespace { stem.removeLast() }
        return (stem.isEmpty ? "Untitled" : stem) + suffix
    }

    public static func folderName(forFamily family: String, fallback: String = "") -> String {
        // ":" too, which the Finder shows as "/".
        var name = String(family.map { $0 == "/" || $0 == ":" ? "-" : $0 }
            .filter { !$0.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) })
        name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        while name.hasPrefix(".") { name = name.dropFirst().trimmingCharacters(in: .whitespaces) }
        while name.utf8.count > 200 { name.removeLast() }
        name = name.trimmingCharacters(in: .whitespaces)
        let ext = (name as NSString).pathExtension
        // An extension like ".app" would make the folder a package, which the scan doesn't look inside.
        if !ext.isEmpty, UTType(filenameExtension: ext, conformingTo: .directory)?.conforms(to: .package) == true {
            name = (name as NSString).deletingPathExtension + " " + ext
        }
        guard name.isEmpty else { return name }
        return fallback.isEmpty ? "Untitled" : folderName(forFamily: fallback)
    }

    func removeEmptyFolders(around path: String) {
        guard let fontLibrary else { return }
        let root = fontLibrary.path
        var folder = (path as NSString).deletingLastPathComponent
        while folder.hasPrefix(root + "/"), Self.removeIfEmpty(folder) {
            folder = (folder as NSString).deletingLastPathComponent
        }
    }

    private static func emptyLibraryFolder(_ folder: String) -> Bool {
        guard isFolder(folder), let items = try? Reachability.listing({ try FileManager.default.contentsOfDirectory(atPath: folder) }) else { return false }
        if items.isEmpty { return true }
        var info = stat()
        return items == [".DS_Store"] && lstat(folder + "/.DS_Store", &info) == 0 && info.st_mode & S_IFMT == S_IFREG
    }

    static func removeIfEmpty(_ folder: String) -> Bool {
        guard emptyLibraryFolder(folder) else { return false }
        let metadata = folder + "/.DS_Store"
        var info = stat()
        if lstat(metadata, &info) == 0 {
            guard info.st_mode & S_IFMT == S_IFREG, unlink(metadata) == 0 else { return false }
        }
        return rmdir(folder) == 0
    }

    @discardableResult
    static func removeEmptyFolders(_ folder: String) -> Bool {
        guard isFolder(folder) else { return false }
        for name in (try? Reachability.listing({ try FileManager.default.contentsOfDirectory(atPath: folder) })) ?? [] {
            let path = (folder as NSString).appendingPathComponent(name)
            if isFolder(path) { removeEmptyFolders(path) }
        }
        return removeIfEmpty(folder)
    }

    public static func hasFontFiles(in folder: URL) -> Bool {
        return Reachability.listing {
            guard let enumerator = FileManager.default.enumerator(
                at: folder.resolvingSymlinksInPath(), includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsPackageDescendants]
            ) else { return false }
            while let next = enumerator.nextObject() {
                guard let url = next as? URL else { continue }
                if url.lastPathComponent.hasPrefix(".") {
                    if url.pathExtension == "icloud" && FontFormat.fileExtensions.contains(url.deletingPathExtension().pathExtension.lowercased()) { return true }
                    enumerator.skipDescendants()
                    continue
                }
                guard FontFormat.fileExtensions.contains(url.pathExtension.lowercased()) else { continue }
                if (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true { return true }
            }
            return false
        }
    }

    // MARK: Moving the library

    public static func filesToMove(in library: URL, locations: Locations) -> [String] {
        let root = library.path
        let names = (try? Reachability.listing({ try FileManager.default.subpathsOfDirectory(atPath: library.resolvingSymlinksInPath().path) })) ?? []
        var info = stat()
        return names.compactMap { name in
            let path = (root as NSString).appendingPathComponent(name)
            guard (name as NSString).lastPathComponent != ".DS_Store", !locations.isInInactiveFolder(path),
                  lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
            return path
        }
    }

    static func copyShortfall(bytes: Int64, online: Int64, available: Int64, clones: Bool) -> Int64 {
        max(0, (clones ? online : bytes) - available)
    }

    public static func canCopyToDefault(folders: [WatchedFolder], locations: Locations) -> Bool {
        let target = locations.defaultFontLibrary
        guard canStartLibrary(at: target, folders: folders, locations: locations),
              isAbsent(target.path) || emptyLibraryFolder(target.path) else { return false }
        var parent = target.deletingLastPathComponent()
        while isAbsent(parent.path), parent.path != "/" { parent.deleteLastPathComponent() }
        return isFolder(parent.path) && FileManager.default.isWritableFile(atPath: parent.path)
    }

    public static func missingCopySpace(_ files: [String], from source: URL, to destination: URL) -> Int64 {
        let source = source.resolvingSymlinksInPath()
        var parent = destination.resolvingSymlinksInPath()
        while !exists(parent.path), parent.path != "/" { parent.deleteLastPathComponent() }
        var here = stat(), there = stat()
        guard stat(source.path, &here) == 0, stat(parent.path, &there) == 0,
              let volume = try? parent.resourceValues(forKeys: [.volumeSupportsFileCloningKey, .volumeAvailableCapacityKey]),
              let free = volume.volumeAvailableCapacity else { return 0 }
        let clones = here.st_dev == there.st_dev && volume.volumeSupportsFileCloning == true
        var bytes: Int64 = 0, online: Int64 = 0
        for path in files {
            var info = stat()
            guard lstat(path, &info) == 0 else { continue }
            bytes += info.st_size
            if info.st_flags & UInt32(SF_DATALESS) != 0 { online += info.st_size }
        }
        let missing = copyShortfall(bytes: bytes, online: online, available: Int64(free), clones: clones)
        if here.st_dev != there.st_dev, let local = try? source.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity {
            return max(missing, online - Int64(local))
        }
        return missing
    }

    private struct CopyChange: Error { let name: String }

    @concurrent
    public func copyLibraryFonts(to destination: URL, libraryID: UUID? = nil, stagingID: UUID = UUID(), progress: Progress? = nil,
                                 staged: (@Sendable (UInt64) throws -> Void)? = nil,
                                 report: (@Sendable (Int, Int) -> Void)? = nil) async throws -> Int {
        let fm = FileManager.default
        guard let fontLibrary, Self.isFolder(fontLibrary.resolvingSymlinksInPath().path),
              !destination.resolvingSymlinksInPath().path.hasPrefix(fontLibrary.resolvingSymlinksInPath().path + "/") else { throw POSIXError(.EINVAL) }
        let parent = destination.deletingLastPathComponent()
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        guard fm.isWritableFile(atPath: parent.path),
              Self.isAbsent(destination.path) || Self.emptyLibraryFolder(destination.path) &&
                Self.disk(of: destination.path) == Self.disk(of: parent.path) && fm.isWritableFile(atPath: destination.path)
        else { throw POSIXError(.EACCES) }
        let staging = parent.appendingPathComponent(".library-" + stagingID.uuidString)
        try fm.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { Self.clearStaging(staging) }
        func check() throws {
            if progress?.isCancelled == true { throw CancellationError() }
            try Task.checkCancellation()
        }
        func names() throws -> [String] {
            let sync = SyncFolder(library: fontLibrary).url.path
            return try Reachability.listing { try fm.subpathsOfDirectory(atPath: fontLibrary.resolvingSymlinksInPath().path) }.filter { name in
                try check()
                let file = fontLibrary.appendingPathComponent(name)
                guard file.path != sync, !file.path.hasPrefix(sync + "/"), !isInInactiveFolder(file.path) else { return false }
                let font = FontFormat.fileExtensions.contains(file.pathExtension.lowercased())
                guard font || Self.isFolder(file.path) else { return false }
                if Reachability.isOnlineOnly(file.path) { throw CopyChange(name: name) }
                return try font && file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true
            }
        }
        var originals: [String: SharedFontStamp] = [:]
        for attempt in 0..<4 {
            do {
                let files = try names()
                let wanted = Set(files)
                for name in Set(originals.keys).subtracting(wanted) {
                    try fm.removeItem(at: staging.appendingPathComponent(name))
                    originals[name] = nil
                }
                for (index, name) in files.enumerated() {
                    try check()
                    let file = fontLibrary.appendingPathComponent(name)
                    guard let stamp = SharedFontStamp(file.path, previous: originals[name]) else { throw CopyChange(name: name) }
                    if stamp != originals[name] {
                        let copy = staging.appendingPathComponent(name)
                        try fm.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
                        if originals.removeValue(forKey: name) != nil { try fm.removeItem(at: copy) }
                        do { try fm.copyItem(at: file, to: copy) }
                        catch {
                            try? fm.removeItem(at: copy)
                            throw CopyChange(name: name)
                        }
                        guard SharedFontStamp(copy.path) == stamp else {
                            originals[name] = nil
                            try fm.removeItem(at: copy)
                            throw CopyChange(name: name)
                        }
                    }
                    originals[name] = stamp
                    if index % 50 == 49 || index + 1 == files.count { report?(index + 1, files.count) }
                }
                try check()
                if let name = try Set(names()).symmetricDifference(wanted).first { throw CopyChange(name: name) }
                for (name, stamp) in originals {
                    try check()
                    let path = fontLibrary.appendingPathComponent(name).path
                    guard let checked = SharedFontStamp(path, previous: stamp), checked == stamp,
                          checked.attributes.inode == stamp.attributes.inode,
                          checked.attributes.modified == stamp.attributes.modified else { throw CopyChange(name: name) }
                }
                break
            } catch let change as CopyChange {
                guard attempt < 3 else { throw change }
                try await Task.sleep(for: .milliseconds(300))
            }
        }
        var info = stat()
        guard lstat(staging.path, &info) == 0 else { throw POSIXError(.ESTALE) }
        let snapshot = JoinOffer.OriginalFiles(folder: "\(info.st_dev):\(info.st_ino)", root: fontLibrary.path,
                                               hashes: Dictionary(uniqueKeysWithValues: originals.map { (destination.appendingPathComponent($0.key).path, $0.value.digest) }))
        try fm.createDirectory(at: locations.support, withIntermediateDirectories: true)
        try staged?(info.st_ino)
        try check()
        let existed = Self.exists(destination.path)
        if existed && !Self.removeIfEmpty(destination.path) { throw POSIXError(.EEXIST) }
        guard Self.renameExclusively(staging.path, to: destination.path) else {
            if existed { try? fm.createDirectory(at: destination, withIntermediateDirectories: false) }
            throw POSIXError(.EIO)
        }
        try JSONEncoder().encode(snapshot).write(to: JoinOffer.OriginalFiles.file(locations.support, libraryID), options: .atomic)
        return originals.count
    }

    private static func clearStaging(_ folder: URL) {
        let fm = FileManager.default
        guard Self.isFolder(folder.path) else { return }
        if let files = fm.enumerator(at: folder, includingPropertiesForKeys: [.isSymbolicLinkKey]) {
            for case let file as URL in files where (try? file.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false { unlock(file) }
        }
        try? fm.removeItem(at: folder)
    }

    private func movedCopies(_ copies: [String: OfficeCopy], moved: (String) -> String) -> [String: OfficeCopy] {
        Dictionary(copies.map { path, copy in
            let target = moved(path)
            return (target, path == target ? copy : copy.relocatingSource(to: target, in: locations.userFonts))
        }, uniquingKeysWith: { first, _ in first })
    }

    @concurrent
    public func moveFontLibrary(to destination: URL, records: ActivationRecords, copy: Bool = false, shared: Bool = false, libraryID: UUID? = nil,
                                progress: Progress? = nil, report: (@Sendable (Int, Int) -> Void)? = nil) async -> ActivationResult {
        let fm = FileManager.default
        var records = records
        let place = (destination.path as NSString).abbreviatingWithTildeInPath
        // A new move would write over the journal of one not yet put back, and lose the files still to go back.
        if hasLibraryMove, await !finishedEarlierMove(records: records) {
            return ActivationResult(records: records, succeeded: 0, failed: [fontLibrary?.path ?? destination.path],
                                    message: String(localized: "Couldn’t move Cicero’s Library to \(place): an earlier move isn’t finished. Check that its disk is connected."))
        }
        if let fontLibrary, !Self.diskIsThere(fontLibrary.path) {
            return ActivationResult(records: records, succeeded: 0, failed: [fontLibrary.path],
                                    message: String(localized: "Couldn’t move Cicero’s Library: its disk isn’t connected"))
        }
        guard let fontLibrary, fm.fileExists(atPath: fontLibrary.path) else {
            if shared { return ActivationResult(records: records, succeeded: 0, failed: [destination.path], message: String(localized: "Cicero’s Library is missing. Find it and try again.")) }
            if self.fontLibrary != nil { return ActivationResult(records: records, succeeded: 0, failed: [], message: "") }
            guard Self.canStartLibrary(at: destination, folders: [], locations: locations),
                  (try? fm.createDirectory(at: destination, withIntermediateDirectories: true)) != nil else {
                return ActivationResult(records: records, succeeded: 0, failed: [destination.path],
                                        message: String(localized: "Couldn’t move Cicero’s Library to \(place)"))
            }
            return ActivationResult(records: records, succeeded: 0, failed: [], message: "")
        }
        let copy = copy || (!shared && SyncPlace.isShared(fontLibrary, ownFile: ownSyncFile))
        let old = fontLibrary.path, new = destination.path
        let failure = ActivationResult(records: records, succeeded: 0, failed: [old], message: String(localized: "Couldn’t move Cicero’s Library to \(place)"))
        let held = locations.inactiveFolders.map(\.path).filter { $0.hasPrefix(old + "/") }
        guard held.allSatisfy({ ($0 as NSString).deletingLastPathComponent == old }) else { return failure }
        if !copy, let folder = Self.unreadFolder(in: old, movingTo: destination, except: held) {
            return ActivationResult(records: records, succeeded: 0, failed: [old],
                                    message: String(localized: "Couldn’t move Cicero’s Library: “\(folder)” can’t be read. Check its permissions and try again."))
        }
        func isLibrary(_ path: String) -> Bool { path.hasPrefix(old + "/") && !isInInactiveFolder(path) }
        func moved(_ path: String) -> String { isLibrary(path) ? new + path.dropFirst(old.count) : path }
        let persistent = records.inPlace.subtracting(records.office.keys).filter(isLibrary).sorted()
        let session = records.temporary.keys.filter(isLibrary).sorted()
        let newWasThere = Self.exists(new)
        if newWasThere && !Self.emptyLibraryFolder(new) { return failure }
        let original = records
        let stagingID = UUID()
        var move = LibraryMove(old: old, new: new, kept: held.map { ($0 as NSString).lastPathComponent }.sorted(),
                               newWasThere: newWasThere, persistent: persistent, session: session, copy: copy, staging: copy ? stagingID : nil)
        if !copy {
            move.drive = LibraryMove.Place(driveOf: new)
            move.files = held.isEmpty ? LibraryMove.Item("", at: old).map { [$0] } : []
        }
        guard copy || move.files != nil, (try? noteLibraryMove(move)) != nil else { return failure }
        func failed() async -> ActivationResult {
            _ = await finishLibraryMove(libraryPath: old, records: original)
            return failure
        }
        if copy {
            let move = move
            do {
                _ = try await copyLibraryFonts(to: destination, libraryID: libraryID, stagingID: stagingID, progress: progress, staged: { inode in
                    var staged = move
                    staged.copyInode = inode
                    try noteLibraryMove(staged)
                }, report: report)
            }
            catch let change as CopyChange {
                forgetLibraryMove()
                return ActivationResult(records: records, succeeded: 0, failed: [old], message: String(localized: "Couldn’t copy “\(change.name)”. Check that it’s downloaded and try again."))
            } catch {
                forgetLibraryMove()
                return ActivationResult(records: records, succeeded: 0, failed: [old], message: String(localized: "Couldn’t copy Cicero’s Library. Nothing was changed."))
            }
        } else if newWasThere && !Self.removeIfEmpty(new) { return await failed() }
        if !persistent.isEmpty {
            let stuck = await registrar.unregister(persistent.map(Self.url), scope: .persistent)
            if copy, stuck.contains(where: { registrar.isActive(Self.url($0)) }) { return await failed() }
        }
        if !session.isEmpty {
            let stuck = await registrar.unregister(session.map(Self.url), scope: .session)
            if copy, stuck.contains(where: { registrar.isActive(Self.url($0)) }) { return await failed() }
        }
        var whole = copy
        if !copy && held.isEmpty {
            do {
                try Self.moveItem(Self.url(old), to: Self.url(new))
                whole = true
            } catch let error as POSIXError where error.code == .EXDEV {
            } catch {
                return await failed()
            }
        }
        if !whole {
            let whole = Self.moveItems(in: old, to: new, except: Set(move.kept)) { files in
                move.folder = LibraryMove.Place(new)
                move.files = files
                guard move.folder != nil else { throw CocoaError(.fileReadUnknown) }
                try noteLibraryMove(move)
            }
            guard whole else { return await failed() }
            if held.isEmpty { Self.removeEmptyFolders(old) }
        }
        records.installedCopies = Dictionary(records.installedCopies.map { (moved($0.key), moved($0.value)) }, uniquingKeysWith: { first, _ in first })
        records.inPlace = Set(records.inPlace.map(moved))
        records.office = movedCopies(records.office, moved: moved)
        records.temporary = Dictionary(records.temporary.map { (moved($0.key), $0.value) }, uniquingKeysWith: { first, _ in first })
        var failedRegistration: [String] = []
        if !persistent.isEmpty {
            let stuck = await registerAndConfirm(persistent.map(moved), scope: .persistent)
            for path in stuck {
                records.inPlace.remove(path)
                failedRegistration.append(path)
            }
        }
        if !session.isEmpty {
            let stuck = await registerAndConfirm(session.map(moved), scope: .session)
            for path in stuck {
                records.temporary[path] = nil
                failedRegistration.append(path)
            }
        }
        let firstPlaces = [locations.defaultFontLibrary, locations.formerDefaultFontLibrary].map(\.standardizedFileURL.path)
        if !copy && firstPlaces.contains(fontLibrary.standardizedFileURL.path) {
            _ = Self.removeIfEmpty(fontLibrary.deletingLastPathComponent().path)
        }
        if copy {
            if !failedRegistration.isEmpty || progress?.isCancelled == true { return await failed() }
            return ActivationResult(records: records, succeeded: 1, failed: [], message: String(localized: "Copied Cicero’s Library to \(place)"))
        }
        let message = failedRegistration.isEmpty
            ? String(localized: "Cicero’s Library moved to \(place)")
            : (failedRegistration.count == 1
                ? String(localized: "Cicero’s Library moved to \(place), but 1 font couldn’t be reactivated")
                : String(localized: "Cicero’s Library moved to \(place), but \(failedRegistration.count.plain) fonts couldn’t be reactivated"))
        return ActivationResult(records: records, succeeded: 1, failed: failedRegistration, message: message)
    }

    private func finishedEarlierMove(records: ActivationRecords) async -> Bool {
        guard let fontLibrary else { return false }
        return await finishLibraryMove(libraryPath: fontLibrary.path, records: records)
    }

    private static func unreadFolder(in library: String, movingTo destination: URL, except held: [String]) -> String? {
        var place = destination
        while !exists(place.path), place.path != "/" { place.deleteLastPathComponent() }
        guard disk(of: place.path) != disk(of: library) else { return nil }
        var folder: String?
        _ = fileMoves(url(library), to: destination) { unread in
            if folder == nil, !held.contains(where: { unread.path == $0 || unread.path.hasPrefix($0 + "/") }) { folder = unread.lastPathComponent }
        }
        return folder
    }

    static func moveItems(in old: String, to new: String, except kept: Set<String>, note: ([LibraryMove.Item]) throws -> Void = { _ in }) -> Bool {
        let fm = FileManager.default
        guard let names = try? Reachability.listing({ try fm.contentsOfDirectory(atPath: old) }),
              (try? fm.createDirectory(atPath: new, withIntermediateDirectories: true)) != nil
        else { return false }
        let items = names.sorted().filter { !kept.contains($0) && $0 != ".DS_Store" }.map {
            (from: url((old as NSString).appendingPathComponent($0)), to: url((new as NSString).appendingPathComponent($0)))
        }
        let otherDisk = disk(of: new) != disk(of: old)
        var flags = stat()
        let sync = SyncFolder(library: url(old))
        let hidden = otherDisk && lstat(sync.url.path, &flags) == 0 && flags.st_mode & S_IFMT == S_IFDIR && flags.st_flags & UInt32(UF_HIDDEN) != 0
        var readsAll = true
        var empty = names.allSatisfy { $0 == ".DS_Store" } ? [url(old)] : []
        // Onto another disk file by file, so a folder is never left half gone.
        let moves = otherDisk ? items.flatMap { fileMoves($0.from, to: $0.to, unread: { _ in readsAll = false }, empty: { empty.append($0) }) } : items
        guard readsAll else {
            removeEmptyFolders(new)
            return false
        }
        // A local drive writes everything it holds at one request, a server only the file asked for.
        let isLocal = otherDisk && Reachability.isOnLocalDisk(new)
        var emptied: [URL] = []
        do {
            // A server can list a full folder as empty without an error, but it never removes one.
            func proveEmpty() throws {
                guard !Reachability.isOnLocalDisk(old) else { return }
                for folder in empty {
                    guard removeIfEmpty(folder.path) else { throw CocoaError(.fileReadUnknown) }
                    emptied.append(folder)
                }
            }
            func item(_ from: URL) throws -> LibraryMove.Item {
                guard let item = LibraryMove.Item(String(from.path.dropFirst(old.count + 1)), at: from.path) else { throw CocoaError(.fileReadUnknown) }
                return item
            }
            if otherDisk {
                try note([])
                var copies: [(copy: URL, from: URL, to: URL)] = [], files: [LibraryMove.Item] = []
                for (from, to) in moves {
                    try fm.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
                    var file = try item(from)
                    let copy = try hiddenCopy(of: from, for: to)
                    copies.append((copy, from, to))
                    guard let stamp = SharedFontStamp(isLocal ? copy.path : from.path) else { throw CocoaError(.fileReadUnknown) }
                    file.digest = stamp.digest
                    files.append(file)
                    guard writeThrough(copy.path, toDrive: !isLocal) else { throw CocoaError(.fileWriteUnknown) }
                }
                try proveEmpty()
                // Before any copy gets its font's name, so a power cut never leaves half a font under it.
                guard !isLocal || writeThrough(new) else { throw CocoaError(.fileWriteUnknown) }
                try note(files)
                for (copy, from, to) in copies {
                    try nameCopy(copy, to)
                    if let added = dateAdded(of: from) { setDateAdded(added, of: to) }
                }
                var folders = Set<String>()
                for (_, _, to) in copies {
                    var folder = to.deletingLastPathComponent()
                    while folder.path.count >= new.count, folders.insert(folder.path).inserted { folder.deleteLastPathComponent() }
                }
                let error = flushError((new as NSString).deletingLastPathComponent, toDrive: !isLocal)
                // Some drives can't flush a folder, and the user's own can be closed to Cicero: only a write that failed is a reason to stop.
                guard error == 0 || cantFlush.contains(error) || [EACCES, EPERM, EROFS].contains(error) else { throw CocoaError(.fileWriteUnknown) }
                guard folders.allSatisfy({ writeThrough($0, toDrive: !isLocal) }), writeThrough(new) else { throw CocoaError(.fileWriteUnknown) }
                // Only once every copy is on the drive, so a drive that drops before leaves all originals.
                for (file, (_, from, to)) in zip(files, copies) {
                    guard file.isFile(at: from.path), removeDuplicate(from.path, keeping: to.path) else { throw CocoaError(.fileWriteUnknown) }
                }
            } else {
                try proveEmpty()
                try note(moves.map { try item($0.from) })
                for (from, to) in moves { try moveItem(from, to: to) }
            }
        } catch {
            for folder in emptied { try? fm.createDirectory(at: folder, withIntermediateDirectories: true) }
            _ = removeIfEmpty(new)
            return false
        }
        if hidden && !kept.contains(SyncFolder.name) { SyncFolder(library: url(new)).hide() }
        if otherDisk { for item in items { removeEmptyFolders(item.from.path) } }
        return true
    }

    // MARK: A move that stopped

    var libraryMoveJournal: URL { locations.support.appendingPathComponent("moving-library.json", isDirectory: false) }

    public var hasLibraryMove: Bool { FileManager.default.fileExists(atPath: libraryMoveJournal.path) }

    func noteLibraryMove(_ move: LibraryMove) throws {
        try FileManager.default.createDirectory(at: locations.support, withIntermediateDirectories: true)
        try JSONEncoder().encode(move).write(to: libraryMoveJournal, options: .atomic)
        // On the disk itself before anything goes off, so a power cut can't leave the move without it.
        guard UserDataStore.syncToDisk(libraryMoveJournal) else { throw POSIXError(.EIO) }
    }

    public func forgetLibraryMove() {
        try? FileManager.default.removeItem(at: libraryMoveJournal)
    }

    @concurrent
    @discardableResult
    public func finishLibraryMove(libraryPath: String, records: ActivationRecords) async -> Bool {
        guard let data = try? Data(contentsOf: libraryMoveJournal), let move = try? JSONDecoder().decode(LibraryMove.self, from: data) else {
            forgetLibraryMove()
            return true
        }
        func standard(_ path: String) -> String { URL(fileURLWithPath: path).standardizedFileURL.path }
        if let id = move.staging {
            let folder = Self.url(move.new).deletingLastPathComponent().appendingPathComponent(".library-" + id.uuidString)
            Self.clearStaging(folder)
        }
        let saved = standard(libraryPath)
        let done: Bool
        var cleaned = true
        if saved == standard(move.new) {
            done = Self.diskIsThere(move.new)
            if done { Self.removeHalfCopies(in: move.new, except: []) }
        } else if saved == standard(move.old) {
            (done, cleaned) = await undo(move, records: records)
        } else {
            done = true
        }
        if done && cleaned {
            forgetLibraryMove()
        } else if done, move.undone != true {
            var undone = move
            undone.undone = true
            try? noteLibraryMove(undone)
        }
        return done
    }

    private func undo(_ move: LibraryMove, records: ActivationRecords) async -> (done: Bool, cleaned: Bool) {
        let fm = FileManager.default
        let old = move.old, new = move.new
        guard Self.diskIsThere(old) else { return (false, false) }
        func moved(_ path: String) -> String { new + path.dropFirst(old.count) }
        func isOn(_ path: String) -> Bool { Self.exists(path) && registrar.isActive(Self.url(path)) }
        let connected = Self.diskIsThere(new)
        var folder = stat()
        let error = lstat(new, &folder) == 0 ? 0 : errno
        // A server can stay mounted and answer with errors, and fonts may be only there.
        var complete = connected && Self.diskIsThere(new) && (error == 0 || error == ENOENT)
        var ownsDestination = complete, cleaned = true
        if complete, move.copy == true {
            var info = stat()
            // A folder created by somebody else before the exclusive rename is never ours to undo.
            ownsDestination = lstat(new, &info) == 0 && info.st_ino == move.copyInode && info.st_mode & S_IFMT == S_IFDIR
        }
        if ownsDestination {
            let persistent = move.persistent.map(moved).filter(isOn), session = move.session.map(moved).filter(isOn)
            if !persistent.isEmpty { _ = await registrar.unregister(persistent.map(Self.url), scope: .persistent) }
            if !session.isEmpty { _ = await registrar.unregister(session.map(Self.url), scope: .session) }
        }
        if ownsDestination, move.copy == true, Self.isFolder(new) {
            for (file, source) in Self.fileMoves(Self.url(new), to: Self.url(old)) {
                guard FontFormat.fileExtensions.contains(file.pathExtension.lowercased()),
                      ActivationEngine.isIdenticalCopy(file.path, of: source.path) else { continue }
                Self.unlock(file)
                try? fm.removeItem(at: file)
            }
            Self.removeEmptyFolders(new)
            if move.newWasThere { try? fm.createDirectory(atPath: new, withIntermediateDirectories: false) }
        }
        if move.copy != true, let files = move.files {
            (complete, cleaned) = Self.putBack(files, of: move)
        } else if complete && move.copy != true {
            Self.removeHalfCopies(in: old, except: Set(move.kept))
            Self.removeHalfCopies(in: new, except: [])
            if error == 0, folder.st_mode & S_IFMT == S_IFDIR {
                let whole = (!Self.exists(old) || Self.removeIfEmpty(old))
                    && (try? fm.createDirectory(atPath: (old as NSString).deletingLastPathComponent, withIntermediateDirectories: true)) != nil
                    && Self.renameExclusively(new, to: old)
                if !whole {
                    complete = Self.merge(new, into: old)
                    // A server that refuses access can list a full folder as empty, but it lets nothing be made in one.
                    if !Self.isAbsent(new), !Self.answers(new) || !Self.emptyLibraryFolder(new) { complete = false }
                }
            }
            if move.newWasThere { try? fm.createDirectory(atPath: new, withIntermediateDirectories: true) }
        }
        func lost(_ path: String) -> Bool { Self.exists(path) && !registrar.isActive(Self.url(path)) }
        let persistent = move.persistent.filter { records.inPlace.contains($0) && lost($0) }
        let session = move.session.filter { records.temporary[$0] != nil && lost($0) }
        if !persistent.isEmpty { _ = await registerAndConfirm(persistent, scope: .persistent) }
        if !session.isEmpty { _ = await registerAndConfirm(session, scope: .session) }
        return (complete, complete && cleaned)
    }

    private static func merge(_ new: String, into old: String) -> Bool {
        let fm = FileManager.default
        var complete = true
        for (from, to) in fileMoves(url(new), to: url(old), unread: { _ in complete = false }) {
            if exists(to.path) {
                if isIdenticalCopy(from.path, of: to.path), (try? fm.removeItem(at: from)) != nil { continue }
            }
            let target = exists(to.path) ? uniqueURL(for: to.lastPathComponent, in: to.deletingLastPathComponent()) : to
            do {
                try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try moveItem(from, to: target)
            } catch {
                complete = false
            }
        }
        removeEmptyFolders(new)
        return complete
    }

    // Another disk can be mounted at the same path: only files the note knows come back, and only from the folder this move made is anything removed.
    private static func putBack(_ files: [LibraryMove.Item], of move: LibraryMove) -> (done: Bool, cleaned: Bool) {
        let old = move.old, new = move.new
        let connected = diskIsThere(new)
        let isOurs = connected && move.folder != nil && LibraryMove.Place(new)?.isFolder(move.folder) == true
        let drive = connected ? LibraryMove.Place(driveOf: new) : nil
        let isDrive = move.drive != nil && drive?.isFolder(move.drive) == true
        // The top folder of every share has the same inode, so only its date tells two servers apart.
        let isSurelyDrive = isDrive && drive == move.drive
        var done = true
        var missing: [String] = []
        removeHalfCopies(in: old, except: Set(move.kept))
        for file in files {
            let here = file.path.isEmpty ? old : (old as NSString).appendingPathComponent(file.path)
            let there = file.path.isEmpty ? new : (new as NSString).appendingPathComponent(file.path)
            let found = move.undone == true || file.isFile(at: here) ? .same : file.found(at: here)
            if found == .same || found == .other && file.digest != nil && isBeside(file, here) {
                if isOurs, file.digest != nil { _ = removeDuplicate(there, keeping: here) }
                continue
            }
            guard found != .unknown else {
                done = false
                continue
            }
            switch connected ? file.found(at: there) : .unknown {
            case .same:
                if file.digest == nil, !isDrive || !renameBack(there, to: here) { done = false }
                if file.digest != nil, !copyBack(file, from: there, to: here, removing: isOurs) { done = false }
            case .other: if file.digest == nil || !isSurelyDrive { done = false }
            case .absent: missing.append(there)
            case .unknown: done = false
            }
        }
        // Somebody else deleted them, once the right drive surely has them no more. A server that refuses access can say that of a file it has.
        if !missing.isEmpty, !isSurelyDrive || !areGone(missing) { done = false }
        if isOurs {
            removeHalfCopies(in: new, except: [])
            removeEmptyFolders(new)
        }
        if done, isDrive, move.newWasThere, isAbsent(new) { try? FileManager.default.createDirectory(atPath: new, withIntermediateDirectories: false) }
        let isReached = connected && (isAbsent(new) || exists(new) && (!isOurs || answers(new)))
        return (done, move.folder == nil || isReached)
    }

    private static func isBeside(_ file: LibraryMove.Item, _ path: String) -> Bool {
        let folder = (path as NSString).deletingLastPathComponent
        let names = (try? Reachability.listing({ try FileManager.default.contentsOfDirectory(atPath: folder) })) ?? []
        return names.contains {
            var info = stat()
            let other = (folder as NSString).appendingPathComponent($0)
            return lstat(other, &info) == 0 && info.st_size == file.size && file.found(at: other) == .same
        }
    }

    private static func renameBack(_ there: String, to here: String) -> Bool {
        let fm = FileManager.default
        guard (try? fm.createDirectory(atPath: (here as NSString).deletingLastPathComponent, withIntermediateDirectories: true)) != nil else { return false }
        if isAbsent(here) || removeIfEmpty(here) { return renameExclusively(there, to: here) }
        if isFolder(there) && isFolder(here) { return merge(there, into: here) }
        return renameExclusively(there, to: uniqueURL(for: (here as NSString).lastPathComponent, in: url(here).deletingLastPathComponent()).path)
    }

    private static func copyBack(_ file: LibraryMove.Item, from there: String, to here: String, removing: Bool) -> Bool {
        let fm = FileManager.default
        let folder = url(here).deletingLastPathComponent()
        do {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            let target = isAbsent(here) ? url(here) : uniqueURL(for: (here as NSString).lastPathComponent, in: folder)
            let copy = try hiddenCopy(of: url(there), for: target)
            do {
                guard file.found(at: copy.path) == .same, writeThrough(copy.path) else { throw CocoaError(.fileWriteUnknown) }
                try nameCopy(copy, target)
            } catch {
                try? fm.removeItem(at: copy)
                throw error
            }
            if let added = dateAdded(of: url(there)) { setDateAdded(added, of: target) }
            guard writeThrough(folder.path) else { return false }
            if removing { _ = removeDuplicate(there, keeping: target.path) }
            return true
        } catch {
            return false
        }
    }

    private static func answers(_ folder: String) -> Bool {
        let probe = (folder as NSString).appendingPathComponent(".cicero-check-\(UUID().uuidString)")
        return mkdir(probe, 0o700) == 0 && rmdir(probe) == 0
    }

    private static func areGone(_ paths: [String]) -> Bool {
        let folders = Set(paths.map { path in
            var folder = (path as NSString).deletingLastPathComponent
            while isAbsent(folder), folder != "/" { folder = (folder as NSString).deletingLastPathComponent }
            return folder
        })
        return folders.allSatisfy(answers) && paths.allSatisfy(isAbsent) && folders.allSatisfy(answers)
    }

    static func removeHalfCopies(in folder: String, except kept: Set<String>) {
        let fm = FileManager.default
        for name in ((try? Reachability.listing({ try fm.contentsOfDirectory(atPath: folder) })) ?? []) where !kept.contains(name) {
            let path = (folder as NSString).appendingPathComponent(name)
            if name.hasPrefix(movingPrefix) {
                unlock(url(path))
                try? fm.removeItem(atPath: path)
            } else if isFolder(path) {
                removeHalfCopies(in: path, except: [])
            }
        }
    }

    static func diskIsThere(_ path: String) -> Bool {
        let parts = (URL(fileURLWithPath: path).standardizedFileURL.path as NSString).pathComponents
        guard parts.count > 2, parts[1] == "Volumes" else { return true }
        let volume = "/Volumes/" + parts[2]
        guard let disk = disk(of: volume) else { return false }
        // A folder can be left in /Volumes where a disk was mounted: it's on the same disk as /Volumes then.
        return disk != Self.disk(of: "/Volumes")
    }

    public static func canStartLibrary(at folder: URL, folders: [WatchedFolder], locations: Locations) -> Bool {
        let path = folder.standardizedFileURL.path
        let root = folder.resolvingSymlinksInPath().path
        guard diskIsThere(path), !folders.contains(where: {
            let other = $0.url.resolvingSymlinksInPath().path
            return other == root || root.hasPrefix(other + "/") || other.hasPrefix(root + "/")
        }) else { return false }
        if isAbsent(path) {
            if path == locations.defaultFontLibrary.standardizedFileURL.path && root == path { return true }
            return refusal(forFontLibraryAt: folder.deletingLastPathComponent(), current: nil, folders: folders, locations: locations) == nil
        }
        guard refusal(forFontLibraryAt: folder, current: nil, folders: folders, locations: locations) == nil,
              let items = try? FileManager.default.contentsOfDirectory(atPath: path) else { return false }
        return items.allSatisfy { $0 == ".DS_Store" }
    }

    public static func refusal(forFontLibraryAt folder: URL, current: URL?, folders: [WatchedFolder], locations: Locations) -> String? {
        let fm = FileManager.default
        let path = folder.standardizedFileURL.path
        let resolved = folder.resolvingSymlinksInPath().path
        func isIn(_ other: String) -> Bool {
            [path, resolved].contains { $0 == other || $0.hasPrefix(other + "/") }
        }
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue else { return String(localized: "Choose a folder.") }
        if ([locations.userFonts, locations.allUsersFonts] + locations.systemFonts).contains(where: { isIn($0.path) }) {
            return String(localized: "macOS automatically activates every font in a Fonts folder, so Cicero wouldn’t be able to deactivate fonts in your library.")
        }
        if [locations.support, locations.caches, locations.inactiveFolder].contains(where: { isIn($0.path) }) {
            return String(localized: "Cicero uses that folder for its own files.")
        }
        let inactive = [locations.inactiveFolder.standardizedFileURL.path, locations.inactiveFolder.resolvingSymlinksInPath().path]
        if inactive.contains(where: { $0.hasPrefix(path + "/") || $0.hasPrefix(resolved + "/") }),
           (try? Reachability.listing({ try fm.contentsOfDirectory(atPath: path) }))?.allSatisfy({ $0 == ".DS_Store" }) == true {
            return String(localized: "Cicero keeps its Inactive folder in “\(folder.lastPathComponent)”. Choose another folder, or create a new folder inside it.")
        }
        if isProtected(path + "/") {
            return String(localized: "That folder is reserved for macOS or another app.")
        }
        if let current {
            let places = [current.standardizedFileURL, current.resolvingSymlinksInPath()]
            if places.contains(where: { [path, resolved].contains($0.path) || [path, resolved].contains($0.deletingLastPathComponent().path) }) {
                return String(localized: "Cicero’s Library is already in that folder.")
            }
            if places.contains(where: { isIn($0.path) }) { return String(localized: "That folder is in Cicero’s Library.") }
        }
        if let watched = folders.first(where: { $0.id != WatchedFolder.fontLibraryID && isIn($0.path) }) {
            return String(localized: "That folder is in “\(watched.localizedDisplayName)”, which is already in your locations. Choose a folder outside your locations.")
        }
        guard (try? Reachability.listing({ try fm.contentsOfDirectory(atPath: path) })) != nil else { return String(localized: "Cicero can’t read that folder.") }
        guard fm.isWritableFile(atPath: path) else { return String(localized: "Cicero can’t make changes in that folder.") }
        return nil
    }

    public enum CloudService: Equatable, Sendable {
        case iCloudDrive
        case dropbox
        case googleDrive
        case other
    }

    public static func cloudService(syncing folder: URL) -> CloudService? {
        let resolved = folder.resolvingSymlinksInPath()
        let paths = [folder.standardizedFileURL.path, resolved.path].map { $0 + "/" }
        if let service = paths.lazy.compactMap(cloudService(ofPath:)).first { return service }
        return (try? resolved.resourceValues(forKeys: [.isUbiquitousItemKey]))?.isUbiquitousItem == true ? .iCloudDrive : nil
    }

    public static func cloudService(ofPath path: String) -> CloudService? {
        if path.contains("/Library/Mobile Documents/") { return .iCloudDrive }
        guard let range = path.range(of: "/Library/CloudStorage/") else { return nil }
        let provider = path[range.upperBound...]
        if provider.hasPrefix("Dropbox") { return .dropbox }
        if provider.hasPrefix("GoogleDrive-") { return .googleDrive }
        return .other
    }

    public static func sharedLibrary(in folder: URL) -> URL? {
        func shared(_ url: URL) -> Bool { SyncPlace.hasMarker(url) }
        if shared(folder) { return folder }
        let children = (try? Reachability.listing { try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey], options: .skipsHiddenFiles) }) ?? []
        let matches = children.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true && shared($0) }.map { folder.appendingPathComponent($0.lastPathComponent, isDirectory: true) }
        return matches.count == 1 ? matches.first : nil
    }

    @concurrent
    public func reconnect(to destination: URL, records: ActivationRecords) async -> (records: ActivationRecords, failed: Bool) {
        guard let old = fontLibrary?.path else { return (records, true) }
        var records = records
        func moved(_ path: String) -> String { isInFontLibrary(path) ? destination.path + path.dropFirst(old.count) : path }
        let persistent = records.inPlace.subtracting(records.office.keys).filter(isInFontLibrary)
        let session = records.temporary.keys.filter(isInFontLibrary)
        func present(_ path: String) -> Bool { Self.exists(moved(path)) && !Reachability.isOnlineOnly(moved(path)) }
        let installed = persistent.filter(present), temporary = session.filter(present)
        if !persistent.isEmpty { _ = await registrar.unregister(persistent.map(Self.url), scope: .persistent) }
        if !session.isEmpty { _ = await registrar.unregister(session.map(Self.url), scope: .session) }
        let failed = installed.isEmpty ? [] : await registerAndConfirm(installed.map(moved), scope: .persistent)
        let failedTemporary = temporary.isEmpty ? [] : await registerAndConfirm(temporary.map(moved), scope: .session)
        records.inPlace = Set(records.inPlace.map(moved))
        records.office = movedCopies(records.office, moved: moved)
        records.temporary = Dictionary(records.temporary.map { (moved($0.key), $0.value) }, uniquingKeysWith: { first, _ in first })
        records.installedCopies = Dictionary(records.installedCopies.map { (moved($0.key), moved($0.value)) }, uniquingKeysWith: { first, _ in first })
        records.inPlace.subtract(failed)
        for path in failedTemporary { records.temporary[path] = nil }
        return (records, !failed.isEmpty || !failedTemporary.isEmpty)
    }

    public static func fontLibraryFolder(in folder: URL) -> URL {
        fontLibraryFolder(in: folder, diskAt: disk(of:))
    }

    static func fontLibraryFolder(in folder: URL, diskAt: (String) -> dev_t?) -> URL {
        let fm = FileManager.default
        if let disk = diskAt(folder.path), disk == diskAt(folder.deletingLastPathComponent().path),
           emptyLibraryFolder(folder.path) { return folder }
        var name = "Cicero Library", number = 1
        while (try? fm.attributesOfItem(atPath: folder.appendingPathComponent(name).path)) != nil {
            number += 1
            name = "Cicero Library \(number)"
        }
        return folder.appendingPathComponent(name, isDirectory: true)
    }
}

struct LibraryMove: Codable, Equatable, Sendable {
    var old: String
    var new: String
    var kept: [String]
    var newWasThere: Bool
    var persistent: [String]
    var session: [String]
    var copy: Bool?
    var staging: UUID?
    var copyInode: UInt64?
    var folder: Place?
    var drive: Place?
    var files: [Item]?
    var undone: Bool?

    struct Place: Codable, Equatable, Sendable {
        var volume: String?
        var inode: UInt64
        var created: Int64

        init?(_ path: String) {
            var info = stat()
            guard lstat(path, &info) == 0 else { return nil }
            volume = OfficeCopy.volumeUUID(for: path)
            inode = info.st_ino
            created = Int64(info.st_birthtimespec.tv_sec) &* 1_000_000_000 &+ Int64(info.st_birthtimespec.tv_nsec)
        }

        init?(driveOf path: String) {
            var folder = path
            while !ActivationEngine.exists(folder), folder != "/" { folder = (folder as NSString).deletingLastPathComponent }
            var info = statfs()
            guard statfs(folder, &info) == 0 else { return nil }
            self.init(withUnsafeBytes(of: &info.f_mntonname) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) })
        }

        func isFolder(_ other: Self?) -> Bool { volume == other?.volume && inode == other?.inode }
    }

    struct Item: Codable, Equatable, Sendable {
        var path: String
        var inode: UInt64
        var size: Int64
        var modified: Int64
        var digest: Data?

        enum Found { case same, other, absent, unknown }

        init?(_ path: String, at file: String) {
            var info = stat()
            guard lstat(file, &info) == 0 else { return nil }
            (self.path, inode, size) = (path, info.st_ino, info.st_size)
            modified = Int64(info.st_mtimespec.tv_sec) &* 1_000_000_000 &+ Int64(info.st_mtimespec.tv_nsec)
        }

        func isFile(at path: String) -> Bool {
            guard let now = Self(self.path, at: path) else { return false }
            return now.inode == inode && (digest == nil || now.size == size && now.modified / 100 == modified / 100)
        }

        func found(at path: String) -> Found {
            guard digest != nil else { return isFile(at: path) ? .same : ActivationEngine.isAbsent(path) ? .absent : ActivationEngine.exists(path) ? .other : .unknown }
            if ActivationEngine.isAbsent(path) { return .absent }
            guard let stamp = SharedFontStamp(path) else { return .unknown }
            return stamp.digest == digest ? .same : .other
        }
    }
}
