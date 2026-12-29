import Foundation

public enum ActivationCleanup: Hashable, Sendable {
    case installed(path: String, origin: String)
    case failedInstall(path: String, source: String)
    case move(source: String, destination: String)
    case leftover(path: String, origin: String, destination: String)
}

public struct ActivationOutcome: Sendable {
    public var result: SettleResult
    public var saved: Bool
    public var cleaned: Set<ActivationCleanup> = []
    public var activatedByImport = 0
}

extension ActivationRecords {
    public var needsActivationRecovery: Bool {
        !unsettled.isEmpty || pendingOffice != nil || officePreference != nil
            || office.contains { path, copy in copy.origin.map { $0.path != path } == true }
    }

    func canMakeAvailable(_ path: String) -> Bool {
        inPlace.contains(path) && office[path] == nil && temporary[path] == nil && unsettled[path] == nil
    }
}

public enum ActivationRunner {
    @MainActor
    public static func makeAvailable(_ selected: Set<String>, removing: Bool = false, store: UserDataStore, engine: ActivationEngine,
                                     library: () -> Library, current: () -> UserData, publish: (UserData) -> Void,
                                     batchSize: Int = 64, cancelled: () -> Bool, progress: (Int) -> Void) async
        -> (failed: Set<String>, mixed: Set<String>, full: Set<String>, saved: Bool) {
        let paths = await Task.detached { selected.sorted() }.value
        var failed = Set<String>(), mixed = Set<String>(), full = Set<String>()
        for start in stride(from: 0, to: paths.count, by: batchSize) {
            guard !cancelled(), !Task.isCancelled else { break }
            let end = min(start + batchSize, paths.count)
            var batch = Set(paths[start..<end])
            var wishes: [String: UnsettledEntry]
            if removing {
                let lost = await engine.lostCopies(among: batch, records: current().records)
                guard await dropLostCopies(lost, store: store, engine: engine, current: current, publish: publish) else {
                    return (failed.union(lost), mixed, full, false)
                }
                failed.formUnion(lost.filter { current().records.office[$0] != nil })
                batch.subtract(lost)
                let on = batch.intersection(current().records.inPlace)
                wishes = await UnsettledEntry.capture(on, wantOn: true)
                wishes.merge(await UnsettledEntry.capture(batch.subtracting(on), wantOn: false)) { first, _ in first }
            } else {
                let plan = await engine.officeCandidates(in: library(), records: current().records, among: batch)
                mixed.formUnion(plan.mixed)
                full.formUnion(plan.full)
                wishes = await UnsettledEntry.capture(plan.paths, wantOn: true)
            }
            for path in wishes.keys { wishes[path]?.useCopy = !removing }
            guard !cancelled(), !Task.isCancelled else { break }
            if !wishes.isEmpty {
                let outcome = await run(wishes, store: store, engine: engine, current: current, publish: publish, onlyInPlace: !removing, sources: Set(wishes.keys))
                failed.formUnion(outcome.result.failed)
                guard outcome.saved else { return (failed, mixed, full, false) }
            }
            progress(end)
        }
        return (failed, mixed, full, true)
    }

    @MainActor
    private static func dropLostCopies(_ lost: Set<String>, store: UserDataStore, engine: ActivationEngine,
                                       current: () -> UserData, publish: (UserData) -> Void) async -> Bool {
        guard !lost.isEmpty else { return true }
        guard await store.prepareForActivation() else { return false }
        let before = current().records
        let dropped = await engine.dropCopies(lost, records: before)
        var data = current()
        for path in lost where dropped.office[path] == nil && data.records.office[path] == before.office[path] && data.records.unsettled[path] == nil {
            data.records.office[path] = nil
            data.records.inPlace.remove(path)
        }
        return await persist(data, store: store, current: current, publish: publish)
    }

    @MainActor
    private static func persist(_ snapshot: UserData, store: UserDataStore, current: () -> UserData, publish: (UserData) -> Void,
                                previous: ActivationRecords? = nil, wishes: [String: UnsettledEntry] = [:],
                                sessions: Set<String> = []) async -> Bool {
        let count = store.publicationCount
        publish(snapshot)
        store.save(snapshot)
        guard await store.flushDurably() else {
            if let previous, !sessions.isEmpty || store.publicationCount == count {
                var data = current()
                for path in wishes.keys where data.records.unsettled[path] == snapshot.records.unsettled[path] {
                    if wishes[path]?.latePromotion == true { data.records.inPlace.remove(path) }
                    data.records.unsettled[path] = previous.unsettled[path]
                }
                for path in sessions {
                    data.records.temporary[path] = previous.temporary[path]
                    data.records.unsettled[path] = previous.unsettled[path]
                }
                if sessions.isEmpty { data.records.pendingOffice = previous.pendingOffice }
                publish(data)
            }
            store.markReadOnly(String(localized: "Cicero couldn’t confirm the save. Check the disk and reopen Cicero before making more changes."))
            return false
        }
        return true
    }

    @MainActor
    public static func moveToTrash(_ plan: TrashPlan, store: UserDataStore, engine: ActivationEngine,
                                   current: () -> UserData, publish: (UserData) -> Void) async -> ActivationResult {
        func failure() -> ActivationResult {
            ActivationResult(records: current().records, succeeded: 0, failed: plan.paths,
                             message: store.isReadOnly ? store.readOnlyMessage : String(localized: "Couldn’t back up the setup. Check disk space and permissions."))
        }
        guard await store.prepareForActivation() else { return failure() }
        // If interrupted after unregistering, restore the active originals that still exist.
        let before = current().records
        let rollback = await engine.trashRollback(plan.paths, records: before)
        var snapshot = current()
        snapshot.records.unsettled.merge(rollback) { _, latest in latest }
        guard await persist(snapshot, store: store, current: current, publish: publish, previous: before, wishes: rollback) else { return failure() }
        var result = await engine.moveToTrash(plan, records: snapshot.records)
        var latest = current()
        let failed = Set(result.failed)
        for path in plan.paths where latest.records.unsettled[path] == snapshot.records.unsettled[path] {
            latest.records.unsettled[path] = failed.contains(path) ? before.unsettled[path] : nil
            latest.records.installedCopies[path] = result.records.installedCopies[path]
            latest.records.appFolderOrigins[path] = result.records.appFolderOrigins[path]
            latest.records.temporary[path] = result.records.temporary[path]
            latest.records.office[path] = result.records.office[path]
            if !result.records.inPlace.contains(path) { latest.records.inPlace.remove(path) }
        }
        result.records = latest.records
        if !(await persist(latest, store: store, current: current, publish: publish)) {
            result.message = store.readOnlyMessage
        }
        return result
    }

    @MainActor
    public static func reconcileLate(_ paths: Set<String>, activeInFonts: Set<String>, store: UserDataStore, engine: ActivationEngine,
                                     current: () -> UserData, publish: (UserData) -> Void) async -> Set<String> {
        let before = current().records
        let failed = await engine.reconcileLate(paths, records: before, activeInFonts: activeInFonts)
        let candidates = paths.filter {
            before.temporary[$0] != nil && !before.inPlace.contains($0) && before.office[$0] == nil
                && before.unsettled[$0] == nil && (failed.contains($0) || engine.isInsideFontsFolder($0))
        }
        guard !candidates.isEmpty else { return failed }
        let wishes = await engine.latePromotions(candidates)
        guard !wishes.isEmpty, await store.prepareForActivation() else { return failed.subtracting(candidates) }
        var data = current()
        var pending: [String: UnsettledEntry] = [:]
        for (path, entry) in wishes where data.records.temporary[path] == before.temporary[path]
            && !data.records.inPlace.contains(path) && data.records.office[path] == nil && data.records.unsettled[path] == nil {
            if !engine.isInsideFontsFolder(path) { data.records.inPlace.insert(path) }
            pending[path] = entry
            data.records.unsettled[path] = entry
        }
        guard !pending.isEmpty, await persist(data, store: store, current: current, publish: publish, previous: before, wishes: pending) else {
            return failed.subtracting(candidates)
        }
        func matches(_ path: String, _ records: ActivationRecords) -> Bool {
            records.temporary[path] == before.temporary[path] && records.unsettled[path] == pending[path]
                && records.inPlace.contains(path) == data.records.inPlace.contains(path) && records.office[path] == nil
        }
        var settling = current().records
        settling.unsettled = pending.filter { matches($0.key, settling) }
        let result = await engine.settle(records: settling)
        var latest = current()
        for path in settling.unsettled.keys where matches(path, latest.records) {
            latest.records.temporary[path] = result.records.temporary[path]
            if !result.records.inPlace.contains(path) { latest.records.inPlace.remove(path) }
            latest.records.unsettled[path] = result.records.unsettled[path]
        }
        _ = await persist(latest, store: store, current: current, publish: publish)
        return failed.subtracting(candidates)
    }

    private static func stage(_ wishes: [String: UnsettledEntry], in data: inout UserData, engine: ActivationEngine, office: Bool?, sources: Set<String>) {
        let previous = data.records
        data.records.unsettled.merge(wishes) { _, latest in latest }
        if let office { data.records.pendingOffice = office }
        for path in wishes.keys where data.records.unsettled[path]?.wantOn == true {
            let copied = previous.office[path] != nil
            let new = !previous.inPlace.contains(path) && !copied
            let wantsCopy = engine.forcedOffice ?? (copied && engine.officeChoice(path) != false || new && sources.contains(path))
            let useCopy = wishes[path]?.useCopy.map { $0 && (copied || engine.officeChoice(path) == nil || sources.contains(path)) } ?? office ?? wantsCopy
            data.records.unsettled[path]?.useCopy = useCopy
            if new, useCopy, office == nil, engine.forcedOffice == nil {
                data.records.unsettled[path]?.allowInPlace = true
            }
        }
    }

    @concurrent public static func prepareImport(_ wishes: [String: UnsettledEntry], in imported: UserData,
                                                 store: UserDataStore, engine: ActivationEngine, intent: ActiveIntent?) async -> UserData? {
        guard !wishes.isEmpty else { return imported }
        guard await store.prepareForActivation() else { return nil }
        var data = imported
        var target = engine
        target.identityFolders = imported.folders
        let sources = await target.officeSources(among: Set(wishes.keys)).fit
        let captured = await intent?.capture(wishes, records: data.records, engine: engine) ?? wishes
        stage(captured, in: &data, engine: target, office: nil, sources: sources)
        return data
    }

    @MainActor
    public static func run(_ wishes: [String: UnsettledEntry], store: UserDataStore, engine: ActivationEngine,
                           current: () -> UserData, publish: (UserData) -> Void,
                           office: Bool? = nil, cleanup: [ActivationCleanup] = [],
                           defaults: UserDefaults? = nil, recovering: Bool = false, intent: ActiveIntent? = nil, publishedImport: Bool = false, staleOfficeOrigins: Set<String> = [], onlyInPlace: Bool = false, sources: Set<String>? = nil,
                           progress: (@Sendable (Int, Int) -> Void)? = nil) async -> ActivationOutcome {
        var wishes = wishes
        var data = current()
        func failure() -> ActivationOutcome {
            let paths = recovering ? Set(data.records.unsettled.keys) : Set(wishes.keys)
            let message = store.isReadOnly ? store.readOnlyMessage : String(localized: "Couldn’t back up the setup. Check disk space and permissions.")
            return ActivationOutcome(result: SettleResult(records: data.records, failed: paths, message: message), saved: false)
        }
        func save(_ snapshot: UserData, previous: ActivationRecords? = nil) async -> Bool {
            let saved = await persist(snapshot, store: store, current: current, publish: publish, previous: previous, wishes: wishes)
            if !saved { data = current() }
            return saved
        }
        guard !store.isReadOnly else { return failure() }
        if recovering || !staleOfficeOrigins.isEmpty, !data.records.office.isEmpty {
            let previous = data.records.office
            let repairs = await engine.relocatedCopies(previous, stale: staleOfficeOrigins)
            data = current()
            var changed = false
            for (path, copy) in repairs where data.records.office[path] == previous[path] {
                data.records.office[path] = copy
                changed = true
            }
            if changed {
                guard await save(data) else { return failure() }
                data = current()
            }
        }
        if let preference = data.records.officePreference, let defaults {
            defaults.set(preference, forKey: "office.enabled")
            data.records.officePreference = nil
            guard await save(data) else { return failure() }
            data = current()
        }
        if publishedImport {
            guard await store.flushDurably() else {
                store.markReadOnly(String(localized: "Cicero couldn’t confirm the save. Check the disk and reopen Cicero before making more changes."))
                return failure()
            }
        } else if !wishes.isEmpty || office != nil {
            guard await store.prepareForActivation() else { return failure() }
            data = current()
            if onlyInPlace {
                wishes = wishes.filter { data.records.canMakeAvailable($0.key) }
                guard !wishes.isEmpty else { return ActivationOutcome(result: SettleResult(records: data.records), saved: true) }
            }
            if let intent {
                wishes = await intent.capture(wishes, records: data.records, engine: engine)
                data = current()
            }
            let turningOn = wishes.filter { $0.value.wantOn && ($0.value.useCopy == true || !data.records.inPlace.contains($0.key)) }
            let sources = if let sources { sources } else { await engine.officeSources(among: Set(turningOn.keys)).fit }
            data = current()
            let previous = data.records
            stage(wishes, in: &data, engine: engine, office: office, sources: sources)
            guard await save(data, previous: previous) else { return failure() }
        }
        let pending = recovering ? data.records.unsettled : data.records.unsettled.filter { wishes[$0.key] != nil }
        guard !pending.isEmpty || data.records.pendingOffice != nil else {
            return ActivationOutcome(result: SettleResult(records: data.records), saved: true)
        }
        var settling = data.records
        if let intent { settling.unsettled = await intent.current(pending) }
        else { settling.unsettled = pending }
        for (path, entry) in pending where entry.refresh == true && wishes[path] == nil {
            settling.unsettled[path]?.retry = true
        }
        let inactive = publishedImport ? await engine.inactiveImportTargets(settling) : []
        var result = await engine.settle(records: settling, progress: progress)
        if let intent, !(await intent.record(pending, result: result)) { return failure() }
        var merged = current()
        for (path, entry) in pending where merged.records.unsettled[path] == entry {
            if result.records.inPlace.contains(path) { merged.records.inPlace.insert(path) }
            else { merged.records.inPlace.remove(path) }
            if entry.trashRollback == true && !result.failed.contains(path) && !result.confirmedOn.contains(path) {
                merged.records.installedCopies[path] = nil
                merged.records.appFolderOrigins[path] = nil
            }
            merged.records.office[path] = result.records.office[path]
            merged.records.temporary[path] = result.records.temporary[path]
            merged.records.unsettled[path] = result.records.unsettled[path]
        }
        if let office = data.records.pendingOffice {
            merged.records.officePreference = Task.isCancelled ? nil : office
            merged.records.pendingOffice = nil
        }
        merged.forgetInstalledAddedFiles()
        result.records = merged.records
        guard await save(merged) else { return failure() }
        let cleaned = await engine.cleanConfirmed(cleanup, result: result, pending: pending)
        var latest = current()
        if let preference = latest.records.officePreference, let defaults {
            defaults.set(preference, forKey: "office.enabled")
            latest.records.officePreference = nil
        }
        for case let .installed(path, origin) in cleaned where latest.records.installedCopies[path] == origin {
            latest.records.installedCopies[path] = nil
        }
        if latest.records != current().records, !(await save(latest)) { return failure() }
        result.records = latest.records
        return ActivationOutcome(result: result, saved: true, cleaned: cleaned,
                                 activatedByImport: inactive.intersection(result.confirmedOn).count)
    }
}

extension ActivationEngine {
    @concurrent
    public func putBackWishes(on: Set<String>, off: Set<String>, earlier: ActivationRecords, current: ActivationRecords) async -> [String: UnsettledEntry] {
        let returning = on.filter { earlier.inPlace.contains($0) || earlier.office[$0] != nil || isInsideFontsFolder($0) || !isOn($0) }
        var wishes = await UnsettledEntry.capture(returning, wantOn: true, restoring: earlier, current: current)
        wishes.merge(await UnsettledEntry.capture(off.subtracting(on), wantOn: false)) { first, _ in first }
        return wishes
    }

    @concurrent
    fileprivate func trashRollback(_ paths: [String], records: ActivationRecords) async -> [String: UnsettledEntry] {
        let active = paths.filter { records.temporary[$0] == nil && (records.inPlace.contains($0)
            || isInsideUserFonts($0) && registrar.isActive(Self.url($0), scope: .persistent)) }
        var wishes = await UnsettledEntry.capture(Set(active), wantOn: true, restoring: records)
        for path in active {
            wishes[path]?.trashRollback = true
        }
        return wishes
    }

    @concurrent
    func cleanConfirmed(_ cleanup: [ActivationCleanup], result: SettleResult, pending: [String: UnsettledEntry]) async -> Set<ActivationCleanup> {
        var done = Set<ActivationCleanup>()
        var shared: Bool?
        func canRemove(_ path: String) -> Bool {
            guard isInFontLibrary(path), let fontLibrary else { return true }
            if shared == nil { shared = syncing || SyncPlace.isShared(fontLibrary, ownFile: ownSyncFile) }
            return shared == false
        }
        for action in cleanup {
            switch action {
            case let .installed(path, origin):
                guard canRemove(path), result.confirmedOff.contains(path), result.records.installedCopies[path] == origin,
                      !registrar.isActive(Self.url(path)), await cancelTurningOff([path]), Self.trashVerifiedDuplicate(path, keeping: origin, trash: didTrash) else { continue }
            case let .failedInstall(path, source):
                guard result.failed.contains(path), !registrar.isActive(Self.url(path)),
                      Self.removeVerifiedDuplicate(path, keeping: source) else { continue }
            case let .move(source, destination):
                guard canRemove(source), result.confirmedOn.contains(destination), await cancelTurningOff([source]), Self.removeVerifiedDuplicate(source, keeping: destination) else { continue }
            case let .leftover(path, origin, destination):
                guard canRemove(path), result.confirmedOff.contains(path), let entry = pending[path], entry.volumeUUID != nil,
                      Self.matchesUnsettledSource(path, entry: entry), !registrar.isActive(Self.url(path)) else { continue }
                if let from = pending[origin], from.handoff {
                    guard result.confirmedOff.contains(origin), from.after.contains(destination), from.volumeUUID != nil,
                          Self.matchesUnsettledSource(origin, entry: from), !registrar.isActive(Self.url(origin)),
                          Self.isIdenticalCopy(origin, of: destination), pending[destination]?.wantOn == true else { continue }
                }
                if let to = pending[destination], to.wantOn {
                    guard result.confirmedOn.contains(destination), to.volumeUUID != nil,
                          Self.matchesUnsettledSource(destination, entry: to),
                          registrar.isActive(Self.url(result.records.office[destination]?.path ?? destination), scope: .persistent) else { continue }
                }
                guard await cancelTurningOff([path]), Self.trashVerifiedDuplicate(path, keeping: destination, trash: didTrash) else { continue }
            }
            done.insert(action)
        }
        return done
    }
}

extension ActivationRunner {
    @MainActor
    public static func change(_ faces: [LibraryFace], on: Bool, restoring earlier: ActivationRecords? = nil, intent: ActiveIntent? = nil, store: UserDataStore, engine: ActivationEngine,
                              current: () -> UserData, publish: (UserData) -> Void) async -> ActivationResult {
        let before = current().records
        let capture = on ? nil : await engine.captureVersions(faces, records: before)
        let plan = await engine.planChange(faces, on: on, records: before, restoring: earlier)
        let outcome = await run(plan.wishes, store: store, engine: engine, current: current, publish: publish, intent: intent)
        let settled = outcome.result
        let done = on ? settled.confirmedOn : settled.confirmedOff
        var result = ActivationResult(records: current().records, succeeded: done.count, failed: settled.failed.sorted(), message: settled.message)
        guard outcome.saved else { return result }
        result.switched = plan.switched
        var separate = plan.separate
        if on, engine.installsIntoFontLibrary, !separate.isEmpty {
            let parked = Set(separate.map(\.face.path).filter { before.appFolderOrigins[$0] == nil && engine.isInInactiveFolder($0) })
            if !parked.isEmpty {
                separate.removeAll { parked.contains($0.face.path) }
                let moved = await install(parked.sorted(), moving: true, intent: intent, store: store, engine: engine, current: current, publish: publish)
                result.records = moved.records
                result.succeeded += moved.succeeded
                result.failed += moved.failed
                result.placed = moved.placed
                result.message = [result.message, moved.message].filter { !$0.isEmpty }.joined(separator: ". ")
            }
        }
        for (path, origin) in plan.origins { result.records.installedCopies[path] = origin }
        if !separate.isEmpty {
            let other = on ? await engine.activate(separate, method: .inPlace, records: result.records)
                : await engine.deactivate(separate, records: result.records)
            result.records = other.records
            result.succeeded += other.succeeded
            result.failed += other.failed
            result.keptNote = other.keptNote
            if result.message.isEmpty { result.message = other.message }
        }
        if let capture, !capture.isEmpty {
            let moved = result.records.appFolderOrigins.filter { before.appFolderOrigins[$0.key] == nil }.map { ($0.value, $0.key) }
            await engine.rememberVersions(capture, confirmed: done.union(separate.map(\.face.path)).subtracting(result.failed),
                                          moved: Dictionary(moved, uniquingKeysWith: { first, _ in first }))
        }
        if result.failed.isEmpty && settled.message.isEmpty && result.placed.isEmpty {
            if let names = FontNames.describe(faces) {
                result.message = on ? String(localized: "\(names) activated") : String(localized: "\(names) deactivated")
            } else {
                result.message = on ? String(localized: "Activated") : String(localized: "Deactivated")
            }
        }
        return result
    }
}

extension ActivationEngine {
    public func splitActivation(_ faces: [LibraryFace], on: Bool, records: ActivationRecords)
        -> (permanent: [LibraryFace], separate: [LibraryFace]) {
        var permanent: [LibraryFace] = [], separate: [LibraryFace] = []
        for face in faces where !face.isAdobeFonts {
            let path = face.face.path
            let moved = records.appFolderOrigins[path] != nil
            let parked = on && isInInactiveFolder(path) && !records.inPlace.contains(path) && records.temporary[path] == nil
            if on ? (moved || parked) : ((face.app != nil && !moved) || face.state.temporaryScope != nil) {
                separate.append(face)
            } else { permanent.append(face) }
        }
        return (permanent, separate)
    }

    @concurrent
    fileprivate func planChange(_ faces: [LibraryFace], on: Bool, records: ActivationRecords, restoring earlier: ActivationRecords?) async
        -> (wishes: [String: UnsettledEntry], separate: [LibraryFace], switched: [FaceID: String], origins: [String: String]) {
        var resolved = records
        let plan = on ? resolveActivationTargets(faces, records: &resolved) : (targets: faces, versions: faces, switched: [:])
        let (permanent, separate) = splitActivation(plan.targets, on: on, records: resolved)
        var wishes = await UnsettledEntry.capture(Set(permanent.map(\.face.path)), wantOn: on, restoring: earlier, current: records)
        if on, let earlier {
            for path in wishes.keys where !earlier.inPlace.contains(path) && !records.inPlace.contains(path) && earlier.office[path] == nil && earlier.copiedSources?.contains(path) != true {
                wishes[path]?.useCopy = nil
            }
        }
        let origins = resolved.installedCopies.filter { records.installedCopies[$0.key] != $0.value }
        return (wishes, separate, plan.switched, origins)
    }
}

extension UnsettledEntry {
    @concurrent
    public static func capture(_ paths: Set<String>, wantOn: Bool, restoring earlier: ActivationRecords? = nil,
                               current: ActivationRecords? = nil) async -> [String: Self] {
        Dictionary(uniqueKeysWithValues: Array(paths).concurrentMap { path in
            var entry = capture(path, wantOn: wantOn)
            if wantOn, let earlier {
                let records = current.flatMap { $0.inPlace.contains(path) ? $0 : nil } ?? earlier
                entry.useCopy = records.office[path] != nil || records.copiedSources?.contains(path) == true
            }
            return (path, entry)
        })
    }
}

extension ActivationRunner {
    @MainActor
    public static func switchVersions(_ switches: [CopySwitch], trashingCopies: Bool, store: UserDataStore, engine: ActivationEngine,
                                      current: () -> UserData, publish: (UserData) -> Void, temporarily: Bool = false) async -> ActivationResult {
        let before = current().records
        let targets = Set(switches.compactMap { $0.target?.face.path })
        let permanent = Set(switches.filter { !temporarily || $0.replacesPermanent }.compactMap { $0.target?.face.path })
        let untilQuit = targets.subtracting(permanent)
        var dependencies: [String: Set<String>] = [:], sessions: [String: Set<String>] = [:], cleanup = Set<ActivationCleanup>()
        for change in switches {
            let required = [change.target?.face.path].compactMap { $0 }
            for other in change.others where !other.isAdobeFonts && !targets.contains(other.face.path) {
                let path = other.face.path
                if other.state.temporaryScope != nil {
                    sessions[path, default: []].formUnion(required)
                    continue
                }
                dependencies[path, default: []].formUnion(required)
                if trashingCopies, !engine.isInFontLibrary(path), let origin = before.installedCopies[path], other.otherCopies.contains(origin) {
                    cleanup.insert(.installed(path: path, origin: origin))
                }
            }
        }
        var wishes = await UnsettledEntry.capture(permanent, wantOn: true)
        for (path, var entry) in await UnsettledEntry.capture(Set(dependencies.keys), wantOn: false) {
            entry.after = dependencies[path]?.sorted() ?? []
            wishes[path] = entry
        }
        let outcome = await run(wishes, store: store, engine: engine, current: current, publish: publish, cleanup: Array(cleanup))
        let result = outcome.result
        var failed = result.failed.subtracting(result.skipped)
        var on = result.confirmedOn
        if outcome.saved, !sessions.isEmpty || !untilQuit.isEmpty {
            guard await store.prepareForActivation() else {
                return ActivationResult(records: current().records, succeeded: on.count,
                                        failed: Array(failed.union(untilQuit).union(sessions.keys)),
                                        message: String(localized: "Couldn’t back up the setup. Check disk space and permissions."))
            }
            let ready = await engine.cancelTurningOff(untilQuit, untilQuit: true)
            let refused = ready ? await engine.registerAndConfirm(Array(untilQuit), scope: .session) : untilQuit
            failed.formUnion(refused)
            on.formUnion(untilQuit.subtracting(refused))
            let release = sessions.compactMap { $0.value.isSubset(of: on) ? $0.key : nil }
            let stuck = await engine.endSessionRegistrations(release)
            failed.formUnion(stuck)
            let released = Set(release).subtracting(stuck)
            let retained = Set(released.flatMap { sessions[$0] ?? [] })
            let undo = Set(stuck.flatMap { sessions[$0] ?? [] }).intersection(untilQuit).subtracting(retained).subtracting(before.temporary.keys)
            let stillOn = await engine.endSessionRegistrations(Array(undo))
            on.subtract(undo.subtracting(stillOn))
            failed.formUnion(stillOn)
            let activated = on.intersection(untilQuit)
            let confirmedSessions = await Task.detached(priority: .userInitiated) {
                var records = ActivationRecords()
                let session = ActivationEngine.currentSession()
                for path in activated { records.temporary[path] = TemporaryRecord(scope: .untilQuit, session: session) }
                engine.verifyDisabledSessions(Array(activated), records: &records)
                return records.temporary
            }.value
            var latest = current()
            let prior = latest.records
            for path in released { latest.records.temporary[path] = nil }
            for path in activated {
                latest.records.unsettled[path] = nil
                latest.records.temporary[path] = confirmedSessions[path]
            }
            if !(await persist(latest, store: store, current: current, publish: publish, previous: prior, sessions: activated.union(released))) {
                _ = await engine.endSessionRegistrations(Array(activated.subtracting(prior.temporary.keys)))
                _ = await engine.registerAndConfirm(Array(released), scope: .session)
                return ActivationResult(records: current().records, succeeded: result.confirmedOn.count,
                                        failed: Array(failed.union(untilQuit).union(sessions.keys)), message: store.readOnlyMessage)
            }
        } else if !outcome.saved { failed.formUnion(untilQuit); failed.formUnion(sessions.keys) }
        let message = outcome.saved && !failed.isEmpty && result.message.isEmpty ? ActivationEngine.message("Switched", "switch", succeeded: on.count, failed: failed.count) : result.message
        return ActivationResult(records: current().records, succeeded: on.count, failed: failed.sorted(), message: message)
    }

    @MainActor
    public static func publishFirst(_ staged: ActivationEngine.FirstImport, destination: URL, store: UserDataStore,
                                    engine: ActivationEngine, current: () -> UserData, publish: (UserData) -> Void) async throws -> String {
        var changed = current()
        let previous = changed.fontLibraryPath
        let enabled = changed.installsIntoFontLibrary
        changed.fontLibraryPath = destination.path
        changed.installsIntoFontLibrary = true
        guard await persist(changed, store: store, current: current, publish: publish),
              current().fontLibrary?.path == destination.path else {
            await engine.discardFirstImport(staged)
            throw CocoaError(.fileWriteUnknown)
        }
        do {
            return try await engine.publishFirstImport(staged)
        } catch let stop as SettleHookAbort {
            throw stop
        } catch {
            var latest = current()
            if latest.fontLibrary?.path == destination.path {
                latest.fontLibraryPath = previous
                latest.installsIntoFontLibrary = enabled
                _ = await persist(latest, store: store, current: current, publish: publish)
            }
            throw error
        }
    }

    static func retainedSources(_ placed: [String: String], cleaned: Set<ActivationCleanup>) -> Set<String> {
        Set(placed.compactMap { source, destination in
            source == destination || cleaned.contains(.move(source: source, destination: destination)) ? nil : source
        })
    }

    @MainActor
    public static func install(_ paths: [String], moving: Bool, first: String? = nil, intent: ActiveIntent? = nil, store: UserDataStore, engine: ActivationEngine,
                               progress: (@MainActor @Sendable (Int, Int) -> Void)? = nil, current: () -> UserData, publish: (UserData) -> Void) async -> ActivationResult {
        guard await store.prepareForActivation() else {
            return ActivationResult(records: current().records, succeeded: 0, failed: paths, message: String(localized: "Couldn’t back up the setup before installing fonts."))
        }
        let placement = await engine.placeForInstall(paths, progress: progress)
        let wishes = await UnsettledEntry.capture(Set(placement.placed.values), wantOn: true)
        var cleanup: [ActivationCleanup] = []
        for (source, path) in placement.placed {
            if moving { cleanup.append(.move(source: source, destination: path)) }
            if placement.new.contains(path) || path == first { cleanup.append(.failedInstall(path: path, source: source)) }
        }
        let outcome = await run(wishes, store: store, engine: engine, current: current, publish: publish, cleanup: cleanup, intent: intent)
        let placed = placement.placed.filter { outcome.result.confirmedOn.contains($0.value) }
        let retained = moving ? retainedSources(placed, cleaned: outcome.cleaned) : []
        let failed = paths.filter { placed[$0] == nil }
        let message = await Task.detached {
            let installed = placed.filter { !retained.contains($0.key) }.map(\.value)
            var detail = outcome.saved && outcome.result.message.isEmpty
                ? installed.isEmpty && failed.isEmpty ? "" : ActivationEngine.installMessage(placed: installed, failed: failed)
                : outcome.result.message
            if !retained.isEmpty {
                let families = FontNames.fonts(inFiles: retained.compactMap { placed[$0] }).map(\.family)
                let names = FontNames.describe(families: families) ?? (retained.count == 1
                    ? String(localized: "1 font") : String(localized: "\(retained.count.plain) fonts"))
                let copies = retained.count == 1 ? String(localized: "Copied \(names). The original couldn’t be moved.")
                    : String(localized: "Copied \(names). The originals couldn’t be moved.")
                detail = [detail, copies].filter { !$0.isEmpty }.joined(separator: ". ")
            }
            return detail
        }.value
        var result = ActivationResult(records: current().records, succeeded: placed.count - retained.count, failed: failed, message: message)
        result.placed = placed
        result.retainedSources = retained
        return result
    }
}

extension ActivationRunner {
    @concurrent
    public static func importPlan(targets: Set<String>, outgoing: Set<String>, placed: [String: String], installedOff: Set<String> = [], leftovers: [String: String] = [:], known: Set<String> = [], library: Library? = nil) async
        -> (wishes: [String: UnsettledEntry], cleanup: [ActivationCleanup], skipped: Set<String>) {
        var targets = targets
        if let library, !outgoing.isEmpty {
            let takingOver = Set(outgoing.compactMap { placed[$0] }).subtracting(targets)
            if !takingOver.isEmpty {
                targets.formUnion(library.faces(inFiles: takingOver).filter(\.canActivate).map(\.face.path))
            }
        }
        var wishes = await UnsettledEntry.capture(targets, wantOn: true)
        var cleanup: [ActivationCleanup] = [], skipped = Set<String>()
        let off = installedOff.subtracting(targets).subtracting(outgoing)
        wishes.merge(await UnsettledEntry.capture(off, wantOn: false)) { first, _ in first }
        let origins = outgoing.subtracting(targets)
        for (path, var entry) in await UnsettledEntry.capture(origins, wantOn: false) {
            guard let target = placed[path], targets.contains(target), path != target else {
                skipped.insert(path)
                continue
            }
            entry.handoff = true
            entry.after = [target]
            wishes[path] = entry
        }
        for (path, origin) in leftovers where FontFormat.isFontFile(path) {
            guard !skipped.contains(origin), !targets.contains(path),
                  let target = placed[origin] ?? (known.contains(origin) ? origin : nil),
                  path != target, ActivationEngine.isIdenticalCopy(path, of: target),
                  OfficeCopy.volumeUUID(for: target) != nil else { continue }
            let entry = UnsettledEntry.capture(path, wantOn: false, after: targets.contains(target) ? [target] : [])
            guard entry.volumeUUID != nil else { continue }
            if wishes[path] == nil { wishes[path] = entry }
            cleanup.append(.leftover(path: path, origin: origin, destination: target))
        }
        return (wishes, cleanup, skipped)
    }
}

extension ActivationEngine {
    @concurrent
    fileprivate func inactiveImportTargets(_ records: ActivationRecords) async -> Set<String> {
        Set(records.unsettled.compactMap { path, entry in
            guard entry.wantOn, !isOn(path) else { return nil }
            if let copy = records.office[path], isOn(copy.path) { return nil }
            return path
        })
    }

    @concurrent
    public func verifiedImport(_ placed: [String: String], active: Set<String>, outcome: ActivationOutcome?) async -> Bool {
        guard let outcome, outcome.saved, outcome.result.failed.isEmpty else { return false }
        let result = outcome.result
        for (origin, destination) in placed {
            guard origin != destination, OfficeCopy.volumeUUID(for: origin) != nil, OfficeCopy.volumeUUID(for: destination) != nil,
                  Self.isIdenticalCopy(origin, of: destination), !registrar.isActive(Self.url(origin)) else { return false }
            if active.contains(origin) {
                guard result.confirmedOff.contains(origin), result.confirmedOn.contains(destination),
                      registrar.isActive(Self.url(result.records.office[destination]?.path ?? destination), scope: .persistent) else { return false }
            }
        }
        return active.isSubset(of: placed.keys)
    }
}
