import Foundation

public struct OfficeCopy: Codable, Equatable, Sendable {
    public static func transferMessage(single: Bool, active: Bool, installed: Bool, enabled: Bool, synced: Bool) -> String {
        guard active, synced || installed else { return "" }
        if installed && enabled {
            return single ? String(localized: "On this Mac it stays active and keeps working in Microsoft Office.") : String(localized: "Active fonts stay active and keep working in Microsoft Office.")
        }
        let status = single ? String(localized: "On this Mac it stays active.") : String(localized: "Active fonts stay active.")
        guard installed else { return status }
        let warning = single
            ? String(localized: "Microsoft Office on this Mac can’t use it there. Turn on “Use active fonts in Microsoft Office” to keep that.")
            : String(localized: "Microsoft Office on this Mac can’t use them there. Turn on “Use active fonts in Microsoft Office” to keep that.")
        return synced ? status + " " + warning : warning
    }

    public static func pauseIfNeeded(_ defaults: UserDefaults, count: Int) -> Bool {
        guard count >= 500, !defaults.bool(forKey: "office.warned") else { return false }
        defaults.set(false, forKey: "office.enabled")
        defaults.set(true, forKey: "office.paused")
        return true
    }

    public static func preference(_ defaults: UserDefaults, libraryOn: Bool, installed: Bool) -> Bool {
        if let choice = defaults.object(forKey: "office.enabled") as? Bool { return choice }
        if let initial = defaults.object(forKey: "office.initial") as? Bool { return initial }
        let initial = !libraryOn && installed
        defaults.set(initial, forKey: "office.initial")
        return initial
    }

    public let path: String
    let inode: UInt64
    let volume: Int64
    let modified: Int64
    let digest: Data
    private let mark: String?
    private static let attribute = "com.maximilianinzinger.Cicero.copy"

    init(path: String, stamp: SharedFontStamp, mark: String? = nil) {
        self.mark = mark
        self.path = path
        inode = stamp.attributes.inode
        volume = stamp.attributes.volume
        modified = stamp.attributes.modified
        digest = stamp.digest
    }

    private static func identity(_ support: URL) throws -> UUID {
        let url = support.appendingPathComponent("office-id")
        if !FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
            try Data(UUID().uuidString.utf8).write(to: url, options: .withoutOverwriting)
        }
        guard let id = UUID(uuidString: try String(contentsOf: url, encoding: .utf8)) else { throw CocoaError(.fileReadCorruptFile) }
        return id
    }

    static func marked(_ staged: String, path: String, stamp: SharedFontStamp, support: URL? = nil) throws -> Self {
        var mark = UUID().uuidString
        if let support {
            mark += ":" + (try identity(support)).uuidString + ":" + String(stamp.attributes.inode) + ":" + stamp.digest.base64EncodedString()
        }
        let result = mark.withCString { setxattr(staged, attribute, $0, mark.utf8.count, 0, XATTR_NOFOLLOW) }
        guard result == 0 else { throw CocoaError(.fileWriteUnknown) }
        return Self(path: path, stamp: stamp, mark: mark)
    }

    static func unmark(_ path: String) {
        _ = removexattr(path, attribute, XATTR_NOFOLLOW)
    }

    static func recover(_ path: String, support: URL) -> Self? {
        var bytes = [UInt8](repeating: 0, count: 160)
        let count = getxattr(path, attribute, &bytes, bytes.count, 0, XATTR_NOFOLLOW)
        guard count > 0, let mark = String(bytes: bytes.prefix(count), encoding: .utf8),
              UUID(uuidString: String(mark.prefix(36))) != nil, let id = try? identity(support),
              let stamp = SharedFontStamp(path),
              mark.dropFirst(36) == ":" + id.uuidString + ":" + String(stamp.attributes.inode) + ":" + stamp.digest.base64EncodedString() else { return nil }
        return Self(path: path, stamp: stamp, mark: mark)
    }

    func owns(_ file: String) -> Bool {
        guard let stamp = SharedFontStamp(file), digest == stamp.digest else { return false }
        guard let mark else {
            return inode == stamp.attributes.inode && modified == stamp.attributes.modified
        }
        var bytes = [UInt8](repeating: 0, count: mark.utf8.count)
        return getxattr(file, Self.attribute, &bytes, bytes.count, 0, XATTR_NOFOLLOW) == bytes.count && bytes.elementsEqual(mark.utf8)
    }

    func release() throws {
        guard mark != nil, owns(path) else { return }
        guard removexattr(path, Self.attribute, XATTR_NOFOLLOW) == 0 else { throw CocoaError(.fileWriteUnknown) }
    }

    func matchesContents(_ file: String) -> Bool {
        SharedFontStamp(file)?.digest == digest
    }

}

extension ActivationEngine {
    private var officeJournal: URL { locations.support.appendingPathComponent("office.json", isDirectory: false) }

    public var hasOfficeJournal: Bool { Self.exists(officeJournal.path) }

    func officeEntries() throws -> [String: OfficeCopy] {
        guard hasOfficeJournal else { return [:] }
        let data = try Data(contentsOf: officeJournal)
        var entries: [String: OfficeCopy] = [:]
        var readable = false
        for line in data.split(separator: 10) {
            guard let pending = try? JSONDecoder().decode([String: OfficeCopy].self, from: line) else { continue }
            readable = true
            for (source, copy) in pending where copy.owns(copy.path) || !Self.exists(copy.path) && entries[source] == nil {
                entries[source] = copy
            }
        }
        guard readable else { throw CocoaError(.fileReadCorruptFile) }
        return entries
    }

    func settleOffice(_ records: ActivationRecords) throws {
        guard hasOfficeJournal else { return }
        for (source, copy) in try officeEntries() where records.office[source] != copy && Self.exists(copy.path) {
            throw CocoaError(.fileWriteUnknown)
        }
        try FileManager.default.removeItem(at: officeJournal)
    }

    public func settleSavedOffice(_ records: ActivationRecords) {
        try? settleOffice(records)
    }

    func finishOffice() { try? FileManager.default.removeItem(at: officeJournal) }

    func removeOffice(_ copy: OfficeCopy, source: String) async throws {
        guard copy.owns(copy.path) else { return }
        try writeOffice([source: copy])
        try await takeOfficeCopy(copy, original: source)
    }

    func completingOffice(_ change: ActivationResult, only: Set<String>) async -> ActivationResult {
        guard !only.isEmpty, officeEnabled || !change.records.office.isEmpty else { return change }
        let paused = officeEnabled && change.records.inPlace.count >= 500 && pauseOffice(change.records.inPlace.count {
            isInFontLibrary($0) && change.records.temporary[$0] == nil
        })
        let updated = await updateOffice(officeEnabled && !paused, records: change.records, only: paused ? nil : only) { _, _ in }
        var result = change
        result.records = updated.records
        result.officeConflicts = updated.officeConflicts
        result.usingLocalFonts.formUnion(updated.usingLocalFonts)
        result.failed += updated.failed
        if !updated.failed.isEmpty {
            result.message = String(localized: "Some fonts couldn’t be updated for Office. Check your Fonts folder and try again.")
        }
        return result
    }

    private func writeOffice(_ copies: [String: OfficeCopy]) throws {
        try FileManager.default.createDirectory(at: locations.support, withIntermediateDirectories: true)
        let line = try JSONEncoder().encode(copies) + Data([10])
        if !FileManager.default.fileExists(atPath: officeJournal.path) {
            try line.write(to: officeJournal, options: .withoutOverwriting)
        } else {
            let file = try FileHandle(forWritingTo: officeJournal)
            defer { try? file.close() }
            try file.seekToEnd()
            try file.write(contentsOf: Data([10]) + line)
        }
        guard UserDataStore.syncToDisk(officeJournal) else { throw CocoaError(.fileWriteUnknown) }
    }

    func takeOfficeCopy(_ copy: OfficeCopy, original: String) async throws {
        let url = Self.url(copy.path)
        guard url.deletingLastPathComponent().path == locations.userFonts.path, copy.owns(copy.path) else { throw CocoaError(.fileReadUnknown) }
        guard await registrar.unregister([url], scope: .persistent).isEmpty else { throw CocoaError(.fileWriteUnknown) }
        let holding = locations.userFonts.appendingPathComponent(".\(UUID().uuidString).tmp", isDirectory: false)
        do {
            try FileManager.default.moveItem(at: url, to: holding)
            // A file can be replaced while macOS unregisters it. Never delete its replacement.
            guard copy.owns(holding.path) else { throw CocoaError(.fileReadUnknown) }
            guard let stamp = SharedFontStamp(original) else { throw CocoaError(.fileReadUnknown) }
            if stamp.digest == copy.digest {
                try FileManager.default.removeItem(at: holding)
            } else {
                try recoverFont(holding.path, named: url.lastPathComponent)
            }
        } catch {
            try? FileManager.default.moveItem(at: holding, to: url)
            if copy.owns(copy.path) { _ = await registerAndConfirm([copy.path], scope: .persistent) }
            throw error
        }
    }

    @concurrent
    public func updateOffice(_ enabled: Bool, records: ActivationRecords, only: Set<String>? = nil,
                             progress: @escaping @Sendable (Int, Int) -> Void) async -> ActivationResult {
        let fm = FileManager.default
        var result = records
        guard let pending = try? officeEntries() else {
            return ActivationResult(records: records, succeeded: 0, failed: [officeJournal.path], message: "")
        }
        result.office.merge(pending) { saved, latest in Self.exists(latest.path) ? latest : saved }
        let only = only?.union(pending.keys)
        let sources = Set(records.inPlace.filter { isInFontLibrary($0) && records.temporary[$0] == nil })
        let wanted = enabled ? sources : []
        var claimed = Set(result.office.values.map { $0.path.lowercased() })
        for source in wanted where result.office[source] == nil && only?.contains(source) != false {
            let path = locations.userFonts.appendingPathComponent(Self.url(source).lastPathComponent).path
            if !claimed.contains(path.lowercased()), let copy = OfficeCopy.recover(path, support: locations.support), copy.matchesContents(source) {
                result.office[source] = copy
                claimed.insert(path.lowercased())
            }
        }
        let all = wanted.union(result.office.keys)
        let paths = (only.map { all.intersection($0) } ?? all).sorted()
        var conflicts: [String: String] = [:]
        var failed: [String] = []
        var done = 0
        for (index, source) in paths.enumerated() {
            if Task.isCancelled { break }
            progress(index, paths.count)
            let original = Self.url(source)
            var destination = locations.userFonts.appendingPathComponent(original.lastPathComponent, isDirectory: false)
            if let copy = result.office[source] {
                destination = Self.url(copy.path)
            } else if claimed.contains(destination.path.lowercased()) {
                destination = Self.uniqueURL(for: original.lastPathComponent, in: locations.userFonts)
            }
            let active = records.inPlace.contains(source)
            do {
                let stamp = SharedFontStamp(source)
                if let copy = result.office[source] {
                    guard destination.deletingLastPathComponent().path == locations.userFonts.path else { throw CocoaError(.fileReadUnknown) }
                    if !copy.owns(copy.path) {
                        claimed.remove(copy.path.lowercased())
                        result.office[source] = nil
                        if active, stamp != nil, !registrar.isActive(original) {
                            guard await registerAndConfirm([source], scope: .persistent).isEmpty else { throw CocoaError(.fileReadUnknown) }
                        }
                    } else {
                        if stamp == nil && active {
                            if !registrar.isActive(destination), !(await registerAndConfirm([copy.path], scope: .persistent)).isEmpty {
                                throw CocoaError(.fileReadUnknown)
                            }
                            continue
                        }
                        guard stamp != nil else { throw CocoaError(.fileReadUnknown) }
                        if wanted.contains(source), stamp?.digest == copy.digest {
                            if registrar.isActive(original) { _ = await registrar.unregister([original], scope: .persistent) }
                            if !registrar.isActive(destination), !(await registerAndConfirm([copy.path], scope: .persistent)).isEmpty {
                                throw CocoaError(.fileReadUnknown)
                            }
                            continue
                        }
                        try writeOffice([source: copy])
                        try await takeOfficeCopy(copy, original: source)
                        claimed.remove(copy.path.lowercased())
                        result.office[source] = nil
                        if !wanted.contains(source) {
                            if active, !(await registerAndConfirm([source], scope: .persistent)).isEmpty { throw CocoaError(.fileReadUnknown) }
                            done += 1
                            continue
                        }
                    }
                }
                guard wanted.contains(source) else { continue }
                guard let stamp else { continue }
                if fm.fileExists(atPath: destination.path) {
                    guard !claimed.contains(destination.path.lowercased()), SharedFontStamp(destination.path) == stamp else {
                        conflicts[source] = destination.path
                        continue
                    }
                    if !registrar.isActive(destination) {
                        guard await registrar.setEnabled([destination], true).isEmpty else { throw CocoaError(.fileWriteUnknown) }
                    }
                    if registrar.isActive(original) {
                        guard await registrar.unregister([original], scope: .persistent).isEmpty else { throw CocoaError(.fileWriteUnknown) }
                    }
                    result.inPlace.remove(source)
                    continue
                }
                try fm.createDirectory(at: locations.userFonts, withIntermediateDirectories: true)
                let staged = locations.userFonts.appendingPathComponent(".\(UUID().uuidString).tmp", isDirectory: false)
                try fm.copyItem(at: original, to: staged)
                Self.unlock(staged)
                defer { try? fm.removeItem(at: staged) }
                guard let made = SharedFontStamp(staged.path), made == stamp else { throw CocoaError(.fileWriteUnknown) }
                let copy = try OfficeCopy.marked(staged.path, path: destination.path, stamp: made, support: locations.support)
                try writeOffice([source: copy])
                guard await registrar.unregister([original], scope: .persistent).isEmpty else { throw CocoaError(.fileWriteUnknown) }
                try fm.moveItem(at: staged, to: destination)
                result.office[source] = copy
                claimed.insert(copy.path.lowercased())
                if !(await registerAndConfirm([destination.path], scope: .persistent)).isEmpty {
                    try await takeOfficeCopy(copy, original: source)
                    result.office[source] = nil
                    throw CocoaError(.fileWriteUnknown)
                }
                done += 1
            } catch {
                if active, result.office[source] == nil, !registrar.isActive(original), SharedFontStamp.Attributes(source) != nil {
                    _ = await registerAndConfirm([source], scope: .persistent)
                }
                failed.append(source)
            }
        }
        progress(paths.count, paths.count)
        var outcome = ActivationResult(records: result, succeeded: done, failed: failed, message: "")
        outcome.usingLocalFonts = records.inPlace.subtracting(result.inPlace)
        outcome.officeConflicts = conflicts
        return outcome
    }
}
