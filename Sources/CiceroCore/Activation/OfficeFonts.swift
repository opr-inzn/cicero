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

    static func marked(_ staged: String, path: String, stamp: SharedFontStamp) throws -> Self {
        let mark = UUID().uuidString
        let result = mark.withCString { setxattr(staged, attribute, $0, mark.utf8.count, 0, XATTR_NOFOLLOW) }
        guard result == 0 else { throw CocoaError(.fileWriteUnknown) }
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

    func matchesContents(_ file: String) -> Bool {
        SharedFontStamp(file)?.digest == digest
    }

}

extension ActivationEngine {
    private var officeJournal: URL { locations.support.appendingPathComponent("office.json", isDirectory: false) }

    public func finishOffice() { try? FileManager.default.removeItem(at: officeJournal) }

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

    func takeOfficeCopy(_ copy: OfficeCopy) async throws {
        let url = Self.url(copy.path)
        guard url.deletingLastPathComponent().path == locations.userFonts.path, copy.owns(copy.path) else { throw CocoaError(.fileReadUnknown) }
        guard await registrar.unregister([url], scope: .persistent).isEmpty else { throw CocoaError(.fileWriteUnknown) }
        let holding = locations.userFonts.appendingPathComponent(".\(UUID().uuidString).tmp", isDirectory: false)
        try FileManager.default.moveItem(at: url, to: holding)
        do {
            // A file can be replaced while macOS unregisters it. Never delete its replacement.
            guard copy.owns(holding.path) else { throw CocoaError(.fileReadUnknown) }
            try FileManager.default.removeItem(at: holding)
        } catch {
            try? FileManager.default.moveItem(at: holding, to: url)
            throw error
        }
    }

    @concurrent
    public func updateOffice(_ enabled: Bool, records: ActivationRecords, only: Set<String>? = nil,
                             progress: @escaping @Sendable (Int, Int) -> Void) async -> ActivationResult {
        let fm = FileManager.default
        var result = records
        if let data = try? Data(contentsOf: officeJournal) {
            for line in data.split(separator: 10) {
                guard let pending = try? JSONDecoder().decode([String: OfficeCopy].self, from: line) else { continue }
                for (source, copy) in pending where result.office[source] == nil || copy.owns(copy.path) {
                    result.office[source] = copy
                }
            }
        }
        let wanted = enabled ? Set(records.inPlace.filter { isInFontLibrary($0) && records.temporary[$0] == nil }) : []
        let all = wanted.union(result.office.keys)
        let paths = (only.map { all.intersection($0) } ?? all).sorted()
        var failed: [String] = []
        var done = 0
        for (index, source) in paths.enumerated() {
            if Task.isCancelled { break }
            progress(index, paths.count)
            let original = Self.url(source)
            let destination = locations.userFonts.appendingPathComponent(original.lastPathComponent, isDirectory: false)
            let active = records.inPlace.contains(source)
            do {
                let stamp = SharedFontStamp(source)
                if let copy = result.office[source] {
                    guard destination.path == copy.path else { throw CocoaError(.fileReadUnknown) }
                    if !copy.owns(copy.path) {
                        result.office[source] = nil
                        if active { _ = await registerAndConfirm([source], scope: .persistent) }
                        if fm.fileExists(atPath: copy.path) { throw CocoaError(.fileReadUnknown) }
                    } else {
                        if active && stamp == nil { throw CocoaError(.fileReadUnknown) }
                        if wanted.contains(source), stamp?.digest == copy.digest {
                            if registrar.isActive(original) { _ = await registrar.unregister([original], scope: .persistent) }
                            if !registrar.isActive(destination), !(await registerAndConfirm([copy.path], scope: .persistent)).isEmpty {
                                throw CocoaError(.fileReadUnknown)
                            }
                            continue
                        }
                        try writeOffice([source: copy])
                        try await takeOfficeCopy(copy)
                        result.office[source] = nil
                        if !wanted.contains(source) {
                            if active, !(await registerAndConfirm([source], scope: .persistent)).isEmpty { throw CocoaError(.fileReadUnknown) }
                            done += 1
                            continue
                        }
                    }
                }
                guard wanted.contains(source) else { continue }
                guard let stamp, !fm.fileExists(atPath: destination.path) else { throw CocoaError(.fileWriteFileExists) }
                try fm.createDirectory(at: locations.userFonts, withIntermediateDirectories: true)
                let staged = locations.userFonts.appendingPathComponent(".\(UUID().uuidString).tmp", isDirectory: false)
                try fm.copyItem(at: original, to: staged)
                defer { try? fm.removeItem(at: staged) }
                guard let made = SharedFontStamp(staged.path), made == stamp else { throw CocoaError(.fileWriteUnknown) }
                let copy = try OfficeCopy.marked(staged.path, path: destination.path, stamp: made)
                try writeOffice([source: copy])
                guard await registrar.unregister([original], scope: .persistent).isEmpty else { throw CocoaError(.fileWriteUnknown) }
                try fm.moveItem(at: staged, to: destination)
                result.office[source] = copy
                if !(await registerAndConfirm([destination.path], scope: .persistent)).isEmpty {
                    try await takeOfficeCopy(copy)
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
        return ActivationResult(records: result, succeeded: done, failed: failed, message: "")
    }
}
