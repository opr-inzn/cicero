import Foundation

private struct FontTransfer: Codable {
    struct File: Codable {
        let source: OfficeCopy
        let holding: String
        let target: OfficeCopy
        let staged: String?
        let office: OfficeCopy?
        let active: Bool
    }

    var id = UUID()
    var files: [File] = []
}

extension ActivationEngine {
    private var transferNote: URL { locations.support.appendingPathComponent("font-transfer.json", isDirectory: false) }

    public var hasTransfer: Bool { Self.exists(transferNote.path) }
    public var recoveredFonts: URL { locations.support.appendingPathComponent("Recovered Fonts", isDirectory: true) }

    func recoverFont(_ path: String, named name: String) throws {
        try FileManager.default.createDirectory(at: recoveredFonts, withIntermediateDirectories: true)
        let destination = Self.uniqueURL(for: name, in: recoveredFonts)
        try FileManager.default.moveItem(atPath: path, toPath: destination.path)
    }

    @concurrent
    public func transferFonts(_ paths: Set<String>, intoLibrary: Bool, active: Set<String>, office: Bool,
                              records: ActivationRecords, returning: [String: String] = [:],
                              progress: @escaping @Sendable (Int, Int) -> Void) async throws -> ActivationResult {
        guard let fontLibrary, await finishTransfer(records: records) else { throw CocoaError(.fileWriteUnknown) }
        try settleOffice(records)
        let fm = FileManager.default
        let folder = intoLibrary ? fontLibrary : locations.userFonts
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try fm.createDirectory(at: locations.support, withIntermediateDirectories: true)
        var plan = FontTransfer()
        var taken = Set<String>()
        var result = ActivationResult(records: records, succeeded: 0, failed: [], message: "")
        var written = false
        defer {
            if !written {
                for file in plan.files {
                    if let staged = file.staged, file.target.matchesContents(staged) { try? fm.removeItem(atPath: staged) }
                    if let copy = file.office, copy.owns(file.holding + ".copy") { try? fm.removeItem(atPath: file.holding + ".copy") }
                }
            }
        }
        let total = paths.count * 2
        for path in paths.sorted() {
            try Task.checkCancellation()
            guard intoLibrary ? isInsideUserFonts(path) : isInFontLibrary(path),
                  records.temporary[path] == nil, !records.office.values.contains(where: { $0.path == path }),
                  let original = SharedFontStamp(path) else { throw CocoaError(.fileReadUnknown) }
            let source = Self.url(path)
            let holding = source.deletingLastPathComponent().appendingPathComponent(".\(UUID()).tmp").path
            let on = active.contains(path)
            let target: OfficeCopy
            var staged: String?
            var copy: OfficeCopy?
            if let existing = records.office[path] {
                guard existing.owns(existing.path), existing.digest == original.digest, isInsideUserFonts(existing.path) else { throw CocoaError(.fileReadUnknown) }
                target = existing
            } else {
                let destination = returning[path].map(Self.url) ?? Self.uniqueURL(for: source.lastPathComponent, in: folder, taken: taken)
                guard destination.standardizedFileURL.path.hasPrefix(folder.path + "/"), !Self.exists(destination.path) else { throw CocoaError(.fileWriteFileExists) }
                try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                let temp = destination.deletingLastPathComponent().appendingPathComponent(".\(UUID()).tmp")
                do {
                    try fm.copyItem(at: source, to: temp)
                    guard let stamp = SharedFontStamp(temp.path), stamp == original else { throw CocoaError(.fileWriteUnknown) }
                    target = (try? OfficeCopy.marked(temp.path, path: destination.path, stamp: stamp, office: false)) ?? OfficeCopy(path: destination.path, stamp: stamp)
                    staged = temp.path
                    if intoLibrary && on && office {
                        let local = locations.userFonts.appendingPathComponent(destination.lastPathComponent)
                        guard path == local.path || !Self.exists(local.path) else { throw CocoaError(.fileWriteFileExists) }
                        try fm.copyItem(atPath: path, toPath: holding + ".copy")
                        guard let made = SharedFontStamp(holding + ".copy"), made == original else { throw CocoaError(.fileWriteUnknown) }
                        copy = try OfficeCopy.marked(holding + ".copy", path: local.path, stamp: made)
                    }
                } catch {
                    try? fm.removeItem(at: temp)
                    try? fm.removeItem(atPath: holding + ".copy")
                    throw error
                }
            }
            taken.insert(target.path.lowercased())
            plan.files.append(.init(source: OfficeCopy(path: path, stamp: original), holding: holding, target: target, staged: staged, office: copy, active: on))
            progress(plan.files.count, total)
        }
        try JSONEncoder().encode(plan).write(to: transferNote, options: .atomic)
        written = true
        do {
            guard UserDataStore.syncToDisk(transferNote) else { throw CocoaError(.fileWriteUnknown) }
            for file in plan.files {
                try Task.checkCancellation()
                let source = file.source.path, target = file.target.path
                guard file.source.owns(source) else { throw CocoaError(.fileReadUnknown) }
                if file.active && file.staged != nil && file.office == nil {
                    guard await registrar.unregister([Self.url(source)], scope: .persistent).isEmpty else { throw CocoaError(.fileWriteUnknown) }
                }
                guard Self.renameExclusively(source, to: file.holding), file.source.matchesContents(file.holding) else { throw CocoaError(.fileWriteUnknown) }
                if let staged = file.staged {
                    guard Self.renameExclusively(staged, to: target) else { throw CocoaError(.fileWriteUnknown) }
                }
                guard file.target.owns(target) else { throw CocoaError(.fileReadUnknown) }
                if let copy = file.office {
                    guard Self.renameExclusively(file.holding + ".copy", to: copy.path) else { throw CocoaError(.fileWriteUnknown) }
                    result.records.office[target] = copy
                }
                result.records.office[source] = nil
                result.records.inPlace.remove(source)
                if file.active {
                    if intoLibrary { result.records.inPlace.insert(target) }
                    let use = file.office?.path ?? target
                    if !registrar.isActive(Self.url(use)), !(await registerAndConfirm([use], scope: .persistent)).isEmpty { throw CocoaError(.fileWriteUnknown) }
                } else if !intoLibrary {
                    guard await registerAndConfirm([target], scope: .persistent).isEmpty,
                          await registrar.setEnabled([Self.url(target)], false).isEmpty else { throw CocoaError(.fileWriteUnknown) }
                }
                result.records.installedCopies = result.records.installedCopies.mapValues { $0 == source ? target : $0 }
                result.placed[source] = target
                result.succeeded += 1
                progress(paths.count + result.succeeded, total)
            }
            try Task.checkCancellation()
            result.records.transfer = plan.id
            return result
        } catch {
            _ = await finishTransfer(records: records)
            throw error
        }
    }

    @concurrent
    public func finishTransfer(records: ActivationRecords) async -> Bool {
        let fm = FileManager.default
        guard Self.exists(transferNote.path) else { return true }
        guard let data = try? Data(contentsOf: transferNote), let plan = try? JSONDecoder().decode(FontTransfer.self, from: data) else { return false }
        let committed = records.transfer == plan.id
        var finished = true
        for file in plan.files.reversed() {
            do {
                let path = file.source.path
                if committed {
                    if file.staged == nil { try file.target.release() }
                    guard Self.exists(file.holding) else { continue }
                    guard file.source.matchesContents(file.holding) else { throw CocoaError(.fileReadUnknown) }
                    let target = file.target.path
                    var info = stat()
                    let found = lstat(target, &info) == 0
                    if found && info.st_mode & S_IFMT == S_IFREG {
                        try fm.removeItem(atPath: file.holding)
                    } else {
                        guard found || errno == ENOENT, Self.diskIsThere(target), fm.isReadableFile(atPath: isInFontLibrary(target) ? fontLibrary?.path ?? "" : locations.userFonts.path) else {
                            throw CocoaError(.fileReadUnknown)
                        }
                        try recoverFont(file.holding, named: Self.url(path).lastPathComponent)
                    }
                    removeEmptyFolders(around: path)
                    continue
                }
                if let staged = file.staged, file.target.matchesContents(staged) { try fm.removeItem(atPath: staged) }
                if let copy = file.office {
                    if copy.owns(file.holding + ".copy") { try fm.removeItem(atPath: file.holding + ".copy") }
                    if copy.owns(copy.path), Self.exists(file.holding) { try await takeOfficeCopy(copy, original: file.holding) }
                }
                if Self.exists(file.holding) {
                    guard file.source.matchesContents(file.holding) else { throw CocoaError(.fileReadUnknown) }
                    if Self.exists(path) {
                        try recoverFont(file.holding, named: Self.url(path).lastPathComponent)
                    } else if !Self.renameExclusively(file.holding, to: path) { throw CocoaError(.fileWriteUnknown) }
                }
                guard file.source.matchesContents(path) else { continue }
                if file.staged != nil && file.target.owns(file.target.path) {
                    _ = await registrar.unregister([Self.url(file.target.path)], scope: .persistent)
                    guard file.target.owns(file.target.path) else { throw CocoaError(.fileReadUnknown) }
                    try fm.removeItem(atPath: file.target.path)
                    removeEmptyFolders(around: file.target.path)
                }
                if file.staged != nil && (file.active || isInsideUserFonts(path)) {
                    if !registrar.isActive(Self.url(path)), !(await registerAndConfirm([path], scope: .persistent)).isEmpty { throw CocoaError(.fileWriteUnknown) }
                    if !file.active, !(await registrar.setEnabled([Self.url(path)], false)).isEmpty { throw CocoaError(.fileWriteUnknown) }
                }
            } catch { finished = false }
        }
        guard finished else { return false }
        return (try? fm.removeItem(at: transferNote)) != nil
    }
}
