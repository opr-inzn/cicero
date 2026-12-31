import AppKit
import CiceroCore
import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    nonisolated static let ciceroBackup = UTType(exportedAs: "com.maximilianinzinger.cicero.backup")
}

extension AppModel {
    // MARK: Export

    func families(of styles: [(family: Family, face: LibraryFace)]) -> [Family] {
        styles.reduce(into: [Family]()) { list, style in
            if !list.contains(where: { $0.id == style.family.id }) { list.append(style.family) }
        }
    }

    func exportStyles(_ styles: [(family: Family, face: LibraryFace)], families: [Family], named name: String?) {
        let chosen = Set(styles.map { SelectedStyle(familyID: $0.family.id, faceID: $0.face.id) })
        exportFonts(families, named: name, including: { chosen.contains(SelectedStyle(familyID: $0.id, faceID: $1.id)) })
    }

    func exportSelectionOrList() {
        let styles = selectedStyleTargets
        if !styles.isEmpty {
            let families = families(of: styles)
            let name = styles.count == 1 ? "\(styles[0].family.name) \(styles[0].face.face.styleName)"
                : families.count == 1 ? families[0].name : String(localized: "\(styles.count.plain) Styles")
            exportStyles(styles, families: families, named: name)
            return
        }
        let selected = selectedFamilies
        if !selected.isEmpty {
            afterDownloadingOnlineStyles(of: selected, to: .export) { [self] in exportFonts($0, named: nil) }
        } else {
            let items = Array(selectedItems), search = (appliedSearch, searchRules, searchMatchAll), list = (documentList, similarFamilyID, externalSimilar, similarStyleID)
            let showsMembers = list.0 == nil && list.1 == nil && list.2 == nil
            let export = { [self] in
                guard Set(items) == selectedItems, search == (appliedSearch, searchRules, searchMatchAll), list == (documentList, similarFamilyID, externalSimilar, similarStyleID) else {
                    return showToast(String(localized: "The selection or search changed, so nothing was exported"))
                }
                var including: (Family, LibraryFace) -> Bool = { _, _ in true }
                if showsMembers, items.contains(where: { if case .set = $0 { true } else { false } }) {
                    let faces = Set(faces(in: items).map(\.id))
                    including = { faces.contains($1.id) }
                }
                exportFonts(visibleFamilies, named: items.count == 1 ? selectionTitle : nil, including: including, folders: showsMembers ? exportFolders(for: items) : { _, _ in [[]] })
            }
            if showsMembers, search.0.isEmpty, search.1.isEmpty {
                afterDownloadingMembers(of: items, to: .export, then: export)
            } else {
                afterDownloadingOnlineStyles(of: visibleFamilies, to: .export) { _ in export() }
            }
        }
    }

    func canExport(_ item: SidebarItem) -> Bool {
        switch item {
        case .folder(WatchedFolder.adobeFontsID): false
        case .set, .smartSet, .tag, .folder, .subfolder, .foundry, .classification, .characterSet: true
        case .all, .active, .inactive, .temporary, .system, .recent, .problems: false
        }
    }

    func exportFonts(in rows: [SidebarRow]) {
        let items = rows.map(\.item)
        afterDownloadingMembers(of: items, to: .export) { [self] in
            let faces = Set(faces(in: items).map(\.id))
            let families = Family.mergedForExport(items.flatMap { families(in: $0) })
            exportFonts(families, named: rows.count == 1 ? rows[0].title : nil, including: { faces.contains($1.id) }, folders: exportFolders(for: items))
        }
    }

    private func exportFolders(for items: [SidebarItem]) -> (Family, LibraryFace) -> [[String]] {
        let chosen = Set(items.compactMap { item -> UUID? in
            guard case .set(let id) = item, data.sets.contains(where: { $0.id == id }) else { return nil }
            return id
        })
        let roots = chosen.filter { data.ancestorIDs(ofSet: $0).allSatisfy { !chosen.contains($0) } }
        guard roots.count > 1 || roots.contains(where: { !data.descendants(ofSet: $0).isEmpty }) else { return { _, _ in [[]] } }
        let names = Dictionary(data.sets.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        var places: [String: [(folder: [String], lookup: FontSet.Lookup)]] = [:]
        for root in data.sets.map(\.id) where roots.contains(root) {
            for set in data.subtreeSets(of: root) {
                let chain = data.ancestorIDs(ofSet: set.id) + [set.id]
                let below = chain.drop(while: { $0 != root }).dropFirst(roots.count > 1 ? 0 : 1)
                let place = (folder: below.compactMap { names[$0] }, lookup: set.lookup())
                for family in set.memberFamilies { places[family, default: []].append(place) }
            }
        }
        let loose = Set(faces(in: items.filter { item in !chosen.contains { item == .set($0) } }).map(\.id))
        return { family, face in
            var folders = (places[family.id] ?? []).filter { $0.lookup.contains(style: face.face.postScriptName, of: family.id) }.map(\.folder)
            if loose.contains(face.id) || folders.isEmpty { folders.insert([], at: 0) }
            return folders
        }
    }

    func exportFonts(_ families: [Family], named name: String?, including: (Family, LibraryFace) -> Bool = { _, _ in true }, folders: (Family, LibraryFace) -> [[String]] = { _, _ in [[]] }) {
        guard !refusesWhileReading() else { return }
        let plan = FontExportPlan(families: families, including: including, folders: folders)
        guard !plan.isEmpty else {
            let missing = families.filter { family in family.faces.contains { $0.isMissingFile && including(family, $0) } }
            let message = switch (missing.isEmpty, plan.protectedCount > 0) {
            case (true, true): String(localized: "Fonts that come with macOS or an app can’t be exported")
            case (false, false): missing.count == 1 ? String(localized: "“\(missing[0].name)” has no file in this location") : String(localized: "These fonts have no file in this location")
            case (false, true): String(localized: "These fonts have no file in this location or come with macOS or an app")
            case (true, false): String(localized: "No fonts to export")
            }
            return showToast(message)
        }
        let defaultName = name ?? (families.count == 1 ? families[0].name : String(localized: "\(families.count.plain) Families"))
        guard let choice = ExportPanel.run(name: defaultName) else { return }
        // Replace in the save panel must never trash the fonts themselves, or a folder holding them.
        let kept = FontExporter.keptPaths(in: library, data: data, locations: locations)
        Task {
            guard await downloadFirst(plan.items.flatMap(\.paths), to: .export) else { return }
            do {
                var note: String?
                let result = try await FontExporter(support: locations.support).export(plan, to: choice.url, format: choice.format, keeping: kept) { note = $0 }
                if note == nil { NSWorkspace.shared.activateFileViewerSelecting([result]) }
                showToast(note.map { plan.completionMessage.withFullStop + " " + $0 } ?? plan.completionMessage)
            } catch let refusal as KeptItemError {
                showToast(refusal.message)
            } catch {
                showToast(String(localized: "Couldn’t export the fonts"))
            }
        }
    }

    // MARK: Backup

    private var backup: LibraryBackup { LibraryBackup(locations: locations) }

    func saveSetupSnapshot(named name: String, nothingWas done: String) async -> Bool {
        let backup = backup
        let current = data
        let saved = await Task.detached(priority: .userInitiated) { (try? backup.saveSnapshot(current, named: name)) != nil }.value
        if !saved {
            let message = switch done {
            case "restored": String(localized: "Couldn’t save the current setup first, so nothing was restored")
            case "imported": String(localized: "Couldn’t save the current setup first, so nothing was imported")
            case "changed": String(localized: "Couldn’t save the current setup first, so nothing was changed")
            default: String(localized: "Couldn’t save the current setup first, so nothing was \(done)")
            }
            showToast(message)
        }
        return saved
    }

    private var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
    }

    func backupInventory() async -> [BackupFont] {
        while isShowingPart, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(100)) }
        return await backup.inventory(of: library, records: data.records, unusedVersions: versions.hidden)
    }

    func backUp(to destination: URL, fonts: [BackupFont], includeFonts: Bool, downloading: @escaping @MainActor (DownloadProgress) -> Void,
                progress: @escaping @Sendable (BackupProgress) -> Void) async throws -> (count: Int, note: String?)? {
        guard startJob(.backingUp) else { return nil }
        defer { endJob(.backingUp) }
        if includeFonts, !(await downloadFirst(fonts.map { ($0.path as NSString).expandingTildeInPath }, to: .backUp, progress: downloading)) { return nil }
        // Replace in the save panel must never trash a font, even when the sheet hasn't counted them yet.
        let kept = FontExporter.keptPaths(in: library, data: data, locations: locations)
        return try await backup.write(to: destination, userData: data, fonts: fonts, includeFonts: includeFonts, keeping: kept,
                                      appVersion: appVersion, progress: progress)
    }

    // MARK: Restore

    private func refusesWhileSharing() -> Bool {
        guard data.pendingShare != nil else { return false }
        showToast(String(localized: "Finish or stop sharing fonts first, in Preferences → Sync"))
        return true
    }

    private static var driveSilent: String { String(localized: "A drive didn’t answer in time, so nothing was restored. Check your drives and try again.") }

    private func endsLeftoverShare() async -> Bool {
        guard data.pendingShare != nil, job == nil else { return true }
        guard await waitUntilSharingKnown() else {
            showToast(Self.driveSilent)
            return false
        }
        guard !syncOn, !sync.removing else { return !refusesWhileSharing() }
        if await finishShare(stopping: true) { return true }
        showToast(String(localized: "Couldn’t finish sharing. Check the disk and try again."))
        return false
    }

    func restoreBackup() {
        guard !isStartingRestore else { return }
        isStartingRestore = true
        Task {
            defer { isStartingRestore = false }
            guard await endsLeftoverShare(), let contents = await chooseBackupToRestore() else { return }
            ask { $0.restorePrompt = contents }
        }
    }

    private func chooseBackupToRestore() async -> BackupContents? {
        if let job {
            showToast(job.waitMessage)
            return nil
        }
        let panel = NSOpenPanel()
        // By the declared type, and by extension in case the type isn't registered with macOS yet.
        panel.allowedContentTypes = [.ciceroBackup] + [UTType(filenameExtension: LibraryBackup.fileExtension)].compactMap { $0 }
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.prompt = String(localized: "Choose")
        panel.message = String(localized: "Choose a Cicero backup to restore.")
        guard panel.runModal() == .OK, let url = panel.url, await downloadFirst([url.path], files: .backups, to: .restore) else { return nil }
        do {
            return try await LibraryBackup.open(url)
        } catch let failure as LibraryBackup.Failure {
            showToast(failure.message)
        } catch {
            showToast(String(localized: "Couldn’t read the backup"))
        }
        return nil
    }

    enum SetupRestore {
        case merge, replace
    }

    private func asksToShare(_ count: Int) -> Bool? {
        let alert = NSAlert()
        alert.messageText = count == 1 ? String(localized: "Share 1 font from this backup with your other Macs?") : String(localized: "Share \(count.plain) fonts from this backup with your other Macs?")
        alert.informativeText = String(localized: "Your Macs now share Cicero’s Library. Keep on This Mac uses a separate folder on this Mac instead.")
        alert.addButton(withTitle: String(localized: "Keep on This Mac"))
        alert.addButton(withTitle: String(localized: "Share"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        return switch alert.runModal() {
        case .alertFirstButtonReturn: false
        case .alertSecondButtonReturn: true
        default: nil
        }
    }

    func restore(_ contents: BackupContents, setup: SetupRestore?, fonts: Bool, progress: @escaping @Sendable (Int, Int) -> Void, commit: @escaping () -> Bool) async {
        let canceled = String(localized: "Restore canceled")
        let leaving = String(localized: "Finish leaving sync first, in Preferences → Sync")
        guard !sync.removing else { return showToast(leaving) }
        guard !refusesWhileSharing(), startJob(.restoring) else { return }
        defer { endJob(.restoring) }
        if fonts {
            guard await waitUntilSharingKnown() else { return showToast(Task.isCancelled ? canceled : Self.driveSilent) }
            guard !sync.removing else { return showToast(leaving) }
        }
        let backup = backup, current = data
        let fontLibrary = setup == .replace && !contents.userData.fontLibraryPath.isEmpty ? nil : current.fontLibraryPath
        let library = current.fontLibrary?.path, isShared = libraryShared, own = ownSyncFile, waiting = waitingForLibrary, merges = setup == .merge
        let places = await Reachability.answer(within: .seconds(30)) {
            backup.places(for: contents, fontLibrary: fontLibrary, library: library, isShared: isShared, ownFile: own, waiting: waiting, fonts: fonts, merging: merges)
        }
        guard !Task.isCancelled else { return showToast(canceled) }
        guard let places else { return showToast(Self.driveSilent) }
        var shares = false
        if places.sharedFonts > 0 {
            guard let answer = await Self.outsideTasks({ self.asksToShare(places.sharedFonts) }) else { return }
            shares = answer
        }
        guard !Task.isCancelled else { return showToast(canceled) }
        guard await saveSetupSnapshot(named: "Before Restore", nothingWas: "restored"), await prepareActivation() else { return }

        let notStopped = String(localized: "Couldn’t turn off sync. Nothing was restored.")
        if setup == .replace, !(await waitForSync()) { return showToast(Task.isCancelled ? canceled : notStopped) }
        guard !Task.isCancelled else { return showToast(canceled) }
        var fontResult: FontRestoreResult?
        if fonts { fontResult = await backup.restoreFonts(contents, fontLibrary: fontLibrary, keepingOutOf: places.unclear + (shares ? [] : places.shared), progress: progress) }
        let fallbackFolder = (fontResult?.fallbackPaths.isEmpty ?? true) ? nil : backup.fallbackFolder
        let stop = { [self] (message: String) in
            if let fallbackFolder { addFallbackFolder(fallbackFolder) }
            if fontResult != nil { rescanQuietly() }
            showToast(message)
        }
        guard !Task.isCancelled else { return stop(canceled) }
        if setup == .replace {
            guard commit() else { return stop(canceled) }
            guard await prepareForReplace() else {
                return stop(fonts ? String(localized: "Couldn’t turn off sync. The font files were restored, but not the setup.") : notStopped)
            }
        }

        let restored = backup.userData(from: contents, fontLibrary: setup == .merge && fontResult == nil ? nil : fontLibrary,
                                       fallbackPaths: fontResult?.fallbackPaths ?? [:])
        let formerLibrary = current.fontLibraryPath
        let placed = (fontResult?.restoredPaths ?? []).union(fontResult?.fallbackPaths.values.map { $0 } ?? [])
        let isPresent = { (path: String) in places.present.contains(path) || placed.contains { $0 == path || $0.hasPrefix(path + "/") } }
        await enqueued { [restored] model in
            guard commit() else { return stop(canceled) }
            model.stopWaitingForLibrary()
            var summary = UserData.MergeSummary()
            switch setup {
            case .merge:
                var data = model.data
                let library = data.fontLibraryPath
                if !data.installsIntoFontLibrary, !library.isEmpty, fontResult?.restoredPaths.contains(where: { $0.hasPrefix(library + "/") }) == true,
                   data.keepFontLibraryAsLocation(hasFonts: true) != nil {
                    data.sidebar.hidden.remove(SidebarSection.folders.key)
                }
                summary = data.merge(restored, exists: isPresent)
                let gone = Set(model.data.folders.map(\.id)).subtracting(data.folders.map(\.id))
                model.data = data
                model.deselect { $0.location.map { gone.contains($0.id) } ?? false }
                guard fontResult != nil else {
                    model.rescanQuietly()
                    return model.showToast(Self.mergeSummary(summary, fonts: nil))
                }
            case .replace:
                var data = restored
                await model.endOffice(for: &data)
                data.records = model.data.records
                data.updateLicenseTags()
                data.keepFormerFontLibraryAsLocation(hasFonts: model.fontLibraryHasFonts)
                model.data = data
                model.selection = .all
                model.clearSearch()
            case nil:
                break
            }
            if let fallbackFolder { model.addFallbackFolder(fallbackFolder) }
            let off = await model.engine.moveIntoFontsFolderOff(fontResult?.turningOff ?? [:])
            let current = model.data.records
            let written = Set((fontResult?.restoredPaths ?? []).map { off.placed[$0] ?? $0 })
            var backupRecords = restored.records
            if setup == .merge {
                backupRecords.inPlace.formIntersection(written.union(fontResult?.newFallbackPaths ?? []))
                backupRecords.installedCopies = backupRecords.installedCopies.filter { written.contains($0.key) }
            }
            let merged = await Task.detached(priority: .userInitiated) { [backupRecords] in
                LibraryBackup.mergedRecords(current: current, backup: backupRecords, written: written,
                                            exists: { FileManager.default.fileExists(atPath: $0) }, isOnlineOnly: Reachability.isOnlineOnly)
            }.value
            model.data.records = merged.records
            model.data.records.office = current.office
            if setup == .merge {
                // The records of a copy on a disk that isn't connected stay, or Cicero would forget it turned that font on.
                model.data.records.installedCopies.merge(current.installedCopies) { new, _ in new }
                model.data.records.appFolderOrigins.merge(current.appFolderOrigins) { new, _ in new }
            }
            if setup != .merge { model.keepFontLibrariesAsLocations(former: formerLibrary) }
            var note = ""
            if !merged.reactivate.isEmpty {
                let wanted = Set(merged.reactivate)
                let library = try? await model.scanner.scan(model.scanInput, progress: { _ in })
                let found = Set(library?.families.flatMap(\.faces).flatMap { [$0.face.path] + $0.otherCopies } ?? [])
                let wishes = await UnsettledEntry.capture(wanted.intersection(found), wantOn: true, restoring: backupRecords, current: current)
                let outcome = await model.applyWanted(wishes, summarizing: true)
                let fallback = String(localized: "The backup was restored, but some fonts couldn’t be turned back on.")
                note = outcome?.result.restoreNote(wanted: wanted, fallback: fallback) ?? fallback
            }
            model.rescanQuietly()
            let message = setup == .merge ? Self.mergeSummary(summary, fonts: fontResult)
                : Self.restoreSummary(settings: setup == .replace, data: restored, fonts: fontResult)
            model.showToast(note.isEmpty ? message : message.withFullStop + " " + note)
        }
    }

    private func keepFontLibrariesAsLocations(former: String) {
        var changed = data
        if !changed.installsIntoFontLibrary, !changed.fontLibraryPath.isEmpty {
            changed.keepFontLibraryAsLocation(hasFonts: fontLibraryHasFonts(URL(fileURLWithPath: changed.fontLibraryPath, isDirectory: true)))
        }
        func standard(_ path: String) -> String { URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL.path }
        if !former.isEmpty, standard(former) != standard(changed.fontLibraryPath),
           !changed.folders.contains(where: { standard($0.path) == standard(former) }),
           fontLibraryHasFonts(URL(fileURLWithPath: former, isDirectory: true)) {
            changed.folders.append(WatchedFolder(path: former))
        }
        if changed != data { data = changed }
    }

    private func addFallbackFolder(_ folder: URL) {
        guard !data.folders.contains(where: { $0.path == folder.path }) else { return }
        data.folders.append(WatchedFolder(path: folder.path))
        data.sidebar.hidden.remove(SidebarSection.folders.key)
    }

    func enqueued(_ work: @escaping (AppModel) async -> Void) async {
        await withCheckedContinuation { continuation in
            let queued = enqueue { model in
                await work(model)
                continuation.resume()
            }
            if !queued { continuation.resume() }
        }
    }

    static func settingsCounts(sets: Int, smartSets: Int, tags: Int, locations: Int) -> [String] {
        var parts: [String] = []
        if case let n = sets, n > 0 { parts.append(n == 1 ? String(localized: "1 folder") : String(localized: "\(n.plain) folders")) }
        if case let n = smartSets, n > 0 { parts.append(n == 1 ? String(localized: "1 smart folder") : String(localized: "\(n.plain) smart folders")) }
        if case let n = tags, n > 0 { parts.append(n == 1 ? String(localized: "1 tag") : String(localized: "\(n.plain) tags")) }
        if case let n = locations, n > 0 { parts.append(n == 1 ? String(localized: "1 location") : String(localized: "\(n.plain) locations")) }
        return parts
    }

    private static func restoreSummary(settings: Bool, data: UserData, fonts: FontRestoreResult?) -> String {
        var parts: [String] = []
        if settings {
            let folders = data.sets.count, smart = data.smartSets.count
            if folders > 0 { parts.append(folders == 1 ? String(localized: "1 folder") : String(localized: "\(folders.plain) folders")) }
            if smart > 0 { parts.append(smart == 1 ? String(localized: "1 smart folder") : String(localized: "\(smart.plain) smart folders")) }
            if parts.isEmpty { parts.append(String(localized: "your settings")) }
        }
        if let fonts {
            let count = fonts.restored + fonts.fallback
            parts.append(count == 1 ? String(localized: "1 font file") : String(localized: "\(count.plain) font files"))
        }
        return ([String(localized: "Restored \(parts.listed())")] + restoreNotes(fonts)).joined(separator: String(localized: "; "))
    }

    private static func mergeSummary(_ summary: UserData.MergeSummary, fonts: FontRestoreResult?) -> String {
        var parts = settingsCounts(sets: summary.sets, smartSets: summary.smartSets, tags: summary.tags, locations: summary.locations)
        if case let n = summary.characterSets, n > 0 { parts.append(n == 1 ? String(localized: "1 coverage set") : String(localized: "\(n.plain) coverage sets")) }
        if case let n = summary.fontFiles, n > 0 { parts.append(n == 1 ? String(localized: "1 added font") : String(localized: "\(n.plain) added fonts")) }
        if let fonts, case let n = fonts.restored + fonts.fallback, n > 0 {
            parts.append(n == 1 ? String(localized: "1 font file") : String(localized: "\(n.plain) font files"))
        }
        let message = if !parts.isEmpty {
            String(localized: "Merged the backup and added \(parts.listed())")
        } else if summary.changed {
            String(localized: "Merged the backup with this Mac’s setup")
        } else {
            String(localized: "Nothing new in the backup")
        }
        return ([message] + restoreNotes(fonts)).joined(separator: String(localized: "; "))
    }

    private static func restoreNotes(_ fonts: FontRestoreResult?) -> [String] {
        var notes: [String] = []
        if let fonts, fonts.skipped > 0 {
            notes.append(fonts.skipped == 1 ? String(localized: "1 was already there") : String(localized: "\(fonts.skipped.plain) were already there"))
        }
        if let fonts, fonts.fallback > 0 {
            notes.append(fonts.fallback == 1
                ? String(localized: "1 couldn’t be restored to its original location and is in ~/\(LibraryBackup.fallbackFolderPath)")
                : String(localized: "\(fonts.fallback.plain) couldn’t be restored to their original locations and are in ~/\(LibraryBackup.fallbackFolderPath)"))
        }
        if let fonts, fonts.failed > 0 {
            notes.append(fonts.failed == 1 ? String(localized: "1 couldn’t be written") : String(localized: "\(fonts.failed.plain) couldn’t be written"))
        }
        return notes
    }
}

private enum ExportPanel {
    static func run(name: String) -> (url: URL, format: FontExportFormat)? {
        let panel = NSSavePanel()
        panel.title = String(localized: "Export Fonts")
        panel.directoryURL = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
        panel.canCreateDirectories = true
        panel.prompt = String(localized: "Export")
        panel.nameFieldLabel = String(localized: "Export As:")
        panel.nameFieldStringValue = name
        let choice = ExportChoice()
        let picker = NSHostingView(rootView: FormatPicker(choice: choice) { [weak panel] in
            if let panel { apply($0, to: panel) }
        })
        picker.setFrameSize(picker.fittingSize)
        panel.accessoryView = picker
        apply(choice.format, to: panel)
        defer { panel.accessoryView = nil }
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        return (url, url.pathExtension.lowercased() == "zip" ? .zip : choice.format)
    }

    private static func apply(_ format: FontExportFormat, to panel: NSSavePanel) {
        let typed = panel.nameFieldStringValue as NSString
        let base = typed.pathExtension.lowercased() == "zip" ? typed.deletingPathExtension : typed as String
        switch format {
        case .folder:
            panel.allowedContentTypes = []
            panel.nameFieldStringValue = base
        case .zip:
            panel.allowedContentTypes = [.zip]
            panel.nameFieldStringValue = base + ".zip"
        }
    }
}

@Observable
private final class ExportChoice {
    var format: FontExportFormat = .folder
}

private struct FormatPicker: View {
    @Bindable var choice: ExportChoice
    let onChange: (FontExportFormat) -> Void

    var body: some View {
        Picker("Format:", selection: $choice.format) {
            ForEach(FontExportFormat.allCases, id: \.self) { Text($0.title).tag($0) }
        }
        .fixedSize()
        .padding(.vertical, 12)
        .padding(.horizontal, 20)
        .onChange(of: choice.format) { onChange(choice.format) }
    }
}
