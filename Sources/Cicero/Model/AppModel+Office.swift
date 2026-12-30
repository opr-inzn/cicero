import AppKit
import CiceroCommands
import CiceroCore

extension AppModel {
    static var officeInstalled: Bool { OfficeApps.isInstalled }

    func officePaths(among urls: [URL]) async -> Set<String> {
        let engine = engine
        guard await Task.detached(operation: { OfficeApps.isInstalled }).value else { return [] }
        return await engine.takingOffice(urls.map(\.standardizedFileURL.path))
    }

    var officeFoldersKey: [String] { data.folders.map { "\($0.id) \($0.path) \(String(describing: availability(ofFolder: $0.id)))" } }

    func checkOfficeFolders() {
        let folders = data.folders, engine = engine
        checkedOfficeFolders = officeFoldersKey
        officeFolders.formIntersection(folders.map(\.id))
        officeFolderCheck?.cancel()
        officeFolderCheck = Task {
            let isInstalled = await Task.detached { OfficeApps.isInstalled }.value
            // One disk that is slow to answer must not hold up the others.
            await withTaskGroup(of: (UUID, Bool).self) { group in
                for folder in folders { group.addTask { (folder.id, isInstalled ? await engine.takesOffice(folder) : false) } }
                for await (id, takes) in group where !Task.isCancelled && takes != officeFolders.contains(id) {
                    if takes { officeFolders.insert(id) } else { officeFolders.remove(id) }
                }
            }
        }
    }

    func officeWishes(_ paths: Set<String>) async -> [String: UnsettledEntry] {
        let on = paths.intersection(data.records.inPlace)
        var wishes = await UnsettledEntry.capture(on, wantOn: true)
        wishes.merge(await UnsettledEntry.capture(paths.subtracting(on), wantOn: false)) { first, _ in first }
        return wishes
    }

    func setOffice(_ on: Bool, in folder: WatchedFolder) {
        guard officeAvailable, !syncBusy, startJob(.movingFonts) else { return }
        officeFailed = []
        updateOffice(OfficeWork(folder: folder.id, removing: !on)) { model in
            guard await model.store.prepareForActivation(), let index = model.data.folders.firstIndex(where: { $0.id == folder.id }) else { return nil }
            model.data.folders[index].inOffice = on
            let engine = model.engine, own = { (path: String) in path.hasPrefix(folder.path + "/") }
            guard on else { return (engine.copiesToEnd(in: model.library, records: model.data.records), [], []) }
            return await engine.officeCandidates(in: model.library, records: model.data.records, among: model.data.records.inPlace.filter(own))
        }
    }

    func makeAvailable(_ paths: Set<String>, mixed: Set<String>) {
        guard officeAvailable, !syncBusy, !paths.isEmpty, startJob(.movingFonts) else { return }
        updateOffice(OfficeWork()) { _ in (paths, mixed, []) }
    }

    func endCopies(in new: Library, returned: Set<String>) {
        guard officeAvailable, !sync.removing, data.folders.contains(where: { $0.inOffice != nil }) else { return }
        officeFailed.subtract(returned)
        let engine = engine, ended = engine.copiesToEnd(in: new, records: data.records).subtracting(officeFailed)
        if ended.isEmpty { endOfficeChoices() }
        else if job == nil, startJob(.movingFonts) { updateOffice(OfficeWork(removing: true)) { _ in (ended, [], []) } }
        let away = data.folders.filter { new.unavailableFolders[$0.id] != nil }.map { $0.path + "/" }
        let missing = new.missingOfficeSources.union(new.invalidOfficeCopies).filter { path in engine.officeChoice(path) != nil && !away.contains(where: path.hasPrefix) }
        let deleted = officeWait.confirmed(missing)
        officeRecheck?.cancel()
        officeRecheck = officeWait.nextCheck(excluding: deleted).map { next in
            Task { [weak self] in
                try? await Task.sleep(until: next, clock: .suspending)
                if !Task.isCancelled { self?.rescanQuietly() }
            }
        }
        if !deleted.isEmpty { enqueue { await $0.dropCopies(deleted, onlyDeleted: true) } }
    }

    func followRenamed(_ moved: [String: String]) {
        renames = moved.reduce(into: [:]) { next, move in
            next[move.key] = renames[move.key].flatMap { $0.path == move.value ? $0 : nil } ?? (move.value, .now)
        }
        guard renames.values.contains(where: { $0.since != nil }) else { return }
        Task { [weak self] in
            try? await Task.sleep(for: Self.renameWait, clock: .suspending)
            self?.enqueue { await $0.finishRenames() }
        }
    }

    // Many apps save by moving the old file aside before the new one is there, so a rename counts only once it has lasted.
    static let renameWait = Duration.seconds(3)

    func finishRenamesToQuit() {
        let paths = Set(renames.values.filter { $0.since.map { $0 + .seconds(1) <= .now } == true }.map(\.path))
        if !paths.isEmpty, !store.isReadOnly { enqueue { await $0.finishRenames(only: paths) } }
    }

    func waitForRenames(in folder: String) async {
        let prefix = folder + "/"
        while let last = renames.filter({ $0.key.hasPrefix(prefix) || $0.value.path.hasPrefix(prefix) }).compactMap(\.value.since).max() {
            guard (try? await Task.sleep(until: last + Self.renameWait, clock: .suspending)) != nil else { return }
            await finishRenames()
        }
    }

    func finishRenames(only shown: Set<String>? = nil) async {
        let due = renames.filter { shown?.contains($0.value.path) ?? $0.value.since.map { $0 + Self.renameWait <= .now } == true }.mapValues(\.path)
        guard !due.isEmpty else { return }
        for old in due.keys { renames[old] = nil }
        unfinishedRenames.formUnion(due.filter { data.records.inPlace.contains($0.key) }.values)
        defer { unfinishedRenames.subtract(data.records.inPlace) }
        let office = data.records.office, copied = due.filter { office[$0.key] != nil }
        defer { if copied.count < due.count || data.records.office != office { rescan() } }
        let wishes = await UnsettledEntry.capture(Set(due.values), wantOn: true), taken = await scanner.takeMoved(Array(due.keys))
        guard !sync.removing, !store.isReadOnly else { return }
        let engine = engine, records = await engine.followMoved(due, records: data.records)
        if records != data.records { data.records = records }
        for (old, new) in copied where records.office[old] != nil && records.unsettled[old] == nil { renames[old] = (new, nil) }
        let moved = taken.filter { engine.officeFolder($0.value) != nil && records.inPlace.contains($0.key) && records.office[$0.key] == nil && records.unsettled[$0.key] == nil }
        let paths = Set(moved.values)
        guard !moved.isEmpty, let outcome = await applyWanted(wishes.filter { paths.contains($0.key) }) else { return }
        let gone = await engine.letGo(moved.filter { outcome.result.confirmedOn.contains($0.value) }.map(\.key))
        data.records.inPlace.subtract(gone)
        let undone = moved.filter { !gone.contains($0.key) }, back = await engine.present(Array(undone.keys))
        if !back.isEmpty {
            let on = await UnsettledEntry.capture(back, wantOn: true), off = await UnsettledEntry.capture(Set(back.compactMap { undone[$0] }), wantOn: false)
            _ = await applyWanted(on.merging(off) { first, _ in first })
        }
        _ = await engine.letGo(Array(undone.values))
    }

    func dropCopies(_ paths: Set<String>, onlyDeleted: Bool = false) async {
        let before = data.records, paths = paths.sorted()
        for start in stride(from: 0, to: paths.count, by: 64) {
            data.records = await engine.dropCopies(Set(paths[start...].prefix(64)), records: data.records, onlyDeleted: onlyDeleted)
            guard await store.flushDurably() else { break }
        }
        if data.records != before { rescanQuietly() }
    }

    func endOffice(for next: inout UserData) async {
        var later = engine
        later.configureLibrary(next)
        let ended = Set(data.records.office.keys.filter { engine.officeChoice($0) != nil && later.officeChoice($0) != true })
        guard !ended.isEmpty else { return }
        _ = await ActivationRunner.makeAvailable(ended, removing: true, store: store, engine: engine, library: { self.library }, current: { self.data },
                                                 publish: publishActivation, cancelled: { false }, progress: { _ in })
        for path in ended where data.records.office[path] != nil && !later.isInFontLibrary(path) {
            guard let place = later.officeFolder(path)?.path ?? engine.officeFolder(path)?.path else { continue }
            if !next.folders.contains(where: { $0.path == place }) { next.folders.append(WatchedFolder(path: place)) }
            for index in next.folders.indices where next.folders[index].path == place { next.folders[index].inOffice = false }
        }
    }

    private func endOfficeChoices() {
        let engine = engine, copied = data.records.office.keys.filter { engine.officeChoice($0) == false }
        for index in data.folders.indices where data.folders[index].inOffice == false && !copied.contains(where: { $0.hasPrefix(data.folders[index].path + "/") }) {
            data.folders[index].inOffice = nil
        }
    }

    private func updateOffice(_ work: OfficeWork, _ find: @escaping (AppModel) async -> (paths: Set<String>, mixed: Set<String>, full: Set<String>)?) {
        officeCancelled = false
        officeWork = work
        enqueue { model in
            defer {
                model.officeWork = nil
                model.endJob(.movingFonts)
                model.rescanQuietly()
            }
            guard var (paths, mixed, full) = await find(model) else {
                return model.showToast(model.store.isReadOnly ? model.store.readOnlyMessage : String(localized: "Couldn’t back up the setup. Check disk space and permissions."))
            }
            @MainActor func change(_ paths: Set<String>, removing: Bool) async -> (failed: Set<String>, mixed: Set<String>, full: Set<String>, saved: Bool) {
                let report: (Int) -> Void = { model.officeWork?.progress = WorkProgress(done: $0, total: paths.count) }
                report(0)
                let outcome = await ActivationRunner.makeAvailable(paths, removing: removing, store: model.store, engine: model.engine,
                    library: { model.library }, current: { model.data }, publish: model.publishActivation,
                    cancelled: { model.officeCancelled }, progress: report)
                if removing { model.officeFailed.formUnion(paths.filter { model.data.records.office[$0] != nil }) }
                return outcome
            }
            var outcome = await change(paths, removing: work.removing)
            if model.officeCancelled, let index = model.data.folders.firstIndex(where: { $0.id == work.folder }) {
                model.data.folders[index].inOffice = false
                model.officeCancelled = false
                model.officeWork = OfficeWork(folder: work.folder, removing: true)
                (paths, mixed, full) = (model.engine.copiesToEnd(in: model.library, records: model.data.records), [], [])
                outcome = await change(paths, removing: true)
            }
            var messages = [String]()
            if !outcome.saved {
                messages.append(model.store.isReadOnly ? model.store.readOnlyMessage : String(localized: "Couldn’t back up the setup. Check disk space and permissions."))
            } else if !outcome.failed.isEmpty {
                messages.append(String(localized: "Some fonts couldn’t be updated for Office. Check your Fonts folder and try again."))
            }
            if !full.union(outcome.full).isEmpty { messages.append(String(localized: "Not enough space for all copies.")) }
            let count = mixed.union(outcome.mixed).count
            if count > 0 {
                messages.append(count == 1 ? String(localized: "1 partially active collection was left unchanged.")
                    : String(localized: "\(count.plain) partially active collections were left unchanged."))
            }
            if !messages.isEmpty { model.showToast(messages.joined(separator: " ")) }
        }
    }

    // macOS can turn a renewed copy off again a moment after its old one went.
    func checkRenewedCopies(since old: ActivationRecords) {
        let renewed = data.records.office.filter { path, copy in old.office[path].map { $0.path != copy.path } == true }
        guard !renewed.isEmpty else { return }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            self?.enqueue { model in
                guard !model.sync.removing else { return }
                let records = model.data.records
                let current = renewed.filter { records.inPlace.contains($0.key) && records.unsettled[$0.key] == nil && records.office[$0.key]?.path == $0.value.path }
                await model.engine.turnOnCopies(current.map(\.value))
            }
        }
    }

    func reconcileOffice(only paths: Set<String>) async -> Set<String> {
        guard officeAvailable else { return paths }
        let candidates = paths.intersection(data.records.office.keys)
        let wishes = await officeWishes(candidates)
        guard !wishes.isEmpty else { return [] }
        guard let outcome = await applyWanted(wishes) else { return candidates }
        if !outcome.result.failed.isEmpty {
            showToast(String(localized: "Some fonts couldn’t be updated for Office. Check your Fonts folder and try again."))
        }
        rescanQuietly()
        return outcome.result.failed
    }

    func settlePendingOnLaunch() async -> Bool {
        await syncOpening?.value
        guard !sync.removing, let outcome = await applyWanted([:], recovering: true, intent: activeIntent) else { return false }
        if !outcome.result.message.isEmpty { showToast(outcome.result.message) }
        return true
    }
}
