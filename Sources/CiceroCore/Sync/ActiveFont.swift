import Foundation

public struct ActiveFont: Hashable, Sendable {
    public let style: String
    public var on: Bool
    public let stamp: SyncStamp

    public enum Action: Sendable { case turnOn, turnOff, done }

    public func action(active: Bool, temporary: Bool) -> Action {
        if on { return active && !temporary ? .done : .turnOn }
        return temporary || !active ? .done : .turnOff
    }

    public func path(_ paths: Set<String>, active: Set<String>, chosen: String?) -> String? {
        let used = paths.intersection(active)
        if !used.isEmpty { return used.count == 1 ? used.first : nil }
        if let chosen { return paths.contains(chosen) ? chosen : nil }
        return paths.count == 1 ? paths.first : nil
    }

    public static func families(_ entries: [ActiveFont]) -> Int {
        Set(entries.map { $0.style.prefix { $0 != "\0" } }).count
    }

    public static func asks(_ families: Int, preference: Bool) -> Bool { preference && families > UserData.manyFamilies }
}

extension Library {
    public func downloadsForActivation(_ edits: [ActiveFont]) -> Set<String> {
        guard let online = onlineOnlyFiles[WatchedFolder.fontLibraryID], !online.isEmpty else { return [] }
        var paths = Set<String>()
        for edit in edits where edit.on {
            if let files = unavailableStyles[edit.style] { paths.formUnion(files) }
        }
        return paths.intersection(online)
    }
}

extension SyncState {
    var activeFonts: [ActiveFont] {
        entries.compactMap { key, entry in
            guard key.text.hasPrefix("active/"), entry.shown == "0" || entry.shown == "1" else { return nil }
            return ActiveFont(style: String(key.text.dropFirst(7)), on: entry.value == "1", stamp: entry.stamp)
        }
    }
}

extension StoredSync {
    var followsActive: Bool { isOn && !needsJoin && activeDisabled != true }

    mutating func resetActive() {
        seenActive = nil
        damagedBaseline = nil
        approvedActive = nil
        awaitingActive = nil
    }

    mutating func rememberQuestion(enabled: Bool) {
        guard seenActive != nil else { return }
        var requests = [ActiveFont]()
        for edit in session.state.activeFonts where edit.stamp.device != session.device && seenActive?[edit.style] != edit.stamp {
            if session.state.removed(edit.stamp.device) {
                seenActive?[edit.style] = edit.stamp
                approvedActive?[edit.style] = nil
            } else if edit.on && approvedActive?[edit.style] != edit.stamp {
                requests.append(edit)
            }
        }
        let ask = ActiveFont.asks(ActiveFont.families(requests), preference: enabled)
        var waiting = [String: SyncStamp]()
        for item in requests where ask || awaitingActive?[item.style] == item.stamp { waiting[item.style] = item.stamp }
        awaitingActive = waiting.isEmpty ? nil : waiting
    }

    mutating func baselineActive() {
        seenActive = Dictionary(uniqueKeysWithValues: session.state.activeFonts.map { ($0.style, $0.stamp) })
    }
}

extension SyncStore {
    public static func publishActive(_ edits: [String: Bool], at date: Date, stamp: SyncStamp? = nil, data: UserData, support: URL) -> Bool {
        guard case .session(_, var record) = load(for: data, support: support), record.followsActive,
              record.lastFolder == data.fontLibrary?.path else { return true }
        record.session.setActive(edits, at: date, stamp: stamp)
        return save(record, support: support)
    }
}

extension SyncStamp {
    func reserving(at date: Date) -> SyncStamp {
        let now = Int64(min(max(0, date.timeIntervalSince1970 * 1_000), Double(SyncFile.latestTime)))
        if now > time { return SyncStamp(time: now, count: 0, device: device) }
        if count < 1 << 30 { return SyncStamp(time: time, count: count + 1, device: device) }
        return SyncStamp(time: time + 1, count: 0, device: device)
    }
}

struct ActiveClick: Codable, Equatable, Sendable {
    let styles: Set<String>
    let date: Date
    var stamp: SyncStamp? = nil
}

public struct ActiveIntent: Sendable {
    private let date = Date()
    private var library: Library?
    private let stamp: SyncStamp?
    private let session: @Sendable () async -> SyncSession?
    private let publish: @MainActor @Sendable ([String: Bool], Date, SyncStamp?) async -> Bool
    private var styles = [String: Set<String>]()

    public func including(_ faces: [LibraryFace]) -> Self {
        var copy = self
        for row in faces { copy.styles[row.face.path, default: []].insert(SharedActivation.key(row.face)) }
        return copy
    }

    public init(service: LibrarySync, library: Library? = nil, publish: @escaping @MainActor @Sendable ([String: Bool], Date, SyncStamp?) async -> Bool) {
        self.library = library
        stamp = service.reserveActive(at: date)
        session = { await service.activeSession }
        self.publish = publish
    }

    public init(data: UserData, support: URL, publish: @escaping @MainActor @Sendable ([String: Bool], Date, SyncStamp?) async -> Bool) {
        if case .session(let current, _) = SyncStore.load(for: data, support: support) {
            stamp = current.activeClock.reserving(at: date)
            session = { current }
        } else {
            stamp = nil
            session = { nil }
        }
        self.publish = publish
    }

    func current(_ pending: [String: UnsettledEntry]) async -> [String: UnsettledEntry] {
        guard let session = await session() else { return pending }
        return pending.filter { $0.value.activeClick.map(session.accepts) ?? true }
    }

    static func paths(_ wishes: [String: UnsettledEntry], records: ActivationRecords, root: String) -> Set<String> {
        let moving = wishes.filter { $0.value.handoff && $0.key.hasPrefix(root + "/") }
        return Set(wishes.keys.filter { path in
            guard path.hasPrefix(root + "/"), let wish = wishes[path], !wish.handoff else { return false }
            return wish.wantOn ? !records.inPlace.contains(path) : records.temporary[path] == nil
        }).subtracting(moving.values.flatMap(\.after))
    }

    @concurrent func capture(_ wishes: [String: UnsettledEntry], records: ActivationRecords, engine: ActivationEngine) async -> [String: UnsettledEntry] {
        guard let root = engine.fontLibrary?.path else { return wishes }
        var result = wishes
        for path in Self.paths(wishes, records: records, root: root) where engine.isInFontLibrary(path) {
            let source = records.office[path]?.path ?? path
            let keys = styles[path] ?? Set(FontFileReader.faces(atPath: source).map(SharedActivation.key))
            if !keys.isEmpty { result[path]?.activeClick = ActiveClick(styles: keys, date: date, stamp: stamp) }
        }
        let external = wishes.filter { path, wish in
            !path.hasPrefix(root + "/") && !wish.handoff && engine.followsCopy(path, records: records) &&
                (wish.wantOn ? !records.inPlace.contains(path) : records.temporary[path] == nil)
        }
        guard !external.isEmpty else { return result }
        var bySize = [Int64: [String]]()
        var online = library?.onlineShared ?? [:]
        if library == nil, let bytes = try? Data(contentsOf: engine.locations.caches.appendingPathComponent("shared.cache")) {
            online = SharedFontStamp.decode(bytes) ?? [:]
        }
        var cached = [Data: [String]]()
        for (path, stamp) in online where engine.isInFontLibrary(path) {
            cached[stamp.digest, default: []].append(path)
        }
        if library == nil, let folder = engine.fontLibrary, let files = try? JoinOffer.files(in: folder) {
            for file in files {
                let path = folder.appendingPathComponent(file).path
                if let size = SharedFontStamp.Attributes(path)?.size { bySize[size, default: []].append(path) }
            }
        }
        for path in external.keys {
            let source = records.office[path]?.path ?? path
            guard let local = SharedFontStamp(source) else { continue }
            let keys = styles[path] ?? Set(FontFileReader.faces(atPath: source).map(SharedActivation.key))
            guard !keys.isEmpty else { continue }
            let candidates = library.map { index in Set(keys.flatMap { index.sharedPaths[$0] ?? [] }) } ?? Set(bySize[local.size] ?? [])
            let known = cached[local.digest]?.contains { path in
                guard let attributes = SharedFontStamp.Attributes(path, online: true) else { return false }
                return online[path]?.attributes.sameVersion(as: attributes) == true
            } == true
            guard known || candidates.contains(where: { engine.isInFontLibrary($0) && SharedFontStamp($0, previous: library?.sharedStamps[$0]) == local }) else { continue }
            result[path]?.activeClick = ActiveClick(styles: keys, date: date, stamp: stamp)
        }
        return result
    }

    func record(_ pending: [String: UnsettledEntry], result: SettleResult) async -> Bool {
        var batches = [Date: [String: Bool]]()
        var stamps = [Date: SyncStamp]()
        let stillOn = Set(pending.filter { !$0.value.wantOn && !result.confirmedOff.contains($0.key) }.flatMap { path, entry in
            let source = result.records.office[path]?.path ?? path
            let read = Reachability.isOnlineOnly(source) ? [] : FontFileReader.faces(atPath: source).map(SharedActivation.key)
            return (entry.activeClick?.styles ?? []).union(styles[path] ?? []).union(read)
        })
        for (path, entry) in pending {
            guard let click = entry.activeClick, !result.failed.contains(path),
                  (entry.wantOn ? result.confirmedOn : result.confirmedOff).contains(path) else { continue }
            stamps[click.date] = click.stamp
            for key in click.styles where entry.wantOn || !stillOn.contains(key) {
                if batches[click.date]?[key] != true { batches[click.date, default: [:]][key] = entry.wantOn }
            }
        }
        for (date, edits) in batches.sorted(by: { $0.key < $1.key }) {
            guard await publish(edits, date, stamps[date]) else { return false }
        }
        return true
    }
}

extension ActivationEngine {
    func followsCopy(_ path: String, records: ActivationRecords) -> Bool {
        guard !Self.isProtected(path), !isInInactiveFolder(path), !path.hasPrefix(locations.allUsersFonts.path + "/"),
              records.appFolderOrigins[path] == nil, WatchedFolder.detectAppName(forPath: path) == nil,
              !appFontFolders.contains(where: { path.hasPrefix($0.path + "/") }) else { return false }
        if isInsideUserFonts(path) { return true }
        var watched = false
        for folder in identityFolders where path.hasPrefix(folder.path + "/") {
            if folder.appName != nil || WatchedFolder.builtInIDs.contains(folder.id) { return false }
            watched = true
        }
        return watched
    }

    @concurrent public func releaseActive(_ path: String, records: ActivationRecords) async -> SettleResult {
        await releaseActive([path], records: records)
    }

    @concurrent public func releaseActive(_ paths: Set<String>, records: ActivationRecords) async -> SettleResult {
        let ready = paths.filter { records.temporary[$0] == nil && records.unsettled[$0] == nil }
        let refused = paths.subtracting(ready)
        guard !ready.isEmpty else { return SettleResult(records: records, failed: refused) }
        var copy = records
        copy.unsettled.merge(await UnsettledEntry.capture(ready, wantOn: false)) { _, new in new }
        var result = await settle(ready, records: copy)
        result.records.unsettled = records.unsettled
        result.failed.formUnion(refused)
        return result
    }
}

extension ActivationRecords {
    public mutating func cancelRestorations(_ styles: Set<String>) -> Set<String> {
        var waiting = Set<String>()
        for (path, item) in sharedActivations where item.temporary == nil && !item.faces.isDisjoint(with: styles) {
            if let deferred = item.waitingPath { waiting.insert(deferred) }
            sharedActivations[path] = nil
        }
        return waiting
    }
}

extension ActiveFont {
    public struct Match: Sendable {
        public let edits: [ActiveFont]
        public let faces: [LibraryFace]
        public let action: Action
        let digest: Data?
        var usedCopy = false
        public var path: String { faces[0].face.path }

        public func cancels(_ earlier: Self) -> Bool {
            path == earlier.path && digest == earlier.digest && action != earlier.action
        }

        func canUndo(records: ActivationRecords, engine: ActivationEngine) -> Bool {
            guard let digest, records.temporary[path] == nil, records.unsettled[path] == nil,
                  SharedFontStamp(path)?.digest == digest else { return false }
            let active = records.office[path]?.path ?? path
            guard active == path || SharedFontStamp(active)?.digest == digest else { return false }
            return engine.isOn(active) == (action == .turnOn)
        }
    }

    @concurrent public static func matches(_ edits: [ActiveFont], library: Library, versions: SharedVersions,
                                           records: ActivationRecords, engine: ActivationEngine) async -> [Match] {
        let groups = Dictionary(uniqueKeysWithValues: versions.groups.map { ($0.id, $0) })
        var found = [String: [ActiveFont]]()
        let active = library.activePaths.union(records.inPlace).union(records.office.keys)
        var missing = [String: Set<String>]()
        for (path, styles) in library.missingStyles where active.contains(path) && engine.isInFontLibrary(path) {
            for style in styles { missing[style, default: []].insert(path) }
        }
        let names = Set(edits.map { String($0.style.prefix { $0 != "\0" }) })
        var external = [String: Set<String>]()
        var localFaces = [String: [LibraryFace]]()
        for family in names.compactMap(library.family) {
            for face in family.faces {
                for row in [face] + face.copies.map(\.libraryFace) {
                    let path = row.face.path
                    guard active.contains(path), !engine.isInFontLibrary(path), row.app == nil, row.canDeactivate,
                          row.state.temporaryScope == nil, records.temporary[path] == nil,
                          engine.followsCopy(path, records: records) else { continue }
                    let key = SharedActivation.key(row.face)
                    let shared = (library.sharedPaths[key] ?? []).union(library.unavailableStyles[key] ?? [])
                    guard !shared.isEmpty, let stamp = SharedFontStamp(records.office[path]?.path ?? path),
                          shared.contains(where: { other in
                              if let cached = library.onlineShared[other], let current = SharedFontStamp.Attributes(other, online: true) {
                                  return cached == stamp && cached.attributes.sameVersion(as: current)
                              }
                              return library.sharedStamps[other] == stamp && SharedFontStamp(other, previous: stamp) == stamp
                          }) else { continue }
                    external[key, default: []].insert(path)
                    localFaces[path, default: []].append(face.copy(where: { $0.face.path == path }) ?? row)
                }
            }
        }
        var offline = Set<String>()
        for edit in edits {
            var paths = library.sharedPaths[edit.style] ?? []
            paths.formUnion(external[edit.style] ?? [])
            if !edit.on { paths.formUnion(missing[edit.style] ?? []) }
            let used = paths.intersection(active)
            if !edit.on, !used.isEmpty {
                let permanent = used.filter { records.temporary[$0] == nil }
                guard permanent.allSatisfy({ records.unsettled[$0] == nil }) else { continue }
                for path in permanent { found[path, default: []].append(edit) }
                if !permanent.isEmpty { continue }
            }
            let turningOffHere = !edit.on && !used.isEmpty
            if !turningOffHere && !library.unreadShared.isEmpty { continue }
            if !turningOffHere, let unavailable = library.unavailableStyles[edit.style] {
                guard edit.on, paths.isEmpty, unavailable.count == 1, let path = unavailable.first,
                      library.missingStyles[path]?.contains(edit.style) == true,
                      let copy = records.office[path], library.onlineShared[path]?.digest == copy.digest,
                      copy.canActivateOffline(path, in: engine.locations.userFonts) else { continue }
                paths.insert(path)
                offline.insert(path)
            }
            let group = groups[edit.style]
            guard let path = edit.path(paths, active: active, chosen: group?.chosen?.path),
                  group == nil || group?.chosen != nil || active.contains(path),
                  records.unsettled[path] == nil, engine.isInFontLibrary(path) || localFaces[path] != nil else { continue }
            found[path, default: []].append(edit)
        }
        let faces = Dictionary(grouping: library.versionFaces(at: Set(found.keys), includingCopies: true), by: { $0.face.path })
        var matches = [Match]()
        for (path, changes) in found {
            guard let edit = changes.max(by: { $0.stamp < $1.stamp }),
                  let rows = localFaces[path] ?? faces[path], !rows.isEmpty else { continue }
            if localFaces[path] != nil {
                guard !edit.on || engine.isOn(records.office[path]?.path ?? path) else { continue }
            } else if offline.contains(path) {
                guard let copy = records.office[path],
                      Set(FontFileReader.faces(atPath: copy.path).map(SharedActivation.key)) == library.missingStyles[path] else { continue }
            } else if edit.on || !active.contains(path) {
                guard let stamp = library.sharedStamps[path], SharedFontStamp(path, previous: stamp) == stamp,
                      Set(FontFileReader.faces(atPath: path).map(SharedActivation.key)) == library.sharedNames[path],
                      SharedFontStamp(path, previous: stamp) == stamp else { continue }
            }
            let registered = engine.isOn(records.office[path]?.path ?? path)
            let action = edit.action(active: registered || !edit.on && active.contains(path), temporary: records.temporary[path] != nil)
            let digest = action == .done ? nil : SharedFontStamp(records.office[path]?.path ?? path)?.digest
            matches.append(Match(edits: changes, faces: rows, action: action, digest: digest,
                                 usedCopy: records.office[path] != nil || records.copiedSources?.contains(path) == true))
        }
        return matches
    }
}
