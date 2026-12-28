import CoreText
import Foundation

public struct LibraryDeparture: Codable, Equatable, Sendable {
    public struct Incomplete: Error {
        public let data: UserData
    }

    let roots: Set<String>
    let records: ActivationRecords
    var destinations: [String: URL]
    public fileprivate(set) var released: [OfficeCopy]?
    var expected: [String: Data]?
    var verified: [String: OfficeCopy]?
    public fileprivate(set) var missing: Int?
    public var linkedPaths: [String: String] {
        destinations.compactMapValues { $0.path }.filter { records.temporary[$0.key]?.scope == .whileAppsRun }
    }
    public let offer: JoinOffer?
    public fileprivate(set) var finished = false
}

extension ActivationRecords {
    public var temporaryApps: Set<String> {
        Set(temporary.values.filter { $0.scope == .whileAppsRun }.flatMap { $0.apps ?? [] })
    }
}

extension ActivationEngine {
    private static func temporaryName(_ digest: Data, for file: URL) -> String {
        digest.map { String(format: "%02x", $0) }.joined() + "." + file.pathExtension
    }

    @concurrent public func beginDeparture(_ data: UserData, from root: String) async throws -> UserData {
        guard data.departure == nil else { return data }
        let paths = [root, data.fontLibraryPath].filter { !$0.isEmpty }
        let roots = Set(paths + paths.map(LibraryScanner.realPath))
        func shared(_ path: String) -> Bool { roots.contains { path.hasPrefix($0 + "/") } }
        let folders = data.scannedFolders(appFolders: [])
        var destination = locations.defaultFontLibrary
        if roots.contains(destination.path) || !Self.canCopyToDefault(folders: folders, locations: locations) {
            destination = Self.uniqueURL(for: destination.lastPathComponent, in: destination.deletingLastPathComponent(),
                                         taken: Set(roots.map { $0.lowercased() }))
            guard !roots.contains(destination.path), Self.canStartLibrary(at: destination, folders: folders, locations: locations) else {
                throw CocoaError(.fileWriteUnknown)
            }
        }
        var result = data
        var records = data.records
        let fonts = URL(fileURLWithPath: LibraryScanner.realPath(locations.userFonts.path), isDirectory: true)
        var reserved = Set<String>()
        var destinations = [String: URL]()
        for path in records.inPlace.union(records.temporary.keys) where shared(path) {
            let folder = records.temporary[path] == nil ? fonts : locations.support.appendingPathComponent("Temporary Fonts")
            let source = Self.url(path)
            let target = folder.appendingPathComponent(source.lastPathComponent)
            destinations[path] = Self.exists(target.path) || !reserved.insert(target.path.lowercased()).inserted
                ? folder.appendingPathComponent(UUID().uuidString).appendingPathExtension(source.pathExtension) : target
        }
        var pending = ActivationRecords()
        pending.transfer = records.transfer
        pending.office = records.office.filter { shared($0.key) || data.pendingShare != nil }
        pending.temporary = records.temporary.filter { shared($0.key) }
        let expected = Dictionary(uniqueKeysWithValues: destinations.keys.compactMap { path in
            (pending.office[path]?.digest ?? SharedFontStamp(path)?.digest).map { (path, $0) }
        })
        for (path, record) in pending.temporary where record.session == Self.currentSession() {
            if let digest = expected[path], let folder = destinations[path]?.deletingLastPathComponent() {
                destinations[path] = folder.appendingPathComponent(Self.temporaryName(digest, for: Self.url(path)))
            }
        }
        result.departure = LibraryDeparture(roots: roots, records: pending, destinations: destinations, expected: expected, offer: data.pendingShare)
        let released = pending.office.compactMap { path, copy -> OfficeCopy? in
            guard shared(path), copy.made == true, copy.origin != nil, copy.owns(copy.path, in: locations.userFonts) else { return nil }
            return copy
        }
        if !released.isEmpty { result.departure?.released = released }
        records.transfer = nil
        records.office = records.office.filter { !shared($0.key) }
        records.inPlace = records.inPlace.filter { !shared($0) }
        records.temporary = records.temporary.filter { !shared($0.key) }
        records.copiedSources = records.copiedSources?.intersection(records.inPlace)
        records.installedCopies = records.installedCopies.filter { !shared($0.key) && !shared($0.value) }
        records.appFolderOrigins = records.appFolderOrigins.filter { !shared($0.key) && !shared($0.value) }
        records.sharedActivations.removeAll()
        records.unsettled = records.unsettled.filter { !shared($0.key) && $0.value.activeClick == nil && !$0.value.after.contains(where: shared) }
        result.records = records
        result.pendingShare = nil
        result.shareLocation = nil
        result.fontLibraryPath = destination.path
        result.installsIntoFontLibrary = true
        result.syncCommit = nil
        return result
    }

    @concurrent public func detaching(_ data: UserData, from root: String, retry: Bool = false,
                                       saveCopies: @MainActor @Sendable (LibraryDeparture) async -> Bool = { _ in true }) async throws -> UserData {
        var result = try await beginDeparture(data, from: root)
        guard var plan = result.departure, !plan.finished else { return result }
        guard await finishTransfer(records: plan.records, departing: plan.roots) else { throw CocoaError(.fileWriteUnknown) }
        if let offer = plan.offer {
            guard await finishSharing(offer, records: plan.records) != nil else { throw CocoaError(.fileWriteUnknown) }
        }
        try JoinOffer.checkpoint("transfer")
        if let folder = result.fontLibrary?.url {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        for path in plan.roots {
            try OfficeCopy.releaseShared(in: locations, root: path, records: plan.records)
        }
        let session = Self.currentSession()
        var verified = [String: OfficeCopy]()
        for (path, target) in plan.destinations {
            let temporary = plan.records.temporary[path]
            if let temporary, temporary.session != session || !registrar.isActive(Self.url(path), scope: .session) && !registrar.isActive(target, scope: .session) {
                plan.destinations[path] = nil
                continue
            }
            if let copy = plan.verified?[path] {
                if copy.owns(copy.path) || !Self.isAbsent(copy.path) && SharedFontStamp(copy.path) == nil {
                    verified[path] = copy
                    continue
                }
            }
            let source = Self.url(path)
            let activeCopy = plan.records.office[path].flatMap { copy in
                temporary == nil && isInsideUserFonts(copy.path) && copy.matchesContents(copy.path) && isOn(copy.path) ? copy : nil
            }
            let current = activeCopy == nil ? SharedFontStamp(path) : nil
            let expected = activeCopy?.digest ?? current?.digest ?? plan.expected?[path]
            var local = target
            if let temporaryDigest = expected, temporary != nil {
                local = target.deletingLastPathComponent().appendingPathComponent(Self.temporaryName(temporaryDigest, for: source))
                plan.destinations[path] = local
            }
            if temporary == nil, let copy = plan.records.office[path], isInsideUserFonts(copy.path),
               copy.digest == expected, copy.matchesContents(copy.path) {
                local = Self.url(copy.path)
            } else if let expected, SharedFontStamp(local.path)?.digest == expected {
                plan.destinations[path] = local
            } else if Self.diskIsThere(path), Self.isAbsent(path),
                      Self.isAbsent(source.deletingLastPathComponent().appendingPathComponent(".\(source.lastPathComponent).icloud").path),
                      plan.roots.contains(where: { path.hasPrefix($0 + "/") && (retry && Self.isAbsent($0) || FileManager.default.isReadableFile(atPath: $0)) }) {
                plan.destinations[path] = nil
                plan.missing = (plan.missing ?? 0) + 1
                continue
            } else {
                guard let current else { continue }
                if Self.exists(local.path) {
                    guard temporary == nil else { continue }
                    local = Self.uniqueURL(for: target.lastPathComponent, in: target.deletingLastPathComponent())
                    plan.destinations[path] = local
                }
                do { try keepCopy(source, at: local, digest: current.digest) } catch { continue }
            }
            guard let stamp = SharedFontStamp(local.path), stamp.digest == expected,
                  current == nil || SharedFontStamp.Attributes(path) == current?.attributes,
                  UserDataStore.syncToDisk(local), UserDataStore.syncDirectory(local.deletingLastPathComponent()) else { continue }
            verified[path] = OfficeCopy(path: local.path, stamp: stamp)
        }
        plan.verified = verified
        guard await saveCopies(plan) else { throw CocoaError(.fileWriteUnknown) }
        result.departure = plan
        var pending = plan.destinations
        for (path, copy) in verified {
            let temporary = plan.records.temporary[path]
            let scope: CTFontManagerScope = temporary == nil ? .persistent : .session
            let original = Self.url(path)
            let local = Self.url(copy.path)
            do {
                guard copy.owns(local.path) else { continue }
                if !registrar.isActive(local, scope: scope) {
                    guard await registerAndConfirm([local.path], scope: scope).isEmpty else { throw CocoaError(.fileWriteUnknown) }
                }
                guard registrar.isActive(local, scope: scope), copy.owns(local.path) else { throw CocoaError(.fileWriteUnknown) }
                if registrar.isActive(original, scope: scope) {
                    _ = await registrar.unregister([original], scope: scope)
                    guard !registrar.isActive(original, scope: scope) else { throw CocoaError(.fileWriteUnknown) }
                }
                if let temporary { result.records.temporary[local.path] = temporary }
                pending[path] = nil
            } catch { continue }
        }
        result.departure?.destinations = pending
        guard pending.isEmpty else { throw LibraryDeparture.Incomplete(data: result) }
        result.departure?.finished = true
        return result
    }

    @concurrent public func reclaim(_ released: [OfficeCopy], in root: URL, records: ActivationRecords) async -> (ActivationRecords, [OfficeCopy]) {
        var next = records
        var waiting = [OfficeCopy]()
        var taken = Set(records.office.values.map(\.path))
        let eligible = released.filter { copy in
            guard copy.made == true, !taken.contains(copy.path), !Self.isAbsent(copy.path),
                  records.temporary[copy.path] == nil else { return false }
            guard let local = SharedFontStamp(copy.path) else { waiting.append(copy); return false }
            return local.attributes.inode == copy.inode && local.attributes.volume == copy.volume &&
                local.attributes.modified == copy.modified && local.digest == copy.digest &&
                registrar.isActive(Self.url(copy.path), scope: .persistent)
        }
        let paths = Set(eligible.map(\.path))
        guard !paths.isEmpty else { return (records, waiting) }
        guard let offer = try? JoinOffer(paths: paths, former: nil, root: root, active: paths) else { return (records, waiting + eligible) }
        for copy in eligible {
            let path = copy.path
            guard let source = offer.matches[path] else {
                if offer.waiting || offer.readFailure == true { waiting.append(copy) }
                continue
            }
            guard next.office[source] == nil, !taken.contains(path), next.temporary[source] == nil,
                  registrar.isActive(Self.url(path), scope: .persistent) else { continue }
            guard let restored = copy.reclaim(source: source, locations: locations) else { waiting.append(copy); continue }
            taken.insert(path)
            next.inPlace.remove(path)
            next.inPlace.insert(source)
            next.office[source] = restored
        }
        return (next, waiting)
    }

    private func keepCopy(_ source: URL, at target: URL, digest: Data) throws {
        let fm = FileManager.default
        let folder = target.deletingLastPathComponent()
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        if !Self.exists(target.path) {
            guard SharedFontStamp.Attributes(source.path) != nil else { throw CocoaError(.fileReadUnknown) }
            let stage = folder.appendingPathComponent(".\(UUID().uuidString)")
            try fm.copyItem(at: source, to: stage)
            defer { try? fm.removeItem(at: stage) }
            guard SharedFontStamp(stage.path)?.digest == digest, Self.isIdenticalCopy(source.path, of: stage.path), UserDataStore.syncToDisk(stage),
                  Self.renameExclusively(stage.path, to: target.path) else { throw CocoaError(.fileWriteUnknown) }
        }
        guard Self.isIdenticalCopy(source.path, of: target.path), UserDataStore.syncDirectory(folder) else {
            throw CocoaError(.fileWriteUnknown)
        }
    }

    public func isTemporaryCopy(_ path: String) -> Bool {
        Self.url(path).deletingLastPathComponent().path == locations.support.appendingPathComponent("Temporary Fonts").path
    }

    public func clearTemporaryCopies(_ data: UserData) {
        let folder = locations.support.appendingPathComponent("Temporary Fonts")
        guard data.departure == nil, (try? folder.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false,
              let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return }
        for name in names {
            let path = folder.appendingPathComponent(name).path
            let stem = (name as NSString).deletingPathExtension
            guard stem.utf8.count == 64, stem.allSatisfy(\.isHexDigit), FontFormat.isFontFile(name),
                  data.records.temporary[path] == nil, !data.records.inPlace.contains(path),
                  let stamp = SharedFontStamp(path), Self.temporaryName(stamp.digest, for: Self.url(path)) == name,
                  !isOn(path), SharedFontStamp.Attributes(path) == stamp.attributes else { continue }
            try? FileManager.default.removeItem(atPath: path)
        }
    }

    public func endDepartingFonts(_ departure: LibraryDeparture) {
        var records = ActivationRecords()
        for (path, target) in departure.destinations {
            guard let temporary = departure.records.temporary[path], temporary.scope == .untilQuit else { continue }
            records.temporary[path] = temporary
            records.temporary[target.path] = temporary
        }
        _ = endUntilQuit(records)
    }
}

extension UserData {
    public mutating func forgetSync() {
        syncCommit = nil
        pendingShare = nil
        shareLocation = nil
        records.sharedActivations = [:]
    }

    public mutating func applyRemoval(_ detached: UserData) {
        records = detached.records
        departure = detached.departure
        pendingShare = detached.pendingShare
        shareLocation = detached.shareLocation
        fontLibraryPath = detached.fontLibraryPath
        installsIntoFontLibrary = detached.installsIntoFontLibrary
        syncCommit = nil
    }
}
