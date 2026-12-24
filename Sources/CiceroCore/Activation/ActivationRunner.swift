import Foundation

public enum ActivationCleanup: Hashable, Sendable {
    case installed(path: String, origin: String)
    case failedInstall(path: String, source: String)
    case move(source: String, destination: String)
    case handoff(path: String, origin: String, destination: String)
}

public struct ActivationOutcome: Sendable {
    public var result: SettleResult
    public var saved: Bool
    public var cleaned: Set<ActivationCleanup> = []
}

public enum ActivationRunner {
    @MainActor
    public static func run(_ wishes: [String: UnsettledEntry], store: UserDataStore, engine: ActivationEngine,
                           current: () -> UserData, publish: (UserData) -> Void,
                           office: Bool? = nil, cleanup: [ActivationCleanup] = [],
                           defaults: UserDefaults? = nil,
                           progress: (@Sendable (Int, Int) -> Void)? = nil) async -> ActivationOutcome {
        var data = current()
        func failure() -> ActivationOutcome {
            let paths = Set(wishes.keys).union(data.records.unsettled.keys)
            let message = store.isReadOnly ? store.readOnlyMessage : String(localized: "Couldn’t back up the setup. Check disk space and permissions.")
            return ActivationOutcome(result: SettleResult(records: data.records, failed: paths, message: message), saved: false)
        }
        func save(_ snapshot: UserData) async -> Bool {
            publish(snapshot)
            store.save(snapshot)
            guard await store.flushDurably() else {
                store.markReadOnly(String(localized: "Cicero couldn’t confirm the save. Check the disk and reopen Cicero before making more changes."))
                return false
            }
            return true
        }
        guard !store.isReadOnly else { return failure() }
        if let preference = data.records.officePreference, let defaults {
            defaults.set(preference, forKey: "office.enabled")
            data.records.officePreference = nil
            guard await save(data) else { return failure() }
            data = current()
        }
        if !wishes.isEmpty || office != nil {
            guard await store.prepareForActivation() else { return failure() }
            data = current()
            data.records.unsettled.merge(wishes) { _, latest in latest }
            if let office { data.records.pendingOffice = office }
            for path in wishes.keys where data.records.unsettled[path]?.wantOn == true {
                data.records.unsettled[path]?.useCopy = office ?? (engine.officeEnabled && engine.installsIntoFontLibrary)
            }
            guard await save(data) else { return failure() }
        }
        let pending = data.records.unsettled
        guard !pending.isEmpty || data.records.pendingOffice != nil else {
            return ActivationOutcome(result: SettleResult(records: data.records), saved: true)
        }
        var result = await engine.settle(records: data.records, progress: progress)
        var merged = current()
        for (path, entry) in pending where merged.records.unsettled[path] == entry {
            if result.records.inPlace.contains(path) { merged.records.inPlace.insert(path) }
            else { merged.records.inPlace.remove(path) }
            merged.records.office[path] = result.records.office[path]
            merged.records.temporary[path] = result.records.temporary[path]
            merged.records.unsettled[path] = result.records.unsettled[path]
        }
        if let office = data.records.pendingOffice {
            merged.records.officePreference = office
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
        return ActivationOutcome(result: result, saved: true, cleaned: cleaned)
    }
}

extension ActivationEngine {
    @concurrent
    func cleanConfirmed(_ cleanup: [ActivationCleanup], result: SettleResult, pending: [String: UnsettledEntry]) async -> Set<ActivationCleanup> {
        var done = Set<ActivationCleanup>()
        for action in cleanup {
            switch action {
            case let .installed(path, origin):
                guard result.confirmedOff.contains(path), result.records.installedCopies[path] == origin,
                      !registrar.isActive(Self.url(path)), Self.trashVerifiedDuplicate(path, keeping: origin, trash: didTrash) else { continue }
            case let .failedInstall(path, source):
                guard result.failed.contains(path), !registrar.isActive(Self.url(path)),
                      Self.removeVerifiedDuplicate(path, keeping: source) else { continue }
            case let .move(source, destination):
                guard result.confirmedOn.contains(destination), Self.removeVerifiedDuplicate(source, keeping: destination) else { continue }
            case let .handoff(path, origin, destination):
                guard result.confirmedOff.contains(origin), result.confirmedOn.contains(destination),
                      pending[origin]?.handoff == true, pending[origin]?.volumeUUID != nil, pending[destination]?.volumeUUID != nil,
                      !registrar.isActive(Self.url(origin)), !registrar.isActive(Self.url(path)),
                      Self.isIdenticalCopy(origin, of: destination),
                      Self.trashVerifiedDuplicate(path, keeping: destination, trash: didTrash) else { continue }
            }
            done.insert(action)
        }
        return done
    }
}

extension ActivationRunner {
    @MainActor
    public static func change(_ faces: [LibraryFace], on: Bool, store: UserDataStore, engine: ActivationEngine,
                              current: () -> UserData, publish: (UserData) -> Void) async -> ActivationResult {
        let before = current().records
        let plan = await engine.planChange(faces, on: on, records: before)
        let outcome = await run(plan.wishes, store: store, engine: engine, current: current, publish: publish)
        let settled = outcome.result
        let done = on ? settled.confirmedOn : settled.confirmedOff
        var result = ActivationResult(records: current().records, succeeded: done.count, failed: settled.failed.sorted(), message: settled.message)
        guard outcome.saved else { return result }
        result.switched = plan.switched
        for (path, origin) in plan.origins { result.records.installedCopies[path] = origin }
        if !plan.separate.isEmpty {
            let other = on ? await engine.activate(plan.separate, method: .inPlace, records: result.records)
                : await engine.deactivate(plan.separate, records: result.records)
            result.records = other.records
            result.succeeded += other.succeeded
            result.failed += other.failed
            result.keptNote = other.keptNote
            if result.message.isEmpty { result.message = other.message }
        }
        if result.failed.isEmpty {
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
    @concurrent
    fileprivate func planChange(_ faces: [LibraryFace], on: Bool, records: ActivationRecords) async
        -> (wishes: [String: UnsettledEntry], separate: [LibraryFace], switched: [FaceID: String], origins: [String: String]) {
        var resolved = records
        let plan = on ? resolveActivationTargets(faces, records: &resolved) : (targets: faces, versions: faces, switched: [:])
        var wishes: [String: UnsettledEntry] = [:], separate: [LibraryFace] = []
        for face in plan.targets where !face.isAdobeFonts {
            let path = face.face.path
            let moved = resolved.appFolderOrigins[path] != nil
            if on ? moved : ((face.app != nil && !moved) || (face.state.temporaryScope != nil && !isInsideFontsFolder(path))) {
                separate.append(face)
            } else if wishes[path] == nil {
                wishes[path] = .capture(path, wantOn: on)
            }
        }
        let origins = resolved.installedCopies.filter { records.installedCopies[$0.key] != $0.value }
        return (wishes, separate, plan.switched, origins)
    }
}

extension UnsettledEntry {
    @concurrent
    public static func capture(_ paths: Set<String>, wantOn: Bool) async -> [String: Self] {
        Dictionary(uniqueKeysWithValues: Array(paths).concurrentMap { ($0, capture($0, wantOn: wantOn)) })
    }
}

extension ActivationRunner {
    @MainActor
    public static func switchVersions(_ switches: [CopySwitch], trashingCopies: Bool, store: UserDataStore, engine: ActivationEngine,
                                      current: () -> UserData, publish: (UserData) -> Void) async -> ActivationResult {
        let origins = current().records.installedCopies
        let targets = Set(switches.compactMap { $0.target?.face.path })
        var dependencies: [String: Set<String>] = [:], cleanup = Set<ActivationCleanup>()
        for change in switches {
            for other in change.others where !other.isAdobeFonts && !targets.contains(other.face.path) {
                let path = other.face.path
                dependencies[path, default: []].formUnion([change.target?.face.path].compactMap { $0 })
                if trashingCopies, let origin = origins[path], other.otherCopies.contains(origin) {
                    cleanup.insert(.installed(path: path, origin: origin))
                }
            }
        }
        var wishes = await UnsettledEntry.capture(targets, wantOn: true)
        for (path, var entry) in await UnsettledEntry.capture(Set(dependencies.keys), wantOn: false) {
            entry.after = dependencies[path]?.sorted() ?? []
            wishes[path] = entry
        }
        let outcome = await run(wishes, store: store, engine: engine, current: current, publish: publish, cleanup: Array(cleanup))
        let result = outcome.result
        return ActivationResult(records: current().records, succeeded: result.confirmedOn.count, failed: result.failed.sorted(),
                                message: result.failed.isEmpty ? String(localized: "Switched") : result.message)
    }

    @MainActor
    public static func install(_ paths: [String], moving: Bool, store: UserDataStore, engine: ActivationEngine,
                               current: () -> UserData, publish: (UserData) -> Void) async -> ActivationResult {
        guard await store.prepareForActivation() else {
            return ActivationResult(records: current().records, succeeded: 0, failed: paths, message: String(localized: "Couldn’t back up the setup before installing fonts."))
        }
        let placement = await engine.placeForInstall(paths)
        let wishes = await UnsettledEntry.capture(Set(placement.placed.values), wantOn: true)
        var cleanup: [ActivationCleanup] = []
        for (source, path) in placement.placed {
            if moving { cleanup.append(.move(source: source, destination: path)) }
            if placement.new.contains(path) { cleanup.append(.failedInstall(path: path, source: source)) }
        }
        let outcome = await run(wishes, store: store, engine: engine, current: current, publish: publish, cleanup: cleanup)
        let placed = placement.placed.filter { outcome.result.confirmedOn.contains($0.value) }
        let failed = paths.filter { placed[$0] == nil }
        let message = await Task.detached {
            ActivationEngine.installMessage(placed: Array(placed.values), failed: failed)
        }.value
        var result = ActivationResult(records: current().records, succeeded: placed.count, failed: failed,
                                      message: outcome.saved ? message : outcome.result.message)
        result.placed = placed
        return result
    }
}
