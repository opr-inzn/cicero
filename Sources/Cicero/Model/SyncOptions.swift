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
        enum Trouble: Sendable { case slow, failed, denied }
        var trouble: Trouble?
        var unavailable: Bool { trouble != nil }
        var resuming = false
        var target: URL?
        var folder: URL { target ?? place.url }
    }

    var rows = [Row]()
    var selected: Row?
    private(set) var manual: SyncPlace?
    var offer: JoinOffer?
    var preparingShare = false
    @ObservationIgnored var shareDeferred = false
    var sharing: Task<Void, Never>?
    var transferringShare = false
    var finishingShare = false
    var shareProgress = 0
    var shareFailures = [JoinOffer.Failure]()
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
        if row.id != manual?.url.path { manual = nil }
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

    static var keptOriginals: String { String(localized: "Cicero keeps the originals in Recovered Fonts when it can’t fully check their copies on a drive.") }

    func keepsOriginals(in folders: [URL], to root: URL) async -> Bool {
        let before = message
        let result = await check(cancellable: false) { ActivationEngine.keepsOriginals(in: folders, to: root) }
        if result == nil { message = before }
        return result == true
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

    func prepare(root: String, on: Bool) {
        if let scope, scope == (root, on) { return }
        if scope?.on != on {
            rows = []
            troubled = []
            selected = nil
            chosen = false
            missingStorage = false
            forgetSlow()
        }
        scope = (root, on)
        loaded = false
    }

    func forgetSlow() {
        slowSince = [:]
        overdue = []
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

    private let discovery = SyncSearch<[Row]>()
    private let providers = SyncSearch<[SyncPlace]>()
    private let previews = SyncSearch<SyncPlace.Details>()
    @ObservationIgnored private var details: Task<Void, Never>?
    private(set) var searching = false
    private var missingStorage = false
    private var troubled = [Row]()
    @ObservationIgnored private var scope: (root: String, on: Bool)?
    private(set) var overdue = Set<String>()
    @ObservationIgnored private var searchKeys = [String: String]()
    @ObservationIgnored private var slowSince = [String: ContinuousClock.Instant]()

    private var slow: Set<String> {
        Set(troubled.filter { $0.trouble == .slow }.map(\.id) + (missingStorage ? ["services"] : []))
    }

    var stillLooking: Bool { !slow.subtracting(overdue).isEmpty }

    var notReady: [String] {
        troubled.filter { $0.trouble == .failed || $0.trouble == .slow && overdue.contains($0.id) }.map(\.place.name) +
            (missingStorage && overdue.contains("services") ? ["CloudStorage"] : [])
    }

    var denied: [String] { troubled.filter { $0.trouble == .denied }.map(\.place.name) }

    private func updateOverdue(since start: ContinuousClock.Instant = .now) {
        let slow = slow
        slowSince = slowSince.filter { slow.contains($0.key) }
        for path in slow where slowSince[path] == nil { slowSince[path] = start }
        let late = Set(slowSince.filter { ContinuousClock.now - $0.value >= .seconds(30) }.keys)
        if late != overdue { overdue = late }
    }

    func waitForChanges() async {
        let deadline = ContinuousClock.now + .seconds(60)
        while !Task.isCancelled && ContinuousClock.now < deadline {
            let slow = slow
            let warning = slow.subtracting(overdue).compactMap { slowSince[$0] }.min().map { $0 + .seconds(30) }
            let end = min(deadline, warning ?? deadline)
            let answered = await withTaskGroup(of: Bool.self) { [discovery, providers, searchKeys] group in
                for path in slow {
                    group.addTask {
                        if path == "services" { await providers.waitUntilFinished(path) } else { await discovery.waitUntilFinished(searchKeys[path] ?? path) }
                        return true
                    }
                }
                group.addTask {
                    try? await Task.sleep(until: end, clock: .continuous)
                    return false
                }
                defer { group.cancelAll() }
                return await group.next() ?? false
            }
            if answered { return }
            updateOverdue()
        }
    }

    var unanswered: [String] {
        var names = troubled.map(\.place.name)
        if missingStorage { names.append("CloudStorage") }
        return Array(Set(names)).sorted()
    }

    private func find(_ model: AppModel) async {
        details?.cancel()
        generation += 1
        let ticket = generation
        let start = ContinuousClock.now
        searching = !loaded || working != nil
        defer { searching = false }
        let on = model.syncOn
        if on {
            chosen = false
            manual = nil
        }
        let current = model.data.fontLibrary?.url
        let base = current ?? model.locations.defaultFontLibrary
        let recorded = !on && UserDefaults.standard.bool(forKey: "sync.hasRecord")
        let manual = manual, selected = chosen ? selected : nil
        let previous = rows
        let home = NSHomeDirectory()
        let available = await providers.read(on ? base.path : "services", timeout: .seconds(2), keepsLate: true) {
            SyncPlace.serviceRoots(containing: on ? base : nil)
        }
        let services = available ?? SyncPlace.serviceRoots(containing: on ? base : nil, includeStorage: false)
        var roots = services
        func include(_ place: SyncPlace) {
            if !roots.contains(where: { $0.url.path == place.url.path }) { roots.append(place) }
        }
        if let manual { include(manual) }
        if let selected, selected.library { include(selected.place) }
        if let current {
            let folder = on ? current.deletingLastPathComponent() : current
            if !on || !["/", "/Volumes", home, home + "/Library", home + "/Library/CloudStorage", home + "/Library/Mobile Documents"].contains(folder.path) {
                include(SyncPlace(name: SyncPlace.providerName(for: folder.path) ?? folder.lastPathComponent, url: folder))
            }
        }

        func isExplicit(_ root: SyncPlace) -> Bool { manual?.url.path == root.url.path || selected?.id == root.url.path }
        let keys = Dictionary(uniqueKeysWithValues: roots.map { root in
            (root.url.path, "\(on)\n\(recorded)\n\(isExplicit(root))\n\(current?.path ?? "")\n\(root.url.path)")
        })
        searchKeys = keys
        let scanned = await withTaskGroup(of: (Int, [Row]).self) { group in
            for (index, root) in roots.enumerated() {
                let service = index < services.count
                let explicit = isExplicit(root), picked = manual?.url.path == root.url.path
                let key = keys[root.url.path] ?? root.url.path
                group.addTask { [discovery] in
                    let rows = await discovery.read(key, keepsLate: true) { () throws -> [Row] in
                        let local = Reachability.isOnLocalDisk(root.url.path)
                        if !local && !explicit && !(recorded && root.url == current) {
                            return []
                        }
                        if !explicit && (service || !recorded) && !SyncPlace.directory(root.url) { return [] }
                        if service && !on && !picked && root.isDisconnected { return [] }
                        let place: SyncPlace
                        let deadline = ContinuousClock.now + .seconds(2)
                        do {
                            SyncPlace.fetchNames(in: root.url, until: deadline)
                            try root.checkRoot()
                            guard let folder = service ? root.serviceFolder() : root else {
                                if explicit { throw CocoaError(.fileReadUnknown) }
                                return []
                            }
                            if folder != root {
                                SyncPlace.fetchNames(in: folder.url, until: deadline)
                                try folder.checkRoot()
                            }
                            place = folder
                        } catch {
                            let denied = (error as? CocoaError)?.code == .fileReadNoPermission
                            return [Row(place: root, library: false, service: service, trouble: denied ? .denied : .failed)]
                        }
                        let resume = recorded && current?.path == place.url.path && SyncPlace.hasMarker(place.url)
                        if resume { return [Row(place: place, library: false, service: service, resuming: true)] }
                        let found = SyncPlace.libraries(in: place, limit: 100, local: local)
                        if !found.isEmpty {
                            return found.compactMap { library in
                                let same = library.url.path == current?.path
                                if same && on { return nil }
                                if same && recorded { return Row(place: library, library: false, service: false, resuming: true) }
                                let info = previous.first { $0.id == library.url.path && $0.library }?.info
                                return Row(place: library, library: true, service: service, info: info)
                            }
                        }
                        guard !on, service || explicit, selected?.id != place.url.path || selected?.library != true else { return [] }
                        let target = place.library(current: current, service: service, askingServers: false)
                        return [Row(place: place, library: false, service: service, target: target)]
                    }
                    let trouble = rows == nil ? .slow : rows?.first?.trouble
                    if let rows, trouble == nil { return (index, rows) }
                    let row = Row(place: root, library: false, service: service, trouble: trouble)
                    let known = trouble == .denied ? [] : previous.filter { $0.library && (!on || $0.id != current?.path) && ($0.id == root.url.path || $0.id.hasPrefix(root.url.path + "/")) }
                    if !known.isEmpty { return (index, on ? known : known + [row]) }
                    guard !on, service || explicit || recorded && current == root.url else { return (index, []) }
                    return (index, [row])
                }
            }
            var ordered = [(Int, [Row])]()
            for await result in group { ordered.append(result) }
            return ordered.sorted { $0.0 < $1.0 }.flatMap { $0.1 }
        }
        guard !Task.isCancelled, generation == ticket, current == model.data.fontLibrary?.url, on == model.syncOn else { return }
        missingStorage = available == nil && !on
        let storage = home + "/Library/CloudStorage/"
        let retained = missingStorage ? previous.filter { $0.library && $0.id.hasPrefix(storage) } : []
        let results = scanned + retained
        let wanted = selected?.id
        let hasLibrary = results.contains(where: \.library)
        let resumes = results.contains(where: \.resuming)
        var seen = Set<String>()
        var list = results.filter { row in
            if row.unavailable && row.id != wanted { return false }
            if row.service && !row.library && !row.resuming && hasLibrary && !resumes && row.id != wanted { return false }
            return seen.insert(row.id).inserted
        }
        list.sort { ($0.resuming ? 0 : $0.unavailable ? 2 : 1) < ($1.resuming ? 0 : $1.unavailable ? 2 : 1) }
        if let wanted, let index = list.firstIndex(where: { $0.id == wanted || $0.id.hasPrefix(wanted + "/") }),
           let old = rows.firstIndex(where: { $0.id == wanted }) {
            let item = list.remove(at: index)
            list.insert(item, at: min(old, list.count))
        }
        let match = wanted.flatMap { path in list.first { $0.id == path } ?? list.first { $0.id.hasPrefix(path + "/") } }
        if match == nil {
            chosen = false
            self.manual = nil
        }
        let unavailable = results.filter(\.unavailable)
        if troubled != unavailable { troubled = unavailable }
        if rows != list { rows = list }
        if self.selected != match ?? list.first { self.selected = match ?? list.first }
        updateOverdue(since: start)
        if !loaded { loaded = true }
        let libraries = list.filter(\.library)
        details = Task { [weak self, previews] in
            await withTaskGroup(of: (String, SyncPlace.Details?).self) { group in
                for row in libraries {
                    group.addTask {
                        let info = await previews.read(row.id, timeout: .seconds(60)) {
                            guard Reachability.isOnLocalDisk(row.id) else { throw CocoaError(.fileReadUnknown) }
                            return row.place.localDetails(reusing: row.info, countFonts: !on)
                        }
                        return (row.id, info)
                    }
                }
                for await (id, info) in group {
                    guard !Task.isCancelled, let self, self.generation == ticket,
                          let index = self.rows.firstIndex(where: { $0.id == id }) else { continue }
                    self.rows[index].info = info
                    if self.selected?.id == id { self.selected = self.rows[index] }
                }
            }
        }
    }

    private func confirmNewLibrary(_ model: AppModel, revision: Int) async -> Bool {
        guard !unanswered.isEmpty else { return true }
        let before = generation
        chosen = true
        await find(model)
        guard generation == before + 1, !Task.isCancelled, model.canStartSync, !model.syncOn else { return false }
        if let library = rows.first(where: { $0.library || $0.resuming }) {
            select(library)
            if library.library { message = String(localized: "Cicero found a library here. Turn on sync to use it.") }
            return false
        }
        for name in unanswered {
            guard model.canAskAboutSync(revision) else { return false }
            let alert = NSAlert()
            alert.messageText = String(localized: "Is your library in \(name)?")
            let denied = denied.contains(name)
            alert.informativeText = denied ? String(localized: "No access to “\(name)”") : String(localized: "\(name) isn’t ready yet. If your library is there, wait for it. Otherwise you’d have two.")
            alert.addButton(withTitle: denied ? String(localized: "Cancel") : String(localized: "Wait"))
            alert.addButton(withTitle: String(localized: "Turn On"))
            guard click.confirm({ alert.runModal() }) == .alertSecondButtonReturn else { return false }
        }
        return true
    }

    private func offer(_ shared: URL, name: String) {
        let place = SyncPlace(name: name, url: shared)
        let row = Row(place: place, library: true, service: false)
        rows.removeAll { $0.id == row.id }
        rows.insert(row, at: 0)
        manual = place
        select(row)
        message = String(localized: "Cicero found a library here. Turn on sync to use it.")
    }

    private func askAboutFonts(_ paths: Set<String>, active: Set<String>, keepsOriginals: Bool) -> Bool? {
        guard !paths.isEmpty else { return false }
        let single = paths.count == 1
        let alert = NSAlert()
        alert.messageText = single ? String(localized: "Also sync the font in your Fonts folder?")
            : String(localized: "Also sync the \(paths.count.plain) fonts in your Fonts folder?")
        if paths.isSubset(of: active) {
            alert.informativeText = single ? String(localized: "It moves to the library and stays active on this Mac.")
                : String(localized: "They move to the library and stay active on this Mac.")
        } else {
            alert.informativeText = single ? String(localized: "It moves to the library and stays off on this Mac.")
                : String(localized: "They move to the library. Fonts that are off stay off on this Mac.")
        }
        if keepsOriginals { alert.informativeText += " " + Self.keptOriginals }
        alert.addButton(withTitle: single ? String(localized: "Sync It Too") : String(localized: "Sync Them Too"))
        alert.addButton(withTitle: String(localized: "Keep on This Mac"))
        alert.addButton(withTitle: String(localized: "Cancel")).keyEquivalent = "\u{1b}"
        switch click.confirm({ alert.runModal() }) {
        case .alertFirstButtonReturn: return true
        case .alertSecondButtonReturn: return false
        default: return nil
        }
    }

    private func askToKeepFonts() -> Bool? {
        let alert = NSAlert()
        alert.messageText = String(localized: "Turn on sync without the fonts in your Fonts folder?")
        alert.informativeText = String(localized: "Cicero couldn’t find this drive’s unique ID, so it can’t move its library and the fonts in your Fonts folder there together.")
        alert.addButton(withTitle: String(localized: "Keep on This Mac"))
        alert.addButton(withTitle: String(localized: "Cancel")).keyEquivalent = "\u{1b}"
        return click.confirm({ alert.runModal() }) == .alertFirstButtonReturn ? false : nil
    }

    func begin(_ row: Row, on model: AppModel) {
        guard !searching, !row.unavailable, rows.contains(where: { $0.id == row.id && !$0.unavailable && $0.library == row.library }), working == nil, model.canStartSync, row.library || counted else { return }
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
            let recorded = (model.sync.pending || UserDefaults.standard.bool(forKey: "sync.hasRecord")) && model.data.fontLibrary != nil
            let result: (URL, String?, LibraryArrival, Bool)? = await check {
                let url = row.library ? place.url : place.startFolder(current: old, service: row.service)
                let same = old.map { SyncPlace.sameFolder(url, $0) } == true
                let refusal = same ? nil : ActivationEngine.refusal(forFontLibraryAt: url, current: old, folders: folders, locations: locations)
                guard refusal == nil else { return (url, refusal, .ordinary, false) }
                let arrival = await SyncPlace.arriving(in: url, search: true, waitForDownloads: false)
                if case .ready(let shared) = arrival {
                    guard let old, SyncPlace.sameFolder(shared, old) else { return (url, nil, arrival, false) }
                    return (url, nil, .ready(old), recorded)
                }
                return (url, nil, arrival, recorded && same && row.resuming)
            }
            guard let (url, refusal, arrival, resume) = result else { return }
            if let refusal { message = refusal; return }
            guard model.canStartSync, model.syncOn == wasOn, current == model.data.fontLibrary else {
                message = String(localized: "Couldn’t turn on sync. Try again.")
                return
            }
            var omissions = [String: Data]()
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
                    let isOwn = old.map { SyncPlace.sameFolder(url, $0) } == true
                    var isArriving = arrival == .possible && !isOwn
                    if isArriving, row.service {
                        guard let holds: Bool = await check({ SyncPlace.holdsNamedLibrary(url) }) else { return }
                        isArriving = holds
                    }
                    if isArriving {
                        guard model.canAskAboutSync(revision), model.confirmLibraryDestination(url, starting: true) else { return }
                    }
                    guard await confirmNewLibrary(model, revision: revision),
                          selected?.id == row.id, selected?.unavailable == false else { return }
                    let verified: ([SyncPlace], Bool, URL)? = await check {
                        guard SyncPlace.directory(place.url.resolvingSymlinksInPath()) else { return nil }
                        let (found, isComplete) = await SyncPlace.searching(in: place, limit: 600, opening: .seconds(5))
                        return (found, isComplete, place.library(current: old, service: row.service))
                    }
                    guard let (found, isComplete, destination) = verified else { return }
                    if found.count == 1, let match = found.first { return offer(match.url, name: place.name) }
                    guard found.isEmpty, destination.path == root.path, model.canStartSync, current == model.data.fontLibrary, !model.syncOn else {
                        message = found.isEmpty ? String(localized: "Couldn’t turn on sync. Try again.") : String(localized: "Choose one of the libraries inside this folder.")
                        return
                    }
                    if !isComplete, !isArriving {
                        guard model.canAskAboutSync(revision), model.confirmLibraryDestination(place.url, starting: true),
                              model.canStartSync, current == model.data.fontLibrary, !model.syncOn, selected?.id == row.id else { return }
                    }
                    let asked = fonts
                    let inPlace = root.path == old?.path
                    guard let staysHere: Bool = await check({
                        guard let old, !inPlace, !asked.isEmpty else { return false }
                        return ActivationEngine.movesByCopying(old, to: root) && ActivationEngine.movesByCopying(locations.userFonts, to: root)
                    }) else { return }
                    let keepsOriginals = !staysHere && !asked.isEmpty ? await self.keepsOriginals(in: [locations.userFonts], to: root) : false
                    guard model.canAskAboutSync(revision), let share = staysHere ? askToKeepFonts() : askAboutFonts(asked, active: model.shareActive, keepsOriginals: keepsOriginals) else { return }
                    guard let files: [String] = await check({ inPlace ? [] : old.map { ActivationEngine.filesToMove(in: $0, locations: locations) } ?? [] }) else { return }
                    guard await model.downloadFirst(files, to: .move, settingsRevision: revision) else { return }
                    guard current == model.data.fontLibrary, model.canStartSync, !model.syncOn else {
                        message = String(localized: "Couldn’t turn on sync. Try again.")
                        return
                    }
                    let paths = await model.personalFonts()
                    guard paths == asked else {
                        fonts = paths
                        message = String(localized: "The fonts in your Fonts folder changed. Try again.")
                        return
                    }
                    if !share {
                        do { omissions = try await ShareChoices.keepingLocal(paths) }
                        catch {
                            message = String(localized: "Couldn’t read the fonts in your Fonts folder. Check the files and try again.")
                            return
                        }
                    }
                    guard model.canStartSync, current == model.data.fontLibrary, !model.syncOn, selected?.id == row.id else { return }
                    let data = model.data
                    guard let writable: Bool = await check({
                        SyncStore.prepareSyncFolder(root, support: locations.support, data: data)
                    }) else { return }
                    guard writable, model.canStartSync, model.canApplySync, model.data == data, !model.syncOn else {
                        message = model.syncMessage(for: .cantWrite)
                        return
                    }
                    guard await model.personalFonts() == asked, model.canStartSync, model.data == data, !model.syncOn else {
                        message = String(localized: "The fonts in your Fonts folder changed. Try again.")
                        return
                    }
                    if share || !inPlace {
                        guard await model.transfer(share ? paths : [], intoLibrary: true, destination: root) else {
                            if !model.transferCancelled { message = String(localized: "Couldn’t move the fonts. Check both folders and the free space, then try again.") }
                            return
                        }
                    }
                }
                if !resume, UserDefaults.standard.bool(forKey: "sync.hasRecord") { await model.runSync(.newLibrary(old), omitting: omissions) }
                else { await model.runSync(.start, omitting: omissions) }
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
        let destination = syncOptions.selected?.folder, selected = syncOptions.selected?.id
        syncOptions.click.perform({ self.clickState(removing: removing) }) { [self] in
            guard destination == syncOptions.selected?.folder, selected == syncOptions.selected?.id,
                  current == data.fontLibrary, on == syncOn, syncStatus == status else { return }
            await action()
        }
    }
}
