import AppKit
import CiceroCore
import Observation

@Observable
final class AppSetWatcher {
    private(set) var running: Set<String> = []

    @ObservationIgnored private weak var model: AppModel?
    @ObservationIgnored private var observation: NSKeyValueObservation?
    @ObservationIgnored private var pending: Task<Void, Never>?
    @ObservationIgnored private var managed: [String: Set<String>] = [:]
    @ObservationIgnored private var dismissed: Set<String> = []
    @ObservationIgnored private var failed: [String: Set<String>] = [:]
    @ObservationIgnored private var failedOnlineOnly: Set<String> = []
    @ObservationIgnored private var downloadedSinceFailing: Set<String> = []
    @ObservationIgnored private var downloadCheck: Task<Void, Never>?
    @ObservationIgnored private var requested: [String: Set<String>] = [:]
    @ObservationIgnored private var restoredRequests = false
    @ObservationIgnored private var queued = false
    @ObservationIgnored private var syncsAgain = false
    @ObservationIgnored private var untoldOnlineOnly: Set<String> = []

    func start(_ model: AppModel) {
        guard self.model == nil else { return }
        self.model = model
        running = Self.runningBundleIDs()
        // The list changes as an app starts launching, before it reads its fonts. The launch notification comes only once it has finished.
        observation = NSWorkspace.shared.observe(\.runningApplications) { [weak self] _, _ in
            Task { @MainActor in self?.runningAppsChanged() }
        }
        track()
    }

    func isRunning(_ app: LinkedApp) -> Bool {
        running.contains(app.bundleID)
    }

    func request(_ postScriptNames: Set<String>, for bundleID: String) {
        guard running.contains(bundleID), !postScriptNames.isSubset(of: requested[bundleID] ?? []) else { return }
        requested[bundleID, default: []].formUnion(postScriptNames)
        scheduleSync(after: .zero)
    }

    func allow(_ postScriptNames: Set<String>) {
        guard !postScriptNames.isDisjoint(with: dismissed) else { return }
        dismissed.subtract(postScriptNames)
        scheduleSync(after: .zero)
    }

    func scanEnded() {
        guard !failedOnlineOnly.isEmpty else { return }
        let paths = failedOnlineOnly
        downloadCheck?.cancel()
        downloadCheck = Task { [weak self] in
            let back = await Task.detached { paths.filter { !Reachability.isOnlineOnly($0) } }.value
            guard let self, !Task.isCancelled, !back.isEmpty else { return }
            downloadedSinceFailing.formUnion(back)
            scheduleSync(after: .zero)
        }
    }

    func forgetRequests() {
        guard !requested.isEmpty else { return }
        requested = [:]
        scheduleSync(after: .zero)
    }

    // MARK: Changes

    private func runningAppsChanged() {
        let now = Self.runningBundleIDs()
        guard now != running, let model else { return }
        let changed = now.symmetricDifference(running)
        let opened = now.subtracting(running)
        running = now
        if model.syncOn, !changed.isSubset(of: opened) {
            if !model.versionBlocks.isEmpty { model.rescanQuietly() }
            if model.blockedActiveOff { model.followActive(retryOff: true) }
        }
        let linked = Set((model.data.sets.flatMap(\.apps) + model.data.folders.flatMap(\.apps)).map(\.bundleID)).union(requested.keys).union(model.data.records.temporaryApps)
        requested = requested.filter { now.contains($0.key) }
        if !opened.isDisjoint(with: linked) { untoldOnlineOnly.formUnion(onlineOnlyPaths(for: opened)) }
        if !changed.isDisjoint(with: linked) { scheduleSync(after: .zero) }
    }

    private func track() {
        guard let model else { return }
        withObservationTracking {
            _ = model.data
            _ = model.library
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.track()
                self?.scheduleSync(after: .milliseconds(250))
            }
        }
    }

    private func scheduleSync(after delay: Duration) {
        pending?.cancel()
        pending = Task { [weak self] in
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled else { return }
            self?.sync()
        }
    }

    // MARK: Syncing

    func relocate(_ departure: LibraryDeparture?, to records: ActivationRecords) {
        guard let departure else { return }
        for (old, new) in departure.linkedPaths where records.temporary[new] != nil {
            if let names = managed.removeValue(forKey: old) { managed[new] = names }
        }
    }

    private func sync() {
        guard let model, model.hasScanned else { return }
        guard !queued else { return syncsAgain = true }
        if !restoredRequests { restoreRequests() }
        let current = Self.onForAppSets(model.data.records)
        let retained = current.union(model.data.departure?.linkedPaths.keys.map { $0 } ?? [])
        for (path, names) in managed where !retained.contains(path) { dismissed.formUnion(names) }
        managed = managed.filter { retained.contains($0.key) }
        let missingManaged = current.filter { managed[$0]?.isEmpty ?? true }
        if !missingManaged.isEmpty {
            let namesByPath = Self.namesByPath(for: missingManaged, in: model.library)
            for path in missingManaged { managed[path] = namesByPath[path] ?? [] }
        }
        let (wanted, faces) = plan()
        let records = model.data.records
        let turningOn = Set(wanted.keys.filter { records.temporary[$0] == nil && !(faces[$0]?.state.isActive ?? true) })
        let turningOff = current.filter { wanted[$0] == nil }
        let appsChanged = current.contains { path in
            wanted[path].map { Set(records.temporary[path]?.apps ?? []) != $0 } ?? false
        }
        guard !turningOn.isEmpty || !turningOff.isEmpty || appsChanged else {
            if !untoldOnlineOnly.isEmpty { model.showToast(Self.onlineOnlyMessage(untoldOnlineOnly.count)) }
            untoldOnlineOnly = []
            return
        }

        var operations: [Int] = []
        let on = self.faces(inFiles: turningOn)
        if !on.isEmpty { operations.append(model.expect(on, at: .on)) }
        let off = Dictionary(grouping: self.faces(inFiles: turningOff)) { face in
            face.app != nil && records.appFolderOrigins[face.face.path] == nil ? SwitchPosition.app : .off
        }
        for (position, faces) in off { operations.append(model.expect(faces, at: position)) }

        queued = model.enqueue { [weak self] model in
            guard let self else { return }
            defer {
                self.queued = false
                if self.syncsAgain {
                    self.syncsAgain = false
                    self.scheduleSync(after: .zero)
                }
            }
            let (wanted, faces) = self.plan()
            let before = Self.onForAppSets(model.data.records)
            let result = await model.engine.syncAppSets(wanted, faces: faces, records: model.data.records)
            model.data.records = result.records
            if !before.subtracting(result.records.temporary.keys).isEmpty { model.engine.clearTemporaryCopies(model.data) }
            let activeForAppSets = Self.onForAppSets(result.records)
            let uncached = activeForAppSets.filter { self.managed[$0] == nil }
            let namesByPath = uncached.isEmpty ? [:] : Self.namesByPath(for: uncached, in: model.library)
            self.managed = Dictionary(uniqueKeysWithValues: activeForAppSets.map { path in
                (path, self.managed[path] ?? namesByPath[path] ?? [])
            })
            for path in result.failed { self.failed[path] = wanted[path] }
            let failedOnline = Set(result.onlineOnly)
            self.failedOnlineOnly.formUnion(failedOnline)
            let untold = self.untoldOnlineOnly.union(failedOnline).count
            self.untoldOnlineOnly = []
            let others = result.failed.count - failedOnline.count
            let newlyActive = Set(activeForAppSets).subtracting(before)
            let activatedFor = wanted.filter { newlyActive.contains($0.key) }
            let apps = self.appNames(wanting: activatedFor.isEmpty ? wanted : activatedFor)
            let activated = FontNames.describe(self.faces(inFiles: newlyActive)).map { String(localized: "\($0) activated for \(apps)") }
                ?? String(localized: "Fonts activated for \(apps)")
            if !result.failed.isEmpty {
                let first = others > 0 ? String(localized: "Couldn’t activate \(others.plain) of \((others + result.succeeded).plain) files") : result.succeeded > 0 ? activated : nil
                model.showToast([first, untold > 0 ? Self.onlineOnlyMessage(untold) : nil].compactMap(\.self).joined(separator: ". "))
            } else if result.succeeded > 0 {
                model.showToast(untold > 0 ? activated + ". " + Self.onlineOnlyMessage(untold) : activated)
            } else if untold > 0 {
                model.showToast(Self.onlineOnlyMessage(untold))
            }
            let scan = model.rescanFontd()
            for operation in operations { model.settle(operation, after: scan) }
        }
    }

    private func onlineOnlyPaths(for opened: Set<String>) -> Set<String> {
        guard let model else { return [] }
        var paths = Set<String>()
        for folder in model.data.folders where !Set(folder.apps.map(\.bundleID)).isDisjoint(with: opened) {
            paths.formUnion(model.library.onlineOnlyFiles[folder.id] ?? [])
        }
        for set in model.data.sets where !Set(set.apps.map(\.bundleID)).isDisjoint(with: opened) {
            let members = model.data.members(ofSet: set.id)
            paths.formUnion(model.library.onlineOnlyPaths(ofMembers: members.families, styles: members.styles).values.joined())
        }
        return paths
    }

    private static func onlineOnlyMessage(_ count: Int) -> String {
        count == 1 ? String(localized: "1 font file is online only, so it wasn’t activated. Download it first")
            : String(localized: "\(count.plain) font files are online only, so they weren’t activated. Download them first")
    }

    private func restoreRequests() {
        restoredRequests = true
        guard let model, model.data.activatesDocumentFonts else { return }
        let session = ActivationEngine.currentSession()
        var apps: [String: Set<String>] = [:]
        for (path, record) in model.data.records.temporary where record.scope == .whileAppsRun && record.session == session {
            let open = Set(record.apps ?? []).intersection(running).intersection(DocumentFontWatcher.bundleIDs)
            if !open.isEmpty { apps[path] = open }
        }
        guard !apps.isEmpty else { return }
        let appSets = model.data.sets.filter { !$0.apps.isEmpty }.map { (apps: Set($0.apps.map(\.bundleID)), lookup: model.data.lookup(ofSetSubtree: $0.id)) }
        var inLocations: [String: Set<FaceID>] = [:]
        for folder in model.data.folders where !folder.apps.isEmpty {
            let copies = Set(model.ownCopies(in: folder, turningOn: false).flatMap { [$0.id] + $0.copies.map(\.face.id) })
            for app in folder.apps { inLocations[app.bundleID, default: []].formUnion(copies) }
        }
        for family in model.library.families {
            for face in family.faces {
                let copyApps = ([face.face.path] + face.otherCopies).reduce(into: Set<String>()) { $0.formUnion(apps[$1] ?? []) }
                for app in copyApps {
                    let inSet = ([face.id] + face.copies.map(\.face.id)).contains { inLocations[app]?.contains($0) == true }
                        || appSets.contains { entry in
                            entry.apps.contains(app) && entry.lookup.contains(style: face.face.postScriptName, of: family.id)
                        }
                    if !inSet { requested[app, default: []].insert(face.face.postScriptName) }
                }
            }
        }
    }

    private func plan() -> (wanted: [String: Set<String>], faces: [String: LibraryFace]) {
        guard let model else { return ([:], [:]) }
        var wanted: [String: Set<String>] = [:]
        var faces: [String: LibraryFace] = [:]
        var wantedNames = Set<String>()
        let records = model.data.records
        let session = ActivationEngine.currentSession()
        for (path, record) in records.temporary where record.scope == .whileAppsRun && record.session == session && model.engine.isTemporaryCopy(path) {
            let open = running.intersection(record.apps ?? [])
            if !open.isEmpty { wanted[path] = open }
        }
        func isOnForOpenApp(_ copy: LibraryFace) -> Bool {
            guard let record = records.temporary[copy.face.path], record.scope == .whileAppsRun, record.session == session else { return false }
            return !ActivationEngine.isProtected(copy.face.path) && !running.isDisjoint(with: record.apps ?? [])
        }
        func want(_ face: LibraryFace, for apps: Set<String>) {
            guard !ActivationEngine.isProtected(face.face.path) else { return }
            wantedNames.insert(face.face.postScriptName)
            guard !dismissed.contains(face.face.postScriptName) else { return }
            let copies = face.everyCopy
            let chosen = copies.first { wanted[$0.face.path] != nil } ?? copies.first(where: isOnForOpenApp) ?? face
            let path = chosen.face.path
            if wanted[path] == nil || path == face.face.path { faces[path] = chosen }
            wanted[path, default: []].formUnion(apps)
        }
        for set in model.data.sets where !set.apps.isEmpty {
            let apps = Set(set.apps.map(\.bundleID)).intersection(running)
            guard !apps.isEmpty else { continue }
            let lookup = model.data.lookup(ofSetSubtree: set.id)
            for name in model.data.members(ofSet: set.id).families {
                guard let family = model.library.family(name) else { continue }
                for face in family.faces where lookup.contains(style: face.face.postScriptName, of: name) { want(face.first(), for: apps) }
            }
        }
        let linked = model.data.folders.filter { !$0.apps.isEmpty }.compactMap { folder -> (apps: Set<String>, faces: [LibraryFace])? in
            let apps = Set(folder.apps.map(\.bundleID)).intersection(running)
            return apps.isEmpty ? nil : (apps, model.ownCopies(in: folder, turningOn: true, forApps: true))
        }
        for isOn in [true, false] {
            for (apps, faces) in linked {
                for face in faces where face.state.isActive == isOn { want(face, for: apps) }
            }
        }
        if !requested.isEmpty {
            for face in model.library.families.lazy.flatMap(\.faces) {
                let apps = Set(requested.filter { $0.value.contains(face.face.postScriptName) }.keys).intersection(running)
                if !apps.isEmpty { want(face.first(), for: apps) }
            }
        }
        dismissed.formIntersection(wantedNames)
        let downloaded = failedOnlineOnly.intersection(downloadedSinceFailing)
        downloadedSinceFailing = downloadedSinceFailing.subtracting(downloaded).intersection(failedOnlineOnly)
        failed = failed.filter { wanted[$0.key] == $0.value && !downloaded.contains($0.key) }
        failedOnlineOnly = failedOnlineOnly.subtracting(downloaded).intersection(failed.keys)
        for path in failed.keys { wanted[path] = nil }
        return (wanted, faces)
    }

    private func faces(inFiles paths: Set<String>) -> [LibraryFace] {
        guard let model, !paths.isEmpty else { return [] }
        return Self.copies(inFiles: paths, in: model.library)
    }

    private static func copies(inFiles paths: Set<String>, in library: Library) -> [LibraryFace] {
        var seen = Set<FaceID>()
        return library.families.flatMap(\.faces)
            .filter { face in paths.contains(face.face.path) || face.copies.contains { paths.contains($0.face.path) } }
            .flatMap(\.everyCopy)
            .filter { paths.contains($0.face.path) && seen.insert($0.id).inserted }
    }

    private static func namesByPath(for paths: Set<String>, in library: Library) -> [String: Set<String>] {
        var result: [String: Set<String>] = [:]
        for face in copies(inFiles: paths, in: library) {
            result[face.face.path, default: []].insert(face.face.postScriptName)
        }
        return result
    }

    private func appNames(wanting wanted: [String: Set<String>]) -> String {
        let ids = wanted.values.reduce(into: Set<String>()) { $0.formUnion($1) }
        var seen = Set<String>()
        var names = ((model?.data.sets ?? []).flatMap(\.apps) + (model?.data.folders ?? []).flatMap(\.apps)).filter { ids.contains($0.bundleID) && seen.insert($0.bundleID).inserted }.map(\.name)
        for app in NSWorkspace.shared.runningApplications {
            guard let id = app.bundleIdentifier, ids.contains(id), seen.insert(id).inserted else { continue }
            names.append(app.localizedName ?? id)
        }
        return names.listed()
    }

    private static func onForAppSets(_ records: ActivationRecords) -> Set<String> {
        Set(records.temporary.filter { $0.value.scope == .whileAppsRun }.keys)
    }

    private static func runningBundleIDs() -> Set<String> {
        Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
    }
}
