import AppKit
import CiceroCore

@MainActor @Observable final class SyncOptions {
    nonisolated struct Row: Identifiable, Equatable, Sendable {
        let place: SyncPlace
        let library: Bool
        let service: Bool
        var id: String { place.url.path }
        var info: SyncPlace.Details?
        var macs: [String] { info?.macs ?? [] }
        var detail: String {
            guard let total = info?.count else { return "" }
            let count = total == 1 ? String(localized: "1 font") : String(localized: "\(total.plain) fonts")
            return String(localized: "\(count) from \(macs.listed())")
        }

        func subtitle(among paths: [String], namesOnly: Bool = false) -> String? {
            let text = namesOnly || info?.count == nil ? macs.listed() : detail
            let parts = [SyncPlace.account(for: id, among: paths), text.isEmpty ? nil : text].compactMap { $0 }
            return parts.isEmpty ? nil : parts.joined(separator: " · ")
        }
        var resuming = false
        var target: URL?
        var folder: URL { target ?? place.url }
    }

    var rows = [Row]()
    var selected: Row?
    private(set) var manual: SyncPlace?
    var offer: JoinOffer?
    var preparingShare = false
    var sharing: Task<Void, Never>?
    var transferringShare = false
    var finishingShare = false
    var shareProgress = 0
    var shareFailures = [JoinOffer.Failure]()
    var share = true
    var fonts = Set<String>()
    var pendingFamilies = 0
    @ObservationIgnored var countRevision = 0
    var counted = false
    var unreadable = false
    @ObservationIgnored var emptyShare: (root: URL, former: String?, fingerprint: Int, id: UUID?)?
    var delayedBlock = false
    let click = SyncClick()
    var changingLibrary = false
    private var turningOff = false
    var confirming: Bool { changingLibrary || turningOff || click.confirming }
    var windowRevision = 0
    @ObservationIgnored private var search: Task<Void, Never>?
    private var remote: Row?
    private(set) var cancelCheck: (() -> Void)?
    var message: String?
    var working: String?
    var loaded = false
    private(set) var picks = 0
    private var chosen = false
    private var generation = 0

    func select(_ row: Row) {
        search?.cancel()
        generation += 1
        if row.id != manual?.url.path && row.id != remote?.id { manual = nil; remote = nil }
        chosen = true
        selected = row
        message = nil
    }

    func confirmTurnOff(_ alert: NSAlert) async -> NSApplication.ModalResponse {
        turningOff = true
        defer { turningOff = false }
        if let window = NSApp.keyWindow { return await alert.beginSheetModal(for: window) }
        return alert.runModal()
    }

    func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        defer { picks += 1 }
        guard click.confirm({ panel.runModal() }) == .OK, let url = panel.url else { return }
        let place = SyncPlace(name: SyncPlace.providerName(for: url.path) ?? url.lastPathComponent, url: url)
        manual = place
        select(Row(place: place, library: false, service: false))
        remote = nil
        loaded = false
    }

    func countFonts(_ model: AppModel) async {
        countRevision &+= 1
        let revision = countRevision
        if !model.syncOn {
            counted = false
            emptyShare = nil
            pendingFamilies = 0
        }
        guard model.hasScanned else { return }
        if model.syncOn, let root = model.data.fontLibrary?.url {
            let id = await JoinOffer.identity(in: root)
            let earlier = model.earlierLibrary, fingerprint = model.library.fingerprint
            if let emptyShare, emptyShare.root == root, emptyShare.former == earlier,
               emptyShare.fingerprint == fingerprint, emptyShare.id == id, fonts.isEmpty { return }
            let (offer, failed) = await model.shareOffer(root: root, old: earlier, id: id)
            let support = model.locations.support
            var choices: ShareChoices?
            if let offer {
                choices = await model.shareChoices(offer)
                Task.detached { offer.forgetCache(in: support) }
            }
            let paths = offer?.unmatched ?? [], former = offer?.former
            guard !Task.isCancelled, countRevision == revision, model.syncOn, model.data.fontLibrary?.url == root,
                  model.earlierLibrary == earlier, model.library.fingerprint == fingerprint else { return }
            let prefix = model.locations.userFonts.path + "/"
            pendingFamilies = choices?.pendingCount ?? 0
            unreadable = failed || (offer != nil && choices == nil) || model.library.unreadableFiles.contains { path in
                path.hasPrefix(prefix) || former.map { path.hasPrefix($0 + "/") } == true
            }
            emptyShare = !unreadable && paths.isEmpty ? (root, earlier, fingerprint, id) : nil
            fonts = paths
            if !unreadable, let id, let service = model.sync.service {
                await service.pruneOmissions(keeping: paths, library: id)
            }
        } else {
            let paths = await model.personalFonts()
            guard !Task.isCancelled, !model.syncOn else { return }
            fonts = paths
        }
        counted = true
    }

    private func check<T: Sendable>(seconds: Int = 10, cancellable: Bool = true, _ work: @escaping @Sendable () async -> T?) async -> T? {
        let (stream, continuation) = AsyncStream<T>.makeStream()
        let task = Task.detached(priority: .utility) {
            if let value = await work() { continuation.yield(value) }
            continuation.finish()
        }
        let timeout = Task {
            try? await Task.sleep(for: .seconds(seconds))
            continuation.finish()
        }
        if cancellable {
            cancelCheck = {
                self.cancelCheck = nil
                continuation.finish()
            }
        }
        defer {
            task.cancel()
            timeout.cancel()
            if cancellable { cancelCheck = nil }
        }
        for await value in stream {
            return !cancellable || cancelCheck != nil ? value : nil
        }
        if !Task.isCancelled && (!cancellable || cancelCheck != nil) {
            message = String(localized: "The folder didn’t respond. Check the connection and choose it again.")
        }
        return nil
    }

    func canReachLibrary(_ url: URL?) async -> Bool {
        guard let url else { return false }
        let result = await check(cancellable: false) {
            FileManager.default.isReadableFile(atPath: url.path) &&
                (try? Reachability.listing { try FileManager.default.contentsOfDirectory(atPath: url.path) }) != nil
        }
        if result == nil { message = nil }
        return result == true
    }

    private func checkServer(_ place: SyncPlace, current: URL?, recorded: Bool) async -> Row? {
        await check(seconds: 5, cancellable: false) {
            let root = SyncPlace(name: place.name, url: place.url.resolvingSymlinksInPath())
            guard SyncPlace.directory(root.url) else { return nil }
            if let found = SyncPlace.libraries(in: [root], limit: 100).first {
                let resume = recorded && current.map { SyncPlace.sameFolder(found.url, $0) } == true
                return Row(place: found, library: !resume, service: false, resuming: resume)
            }
            return Row(place: root, library: false, service: false, target: root.library(current: current, service: false))
        }
    }

    func refresh(_ model: AppModel) async {
        let previous = search
        previous?.cancel()
        let next = Task {
            await previous?.value
            guard !Task.isCancelled else { return }
            await find(model)
        }
        search = next
        await withTaskCancellationHandler { await next.value } onCancel: { next.cancel() }
    }

    private func find(_ model: AppModel) async {
        generation += 1
        let ticket = generation
        if model.syncOn { chosen = false }
        let current = model.data.fontLibrary?.url
        let recorded = !model.syncOn && UserDefaults.standard.bool(forKey: "sync.hasRecord")
        let manual = manual, on = model.syncOn, selected = chosen ? selected : nil
        let previous = rows
        let base = current ?? model.locations.defaultFontLibrary
        if let manual, !Reachability.isOnLocalDisk(manual.url.path) {
            let item = await checkServer(manual, current: current, recorded: recorded)
            guard !Task.isCancelled, generation == ticket else { return }
            remote = item
            if let item, self.selected?.id == manual.url.path { self.selected = item }
            if item == nil { self.manual = nil }
        } else { remote = nil }
        let remote = remote
        let task = Task.detached(priority: .utility) { () -> [Row] in
            let localBase = Reachability.isOnLocalDisk(base.path)
            let server = !localBase && recorded ? current : nil
            let current = localBase ? current : nil
            let resume = recorded && current.map(SyncPlace.hasMarker) == true
            let services = SyncPlace.services(containing: on ? base : nil)
            var roots = services
            if let manual, remote == nil, Reachability.isOnLocalDisk(manual.url.path) { roots.insert(manual, at: 0) }
            if let selected, selected.library, remote == nil { roots.insert(selected.place, at: 0) }
            if let current {
                let parent = current.deletingLastPathComponent()
                let home = NSHomeDirectory()
                if on, !["/", "/Volumes", home, home + "/Library", home + "/Library/CloudStorage", home + "/Library/Mobile Documents"].contains(parent.path) {
                    roots.append(SyncPlace(name: SyncPlace.providerName(for: parent.path) ?? parent.lastPathComponent, url: parent))
                }
                if !on && !resume { roots.append(SyncPlace(name: SyncPlace.providerName(for: current.path) ?? current.lastPathComponent, url: current)) }
            }
            let found = SyncPlace.libraries(in: roots, limit: 100, local: true)
            let currentPath = current?.resolvingSymlinksInPath().path
            var list = [Row]()
            func add(_ place: SyncPlace, library: Bool) {
                let path = place.url.resolvingSymlinksInPath().path
                guard !list.contains(where: { $0.place.url.resolvingSymlinksInPath().path == path }) else { return }
                let service = services.contains { $0.url.path == place.url.path }
                var row = Row(place: place, library: library, service: service)
                if let old = previous.first(where: { $0.id == row.id && $0.library == library }) { row = old }
                if !library { row.target = place.library(current: current, service: service) }
                row.resuming = resume && row.folder.path == current?.path
                list.append(row)
            }
            if resume, let current { add(SyncPlace(name: SyncPlace.providerName(for: current.path) ?? current.lastPathComponent, url: current), library: false) }
            for place in found where place.url.resolvingSymlinksInPath().path != currentPath || !on && !resume {
                add(place, library: true)
            }
            if on, let remote, remote.library, remote.id != base.path, !list.contains(where: { $0.id == remote.id }) {
                list.append(remote)
            }
            if !on {
                if list.isEmpty || resume {
                    for place in services where !list.contains(where: { $0.id.hasPrefix(place.url.path + "/") }) { add(place, library: false) }
                }
                if let server, remote?.resuming != true {
                    let place = SyncPlace(name: server.lastPathComponent, url: server)
                    list.insert(Row(place: place, library: false, service: false, resuming: true), at: 0)
                }
                if let remote, !list.contains(where: { $0.id == remote.id }) { list.append(remote) }
                for place in [manual, selected?.place].compactMap({ $0 }) where remote == nil {
                    guard Reachability.isOnLocalDisk(place.url.path), SyncPlace.directory(place.url.resolvingSymlinksInPath()) else { continue }
                    if selected?.id == place.url.path && selected?.library == true { continue }
                    let path = place.url.resolvingSymlinksInPath().path
                    if !found.contains(where: { $0.url.resolvingSymlinksInPath().path.hasPrefix(path + "/") }) {
                        add(place, library: false)
                    }
                }
            }
            return list
        }
        let result = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
        guard !Task.isCancelled, generation == ticket, current == model.data.fontLibrary?.url, on == model.syncOn else { return }

        let wanted = chosen ? self.selected?.id : nil
        var list = result
        if let wanted, let index = list.firstIndex(where: { $0.id == wanted || $0.id.hasPrefix(wanted + "/") }),
           let old = rows.firstIndex(where: { $0.id == wanted }) {
            let item = list.remove(at: index)
            list.insert(item, at: min(old, list.count))
        }
        if let wanted, !list.contains(where: { $0.id == wanted || $0.id.hasPrefix(wanted + "/") }) {
            chosen = false
            self.manual = nil
        }
        rows = list
        self.selected = list.first { row in wanted.map { row.id == $0 || row.id.hasPrefix($0 + "/") } ?? false } ?? list.first
        loaded = true
        for row in list where row.library && row.id != remote?.id {
            let info = await row.place.details(reusing: row.info, countFonts: !on)
            guard !Task.isCancelled, generation == ticket, let i = rows.firstIndex(where: { $0.id == row.id }) else { return }
            rows[i].info = info
            if self.selected?.id == row.id { self.selected = rows[i] }
        }
    }

    private func offer(_ shared: URL, name: String) {
        let place = SyncPlace(name: name, url: shared)
        let row = Row(place: place, library: true, service: false)
        rows.removeAll { $0.id == row.id }
        rows.insert(row, at: 0)
        manual = place
        remote = nil
        select(row)
        message = String(localized: "Cicero found a library here. Click Join to use it.")
    }

    func begin(_ row: Row, on model: AppModel) {
        guard working == nil, model.canStartSync, row.library || counted else { return }
        search?.cancel()
        generation += 1
        message = nil
        let revision = windowRevision
        working = row.library ? String(localized: "Joining your library in \(row.place.name)") : String(localized: "Moving your fonts to \(row.place.name)")
        Task {
            defer { working = nil }
            let old = model.data.fontLibrary?.url
            let current = model.data.fontLibrary
            let wasOn = model.syncOn
            let locations = model.locations, folders = model.data.scannedFolders()
            let place = row.place
            let recorded = UserDefaults.standard.bool(forKey: "sync.hasRecord") && model.data.fontLibrary != nil
            let result: (URL, String?, LibraryArrival, Bool)? = await check {
                let url = row.library ? place.url : place.startFolder(current: old, service: row.service)
                let same = old.map { SyncPlace.sameFolder(url, $0) } == true
                let refusal = same ? nil : ActivationEngine.refusal(forFontLibraryAt: url, current: old, folders: folders, locations: locations)
                guard refusal == nil else { return (url, refusal, .ordinary, false) }
                let arrival = await SyncPlace.arriving(in: url, search: true, waitForDownloads: false)
                if case .ready(let shared) = arrival { return (url, nil, arrival, recorded && old.map { SyncPlace.sameFolder(shared, $0) } == true) }
                return (url, nil, arrival, recorded && same && row.resuming)
            }
            guard let (url, refusal, arrival, resume) = result else { return }
            if let refusal { message = refusal; return }
            guard model.canStartSync, model.syncOn == wasOn, current == model.data.fontLibrary else {
                message = String(localized: "Couldn’t turn on sync. Try again.")
                return
            }
            switch arrival {
            case .ready(let shared):
                if !row.library && !resume { return offer(shared, name: place.name) }
                await model.runSync(resume ? .start : .join(shared), settingsRevision: revision)
            case .downloadFolder, .waiting, .problem(.notDownloaded):
                model.waitForLibrary(url, joining: true)
                return
            case .ambiguous:
                message = String(localized: "Choose one of the libraries inside this folder.")
                return
            case .problem(let problem):
                message = model.syncMessage(for: problem)
                return
            case .ordinary, .possible:
                if row.library { model.waitForLibrary(url, joining: true); return }
                if resume {
                    if arrival == .possible {
                        guard model.canAskAboutSync(revision), model.confirmLibraryDestination(url, starting: true) else { return }
                    }
                } else {
                    guard let root = row.target else { message = String(localized: "Couldn’t turn on sync. Try again."); return }
                    guard let files: [String] = await check({ old.map { ActivationEngine.filesToMove(in: $0, locations: locations) } ?? [] }) else { return }
                    guard await model.downloadFirst(files, to: .move, settingsRevision: revision) else { return }
                    guard current == model.data.fontLibrary, model.canStartSync, !model.syncOn else {
                        message = String(localized: "Couldn’t turn on sync. Try again.")
                        return
                    }
                    let paths: Set<String> = share ? await model.personalFonts() : []
                    if share, paths != fonts {
                        fonts = paths
                        message = String(localized: "The fonts in your Fonts folder changed. Check the count and try again.")
                        return
                    }
                    let verified: ([SyncPlace], URL)? = await check {
                        guard SyncPlace.directory(place.url.resolvingSymlinksInPath()) else { return nil }
                        return (SyncPlace.libraries(in: [place], limit: 600), place.library(current: old, service: row.service))
                    }
                    guard let (found, destination) = verified else { return }
                    if found.count == 1, let match = found.first { return offer(match.url, name: place.name) }
                    guard found.isEmpty, destination.path == root.path, model.canStartSync, current == model.data.fontLibrary, !model.syncOn else {
                        message = found.isEmpty ? String(localized: "Couldn’t turn on sync. Try again.") : String(localized: "Choose one of the libraries inside this folder.")
                        return
                    }
                    let data = model.data
                    guard let writable: Bool = await check({
                        SyncStore.prepareSyncFolder(root, support: locations.support, data: data)
                    }) else { return }
                    guard writable, model.canStartSync, model.canApplySync, model.data == data, !model.syncOn else {
                        message = model.syncMessage(for: .cantWrite)
                        return
                    }
                    guard await model.transfer(paths, intoLibrary: true, destination: root) else {
                        if !model.transferCancelled { message = String(localized: "Couldn’t move the fonts. Check both folders and the free space, then try again.") }
                        return
                    }
                }
                if !resume, recorded, let old { await model.runSync(.newLibrary(old)) }
                else { await model.runSync(.start) }
            }
            if model.syncOn { chosen = false }
            if !model.syncOn && model.sync.question == nil && model.syncMessage == nil && !model.sync.blocked {
                message = String(localized: "Couldn’t turn on sync. Try again.")
            }
        }
    }
}

extension AppModel {
    var transientSyncBlock: Bool {
        !syncReady || syncBusy || job != nil || isWorking || trashPlan != nil
    }

    var syncSettingsBlocked: Bool {
        !syncOptions.confirming && sync.question == nil &&
            (syncBusy || syncOptions.click.running || syncOptions.working != nil || syncOptions.preparingShare)
    }

    private func blockedByOtherWork(removing: Bool) -> Bool {
        !syncReady || job != nil || trashPlan != nil || (isWorking && !(removing && followingActiveOnly))
    }

    var syncControlsAvailable: Bool { controlsAvailable(removing: false) }

    func controlsAvailable(removing: Bool) -> Bool {
        if syncOptions.confirming || sync.question != nil { return true }
        if !syncOptions.click.running && blockedByOtherWork(removing: removing) { return false }
        return !syncOptions.delayedBlock || !syncSettingsBlocked
    }

    private func clickState(removing: Bool) -> SyncClick.State {
        guard !blockedByOtherWork(removing: removing), !syncOptions.confirming,
              !syncOptions.preparingShare, syncOptions.working == nil, sync.question == nil,
              waitingForLibrary == nil else { return .blocked }
        return syncBusy ? .exchange : .ready
    }

    var canStartSync: Bool {
        !transientSyncBlock && !syncOptions.preparingShare && waitingForLibrary == nil && sync.question == nil
    }

    func afterExchange(removing: Bool = false, _ action: @escaping @MainActor () async -> Void) {
        guard controlsAvailable(removing: removing), !sync.controlsBusy else { return }
        let current = data.fontLibrary, on = syncOn, status = syncStatus
        let destination = syncOptions.selected?.folder, share = syncOptions.share, selected = syncOptions.selected?.id
        syncOptions.click.perform({ self.clickState(removing: removing) }) { [self] in
            guard destination == syncOptions.selected?.folder, selected == syncOptions.selected?.id, share == syncOptions.share,
                  current == data.fontLibrary, on == syncOn, syncStatus == status else { return }
            await action()
        }
    }
}
