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
    private let size: Int64?
    let digest: Data
    private let mark: String?
    private static let attribute = "com.maximilianinzinger.Cicero.copy"

    init(path: String, stamp: SharedFontStamp, mark: String? = nil) {
        self.mark = mark
        self.path = path
        inode = stamp.attributes.inode
        volume = stamp.attributes.volume
        modified = stamp.attributes.modified
        size = stamp.size
        digest = stamp.digest
    }

    static func identity(_ support: URL) throws -> UUID {
        let url = support.appendingPathComponent("office-id")
        if let text = try? String(contentsOf: url, encoding: .utf8), let id = UUID(uuidString: text) { return id }
        let id = UUID()
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        try Data(id.uuidString.utf8).write(to: url, options: .atomic)
        return id
    }

    static func marked(_ staged: String, path: String, stamp: SharedFontStamp, support: URL? = nil, source: String? = nil, sourceInode: UInt64? = nil) throws -> Self {
        var mark = UUID().uuidString
        if let support, let source {
            let id = try identity(support)
            let inode = sourceInode ?? SharedFontStamp.Attributes(source)?.inode ?? 0
            mark += ":\(id):\(stamp.attributes.inode):\(stamp.digest.base64EncodedString()):\(inode):\(source)"
        }
        let result = mark.withCString { setxattr(staged, attribute, $0, mark.utf8.count, 0, XATTR_NOFOLLOW) }
        guard result == 0 else { throw CocoaError(.fileWriteUnknown) }
        return Self(path: path, stamp: stamp, mark: mark)
    }

    var origin: (inode: UInt64, path: String)? {
        guard let parts = mark?.split(separator: ":", maxSplits: 5), parts.count == 6, let inode = UInt64(parts[4]) else { return nil }
        return (inode, String(parts[5]))
    }

    static func unmark(_ path: String) {
        _ = removexattr(path, attribute, XATTR_NOFOLLOW)
    }

    static func recover(_ path: String, support: URL) -> Self? {
        var bytes = [UInt8](repeating: 0, count: 4096)
        let count = getxattr(path, attribute, &bytes, bytes.count, 0, XATTR_NOFOLLOW)
        guard count > 0, let mark = String(bytes: bytes.prefix(count), encoding: .utf8) else { return nil }
        let parts = mark.split(separator: ":", maxSplits: 5)
        guard parts.count == 6, UUID(uuidString: String(parts[0])) != nil,
              let id = try? String(contentsOf: support.appendingPathComponent("office-id"), encoding: .utf8),
              UUID(uuidString: id) != nil, parts[1] == id,
              let stamp = SharedFontStamp(path), UInt64(parts[2]) == stamp.attributes.inode,
              parts[3] == stamp.digest.base64EncodedString() else { return nil }
        return Self(path: path, stamp: stamp, mark: mark)
    }

    func matchesForScan() -> Bool {
        guard let current = SharedFontStamp.Attributes(path) else { return false }
        guard current.inode == inode, current.modified == modified, current.size == size, let mark else { return owns(path) }
        return hasMark(mark, at: path)
    }

    func owns(_ file: String) -> Bool {
        guard let stamp = SharedFontStamp(file), digest == stamp.digest else { return false }
        guard let mark else {
            return inode == stamp.attributes.inode && modified == stamp.attributes.modified
        }
        return hasMark(mark, at: file)
    }

    private func hasMark(_ mark: String, at file: String) -> Bool {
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
    func officeEntries(excluding records: ActivationRecords, recovering: Bool = false) -> [String: OfficeCopy] {
        let known = Set(records.office.values.map(\.path))
        let names = (try? FileManager.default.contentsOfDirectory(atPath: locations.userFonts.path)) ?? []
        var copies: [String: OfficeCopy] = [:]
        for name in names {
            let file = locations.userFonts.appendingPathComponent(name, isDirectory: false)
            guard !known.contains(file.path), let copy = OfficeCopy.recover(file.path, support: locations.support), let source = copy.origin?.path else { continue }
            if file.lastPathComponent.hasPrefix(".office-") && file.pathExtension == "tmp" {
                guard recovering else { continue }
                if copy.matchesContents(source) { try? FileManager.default.removeItem(at: file) }
                else { try? recoverFont(file.path, named: Self.url(source).lastPathComponent) }
            } else if !file.lastPathComponent.hasPrefix(".") {
                copies[source] = copy
            }
        }
        return copies
    }

    func removeOffice(_ copy: OfficeCopy, source: String) async throws {
        guard copy.owns(copy.path) else { return }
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
        result.failed += updated.failed
        if !updated.failed.isEmpty {
            result.message = String(localized: "Some fonts couldn’t be updated for Office. Check your Fonts folder and try again.")
        }
        return result
    }

    func takeOfficeCopy(_ copy: OfficeCopy, original: String) async throws {
        let url = Self.url(copy.path)
        guard url.deletingLastPathComponent().path == locations.userFonts.path, copy.owns(copy.path) else { throw CocoaError(.fileReadUnknown) }
        Self.unlock(url)
        let wasOn = registrar.isActive(url)
        guard await registrar.unregister([url], scope: .persistent).isEmpty else { throw CocoaError(.fileWriteUnknown) }
        let holding = locations.userFonts.appendingPathComponent(".office-\(UUID()).tmp", isDirectory: false)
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
            if wasOn && copy.owns(copy.path) { _ = await registerAndConfirm([copy.path], scope: .persistent) }
            throw error
        }
    }

    public func repairOffice(_ enabled: Bool, records: ActivationRecords, journal: ActivationJournal?) async -> ActivationResult {
        var paths = Set(journal?.entries.map(\.path) ?? [])
        if enabled {
            paths.formUnion(records.inPlace.subtracting(records.office.keys))
            for (source, copy) in records.office where !records.inPlace.contains(source) || !Self.exists(copy.path) {
                paths.insert(source)
            }
        } else {
            paths.formUnion(records.office.keys)
        }
        let pending = officeEntries(excluding: records, recovering: true)
        var repaired = records
        adopt(pending, into: &repaired)
        paths.formUnion(pending.keys)
        return await updateOffice(enabled, records: repaired, only: paths) { _, _ in }
    }

    private func adopt(_ pending: [String: OfficeCopy], into records: inout ActivationRecords) {
        for (source, copy) in pending {
            if isInFontLibrary(source), records.office[source] == nil,
               records.inPlace.contains(source) || copy.matchesContents(source) {
                records.office[source] = copy
            } else {
                try? copy.release()
            }
        }
    }

    @concurrent
    public func updateOffice(_ enabled: Bool, records: ActivationRecords, only: Set<String>? = nil,
                             progress: @escaping @Sendable (Int, Int) -> Void) async -> ActivationResult {
        let fm = FileManager.default
        var result = records
        if only == nil && !hasTransfer {
            try? fm.removeItem(at: locations.support.appendingPathComponent("office.json"))
            adopt(officeEntries(excluding: records, recovering: true), into: &result)
        }
        let sources = Set(records.inPlace.filter { isInFontLibrary($0) && records.temporary[$0] == nil })
        let wanted = enabled ? sources : []
        var claimed = Set(result.office.values.map { $0.path.lowercased() })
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
                        if stamp == nil || wanted.contains(source) && stamp?.digest == copy.digest {
                            if active && registrar.isActive(original) { _ = await registrar.unregister([original], scope: .persistent) }
                            if registrar.isActive(destination) != active {
                                let failed = active ? await registerAndConfirm([copy.path], scope: .persistent) : await registrar.setEnabled([destination], false)
                                guard failed.isEmpty else { throw CocoaError(.fileWriteUnknown) }
                            }
                            continue
                        }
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
                        guard await registerAndConfirm([destination.path], scope: .persistent).isEmpty else { throw CocoaError(.fileWriteUnknown) }
                    }
                    if registrar.isActive(original) {
                        guard await registrar.unregister([original], scope: .persistent).isEmpty else { throw CocoaError(.fileWriteUnknown) }
                    }
                    result.inPlace.remove(source)
                    continue
                }
                try fm.createDirectory(at: locations.userFonts, withIntermediateDirectories: true)
                let staged = locations.userFonts.appendingPathComponent(".office-\(UUID()).tmp", isDirectory: false)
                try fm.copyItem(at: original, to: staged)
                Self.unlock(staged)
                defer { try? fm.removeItem(at: staged) }
                guard let made = SharedFontStamp(staged.path), made == stamp else { throw CocoaError(.fileWriteUnknown) }
                let copy = try OfficeCopy.marked(staged.path, path: destination.path, stamp: made, support: locations.support, source: source)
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
                if let copy = result.office[source], copy.owns(copy.path), registrar.isActive(Self.url(copy.path)) {
                    result.inPlace.insert(source)
                } else if active, result.office[source] == nil, !registrar.isActive(original), SharedFontStamp.Attributes(source) != nil {
                    _ = await registerAndConfirm([source], scope: .persistent)
                }
                failed.append(source)
            }
        }
        progress(paths.count, paths.count)
        var outcome = ActivationResult(records: result, succeeded: done, failed: failed, message: "")
        outcome.officeConflicts = conflicts
        return outcome
    }
}
