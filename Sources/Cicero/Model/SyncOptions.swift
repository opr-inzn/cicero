import AppKit
import CiceroCore

@MainActor @Observable final class SyncOptions {
    nonisolated struct Row: Identifiable, Equatable, Sendable {
        let place: SyncPlace
        let library: Bool
        let service: Bool
        var id: String { place.url.path }
        var detail = ""
        var macs = [String]()
        var resuming = false
        var target: URL?
        var folder: URL { target ?? place.url }
    }

    var rows = [Row]()
    var selected: Row?
    private(set) var manual: SyncPlace?
    var share = true
    var fonts = Set<String>()
    var message: String?
    var working: String?
    var loaded = false
    private(set) var picks = 0
    var answerID: UUID?
    var own = false
    var questionMacs = [String]()
    private var chosen = false
    private var generation = 0

    func select(_ row: Row) {
        generation += 1
        chosen = true
        selected = row
        message = nil
    }

    func choose(_ model: AppModel) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        defer { picks += 1 }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let place = SyncPlace(name: url.lastPathComponent, url: url)
        manual = place
        select(Row(place: place, library: false, service: false))
        working = String(localized: "Looking for your library")
        Task {
            await refresh(model, details: false)
            working = nil
        }
    }

    func refresh(_ model: AppModel, details: Bool = true) async {
        generation += 1
        let ticket = generation
        let current = model.data.fontLibrary?.url
        let recorded = !model.syncOn && UserDefaults.standard.bool(forKey: "sync.hasRecord")
        let manual = manual, on = model.syncOn, selected = chosen ? selected : nil
        let previous = rows
        let base = current ?? model.locations.defaultFontLibrary
        let result = await Task.detached(priority: .utility) {
            let resume = recorded && current.map(SyncPlace.hasMarker) == true
            let services = SyncPlace.services()
            var roots = services
            if let manual { roots.append(manual) }
            if let current {
                let parent = current.deletingLastPathComponent()
                if on, parent.path != NSHomeDirectory(), parent.path != "/", parent.path != "/Volumes" {
                    roots.append(SyncPlace(name: parent.lastPathComponent, url: parent))
                }
                if !on && !resume { roots.append(SyncPlace(name: current.lastPathComponent, url: current)) }
            }
            let found = SyncPlace.libraries(in: roots)
            let currentPath = current?.resolvingSymlinksInPath().path
            var list = [Row]()
            func add(_ place: SyncPlace, library: Bool) {
                let path = place.url.resolvingSymlinksInPath().path
                guard !list.contains(where: { $0.place.url.resolvingSymlinksInPath().path == path }) else { return }
                let service = services.contains { $0.url.path == place.url.path }
                var row = Row(place: place, library: library, service: service)
                if let old = previous.first(where: { $0.id == row.id && $0.library == library }) { row = old }
                if !library { row.target = place.library(current: base, service: service) }
                row.resuming = resume && row.folder.path == current?.path
                list.append(row)
            }
            if resume, let current { add(SyncPlace(name: SyncPlace.providerName(for: current.path) ?? current.lastPathComponent, url: current), library: false) }
            for place in found where place.url.resolvingSymlinksInPath().path != currentPath || !on && !resume {
                add(place, library: true)
            }
            if !on {
                if list.isEmpty || resume {
                    for place in services where !list.contains(where: { $0.id.hasPrefix(place.url.path + "/") }) { add(place, library: false) }
                }
                for place in [manual, selected?.place].compactMap({ $0 }) {
                    let path = place.url.resolvingSymlinksInPath().path
                    if !found.contains(where: { $0.url.resolvingSymlinksInPath().path.hasPrefix(path + "/") }) {
                        add(place, library: selected?.id == place.url.path && selected?.library == true)
                    }
                }
            }
            return list
        }.value
        let personal: Set<String> = on ? [] : await model.personalFonts()
        guard !Task.isCancelled, generation == ticket, current == model.data.fontLibrary?.url, on == model.syncOn else { return }
        if !on { fonts = personal }
        let wanted = chosen ? self.selected?.id : nil
        var list = result
        if let wanted, let index = list.firstIndex(where: { $0.id == wanted || $0.id.hasPrefix(wanted + "/") }),
           let old = rows.firstIndex(where: { $0.id == wanted }) {
            let item = list.remove(at: index)
            list.insert(item, at: min(old, list.count))
        }
        rows = list
        self.selected = list.first { row in wanted.map { row.id == $0 || row.id.hasPrefix($0 + "/") } ?? false } ?? list.first
        loaded = true
        guard details else { return }
        for row in list where row.library && (row.macs.isEmpty || !on) {
            let info = await Task.detached(priority: .utility) { await row.place.details() }.value
            guard !Task.isCancelled, generation == ticket, let i = rows.firstIndex(where: { $0.id == row.id }) else { return }
            let count = info.count == 1 ? String(localized: "1 font") : String(localized: "\(info.count.plain) fonts")
            rows[i].detail = info.macs.isEmpty ? count : String(localized: "\(count) from \(info.macs.listed())")
            rows[i].macs = info.macs
            if self.selected?.id == row.id { self.selected = rows[i] }
        }
    }

    func begin(_ row: Row, on model: AppModel) {
        guard working == nil, model.canStartSync else { return }
        generation += 1
        message = nil
        questionMacs = row.macs
        working = row.library ? String(localized: "Joining your library in \(row.place.name)") : String(localized: "Moving your fonts to \(row.place.name)")
        Task {
            defer { working = nil }
            let old = model.data.fontLibraryPath.isEmpty ? model.locations.defaultFontLibrary : URL(fileURLWithPath: model.data.fontLibraryPath, isDirectory: true)
            let current = model.data.fontLibraryPath
            let wasOn = model.syncOn
            let locations = model.locations, folders = model.data.scannedFolders()
            let place = row.place
            let (url, refusal) = await Task.detached {
                let url = row.library ? place.url : place.startFolder(current: old, service: row.service)
                let same = url.resolvingSymlinksInPath().path == old.resolvingSymlinksInPath().path
                return (url, same ? nil : ActivationEngine.refusal(forFontLibraryAt: url, current: old, folders: folders, locations: locations))
            }.value
            if let refusal { message = refusal; return }
            let arrival = await SyncPlace.arriving(in: url, search: true)
            guard model.canStartSync, model.syncOn == wasOn, current == model.data.fontLibraryPath else { return }
            let recorded = UserDefaults.standard.bool(forKey: "sync.hasRecord")
            let resume = row.resuming && model.data.fontLibrary?.path == url.path && recorded
            switch arrival {
            case .ready(let shared):
                if !row.library && (!resume || shared.path != url.path) {
                    await refresh(model, details: false)
                    return
                }
                await model.runSync(resume && shared.path == url.path ? .start : .join(shared))
            case .waiting, .problem(.notDownloaded):
                model.waitForLibrary(url, joining: true)
                return
            case .ambiguous:
                message = String(localized: "Choose one of the libraries inside this folder.")
                await refresh(model)
                return
            case .problem(let problem):
                message = model.syncMessage(for: problem)
                return
            case .ordinary, .possible:
                if row.library { model.waitForLibrary(url, joining: true); return }
                if resume {
                    if arrival == .possible && !model.confirmLibraryDestination(url, starting: true) { return }
                } else {
                    let root = await Task.detached { place.library(current: old, service: row.service) }.value
                    let files = await Task.detached { ActivationEngine.filesToMove(in: old, locations: locations) }.value
                    guard await model.downloadFirst(files, to: .move), current == model.data.fontLibraryPath,
                          model.canStartSync, !model.syncOn else { return }
                    let paths: Set<String> = share ? fonts.intersection(await model.personalFonts()) : []
                    let ready = await Task.detached {
                        let found = SyncPlace.libraries(in: [place])
                        return found.isEmpty && place.library(current: old, service: row.service).path == root.path
                    }.value
                    guard ready, model.canStartSync, current == model.data.fontLibraryPath, !model.syncOn else {
                        await refresh(model, details: false)
                        return
                    }
                    guard await model.transfer(paths, intoLibrary: true, destination: root) else {
                        if !model.transferCancelled { message = String(localized: "Couldn’t move the fonts. Check both folders and the free space, then try again.") }
                        return
                    }
                }
                await model.runSync(!resume && recorded ? .newLibrary(old) : .start)
            }
            if model.syncOn { chosen = false }
            if !model.syncOn && model.sync.question == nil && model.syncMessage == nil && !model.sync.blocked {
                message = String(localized: "Couldn’t turn on sync. Try again.")
            }
        }
    }
}

extension AppModel {
    var canStartSync: Bool {
        syncReady && !syncBusy && job == nil && !isWorking && trashPlan == nil && waitingForLibrary == nil && sync.question == nil
    }
}
