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

    // Data loss: without a UUID on both disks nothing proves the copy is on the disk it went to, so no original may be removed.
    public static func movesByCopying(_ library: URL, to destination: URL) -> Bool {
        let place = existingFolder(for: destination)
        var info = stat()
        if lstat(library.path, &info) == 0, info.st_dev == disk(of: place.path) { return false }
        return [library, place].contains { OfficeCopy.volumeUUID(for: $0.resolvingSymlinksInPath().path) == nil }
    }

    public static func keepsOriginals(in folders: [URL], to destination: URL) -> Bool {
        (folders + [destination]).contains { OfficeCopy.volumeUUID(for: existingFolder(for: $0).resolvingSymlinksInPath().path) == nil }
    }

    private static func existingFolder(for destination: URL) -> URL {
        var place = destination
        while !exists(place.path), place.path != "/" { place.deleteLastPathComponent() }
        return place
    }

    private struct CopyChange: Error { let name: String }

    @concurrent
    public func copyLibraryFonts(to destination: URL, libraryID: UUID? = nil, stagingID: UUID = UUID(), moving: Bool = false, progress: Progress? = nil,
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
                // A server can hold “é” as one character and as two in two files, which are one and the same String here.
                if let twice = Dictionary(grouping: files, by: { $0 }).first(where: { $0.value.count > 1 }) { throw CopyChange(name: twice.key) }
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
                        // Data loss: on a disk that ignores capitals, a file already here is the copy of another original.
                        guard !Self.exists(copy.path) else { throw CopyChange(name: name) }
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
                        if moving, let added = Self.dateAdded(of: file) { Self.setDateAdded(added, of: copy) }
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
                let copies = Set(try Reachability.listing { try fm.subpathsOfDirectory(atPath: staging.path) })
                if let name = files.first(where: { !copies.contains($0) }) { throw CopyChange(name: name) }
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
        if !moving { try JSONEncoder().encode(snapshot).write(to: JoinOffer.OriginalFiles.file(locations.support, libraryID), options: .atomic) }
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
    public func moveFontLibrary(to destination: URL, records: ActivationRecords, copy: Bool = false, shared: Bool = false, movesByCopying: Bool? = nil, libraryID: UUID? = nil,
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
        let leaving = copy || (!shared && SyncPlace.isShared(fontLibrary, ownFile: ownSyncFile))
        let staying = !leaving && (movesByCopying ?? Self.movesByCopying(fontLibrary, to: destination))
        let copy = leaving || staying
        let old = fontLibrary.path, new = destination.path
        let failure = ActivationResult(records: records, succeeded: 0, failed: [old], message: String(localized: "Couldn’t move Cicero’s Library to \(place)"))
        let held = locations.inactiveFolders.map(\.path).filter { $0.hasPrefix(old + "/") }
        guard held.allSatisfy({ ($0 as NSString).deletingLastPathComponent == old }) else { return failure }
        // Data loss: a second copy of a synced library would split the Macs between two libraries.
        if staying && shared { return failure }
        if !leaving, let folder = Self.unreadFolder(in: old, movingTo: destination, except: held) {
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
        let move = LibraryMove(old: old, new: new, kept: held.map { ($0 as NSString).lastPathComponent }.sorted(),
                               newWasThere: newWasThere, persistent: persistent, session: session, copy: copy, staging: copy ? stagingID : nil)
        guard (try? noteLibraryMove(move)) != nil else { return failure }
        func failed() async -> ActivationResult {
            _ = await finishLibraryMove(libraryPath: old, records: original)
            return failure
        }
        if copy {
            do {
                _ = try await copyLibraryFonts(to: destination, libraryID: libraryID, stagingID: stagingID, moving: staying, progress: progress, staged: { inode in
                    var staged = move
                    staged.copyInode = inode
                    try noteLibraryMove(staged)
                }, report: report)
            }
            catch let change as CopyChange {
                if Self.diskIsThere(new) { forgetLibraryMove() }
                return ActivationResult(records: records, succeeded: 0, failed: [old], message: String(localized: "Couldn’t copy “\(change.name)”. Check that it’s downloaded and try again."))
            } catch {
                if Self.diskIsThere(new) { forgetLibraryMove() }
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
            guard Self.moveItems(in: old, to: new, except: Set(move.kept)) else { return await failed() }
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
        if leaving {
            if !failedRegistration.isEmpty || progress?.isCancelled == true { return await failed() }
            return ActivationResult(records: records, succeeded: 1, failed: [], message: String(localized: "Copied Cicero’s Library to \(place)"))
        }
        if staying {
            var message = String(localized: "Copied Cicero’s Library to \(place)") + ". " + String(localized: "The old folder stays at \((old as NSString).abbreviatingWithTildeInPath)")
            if !failedRegistration.isEmpty {
                message += ". " + (failedRegistration.count == 1 ? String(localized: "Couldn’t reactivate 1 font") : String(localized: "Couldn’t reactivate \(failedRegistration.count.plain) fonts"))
            }
            return ActivationResult(records: records, succeeded: 1, failed: failedRegistration, message: message)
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
        let move = (try? Data(contentsOf: libraryMoveJournal)).flatMap { try? JSONDecoder().decode(LibraryMove.self, from: $0) }
        return await finishLibraryMove(libraryPath: fontLibrary.path, records: records) || move?.copy == true
    }

    private static func unreadFolder(in library: String, movingTo destination: URL, except held: [String]) -> String? {
        guard disk(of: existingFolder(for: destination).path) != disk(of: library) else { return nil }
        var folder: String?
        _ = fileMoves(url(library), to: destination) { unread in
            if folder == nil, !held.contains(where: { unread.path == $0 || unread.path.hasPrefix($0 + "/") }) { folder = unread.lastPathComponent }
        }
        return folder
    }

    static func moveItems(in old: String, to new: String, except kept: Set<String>) -> Bool {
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
        var done: [(from: URL, to: URL)] = []
        var readsAll = true
        // Onto another disk file by file, so a folder is never left half gone.
        let moves = otherDisk ? items.flatMap { fileMoves($0.from, to: $0.to) { _ in readsAll = false } } : items
        guard readsAll else {
            removeEmptyFolders(new)
            return false
        }
        for (from, to) in moves {
            do {
                try fm.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
                try moveItem(from, to: to)
                done.append((from, to))
            } catch {
                for (from, to) in done.reversed() {
                    try? fm.createDirectory(at: from.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try? moveItem(to, to: from)
                }
                removeEmptyFolders(new)
                return false
            }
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
        if saved == standard(move.new) {
            done = Self.diskIsThere(move.new)
            if done { Self.removeHalfCopies(in: move.new, except: []) }
        } else if saved == standard(move.old) {
            done = await undo(move, records: records)
        } else {
            done = true
        }
        if done { forgetLibraryMove() }
        return done
    }

    private func undo(_ move: LibraryMove, records: ActivationRecords) async -> Bool {
        let fm = FileManager.default
        let old = move.old, new = move.new
        guard Self.diskIsThere(old) else { return false }
        func moved(_ path: String) -> String { new + path.dropFirst(old.count) }
        func isOn(_ path: String) -> Bool { Self.exists(path) && registrar.isActive(Self.url(path)) }
        var complete = Self.diskIsThere(new)
        var ownsDestination = complete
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
        if complete && move.copy != true {
            Self.removeHalfCopies(in: old, except: Set(move.kept))
            Self.removeHalfCopies(in: new, except: [])
            if Self.isFolder(new) {
                let whole = (!Self.exists(old) || Self.removeIfEmpty(old))
                    && (try? fm.createDirectory(atPath: (old as NSString).deletingLastPathComponent, withIntermediateDirectories: true)) != nil
                    && Self.renameExclusively(new, to: old)
                if !whole {
                    for (from, to) in Self.fileMoves(Self.url(new), to: Self.url(old), unread: { _ in complete = false }) {
                        if Self.exists(to.path) {
                            if ActivationEngine.isIdenticalCopy(from.path, of: to.path), (try? fm.removeItem(at: from)) != nil { continue }
                        }
                        let target = Self.exists(to.path) ? Self.uniqueURL(for: to.lastPathComponent, in: to.deletingLastPathComponent()) : to
                        do {
                            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                            try Self.moveItem(from, to: target)
                        } catch {
                            complete = false
                        }
                    }
                    Self.removeEmptyFolders(new)
                }
            }
            if move.newWasThere { try? fm.createDirectory(atPath: new, withIntermediateDirectories: true) }
        }
        func lost(_ path: String) -> Bool { Self.exists(path) && !registrar.isActive(Self.url(path)) }
        let persistent = move.persistent.filter { records.inPlace.contains($0) && lost($0) }
        let session = move.session.filter { records.temporary[$0] != nil && lost($0) }
        if !persistent.isEmpty { _ = await registerAndConfirm(persistent, scope: .persistent) }
        if !session.isEmpty { _ = await registerAndConfirm(session, scope: .session) }
        return complete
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
}
