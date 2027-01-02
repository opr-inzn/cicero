import AppKit
import AudioToolbox
import CiceroCore

extension Array where Element == String {
    var uniqueNames: [String] {
        reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
    }
}

extension AppModel {
    // MARK: Activation

    func activateByDefault(_ families: [Family], inShownLocation: Bool? = nil) {
        if data.activatesTemporarily {
            activateTemporarily(families, inShownLocation: inShownLocation)
        } else {
            activate(families, inShownLocation: inShownLocation)
        }
    }

    func activateByDefault(_ faces: [LibraryFace], inShownLocation: Bool = false) {
        if data.activatesTemporarily {
            activateTemporarily(faces, inShownLocation: inShownLocation)
        } else {
            activate(faces, inShownLocation: inShownLocation)
        }
    }

    func activateOtherWay(_ families: [Family], inShownLocation: Bool? = nil) {
        if data.activatesTemporarily {
            activate(families, inShownLocation: inShownLocation)
        } else {
            activateTemporarily(families, inShownLocation: inShownLocation)
        }
    }

    func activateOtherWay(_ faces: [LibraryFace], inShownLocation: Bool = false) {
        if data.activatesTemporarily {
            activate(faces, inShownLocation: inShownLocation)
        } else {
            activateTemporarily(faces, inShownLocation: inShownLocation)
        }
    }

    func activate(_ families: [Family], confirmed: Bool = false, inShownLocation: Bool? = nil) {
        let inLocation = inShownLocation ?? !shownPlaces.isEmpty
        activate(families, confirmed: confirmed, inShownLocation: inLocation, places: clickedPlaces(inLocation))
    }

    private func activate(_ families: [Family], confirmed: Bool, inShownLocation inLocation: Bool, places: Set<SidebarItem>) {
        guard !refusesWhileReading(families.flatMap(\.faces)) else { return }
        if !confirmed, !goneFolders.isEmpty, refusesGone(families.flatMap(\.faces).filter(\.canActivate), in: places) { return }
        let source = locationName(of: places)
        if !confirmed, askFirstAboutMany(families, in: places, temporarily: false, then: { [weak self] in
            self?.activate(families, confirmed: true, inShownLocation: inLocation, places: places)
        }) {
            return
        }
        let intent = activeIntent
        afterDownloadingOnlineStyles(of: families, in: places, to: .turnOn, usingCopies: true, turningOn: true) { [self] families in
            activate(families.flatMap(\.faces), confirmed: confirmed, inShownLocation: inLocation, places: places, source: source, intent: intent, waited: true)
        }
    }

    private func askFirstAboutMany(_ families: [Family], in places: Set<SidebarItem>, temporarily: Bool, then run: @escaping () -> Void) -> Bool {
        guard data.asksBeforeActivating(families.count) else { return false }
        let online = onlineOnlyStylePaths(of: families, in: places)
        guard !online.isEmpty else { return false }
        let ids = families.filter { library.onlineOnlyFamilies[$0.id]?.contains(where: online.contains) == true }.map(\.id)
        return askFirstAboutMany(faces: families.flatMap(\.faces), alsoTurningOn: ids, temporarily: temporarily, then: run)
    }

    func onlineOnlyStylePaths(of families: [Family], in places: Set<SidebarItem>? = nil) -> Set<String> {
        guard !families.isEmpty, !library.onlineOnlyFamilies.isEmpty, !showsTemporary || openFamilyID != nil else { return [] }
        var paths = Set(families.flatMap { library.onlineOnlyFamilies[$0.id] ?? [] })
        guard !paths.isEmpty else { return [] }
        let places = places ?? shownPlaces
        if !places.isEmpty { paths.formIntersection(onlineOnlyFiles(in: places)) }
        return paths
    }

    func onlineOnlyFiles(in places: Set<SidebarItem>) -> Set<String> {
        var inPlaces = Set<String>()
        for place in places {
            switch place {
            case .folder(let id): inPlaces.formUnion(library.onlineOnlyFiles[id] ?? [])
            case .subfolder(let id, let rel): inPlaces.formUnion(onlineOnlyFiles(in: DownloadScope(folder: id, relativePath: rel)))
            default: break
            }
        }
        return inPlaces
    }

    func hasOnlineOnlyStyles(_ families: [Family], in places: Set<SidebarItem>? = nil) -> Bool {
        !onlineOnlyStylePaths(of: families, in: places).isEmpty
    }

    func afterDownloadingOnlineStyles(of families: [Family], in places: Set<SidebarItem>? = nil, to reason: DownloadReason, usingCopies: Bool = false, turningOn: Bool = false, replaced: Set<String>? = nil, then work: @escaping ([Family]) -> Void) {
        if reason == .export, refusesWhileReading() { return }
        let ids = families.map(\.id), places = places ?? shownPlaces
        var unlisted = onlineOnlyStylePaths(of: families, in: places)
        guard !unlisted.isEmpty else { return work(families) }
        let isGone = turningOn ? gonePaths() : { _ in false }
        unlisted = unlisted.filter { !isGone($0) }
        if unlisted.isEmpty, families.allSatisfy({ $0.faces.allSatisfy(\.isMissingFile) }) { return }
        let faces = turningOn ? firstCopies(families.flatMap(\.faces), in: places) : families.flatMap(\.faces)
        var listed = faces.filter { !$0.isMissingFile && !isGone($0.face.path) }.map(\.face.path)
        if turningOn, replaced == nil {
            return choosingVersions(of: faces, in: places) { [self] versions in
                afterDownloadingOnlineStyles(of: families, in: places, to: reason, usingCopies: usingCopies, turningOn: true, replaced: versions.map { replacedPaths(faces, by: $0) } ?? [], then: work)
            }
        }
        if let replaced {
            unlisted.subtract(replaced)
            listed.removeAll(where: replaced.contains)
        }
        if usingCopies { unlisted.subtract(listed) }
        guard !unlisted.isEmpty else { return work(families) }
        let keys = Set(ids.map { "family." + $0 })
        guard fetchingStyles.isDisjoint(with: keys) else { return showToast(String(localized: "Wait for the download to finish first")) }
        fetchingStyles.formUnion(keys)
        let copies = usingCopies ? data.records.office.filter { !unlisted.contains($0.key) } : [:]
        afterDownloading(Array(unlisted) + listed, to: reason, copies: copies, otherwise: { [weak self] in self?.fetchingStyles.subtract(keys) }) { [weak self] in
            guard let self else { return }
            Task {
                defer { self.fetchingStyles.subtract(keys) }
                await self.waitForScan(self.rescanQuietly())
                let gone = !places.isEmpty && places.allSatisfy(self.isGone(_:))
                let only = places.isEmpty ? nil : self.onlyIn(places)
                let inPlaces = places.map(self.filter(for:))
                let found = gone ? [] : ids.compactMap { id -> Family? in
                    guard let family = self.library.family(id), inPlaces.isEmpty || inPlaces.contains(where: { $0(family) }) else { return nil }
                    return only?[id] ?? family
                }
                guard !found.isEmpty else {
                    if turningOn, gone || self.stillKept(families.flatMap(\.faces)).isEmpty { return }
                    return self.showToast(families.count == 1 ? String(localized: "“\(families[0].name)” is no longer in the library") : String(localized: "These families are no longer in the library"))
                }
                work(found)
            }
        }
    }

    func activate(_ faces: [LibraryFace], confirmed: Bool = false, inShownLocation: Bool = false, places: Set<SidebarItem>? = nil, source: String? = nil, intent: ActiveIntent? = nil, waited: Bool = false) {
        let places = places ?? clickedPlaces(inShownLocation)
        guard !refusesWhileReading(faces) else { return }
        let targets = firstCopies(faces.filter(\.canActivate), in: places)
        guard !targets.isEmpty else { return showToast(String(localized: "Already active")) }
        guard !refusesGone(targets, in: places, silently: waited) else { return }
        let source = inShownLocation ? source ?? locationName(of: places) : ""
        if !confirmed, let prompt = manyActivationPrompt(for: targets, temporarily: false) {
            afterManyConfirmed[prompt.id] = { [weak self] in self?.activate(targets, confirmed: true, inShownLocation: inShownLocation, places: places, source: source, waited: true) }
            return ask(overActivationSheets: true) { $0.manyActivationPrompt = prompt }
        }
        if inShownLocation, let plan = CopyChooser.locationSwitchPlan(for: targets, records: data.records, library: library) {
            return handleLocationSwitch(plan, source: source, places: places)
        }
        performActivation(targets, reserved: intent, places: places)
    }

    func prepareActivation() async -> Bool {
        guard !awaitingPrivateLibrary else { return false }
        guard await store.prepareForActivation() else {
            showToast(String(localized: "Couldn’t back up the setup. Check disk space and permissions."))
            return false
        }
        return true
    }

    func applyWanted(_ wishes: [String: UnsettledEntry], cleanup: [ActivationCleanup] = [], recovering: Bool = false, intent: ActiveIntent? = nil, publishedImport: Bool = false, summarizing: Bool = false) async -> ActivationOutcome? {
        guard !awaitingPrivateLibrary else { return nil }
        let outcome = await ActivationRunner.run(wishes, store: store, engine: engine, current: { self.data },
                                                 publish: publishActivation, cleanup: cleanup, recovering: recovering, intent: intent, publishedImport: publishedImport)
        guard outcome.saved || summarizing else {
            showToast(outcome.result.message)
            return nil
        }
        return outcome
    }

    func runWantedActivation(_ faces: [LibraryFace], intent: ActiveIntent?) async -> ActivationResult {
        if awaitingPrivateLibrary { return removalInProgress(faces) }
        let result = await ActivationRunner.change(faces, on: true, intent: intent, store: store, engine: engine, current: { self.data }, publish: publishActivation)
        let failed = Set(result.failed)
        await scanner.forgetGone(faces.filter { failed.contains($0.face.path) && expectedFacePositions[$0.id] != .off }.map(\.face.path))
        return result
    }

    private func removalInProgress(_ faces: [LibraryFace]) -> ActivationResult {
        let message = sync.removing || sync.removalNotice ? String(localized: "This Mac was removed from sync.") : String(localized: "The font library changed. Try again.")
        return ActivationResult(records: data.records, succeeded: 0, failed: faces.map(\.face.path), message: message)
    }

    func runWantedDeactivation(_ faces: [LibraryFace], intent: ActiveIntent?, removingLocation: Bool = false) async -> ActivationResult {
        if awaitingPrivateLibrary { return removalInProgress(faces) }
        await finishRenames(only: Set(faces.map(\.face.path)))
        unfinishedRenames.subtract(data.records.inPlace)
        if !removingLocation, !data.records.sharedActivations.isEmpty {
            let keys = Set(faces.map { SharedActivation.key($0.face) })
            data.records.sharedActivations = data.records.sharedActivations.filter { $0.value.faces.isDisjoint(with: keys) }
        }
        var engine = engine
        engine.remembersOff = !removingLocation
        return await ActivationRunner.change(faces, on: false, intent: intent, store: store, engine: engine, current: { self.data }, publish: publishActivation)
    }

    func runWantedSwitch(_ switches: [CopySwitch], trashingCopies: Bool, temporarily: Bool = false, intent: ActiveIntent? = nil) async -> ActivationResult {
        guard !awaitingPrivateLibrary else { return removalInProgress(switches.flatMap { $0.others + [$0.target].compactMap { $0 } }) }
        return await ActivationRunner.switchVersions(switches, trashingCopies: trashingCopies, store: store, engine: engine,
                                              current: { self.data }, publish: publishActivation, temporarily: temporarily, intent: intent)
    }

    func runWantedInstall(_ paths: [String], moving: Bool, first: String?, intent: ActiveIntent?, engine: ActivationEngine) async -> ActivationResult {
        await ActivationRunner.install(paths, moving: moving, first: first, intent: intent, store: store, engine: engine,
                                       progress: { done, total in
            self.fileStage = done == total ? .activating : .copying(done, total)
        }, current: { self.data }, publish: publishActivation)
    }

    func performActivation(_ faces: [LibraryFace], note: String? = nil, automatic: Bool = false, reserved: ActiveIntent? = nil, added: AddedLocations? = nil, places: Set<SidebarItem> = [], again: Bool = false) {
        let intent = automatic ? nil : (reserved ?? activeIntent)?.including(faces)
        let returning = UUID()
        facesReturning[returning] = faces
        choosingVersions(of: faces, exact: automatic, in: places) { [self] chosen in
            let ready = keptVersions(faces, as: chosen, in: places).versions.map(\.face.path)
            let checked = chosen.map { _ in Set(ready) }
            afterDownloading(ready, to: .turnOn, copies: data.records.office, otherwise: { [self] in facesReturning[returning] = nil }) { [self] in
                let (faces, versions) = keptVersions(faces, as: chosen, in: places)
                guard !faces.isEmpty else {
                    facesReturning[returning] = nil
                    return
                }
                facesReturning[returning] = versions
                let operation = expect(chosen == nil ? faces : faces + versions, at: .on)
                let queued = enqueue { model in
                    defer { model.facesReturning[returning] = nil }
                    let (faces, versions, online, changed) = await model.versionsToTurnOn(faces, exact: automatic, in: places, checked: checked, copies: true)
                    model.facesReturning[returning] = versions
                    if changed { model.expect(only: faces + versions, in: operation) }
                    guard !faces.isEmpty else {
                        model.finish(ActivationResult(records: model.data.records, succeeded: 0, failed: [], message: ""), operation: operation)
                        return
                    }
                    guard online.isEmpty else {
                        if again { return model.finishUndownloaded(online, of: versions, operation: operation) }
                        model.releaseUndo(operation)
                        return model.performActivation(faces, note: note, automatic: automatic, reserved: intent, added: added, places: places, again: true)
                    }
                    let records = model.data.records
                    var result = await model.runWantedActivation(versions, intent: changed ? intent?.including(versions) : intent)
                    let shown = model.leaveOutGoingOff(versions, from: &result, records: records)
                    if let note, automatic || result.failed.isEmpty, !result.message.isEmpty {
                        result.message = result.message.withFullStop + " " + note
                    }
                    var undo = model.undo(restoring: shown, result: result, records: records, syncActive: !automatic)
                    if let added, !result.message.isEmpty, added.folders.allSatisfy({ folder in !model.foldersLeaving.contains(folder.id) && model.data.folders.contains { $0.id == folder.id } }) {
                        result.message = added.message.withFullStop + " " + result.message
                        undo = { _ in added.undo() }
                    }
                    model.finish(result, operation: operation, undo: undo)
                }
                if !queued { facesReturning[returning] = nil }
            }
        }
    }

    private func clickedPlaces(_ inShownLocation: Bool) -> Set<SidebarItem> {
        showsTemporary && openFamilyID == nil ? [.temporary] : inShownLocation ? shownPlaces : []
    }

    private func choosingVersions(of faces: [LibraryFace], exact: Bool = false, in places: Set<SidebarItem>, then work: @escaping ([LibraryFace]?) -> Void) {
        guard !exact, !places.contains(.temporary), engine.choosesVersions(of: faces) else { return work(nil) }
        let engine = activationEngine(for: faces, in: places)
        Task { work(await engine.lastActiveVersions(of: faces)) }
    }

    private func firstCopies(_ faces: [LibraryFace], in places: Set<SidebarItem>) -> [LibraryFace] {
        guard faces.contains(where: \.isPreferred) else { return faces }
        let matches = places.allSatisfy { $0.location != nil } ? copyMatcher(for: places) : nil
        return faces.map { $0.first(where: matches ?? { _ in true }) }
    }

    private func keptVersions(_ faces: [LibraryFace], as chosen: [LibraryFace]?, in places: Set<SidebarItem>) -> (faces: [LibraryFace], versions: [LibraryFace]) {
        guard !goneFolders.isEmpty else { return (faces, chosen ?? faces) }
        guard let chosen else {
            let kept = stillKept(faces)
            return (kept, withoutGoneCopies(kept))
        }
        let kept = Set(stillKept(faces + chosen).map(\.id)), fromGone = places.contains(where: isGone)
        let pairs = zip(faces, chosen).compactMap { face, version -> (LibraryFace, LibraryFace)? in
            if fromGone, !kept.contains(face.id) { return nil }
            return kept.contains(version.id) ? (face, version) : kept.contains(face.id) ? (face, face) : nil
        }
        return (pairs.map(\.0), withoutGoneCopies(pairs.map(\.1)))
    }

    private func withoutGoneCopies(_ faces: [LibraryFace]) -> [LibraryFace] {
        let copies = faces.flatMap(\.copies).map(\.libraryFace), kept = stillKept(copies)
        guard kept.count < copies.count else { return faces }
        let ids = Set(kept.map(\.id))
        return faces.map { face in
            LibraryFace(face: face.face, state: face.state, copies: face.copies.filter { ids.contains($0.face.id) }, dateAdded: face.dateAdded, app: face.app, folderIDs: face.folderIDs)
        }
    }

    func versionsToTurnOn(_ faces: [LibraryFace], exact: Bool = false, in places: Set<SidebarItem>, checked: Set<String>?,
                                  copies: Bool) async -> (faces: [LibraryFace], versions: [LibraryFace], online: [String], changed: Bool) {
        var chosen = faces, found: [String] = []
        let chooses = checked != nil || !exact && !places.contains(.temporary) && engine.choosesVersions(of: faces)
        if chooses {
            chosen = await activationEngine(for: faces, in: places).lastActiveVersions(of: faces)
            found = await Reachability.onlineOnly(among: faces + chosen, except: checked ?? Set(faces.map(\.face.path)), copies: copies ? data.records.office : [:], in: locations.userFonts)
        }
        let (kept, versions) = keptVersions(faces, as: chooses ? chosen : nil, in: places)
        let changed = kept.count != faces.count || checked != nil || chooses && zip(kept, versions).contains { $0.id != $1.id }
        return (kept, versions, found.isEmpty ? [] : versions.map(\.face.path).filter(found.contains), changed)
    }

    private func finishUndownloaded(_ online: [String], of versions: [LibraryFace], operation: Int) {
        let failed = Set(online).count, count = Set(versions.map(\.face.path)).count
        let message = count == 1 ? String(localized: "Couldn’t download the font file. Check your connection and try again")
            : String(localized: "Couldn’t download \(failed.plain) of \(count.plain) files. Check your connection and try again")
        finish(ActivationResult(records: data.records, succeeded: 0, failed: online, message: message), operation: operation)
    }

    private func replacedPaths(_ faces: [LibraryFace], by versions: [LibraryFace]) -> Set<String> {
        Set(faces.map(\.face.path)).subtracting(versions.map(\.face.path))
    }

    private func leaveOutGoingOff(_ faces: [LibraryFace], from result: inout ActivationResult, records: ActivationRecords) -> [LibraryFace] {
        let goingOff = filesGoingOff.values.reduce(into: Set<String>()) { $0.formUnion($1) }
        let shown = faces.filter { !goingOff.contains($0.face.path) || result.switched[$0.id] != nil }
        if shown.count < faces.count {
            let failed = FailedFiles(result, faces: faces, records: records)
            result.message = ActivationEngine.activatedMessage(for: shown) { !failed.paths(of: $0).isEmpty }
        }
        return shown
    }

    func gonePaths() -> (String) -> Bool {
        let gone = goneFolders
        lazy var isListed = libraryPaths()
        return { path in gone.contains(where: path.hasPrefix) && !isListed(path) }
    }

    func stillKept(_ faces: [LibraryFace]) -> [LibraryFace] {
        guard !goneFolders.isEmpty else { return faces }
        let isGone = gonePaths()
        return faces.filter { $0.app != nil || data.records.inPlace.contains($0.face.path) || !isGone($0.face.path) }
    }

    private func refusesGone(_ faces: [LibraryFace], in places: Set<SidebarItem>, silently: Bool = false) -> Bool {
        let faces = firstCopies(faces, in: places)
        guard !faces.isEmpty, stillKept(faces).isEmpty, places.contains(where: { $0 == .temporary || isGone($0) }) || !engine.remembersVersions || stillKept(faces.flatMap(\.copies).map(\.libraryFace)).isEmpty else { return false }
        if !silently { showGone(one: Set(faces.map(\.face.familyName)).count == 1) }
        return true
    }

    private func refusesGone(_ items: [SidebarItem], temporarily: Bool) -> Bool {
        if items.allSatisfy(isGone) {
            showGone(one: false)
            return true
        }
        return !goneFolders.isEmpty && refusesGone(faces(in: items, turningOn: true).filter(temporarily ? \.canActivateTemporarily : \.canActivate), in: Set(items))
    }

    private func showGone(one: Bool) {
        guard toastUndo == nil else { return }
        showToast(one ? String(localized: "This font is no longer in your library.") : String(localized: "These families are no longer in the library"))
    }

    private func stillInLibrary(_ faces: [LibraryFace], without leaving: Set<UUID> = []) -> [LibraryFace] {
        let isListed = libraryPaths(without: leaving)
        return faces.filter { $0.app != nil || isListed($0.face.path) }
    }

    private func serverPlaces(of faces: [LibraryFace], without leaving: Set<UUID>) -> Set<String> {
        guard !faces.isEmpty else { return [] }
        return FolderPath.onServers(data.scannedFolders().filter { !leaving.contains($0.id) }.map(\.path) + data.fontFiles + faces.map(\.face.path))
    }

    // Outside the queue, where a server that never answers holds up neither other changes nor a quit.
    private func enqueue(lookingUp places: @escaping (AppModel) -> Set<String>, then work: @escaping (AppModel, _ found: Bool) async -> Void) {
        let looked = places(self), mounts = FolderPath.mounts
        func queue(_ found: Bool) {
            enqueue { model in
                guard !found || mounts == FolderPath.mounts && places(model).isSubset(of: looked) else { return model.enqueue(lookingUp: places, then: work) }
                await work(model, found)
            }
        }
        if looked.isEmpty { queue(true) } else { Task { queue(await FolderPath.lookUp(looked)) } }
    }

    private func placesToLookUp(removing ids: Set<UUID>, bringingBack folders: [WatchedFolder] = []) -> Set<String> {
        let places = serverPlaces(of: keptFonts(in: data.folders.filter { ids.contains($0.id) && $0.appName == nil }, leavingOutStaying: false), without: ids)
        return places.isEmpty ? [] : places.union(FolderPath.onServers(folders.map(\.path)))
    }

    private func enqueueRemoval(of ids: Set<UUID>, bringingBack folders: [WatchedFolder] = [], then work: @escaping (AppModel) async -> Void) {
        if !store.isReadOnly { foldersLeaving.formUnion(ids) }
        enqueue(lookingUp: { $0.placesToLookUp(removing: ids, bringingBack: folders) }) { model, found in
            model.foldersLeaving.subtract(ids)
            if found { return await work(model) }
            model.rescan()
            model.showToast(String(localized: "Some fonts couldn’t be turned off, so the locations were kept."))
        }
    }

    private func libraryPaths(without leaving: Set<UUID> = []) -> (String) -> Bool {
        let prefixes = data.scannedFolders().filter { !leaving.contains($0.id) }.flatMap { FolderPath.prefixes(of: $0) }
            + [locations.userFonts.path + "/", locations.allUsersFonts.path + "/"]
        let files = Set(data.fontFiles.flatMap(FolderPath.spellings(of:)))
        return { path in
            FolderPath.spellings(of: path).contains { path in
                files.contains(path) || prefixes.contains(where: path.hasPrefix) || WatchedFolder.detectAppName(forPath: path) != nil
            }
        }
    }

    func activateTemporarily(_ families: [Family], confirmed: Bool = false, inShownLocation: Bool? = nil) {
        let inLocation = inShownLocation ?? !shownPlaces.isEmpty
        activateTemporarily(families, confirmed: confirmed, inShownLocation: inLocation, places: clickedPlaces(inLocation))
    }

    private func activateTemporarily(_ families: [Family], confirmed: Bool, inShownLocation inLocation: Bool, places: Set<SidebarItem>) {
        guard !refusesWhileReading(families.flatMap(\.faces)) else { return }
        if !confirmed, !goneFolders.isEmpty, refusesGone(families.flatMap(\.faces).filter(\.canActivateTemporarily), in: places) { return }
        if !confirmed, askFirstAboutMany(families, in: places, temporarily: true, then: { [weak self] in
            self?.activateTemporarily(families, confirmed: true, inShownLocation: inLocation, places: places)
        }) {
            return
        }
        afterDownloadingOnlineStyles(of: families, in: places, to: .turnOn, turningOn: true) { [self] families in
            activateTemporarily(families.flatMap(\.faces), confirmed: confirmed, inShownLocation: inLocation, places: places, waited: true)
        }
    }

    func activateTemporarily(_ faces: [LibraryFace], confirmed: Bool = false, inShownLocation: Bool = false, places: Set<SidebarItem>? = nil, waited: Bool = false) {
        let places = places ?? clickedPlaces(inShownLocation)
        guard !refusesWhileReading(faces) else { return }
        let targets = firstCopies(faces.filter(\.canActivateTemporarily), in: places)
        guard !targets.isEmpty else { return showToast(String(localized: "Already active")) }
        guard !refusesGone(targets, in: places, silently: waited) else { return }
        if !confirmed, let prompt = manyActivationPrompt(for: targets, temporarily: true) {
            afterManyConfirmed[prompt.id] = { [weak self] in self?.activateTemporarily(targets, confirmed: true, inShownLocation: inShownLocation, places: places, waited: true) }
            return ask(overActivationSheets: true) { $0.manyActivationPrompt = prompt }
        }
        if inShownLocation {
            let installedCopies = data.records.installedCopies
            var free: [LibraryFace] = []
            var blocked: [(face: LibraryFace, copies: [FaceCopy])] = []
            for face in targets {
                let others = face.copies.filter { $0.state.isActive && installedCopies[$0.face.path] != face.face.path }
                if others.isEmpty { free.append(face) } else { blocked.append((face, others)) }
            }
            if !blocked.isEmpty {
                let note = activeCopyMessage(for: blocked.map(\.face), copies: blocked.flatMap(\.copies))
                guard !free.isEmpty else { return showToast(note) }
                return performTemporaryActivation(free, note: note, places: places)
            }
        }
        performTemporaryActivation(targets, places: places)
    }

    private func performTemporaryActivation(_ faces: [LibraryFace], note: String? = nil, places: Set<SidebarItem> = [], again: Bool = false) {
        let root = data.fontLibrary?.path
        choosingVersions(of: faces, in: places) { [self] chosen in
            let ready = keptVersions(faces, as: chosen, in: places).versions.map(\.face.path)
            let checked = chosen.map { _ in Set(ready) }
            afterDownloading(ready, to: .turnOn) { [self] in
                let (faces, versions) = keptVersions(faces, as: chosen, in: places)
                guard !faces.isEmpty else { return }
                let operation = expect(chosen == nil ? faces : faces + versions, at: .on)
                enqueue { model in
                    let (faces, versions, online, changed) = await model.versionsToTurnOn(faces, in: places, checked: checked, copies: false)
                    if changed { model.expect(only: faces + versions, in: operation) }
                    guard !model.awaitingPrivateLibrary, root == model.data.fontLibrary?.path else {
                        model.finish(model.removalInProgress(faces), operation: operation)
                        return
                    }
                    guard !faces.isEmpty else {
                        model.finish(ActivationResult(records: model.data.records, succeeded: 0, failed: [], message: ""), operation: operation)
                        return
                    }
                    guard online.isEmpty else {
                        if again { return model.finishUndownloaded(online, of: versions, operation: operation) }
                        model.releaseUndo(operation)
                        return model.performTemporaryActivation(faces, note: note, places: places, again: true)
                    }
                    let records = model.data.records
                    var result = await model.engine.activateTemporarily(versions, records: records)
                    if let note, result.failed.isEmpty, !result.message.isEmpty {
                        result.message += ". " + note
                    }
                    model.finish(result, operation: operation, undo: model.undo(restoring: versions, result: result, records: records))
                }
            }
        }
    }

    private func handleLocationSwitch(_ plan: LocationSwitchPlan, source: String, places: Set<SidebarItem>) {
        if plan.others.isEmpty {
            let note = activeCopyMessage(for: plan.locked.map(\.face), copies: plan.locked.flatMap(\.copies))
            guard !plan.styles.isEmpty else { return showToast(note) }
            return performActivation(plan.styles, note: note, places: places)
        }
        let request = LocationSwitchRequest(libraryRoot: data.fontLibrary?.path, source: source, plan: plan)
        ask { $0.locationSwitchPrompt = request }
    }

    func confirmLocationSwitch(_ request: LocationSwitchRequest) {
        afterDownloading(stillKept(request.plan.switches.compactMap(\.target)).map(\.face.path), to: .turnOn) { [self] in
            guard request.libraryRoot == data.fontLibrary?.path else { return sharingChanged() }
            let operation = expect(request.plan.styles, at: .on)
            let lockedNote = request.plan.locked.isEmpty
                ? nil
                : activeCopyMessage(for: request.plan.locked.map(\.face), copies: request.plan.locked.flatMap(\.copies))
            enqueue { model in
                guard request.libraryRoot == model.data.fontLibrary?.path else {
                    model.finish(model.removalInProgress(request.plan.styles), operation: operation)
                    return
                }
                let records = model.data.records
                let kept = Set(model.stillKept(request.plan.styles).map(\.id))
                let switches = request.plan.switches.filter { $0.target.map { kept.contains($0.id) } ?? true }
                let styles = switches.compactMap(\.target)
                guard !styles.isEmpty else {
                    model.finish(ActivationResult(records: records, succeeded: 0, failed: [], message: ""), operation: operation)
                    return
                }
                let intent = model.activeIntent?.including(styles + switches.flatMap(\.others))
                var result = await model.runWantedSwitch(switches, trashingCopies: false, intent: intent)
                if result.failed.isEmpty, result.message.isEmpty {
                    let count = Set(styles.map(\.face.familyName)).count
                    result.message = (count == 1 ? String(localized: "Using copy in \(request.source)") : String(localized: "Using copies in \(request.source)"))
                        + (lockedNote.map { ". \($0)" } ?? "")
                }
                let undo = result.failed.isEmpty ? model.undo(restoring: styles + switches.flatMap(\.others), result: result, records: records, syncActive: true) : nil
                model.finish(result, operation: operation, undo: undo)
            }
        }
    }

    private func manyActivationPrompt(for faces: [LibraryFace], temporarily: Bool) -> ManyActivationPrompt? {
        ActivationQuestions.many(for: faces, temporarily: temporarily, data: data)
    }

    func confirm(_ prompt: ManyActivationPrompt) {
        manyActivationPrompt = nil
        afterManyConfirmed.removeValue(forKey: prompt.id)?()
    }

    func dismissManyActivationPrompt(_ id: UUID? = nil) {
        guard let current = manyActivationPrompt, id == nil || current.id == id else { return }
        afterManyConfirmed[current.id] = nil
        manyActivationPrompt = nil
    }

    func deactivate(_ families: [Family], inShownLocation: Bool? = nil) {
        deactivate(families.flatMap(\.faces), inShownLocation: inShownLocation ?? !shownPlaces.isEmpty)
    }

    func deactivate(_ faces: [LibraryFace], inShownLocation: Bool = false, onlyTheseFiles: Bool = false) {
        guard !refusesWhileReading(faces) else { return }
        let expanded: [LibraryFace]
        if inShownLocation, let matches = copyMatcher(for: shownPlaces) {
            var seen = Set<FaceID>()
            expanded = faces.flatMap { face -> [LibraryFace] in
                let copies = matches(FaceCopy(face)) ? face.copies(where: matches) : [face]
                return copies.isEmpty ? [face] : copies
            }.filter { seen.insert($0.id).inserted }
        } else {
            expanded = onlyTheseFiles ? faces : faces.withActiveCopies(untilQuit: showsTemporary && openFamilyID == nil)
        }
        let targets = expanded.filter(\.canDeactivate)
        guard !targets.isEmpty else {
            return showToast(expanded.contains { $0.state.isActive } ? String(localized: "These fonts are managed by macOS or another app") : String(localized: "Nothing to deactivate"))
        }
        guard !isSwitchingCopies(of: targets) else { return showToast(String(localized: "Cicero is still changing fonts. Try again when it’s done.")) }
        performDeactivation(targets)
    }

    func expectDeactivated(_ faces: [LibraryFace]) -> (operation: Int, changing: [LibraryFace]) {
        let kept = ActivationEngine.inSharedAppFolders(faces, records: data.records)
        let operation = expect(faces) { kept.contains($0.face.path) ? .app : .off }
        return (operation, faces.filter { !kept.contains($0.face.path) || $0.position != .app })
    }

    func performDeactivation(_ faces: [LibraryFace]) {
        let intent = activeIntent?.including(faces)
        let (operation, changing) = expectDeactivated(faces)
        enqueue { model in
            let records = model.data.records
            let result = await model.runWantedDeactivation(faces, intent: intent)
            model.finish(result, operation: operation, undo: model.undo(restoring: changing, result: result, records: records, syncActive: true))
        }
    }

    func canSwitch(_ family: Family) -> Bool {
        family.hasActivatable || family.hasDeactivatable || (family.faces.allSatisfy(\.isMissingFile) && hasOnlineOnlyStyles([family]))
    }

    private func activateBySwitch(_ families: [Family]) {
        if showsTemporary, openFamilyID == nil { activateTemporarily(families) } else { activateByDefault(families) }
    }

    func toggle(_ family: Family) {
        guard !supersedeUndo(family.faces), !isExpecting(family) else { return }
        let targets = targets(for: family).filter { !isExpecting($0) }
        if targets.count > 1 {
            return family.position == .on ? deactivate(targets) : activateBySwitch(targets)
        }
        switch family.position {
        case .on: deactivate([family])
        case .app: activateBySwitch([family])
        case .off: family.app == nil ? activateBySwitch([family]) : useInAppOnly([family])
        }
    }

    func useInAppOnly(_ families: [Family], in places: Set<SidebarItem>? = nil) {
        guard !refusesWhileReading(families.flatMap(\.faces)) else { return }
        afterDownloadingOnlineStyles(of: families, in: places, to: .turnOn) { [self] families in
            useInAppOnly(families.flatMap(\.faces))
        }
    }

    func toggle(_ face: LibraryFace, in family: Family) {
        guard !supersedeUndo([face]), expectedFacePositions[face.id] == nil else { return }
        let inShownLocation = !shownPlaces.isEmpty
        if showsTemporary, openFamilyID == nil, face.position == .app || face.position == .off && face.app == nil { return activateTemporarily([face]) }
        switch face.position {
        case .on: deactivate([face], inShownLocation: inShownLocation)
        case .app: activateByDefault([face], inShownLocation: inShownLocation)
        case .off: face.app == nil ? activateByDefault([face], inShownLocation: inShownLocation) : useInAppOnly([face])
        }
    }

    func useInAppOnly(_ faces: [LibraryFace]) {
        guard !refusesWhileReading(faces) else { return }
        afterDownloading(faces.map(\.face.path), to: .turnOn) { [self] in
            let operation = expect(faces, at: .app)
            enqueue { model in
                let inApp = faces.filter { $0.app != nil }, before = await model.engine.captureVersions(inApp, records: model.data.records)
                let result = await model.engine.useInAppOnly(faces, records: model.data.records)
                await model.engine.rememberVersions(before, confirmed: Set(inApp.map(\.face.path)).subtracting(result.failed))
                model.finish(result, operation: operation)
            }
        }
    }

    @discardableResult
    func finish(_ result: ActivationResult, operation: Int? = nil, operations: [Int] = [], undo: ((Int) -> Void)? = nil) -> Int {
        var data = data
        let hadMoves = result.records.appFolderOrigins != data.records.appFolderOrigins
        data.records = result.records
        data.forgetInstalledAddedFiles()
        self.data = data
        if hadMoves {
            let support = locations.support
            let store = store
            let recorded = data.records.appFolderOrigins
            Task.detached(priority: .utility) {
                if store.flush(durably: true) { AppFolderMoves.remove(recorded: recorded, support: support) }
            }
        }
        var except: Set<String> = [locations.userFonts.path, locations.allUsersFonts.path]
        except.formUnion(locations.allInactiveFolders.map(\.path))
        if hadMoves { except.formUnion(data.scannedFolders().filter { $0.appName != nil }.map(\.path)) }
        if let libraryFolder = data.fontLibrary?.path { except.insert(libraryFolder) }
        let scan = result.failed.isEmpty ? rescanFontd(except: except) : rescanQuietly()
        for operation in [operation].compactMap(\.self) + operations { settle(operation, after: scan) }
        if !result.message.isEmpty { showToast(result.message, undo: undo.map { action in { action(scan) } }) }
        return scan
    }

    enum EarlierState {
        case off, app, untilQuit, whileAppsRun, on

        init(_ face: LibraryFace) {
            switch face.state.temporaryScope {
            case .untilQuit: self = .untilQuit
            case .whileAppsRun: self = .whileAppsRun
            case nil: self = switch face.position { case .on: .on; case .app: .app; case .off: .off }
            }
        }

        func matches(_ face: LibraryFace) -> Bool {
            switch self {
            case .untilQuit: face.state.temporaryScope == .untilQuit
            case .whileAppsRun: face.state.temporaryScope == .whileAppsRun
            case .on: face.position == .on && face.state.temporaryScope == nil
            case .app: face.position == .app
            case .off: face.position == .off
            }
        }
    }

    func undo(restoring faces: [LibraryFace], result: ActivationResult, records: ActivationRecords, syncActive: Bool = false) -> ((Int) -> Void)? {
        let failedFiles = FailedFiles(result, faces: faces, records: records)
        let changed = faces.filter { failedFiles.paths(of: $0).isEmpty }
        guard !changed.isEmpty else { return nil }
        let root = data.fontLibrary?.path
        return { [weak self] scan in
            guard let self else { return }
            guard !self.store.isReadOnly else { return self.showToast(self.store.readOnlyMessage) }
            let intent = syncActive ? self.activeIntent : nil
            let undo = ActivationUndo(changed, after: scan)
            let operation = self.expect(changed, undo: undo) { $0.position }
            Task {
                guard await self.waitForUndo(operation), self.data.fontLibrary?.path == root, !self.awaitingPrivateLibrary else {
                    guard self.waitingUndo(operation) != nil else { return }
                    self.releaseUndo(operation)
                    return self.showToast(String(localized: "Couldn’t undo. Check the library and try again."))
                }
                self.restore(operation, records: records, intent: intent, root: root)
            }
        }
    }

    private func restore(_ operation: Int, records: ActivationRecords, intent: ActiveIntent?, root: String?) {
        guard let earlier = waitingUndo(operation)?.faces else { return }
        let kept = Set(stillKept(earlier).map(\.id))
        let found = findAgain(earlier, kept: kept)
        let foundIDs = Set(found.map(\.old.id))
        let missing = earlier.filter { !kept.contains($0.id) && !foundIDs.contains($0.id) && EarlierState($0) != .off }
        guard !found.isEmpty else {
            releaseUndo(operation)
            return showToast(String(localized: "Couldn’t undo: these fonts are no longer in your library"))
        }
        var off: [LibraryFace] = [], app: [LibraryFace] = [], on: [LibraryFace] = [], untilQuit: [LibraryFace] = []
        var forApps: [LibraryFace] = []
        for (old, current) in found {
            let state = EarlierState(old)
            guard !state.matches(current) else { continue }
            switch state {
            case .off: if current.canDeactivate { off.append(current) }
            case .app: if current.app != nil { app.append(current) }
            case .on: if current.canActivate { on.append(current) }
            case .untilQuit, .whileAppsRun:
                if current.state.isActive {
                    if current.app != nil {
                        app.append(current)
                    } else if current.canDeactivate {
                        off.append(current)
                    } else {
                        continue
                    }
                }
                if state == .untilQuit { untilQuit.append(current) } else { forApps.append(current) }
            }
        }
        guard !off.isEmpty || !app.isEmpty || !on.isEmpty || !untilQuit.isEmpty || !forApps.isEmpty else {
            releaseUndo(operation)
            return showToast(String(localized: "Nothing to undo"))
        }
        afterDownloading(stillKept(app + on + untilQuit).map(\.face.path), to: .turnOn, otherwise: { [self] in releaseUndo(operation) }) { [self] in
            guard let pending = waitingUndo(operation) else { return }
            guard data.fontLibrary?.path == root, !awaitingPrivateLibrary else {
                releaseUndo(operation)
                return sharingChanged()
            }
            guard pending.faces.count == earlier.count else { return restore(operation, records: records, intent: intent, root: root) }
            releaseUndo(operation)
            let intent = intent?.including(on + off)
            let operations = (off.isEmpty ? [] : [expectDeactivated(off).operation])
                + [(app, SwitchPosition.app), (on + untilQuit, .on)].filter { !$0.0.isEmpty }.map { expect($0.0, at: $0.1) }
            let changing = found.filter { !EarlierState($0.old).matches($0.current) }.map(\.current)
            let asked = (on: on, off: off, app: app, untilQuit: untilQuit, forApps: forApps)
            enqueue { model in
                guard !model.awaitingPrivateLibrary, model.data.fontLibrary?.path == root else {
                    model.finish(model.removalInProgress(earlier), operations: operations)
                    return
                }
                let on = model.stillKept(asked.on)
                let untilQuit = model.withoutGoneCopies(model.stillKept(asked.untilQuit))
                let forApps = model.stillKept(asked.forApps)
                let gone = Set((missing + asked.on + asked.untilQuit + asked.forApps).map { SharedActivation.key($0.face) })
                    .subtracting((on + untilQuit + forApps).map { SharedActivation.key($0.face) })
                let isLeft = { (face: LibraryFace) in !gone.contains(SharedActivation.key(face.face)) }
                let off = asked.off.filter(isLeft), app = asked.app.filter(isLeft), named = changing.filter(isLeft)
                guard !named.isEmpty else {
                    model.finish(ActivationResult(records: model.data.records, succeeded: 0, failed: [], message: ""), operations: operations)
                    return
                }
                let namesForApps = Set(forApps.map(\.face.postScriptName))
                let reactivating = namesForApps.union(untilQuit.map(\.face.postScriptName))
                let returningToApp = app.filter { !reactivating.contains($0.face.postScriptName) }.map(\.position)
                let activating = !on.isEmpty || !reactivating.isEmpty
                let deactivating = off.contains { !reactivating.contains($0.face.postScriptName) }
                model.isRestoringTemporary = true
                defer { model.isRestoringTemporary = false }
                var failed: [String] = []
                var failure: String?
                var kept: String?
                func take(_ result: ActivationResult) {
                    failed += result.failed
                    if !result.failed.isEmpty, failure == nil { failure = result.message }
                    kept = kept ?? result.keptNote
                }
                let (wantedOn, appOn) = model.engine.splitActivation(on, on: true, records: model.data.records)
                let (wantedOff, separateOff) = model.engine.splitActivation(off, on: false, records: model.data.records)
                if !wantedOn.isEmpty || !wantedOff.isEmpty {
                    var onByStyle: [String: [String]] = [:]
                    let turningOn = Set(wantedOn.map(\.face.path))
                    let turningOff = Set(wantedOff.map(\.face.path)).subtracting(turningOn)
                    var wishes = await UnsettledEntry.capture(turningOn, wantOn: true, restoring: records, current: model.data.records)
                    wishes.merge(await UnsettledEntry.capture(turningOff, wantOn: false)) { first, _ in first }
                    for face in wantedOn {
                        let key = face.face.familyName + "\u{0}" + face.face.postScriptName
                        onByStyle[key, default: []].append(face.face.path)
                    }
                    for face in wantedOff where turningOff.contains(face.face.path) {
                        let key = face.face.familyName + "\u{0}" + face.face.postScriptName
                        wishes[face.face.path]?.after.append(contentsOf: onByStyle[key] ?? [])
                    }
                    let beforeOff = await model.engine.captureVersions(wantedOff, records: model.data.records)
                    if let outcome = await model.applyWanted(wishes, intent: intent) {
                        await model.engine.rememberVersions(beforeOff, confirmed: outcome.result.confirmedOff)
                        failed += outcome.result.failed.sorted()
                        if !outcome.result.message.isEmpty, failure == nil { failure = outcome.result.message }
                    } else {
                        let scan = model.rescan()
                        for operation in operations { model.settle(operation, after: scan) }
                        return
                    }
                }
                if !separateOff.isEmpty {
                    let res = await model.engine.deactivate(separateOff, records: model.data.records)
                    model.data.records = res.records
                    take(res)
                }
                if !app.isEmpty {
                    let res = await model.engine.useInAppOnly(app, records: model.data.records)
                    model.data.records = res.records
                    take(res)
                }
                if !appOn.isEmpty {
                    let res = await model.engine.activate(appOn, method: .inPlace, records: model.data.records)
                    model.data.records = res.records
                    take(res)
                }
                let temporary = untilQuit.filter { !failed.contains($0.face.path) }.map { face in
                    face.state.isActive ? LibraryFace(face: face.face, state: face.app.map(FaceState.appOnly) ?? .inactive, copies: face.copies, app: face.app) : face
                }
                if !temporary.isEmpty {
                    let res = await model.engine.activateTemporarily(temporary, records: model.data.records)
                    model.data.records = res.records
                    take(res)
                }
                let change = ActivationEngine.undoMessage(activated: activating, deactivated: deactivating, returningToApp: returningToApp, name: FontNames.describe(named))
                let message = failure ?? [change, kept].compactMap { $0 }.joined(separator: change.hasSuffix(".") ? " " : ". ")
                model.finish(ActivationResult(records: model.data.records, succeeded: 0, failed: failed, message: message), operations: operations)
                model.appSets.allow(namesForApps)
            }
        }
    }

    private func findAgain(_ earlier: [LibraryFace], kept: Set<FaceID>) -> [(old: LibraryFace, current: LibraryFace)] {
        let names = Set(earlier.map(\.face.postScriptName))
        var byID: [FaceID: LibraryFace] = [:]
        var byName: [String: [LibraryFace]] = [:]
        for face in library.families.lazy.flatMap(\.rows) where names.contains(face.face.postScriptName) {
            byID[face.id] = face
            for copy in face.everyCopy.dropFirst() where byID[copy.id] == nil { byID[copy.id] = copy }
            byName[face.face.familyName + "\u{0}" + face.face.postScriptName, default: []].append(face)
        }
        let wanted = Set(earlier.map(\.id))
        let installedCopies = data.records.installedCopies
        var seen = Set<FaceID>()
        return earlier.compactMap { old in
            var candidates = byName[old.face.familyName + "\u{0}" + old.face.postScriptName] ?? []
            if !kept.contains(old.id) { candidates = candidates.flatMap(\.everyCopy).filter { installedCopies[$0.face.path] == old.face.path } }
            guard let found = byID[old.id] ?? candidates.first(where: { $0.id.index == old.id.index }) ?? candidates.first else { return nil }
            let turnedOn = EarlierState(old) == .off && !found.state.isActive
                ? found.everyCopy.first { copy in
                    copy.state.isActive && !wanted.contains(copy.id)
                        && (installedCopies[copy.face.path] == found.face.path || installedCopies[found.face.path] == copy.face.path)
                }
                : nil
            let current = turnedOn ?? found
            guard seen.insert(current.id).inserted else { return nil }
            return (old, current)
        }
    }

    // MARK: Copies

    func copySources(of styles: [LibraryFace]) -> [CopySource] {
        CopyChooser.sources(of: styles, folders: data.namedFolders, records: data.records, locations: locations)
    }

    func useCopies(from source: CopySource) {
        guard !refusesWhileReading() else { return }
        let plan = CopyChooser.plan(source, records: data.records, library: library)
        guard !plan.isEmpty else { return showToast(String(localized: "Already using the copies from \(source.name)")) }
        let request = CopySwitchRequest(libraryRoot: data.fontLibrary?.path, source: source.name, plan: plan)
        if plan.alsoTurnsOff.isEmpty {
            confirmCopySwitch(request)
        } else {
            ask { $0.copySwitchPrompt = request }
        }
    }

    func confirmCopySwitch(_ request: CopySwitchRequest) {
        afterDownloading(stillKept(request.plan.switches.compactMap(\.target)).map(\.face.path), to: .turnOn) { [self] in
            guard request.libraryRoot == data.fontLibrary?.path else { return sharingChanged() }
            let operation = expect(request.plan.styles, at: .on)
            enqueue { model in
                guard request.libraryRoot == model.data.fontLibrary?.path else {
                    model.finish(model.removalInProgress(request.plan.styles), operation: operation)
                    return
                }
                var plan = request.plan
                let kept = Set(model.stillKept(plan.switches.compactMap(\.chosen)).map(\.id))
                plan.switches.removeAll { $0.chosen.map { !kept.contains($0.id) } ?? false }
                guard !plan.isEmpty else {
                    model.finish(ActivationResult(records: model.data.records, succeeded: 0, failed: [], message: ""), operation: operation)
                    return
                }
                let temporarily = model.data.activatesTemporarily
                let intent = model.activeIntent?.including(plan.switches.flatMap { $0.others + [$0.target].compactMap(\.self) })
                var result = await model.runWantedSwitch(plan.switches, trashingCopies: true, temporarily: temporarily, intent: intent)
                if result.failed.isEmpty, result.message.isEmpty {
                    result.message = plan.leavesOtherCopiesOn
                        ? String(localized: "Using copies from \(request.source). Another copy is still active outside Cicero, so apps may use it instead")
                        : String(localized: "Using copies from \(request.source)")
                }
                model.finish(result, operation: operation)
            }
        }
    }

    func locationName(of places: Set<SidebarItem>) -> String {
        let names = places.map { place -> String in
            switch place {
            case .folder(let id): folderName(id)
            case .subfolder(_, let relativePath): (relativePath as NSString).lastPathComponent
            default: ""
            }
        }.filter { !$0.isEmpty }.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        return names.isEmpty ? String(localized: "this location") : names.listed()
    }

    func activeCopyPlace(of copy: FaceCopy) -> String {
        switch copy.state.source {
        case .macOS: return String(localized: "with macOS")
        case .allUsers: return String(localized: "for all users")
        case .app: return String(localized: "in another app")
        case .otherApp: return String(localized: "in another font manager")
        case .adobeFonts: return String(localized: "in Adobe Fonts")
        default: break
        }
        let path = data.records.installedCopies[copy.face.path] ?? copy.face.path
        if let folder = data.namedFolders.filter({ path.hasPrefix($0.path + "/") }).max(by: { $0.path.count < $1.path.count }),
           shownLocation == folder.id {
            return String(localized: "in “\(URL(fileURLWithPath: path).deletingLastPathComponent().lastPathComponent)”")
        }
        return placeName(of: path)
    }

    func activeElsewherePlaces(of family: Family) -> (places: String, isLocked: Bool)? {
        guard !shownPlaces.isEmpty, !family.hasActive else { return nil }
        let installedCopies = data.records.installedCopies
        let others = family.faces.flatMap { face in
            face.copies.filter { $0.state.isActive && installedCopies[$0.face.path] != face.face.path }
        }
        guard !others.isEmpty else { return nil }
        let places = activeCopyPlaces(others)
        let isLocked = others.contains { !CopyChooser.canSwapOff($0) }
        return (places, isLocked)
    }

    func activeCopyMessage(for faces: [LibraryFace], copies: [FaceCopy]) -> String {
        let places = activeCopyPlaces(copies)
        let names = familyNames(of: faces)
        if names.count == 1 { return String(localized: "Another copy of \(names[0]) is already active \(places)") }
        return String(localized: "Other copies of \(names.listed()) are already active \(places)")
    }

    func activeCopyPlaces(_ copies: [FaceCopy]) -> String {
        copies.map(activeCopyPlace).uniqueNames.listed()
    }

    func familyNames(of faces: [LibraryFace]) -> [String] {
        let names = faces.map(\.face.familyName).uniqueNames
        return names.count > 3 ? Array(names.prefix(3)) + [String(localized: "\((names.count - 3).plain) more")] : names
    }

    // MARK: Font Library

    func placeName(of path: String) -> String {
        if path.hasPrefix(locations.userFonts.path + "/") { return String(localized: "in your Fonts folder") }
        if locations.isInInactiveFolder(path) { return String(localized: "in the Inactive folder") }
        if let library = data.fontLibrary, path.hasPrefix(library.path + "/") { return String(localized: "in \(folderName(WatchedFolder.fontLibraryID))") }
        if data.fontFiles.contains(path) { return String(localized: "in \(folderName(WatchedFolder.addedFilesID))") }
        if let folder = data.namedFolders.filter({ path.hasPrefix($0.path + "/") }).max(by: { $0.path.count < $1.path.count }) {
            return String(localized: "in \(folder.localizedDisplayName)")
        }
        if WatchedFolder.appFontFolders().contains(where: { path.hasPrefix($0.path + "/") }) { return String(localized: "in \(folderName(WatchedFolder.adobeAppsID))") }
        return String(localized: "in “\(URL(fileURLWithPath: path).deletingLastPathComponent().lastPathComponent)”")
    }

    func replacedPlaces(_ duplicate: AddedDuplicate) -> String { places(of: duplicate.replacements.map(\.old)) }

    func places(of paths: [String]) -> String {
        let places = paths.map(placeName).uniqueNames
        return places.listed()
    }

    func warnsBeforeReplacing(_ duplicate: AddedDuplicate) -> Bool {
        duplicate.replacesSeveralCopies || duplicate.replacements.contains { replacement in
            let path = replacement.old
            let isCiceros = path.hasPrefix(locations.userFonts.path + "/") || locations.isInInactiveFolder(path)
                || data.fontLibrary.map { path.hasPrefix($0.path + "/") } == true
            return !isCiceros || sharedRoot.map { path.hasPrefix($0 + "/") } == true
        }
    }

    func warnsBeforeReplacing(_ duplicate: AddedDuplicate, in prompt: DuplicatePrompt) -> Bool {
        warnsBeforeReplacing(duplicate) || prompt.drives.limited(to: Set(duplicate.replacements.map(\.old))).changesTrash
    }

    func replacesSharedFile(_ duplicate: AddedDuplicate) -> Bool {
        guard let sharedRoot else { return false }
        return duplicate.replacements.contains { $0.old.hasPrefix(sharedRoot + "/") }
    }

    func replaceWarning(_ duplicate: AddedDuplicate) -> String {
        let detail = replacementDetails(duplicate)
        guard replacesSharedFile(duplicate) else { return detail }
        let warning = String(localized: "Replacing files in Cicero’s Library affects every Mac using this folder.")
        return duplicate.replacesSeveralCopies || duplicate.replacements.contains(where: { !engine.isInFontLibrary($0.old) }) ? warning + " " + detail : warning
    }

    private func replacementDetails(_ duplicate: AddedDuplicate) -> String {
        let replaced = duplicate.replacements.map(\.old)
        let files = places(of: replaced), count = replaced.count.plain
        return replaced.count == 1 ? String(localized: "Replaces the file \(files)") : String(localized: "Replaces \(count) files: \(files)")
    }

    struct ImportStart: Sendable {
        let id = UUID()
        var engine: ActivationEngine
        var plan: ActivationEngine.CopyPlan?
        var first: String?
    }

    func recheckImport() async {
        guard !store.isReadOnly else { engine.stopImportWatch(); return }
        let missing = await engine.missingImportedFonts(records: data.records)
        guard !missing.isEmpty, !store.isReadOnly else { return }
        await enqueued { model in
            guard !model.store.isReadOnly else { return }
            await model.engine.disableImportedFonts(missing, records: model.data.records)
        }
    }

    func finishImport(_ start: ImportStart, wishes: [String: UnsettledEntry] = [:], outcome: ActivationOutcome?) async -> Bool {
        guard !start.engine.importsIntoLibrary else { return true }
        guard let outcome, outcome.saved else { return false }
        let wanted = Set(wishes.compactMap { $0.value.wantOn ? $0.key : nil })
        await start.engine.finishImport(start.id, confirmedOn: outcome.result.confirmedOn, wantedOn: wanted, records: data.records)
        startImportWatch()
        return true
    }

    func startImportWatch() {
        if importWatchTask == nil, engine.watchingImportedFonts {
            importWatchTask = Task { [weak self] in
                while let model = self {
                    await model.recheckImport()
                    if !model.engine.watchingImportedFonts { model.importWatchTask = nil; break }
                    try? await Task.sleep(for: .seconds(10))
                }
            }
        }
    }

    func finishInterruptedImport(_ start: ImportStart) {
        guard !start.engine.importsIntoLibrary else { return }
        start.engine.limitImportWatch(start.id)
        startImportWatch()
        enqueue { model in
            let paths = await model.engine.importedOffPaths(start.id, records: model.data.records)
            let outcome = await model.applyWanted(UnsettledEntry.capture(paths, wantOn: false))
            _ = await model.finishImport(start, outcome: outcome)
        }
    }

    func firstLibraryFolder(_ proposed: URL, folders: [WatchedFolder]) async -> URL? {
        let locations = locations
        if await Task.detached(operation: {
            ActivationEngine.canStartLibrary(at: proposed, folders: folders, locations: locations)
        }).value { return proposed }
        guard !Task.isCancelled else { return nil }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = String(localized: "Choose")
        panel.message = String(localized: "Choose an empty folder for Cicero’s Library. Your existing folders will stay as they are.")
        let checker = FontLibraryFolderCheck { url in
            ActivationEngine.canStartLibrary(at: url, folders: folders, locations: locations) ? nil
                : String(localized: "Choose an empty folder outside your locations.")
        }
        panel.delegate = checker
        defer { withExtendedLifetime(checker) {} }
        return panel.runModal() == .OK ? panel.url : nil
    }

    func prepareLibraryForImport(_ files: [String], bulk: Bool = false, plan: ActivationEngine.CopyPlan? = nil,
                                 proposedFolder: URL? = nil, intoLibrary: Bool? = nil) async -> ImportStart? {
        guard !awaitingPrivateLibrary else {
            showToast(String(localized: "Cicero is still changing fonts. Try again when it’s done."))
            return nil
        }
        var start = ImportStart(engine: incomingEngine(intoLibrary: intoLibrary ?? importsIntoLibrary), plan: plan)
        if bulk {
            start.engine.appFontFolders = await Task.detached(priority: .userInitiated) { [library] in library.appFontFolders }.value
        }
        guard start.engine.importsIntoLibrary, data.fontLibrary == nil, !files.isEmpty else { return start }
        let expected = installDestination
        if let url = data.formerFontLibrary, await data.canResumeFontLibrary(at: url, locations: locations) {
            guard !Task.isCancelled, await prepareActivation() else { return nil }
            if bulk { await enqueued { await $0.waitForRenames(in: url.path) } } else { await waitForRenames(in: url.path) }
            guard !Task.isCancelled else { return nil }
            var resumed = data
            if !syncBusy, resumed.formerFontLibrary == url, resumed.resumeFontLibrary(at: url, locations: locations) == nil {
                if let taken = data.fontLibraryLocation { deselect { $0 == .folder(taken.id) } }
                data = resumed
                watchSync()
                rescanQuietly()
            } else if data.fontLibrary == nil || !keepsLibrary(nil, for: expected) {
                showToast(String(localized: "Cicero is still changing fonts. Try again when it’s done."))
                return nil
            }
            let appFolders = start.engine.appFontFolders
            start.engine = incomingEngine(intoLibrary: true)
            start.engine.appFontFolders = appFolders
            return start
        }
        let folders = data.scannedFolders(), locations = locations
        let proposed = proposedFolder ?? start.engine.fontLibrary ?? locations.defaultFontLibrary
        guard let destination = await firstLibraryFolder(proposed, folders: folders) else { return nil }
        func canContinue() -> Bool {
            guard !Task.isCancelled else { return false }
            guard !syncBusy, data.fontLibrary == nil else {
                showToast(String(localized: "Cicero is still changing fonts. Try again when it’s done."))
                return false
            }
            return true
        }
        guard canContinue(), await prepareActivation() else { return nil }
        start.engine.fontLibrary = destination
        let incoming = start.engine
        if bulk {
            start.plan = await Task.detached(priority: .userInitiated) {
                plan.map { incoming.revalidatePlan($0, files: files) } ?? incoming.copyPlan(files)
            }.value
        }
        guard let source = bulk ? start.plan?.toCopy.first?.path : files.first else { return start }
        guard !Task.isCancelled else { return nil }
        do {
            let first = try await incoming.stageFirstImport(source)
            let free = await Task.detached { [destination] in
                ActivationEngine.canStartLibrary(at: destination, folders: folders, locations: locations)
            }.value
            guard free, !Task.isCancelled, !syncBusy, data.fontLibrary == nil, data.scannedFolders() == folders else {
                await incoming.discardFirstImport(first)
                guard canContinue() else { return nil }
                return await prepareLibraryForImport(files, bulk: bulk, plan: plan, proposedFolder: destination, intoLibrary: intoLibrary)
            }
            start.first = try await ActivationRunner.publishFirst(first, destination: destination, store: store, engine: incoming,
                                                                  current: { self.data }, publish: publishActivation)
            return start
        } catch {
            showToast(store.isReadOnly ? store.readOnlyMessage : error.localizedDescription)
            return nil
        }
    }

    func fontLibraryHasFonts(_ folder: URL) -> Bool {
        let prefix = folder.path + "/"
        return ActivationEngine.hasFontFiles(in: folder) || data.records.inPlace.contains { $0.hasPrefix(prefix) }
    }

    func cancelLibraryCopy() {
        libraryCopy?.cancel()
        copyTask?.cancel()
        libraryCopy = nil
    }

    func canAskAboutSync(_ revision: Int?) -> Bool {
        guard let revision, revision != syncOptions.windowRevision else { return true }
        showToast(String(localized: "Open Preferences → Sync to continue."))
        return false
    }

    func turnOffSync() async {
        guard canStartSync, syncOn else { return }
        let current = data.fontLibrary?.url, folders = data.scannedFolders(), locations = locations
        let destination = locations.defaultFontLibrary
        let revision = syncOptions.windowRevision
        sync.busy = true
        let available = await syncOptions.canReachLibrary(current)
        let (useDefault, count) = await Task.detached {
            guard available, let current else { return (false, 0) }
            let usable = ActivationEngine.canCopyToDefault(folders: folders, locations: locations)
            let files = ActivationEngine.filesToMove(in: current, locations: locations)
            return (usable, files.filter { FontFormat.fileExtensions.contains(($0 as NSString).pathExtension.lowercased()) }.count)
        }.value
        guard current == data.fontLibrary?.url, syncOn, canAskAboutSync(revision) else { sync.busy = false; return }
        let alert = NSAlert()
        alert.messageText = String(localized: "Turn off sync on this Mac?")
        if !available {
            alert.informativeText = String(localized: "Cicero can’t reach the shared folder, so it can’t copy your fonts. Sync stops on this Mac only.")
        } else if useDefault {
            let path = SyncPlace.displayPath(destination.path)
            alert.informativeText = count == 1
                ? String(localized: "Cicero copies your font to \(path) and stops syncing here. The shared folder and your other Macs stay as they are.")
                : String(localized: "Cicero copies your \(count.plain) fonts to \(path) and stops syncing here. The shared folder and your other Macs stay as they are.")
        } else {
            alert.informativeText = String(localized: "Choose a folder for a copy of your fonts. Cicero stops syncing here. The shared folder and your other Macs stay as they are.")
        }
        alert.addButton(withTitle: String(localized: "Turn Off"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        let response = await syncOptions.confirmTurnOff(alert)
        sync.busy = false
        if sync.retry { scheduleSync() }
        guard response == .alertFirstButtonReturn, syncOn, current == data.fontLibrary?.url else { return }
        guard canStartSync else { return showToast(String(localized: "Cicero is still changing fonts. Try again when it’s done.")) }
        guard await finishShare(stopping: true) else { return }
        if !available { await runSync(.stop) }
        else if useDefault { await useLibraryFolder(destination, copy: true, turnOff: true, direct: true, settingsRevision: revision) }
        else if canAskAboutSync(revision) { await changeFontLibrary(copy: true, turnOff: true) }
    }

    func setImportsIntoLibrary(_ on: Bool) {
        guard librarySettingsAvailable, !syncOn, data.importsIntoLibrary != on else { return }
        data.importsIntoLibrary = on
        guard on, let former = data.formerFontLibrary else { return }
        Task {
            guard await data.canResumeFontLibrary(at: former, locations: locations) else { return }
            enqueue { model in
                guard model.data.importsIntoLibrary, model.data.formerFontLibrary == former else { return }
                await model.resumeFontLibrary(former, automatic: true)
            }
        }
    }

    private func resumeFontLibrary(_ url: URL, automatic: Bool) async {
        guard await prepareActivation() else { return }
        await waitForRenames(in: url.path)
        guard !syncOn, !syncBusy, job == nil, data.formerFontLibrary == url,
              !automatic || data.importsIntoLibrary else {
            if !automatic { showToast(String(localized: "Cicero is still changing fonts. Try again when it’s done.")) }
            return
        }
        var changed = data
        if let reason = changed.resumeFontLibrary(at: url, locations: locations) {
            if !automatic { showToast(reason) }
            return
        }
        if let taken = data.fontLibraryLocation { deselect { $0 == .folder(taken.id) } }
        data = changed
        watchSync()
        rescanQuietly()
    }

    func changeFontLibrary(reconnect: Bool = false, sharedMove: Bool = false, copy: Bool = false, turnOff: Bool = false) async {
        let sharing = reconnect || sharedMove || copy
        guard librarySettingsAvailable, !syncBusy, syncOn == sharing, job == nil else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = String(localized: "Choose")
        // One line: the panel cuts off a longer message.
        panel.message = String(localized: "Choose where Cicero’s Library goes. In a folder with other files, it goes into a new “Cicero Library” folder.")
        let former = sharing ? nil : data.formerFontLibrary
        let location = data.fontLibraryLocation?.id
        panel.directoryURL = (data.fontLibrary?.url ?? former)?.deletingLastPathComponent()
        let current = data.fontLibrary?.url, folders = data.scannedFolders(), locations = locations
        let checker = FontLibraryFolderCheck { url in
            if !sharedMove && !copy && (url.path == current?.path || url.path == current?.deletingLastPathComponent().path) { return nil }
            let watched = url.path == former?.path ? folders.filter { $0.id != location } : folders
            return ActivationEngine.refusal(forFontLibraryAt: url, current: current, folders: watched, locations: locations)
        }
        panel.delegate = checker
        sync.busy = true
        let response = syncOptions.click.confirm { panel.runModal() }
        sync.busy = false
        if sync.retry { scheduleSync() }
        withExtendedLifetime(checker) {}
        guard response == .OK, let url = panel.url?.standardizedFileURL else { return }
        if url.path == former?.path {
            await enqueued { model in await model.resumeFontLibrary(url, automatic: false) }
            return
        }
        await useLibraryFolder(url, reconnect: reconnect, sharedMove: sharedMove, copy: copy, turnOff: turnOff)
    }

    func useLibraryFolder(_ url: URL, reconnect: Bool = false, sharedMove: Bool = false, copy: Bool = false, turnOff: Bool = false, direct: Bool = false, waiting: String? = nil, settingsRevision: Int? = nil) async {
        let sharing = reconnect || sharedMove || copy
        guard syncOn == sharing, !syncBusy, job == nil else { return }
        let revision = waiting == nil ? settingsRevision ?? syncOptions.windowRevision : nil
        let current = data.fontLibrary?.url, folders = data.scannedFolders(), locations = locations
        sync.busy = true
        sharedPaused = true
        pendingDownload = nil
        cancelSharedDownload()
        let progress = copy ? Progress(totalUnitCount: 1) : nil
        if copy {
            libraryCopy = progress
            copyProgress = WorkProgress(done: 0, total: 0)
            copyingFonts = false
        }
        let task = Task {
            defer {
                if copy {
                    libraryCopy = nil
                    copyProgress = nil
                    copyTask = nil
                }
            }
            defer {
                sharedPaused = false
                fetchSharedFonts(retry: true)
            }
            await sharedTask?.value
            defer {
                sync.busy = false
                if sync.retry { scheduleSync() }
                if let waiting, waitingForLibrary == waiting { waitForLibrary(URL(fileURLWithPath: waiting)) }
            }
            if (sharedMove || copy), !(await Reachability.waitForReads()) {
                return showToast(String(localized: "Wait for the download to finish first"))
            }
            if direct {
                guard await Task.detached(operation: {
                    ActivationEngine.canCopyToDefault(folders: folders, locations: locations)
                }).value else { return showToast(String(localized: "This folder already contains Cicero’s Library. Choose another one.")) }
            }
            let arrival: LibraryArrival = direct ? .ordinary : await SyncPlace.arriving(in: url, search: false)
            guard waitingForLibrary == waiting, data.fontLibrary?.url == current, job == nil else { return }
            let shared: URL?
            switch arrival {
            case .problem(let issue) where issue != .notDownloaded:
                if waiting != nil { stopWaitingForLibrary() }
                return showToast(syncMessage(for: issue))
            case .ambiguous:
                return showToast(String(localized: "Choose one of the libraries inside this folder."))
            case .ready(let root): shared = root
            case .downloadFolder:
                if waiting != nil { stopWaitingForLibrary() }
                return showToast(String(localized: "Download this folder in Finder, then try again."))
            case .waiting, .problem:
                if sharing { return showToast(String(localized: "Wait for this folder to download, then try again.")) }
                if waiting == nil { waitForLibrary(url) }
                return
            case .possible, .ordinary:
                if waiting != nil { return }
                if arrival == .possible {
                    if sharing || ownSyncFile != nil, !canAskAboutSync(revision) { return }
                    if sharing {
                        let alert = NSAlert()
                        alert.messageText = String(localized: "Is a library from another Mac still arriving?")
                        alert.informativeText = String(localized: "If so, wait for the library to arrive before changing folders.")
                        alert.addButton(withTitle: String(localized: "Cancel"))
                        alert.addButton(withTitle: String(localized: "Continue"))
                        guard syncOptions.click.confirm({ alert.runModal() }) == .alertSecondButtonReturn else { return }
                    } else if ownSyncFile != nil, !confirmLibraryDestination(url) { return }
                }
                shared = nil
            }
            let same = await Task.detached { shared != nil && shared?.resolvingSymlinksInPath().path == current?.resolvingSymlinksInPath().path }.value
            if same && !sharedMove && !copy {
                if waiting != nil { stopWaitingForLibrary() }
                watchSync()
                scheduleSync()
                rescanQuietly()
                return
            }
            let refusal = await Task.detached {
                direct ? nil : ActivationEngine.refusal(forFontLibraryAt: shared ?? url, current: current, folders: folders, locations: locations)
            }.value
            if let refusal {
                if waiting != nil { stopWaitingForLibrary() }
                return showToast(refusal)
            }
            if let shared {
                if sharedMove || copy { return showToast(String(localized: "This folder already contains Cicero’s Library. Choose another one.")) }
                let hasFonts = await Task.detached { current.map { !FileManager.default.fileExists(atPath: $0.path) || ActivationEngine.hasFontFiles(in: $0) } ?? false }.value
                if reconnect, let problem = await sync.service?.checkFolder(shared) {
                    if problem == .removed { scheduleRemoval() }
                    sync.status = .problem(problem)
                    if let message = syncMessage { showToast(message) }
                    return
                }
                await enqueued { model in
                    guard model.job == nil, model.data.fontLibrary?.url == current, model.waitingForLibrary == waiting else { return }
                    if waiting != nil { model.stopWaitingForLibrary() }
                    if reconnect {
                        let result = await model.engine.reconnect(to: shared, records: model.data.records)
                        model.moveTemporaryHistory(from: current?.path, to: shared.path)
                        model.moveFollowed(from: current?.path, to: shared.path)
                        model.restoringTemporary { model.data.records = result.records }
                        if result.failed { model.showToast(String(localized: "Some fonts stayed off. Try turning them on again.")) }
                    } else {
                        model.data.keepFontLibraryAsLocation(hasFonts: hasFonts || current.map { url in model.data.records.inPlace.union(model.data.records.temporary.keys).contains { $0.hasPrefix(url.path + "/") } } == true)
                        model.sync.status = .off
                    }
                    model.data.installsIntoFontLibrary = true
                    model.data.fontLibraryPath = shared.path
                    if reconnect, await model.sync.service?.rememberFolder(shared) != true { model.showToast(model.syncMessage(for: .cantWrite)) }
                    model.watchSync()
                    model.scheduleSync()
                    model.rescanQuietly()
                }
                return
            }
            guard !reconnect else { return showToast(String(localized: "Choose the folder with your shared library.")) }
            let destination = direct ? url : await Task.detached { ActivationEngine.fontLibraryFolder(in: url) }.value
            let files = await Task.detached(priority: .userInitiated) { current.map { ActivationEngine.filesToMove(in: $0, locations: locations) } ?? [] }.value
            await waitForSharing()
            let copying = copy || (!sharing && libraryShared)
            let otherDisk = await Task.detached { current.map { ActivationEngine.movesByCopying($0, to: destination) } ?? false }.value
            let staying = otherDisk && !copying && !sharing
            let needed = copying || staying ? files.filter { FontFormat.fileExtensions.contains(($0 as NSString).pathExtension.lowercased()) } : files
            if copy || staying, let current {
                let missing = await Task.detached { ActivationEngine.missingCopySpace(needed, from: current, to: destination) }.value
                if missing > 0 {
                    let size = missing.formatted(.byteCount(style: .file))
                    return showToast(String(localized: "Free up \(size) more space to copy your fonts, then try again."))
                }
            }
            guard !Task.isCancelled, await downloadFirst(needed, files: .files, to: copying || staying ? .copy : .move, settingsRevision: revision, progress: { state in
                if copy { self.copyProgress = WorkProgress(done: state.files, total: state.totalFiles) }
            }) else { return }
            await enqueued { model in
                guard model.job == nil, model.data.fontLibrary?.url == current else { return }
                guard (model.syncOn == sharing) else { return }
                if sharedMove, let current, let problem = await model.sync.service?.checkFolder(current) {
                    if problem == .removed { model.scheduleRemoval() }
                    model.sync.status = .problem(problem)
                    if let message = model.syncMessage { model.showToast(message) }
                    return
                }
                guard await model.prepareActivation() else { return }
                guard progress?.isCancelled != true else { return }
                let original = model.data.records
                let engine = model.engine
                if copy {
                    model.copyingFonts = true
                    model.copyProgress = WorkProgress(done: 0, total: needed.count)
                }
                let result = await engine.moveFontLibrary(to: destination, records: original, copy: copying, shared: sharing, movesByCopying: otherDisk, libraryID: await model.sync.service?.libraryID, progress: progress) { done, total in
                    guard copy else { return }
                    Task { @MainActor in
                        if model.libraryCopy === progress { model.copyProgress = WorkProgress(done: done, total: total) }
                    }
                }
                let moved = result.succeeded > 0 || result.failed.isEmpty
                if copy, let current {
                    model.libraryCopy = nil
                    guard moved else {
                        if progress?.isCancelled != true { model.showToast(result.message) }
                        return
                    }
                    let snapshot = model.data
                    var next = snapshot
                    next.fontLibraryPath = destination.path
                    next.installsIntoFontLibrary = true
                    next.records = result.records
                    next.forgetSync()
                    let encoded = await Task.detached(priority: .userInitiated) { [next] in try? UserDataStore.encoded(next) }.value
                    model.sync.busy = false
                    let left = await model.sync.leave(on: model) {
                        guard progress?.isCancelled != true, model.data.records == original, model.data.fontLibrary?.url == current else { return false }
                        if model.data != snapshot {
                            next = model.data
                            next.fontLibraryPath = destination.path
                            next.records = result.records
                            next.forgetSync()
                            return model.store.saveLibraryCopy(next)
                        }
                        return model.store.saveLibraryCopy(next, encoded: encoded)
                    }
                    model.sync.busy = true
                    guard left else {
                        _ = await engine.finishLibraryMove(libraryPath: current.path, records: original)
                        if progress?.isCancelled != true { model.showToast(String(localized: "Couldn’t stop syncing. Nothing was changed.")) }
                        return
                    }
                    model.moveTemporaryHistory(from: current.path, to: destination.path)
                    model.restoringTemporary {
                        model.data = next
                        model.finish(result)
                        model.data.forgetSync()
                    }
                    await model.sync.service?.finishLeaving(retire: !turnOff)
                    engine.forgetLibraryMove()
                    model.scheduleSync()
                    return
                }
                if moved {
                    model.moveTemporaryHistory(from: current?.path, to: destination.path)
                    if result.succeeded > 0, !copying { model.moveFollowed(from: current?.path, to: destination.path) }
                    model.data.fontLibraryPath = destination.path
                    model.data.installsIntoFontLibrary = true
                    if sharedMove, await model.sync.service?.rememberFolder(destination) != true { model.showToast(model.syncMessage(for: .cantWrite)) }
                    if !sharedMove { model.sync.status = .off }
                    model.watchSync()
                    model.scheduleSync()
                }
                model.restoringTemporary { model.finish(result) }
                // What the move wrote down goes only once the new path is on the disk, so a stop in between still has it.
                if moved {
                    let store = model.store
                    if await Task.detached(priority: .utility, operation: { store.flush(durably: true) }).value {
                        model.engine.forgetLibraryMove()
                    }
                }
            }
        }
        if copy { copyTask = task }
        await task.value
    }

    // MARK: Trash

    func requestTrash(_ families: [Family], in places: Set<SidebarItem>? = nil) {
        let title = families.count == 1 ? String(localized: "“\(families[0].name)”") : String(localized: "\(families.count.plain) Families")
        requestTrash(families.flatMap(\.faces).filter { !$0.isMissingFile }, onlineOnly: onlineOnlyStylePaths(of: families, in: places).sorted(),
                     removing: families.map(\.id), title: title)
    }

    func requestTrash(styles: [(family: Family, face: LibraryFace)]) {
        let present = styles.filter { !$0.face.isMissingFile }
        guard !present.isEmpty else { return }
        var seen = Set<String>()
        let families = present.map(\.family).filter { seen.insert($0.id).inserted }
        let chosen = Set(present.map { SelectedStyle(familyID: $0.family.id, faceID: $0.face.id) })
        let whole = families.filter { family in family.faces.allSatisfy { chosen.contains(SelectedStyle(familyID: family.id, faceID: $0.id)) } }
        let title: String = if present.count == 1 {
            String(localized: "“\(present[0].family.name + " " + present[0].face.face.styleName)”")
        } else if families.count == 1 {
            String(localized: "\(present.count.plain) Styles of “\(families[0].name)”")
        } else {
            String(localized: "\(present.count.plain) Styles")
        }
        requestTrash(present.map(\.face), removing: whole.map(\.id), title: title)
    }

    func requestTrash(_ faces: [LibraryFace], onlineOnly: [String] = [], removing families: [String], title: String) {
        guard !refusesWhileReading() else { return }
        afterSharingCheck { $0.presentTrash(faces, onlineOnly: onlineOnly, removing: families, title: title) }
    }

    private func presentTrash(_ faces: [LibraryFace], onlineOnly: [String], removing families: [String], title: String) {
        guard let plan = engine.trashPlan(for: faces, onlineOnly: onlineOnly, removing: families, in: library, title: title, office: data.records.office) else {
            return showToast(String(localized: "Fonts that come with macOS or an app can’t be moved to the Trash"))
        }
        ask(about: plan)
    }

    func moveToTrash(_ plan: TrashPlan, note: String = "", when isCurrent: @escaping @MainActor (AppModel) async -> Bool = { _ in true },
                     then finish: @escaping @MainActor (AppModel, Set<String>) -> Void = { _, _ in }) {
        guard !store.isReadOnly, !refusesWhileReading() else { return }
        let shared = trashSharedRoot
        enqueue { model in
            guard !model.sync.removing, model.data.fontLibrary?.path == plan.libraryRoot else { return model.sharingChanged() }
            guard await isCurrent(model) else { return }
            let touchesLibrary = plan.paths.contains(where: model.engine.isInFontLibrary)
            let required = Set(plan.sharedPlaceholders).union(plan.officeSources.keys)
            if !required.isEmpty {
                guard await model.downloadFirst(Array(required), to: .trash) else { return }
            }
            if touchesLibrary, !(await model.sharingStillMatches(shared)) { return model.sharingChanged() }
            model.fileStage = .trashing
            defer { model.fileStage = nil }
            await model.finishRenames(only: Set(plan.paths))
            let before = TrashUndo(plan: plan, data: model.data, library: model.library, shared: model.syncOn ? shared : nil)
            let paths = Set(plan.paths)
            model.pageContents.forget(paths: paths)
            model.pageFeatures.forget(paths: paths)
            FeatureSampleStore.shared.forget(paths: paths)
            FontLoader.shared.releaseForTrash(paths)
            let result = await ActivationRunner.moveToTrash(plan, store: model.store, engine: model.engine,
                                                             current: { model.data }, publish: model.publishActivation)
            if result.failed.isEmpty && !model.store.isReadOnly {
                for path in plan.paths where model.data.records.sharedActivations[path] != nil {
                    model.data.records.sharedActivations[path] = nil
                }
                model.data.forgetTrashed(before.removedFamilies, keeping: before.keeping)
                model.selectedIDs.subtract(plan.removedFamilies)
                if let open = model.openFamilyID, plan.removedFamilies.contains(open) { model.openFamilyID = nil }
            }
            let trashed = result.trashed
            model.forgetFollowed(Set(plan.paths).subtracting(result.failed))
            finish(model, Set(result.failed))
            if result.succeeded > 0 { TrashSound.play() }
            let unknown = result.succeeded - trashed.count
            #if CICERO_MEASURE
            model.lastTrashed = trashed
            #endif
            model.showToast(note.isEmpty ? result.message : note.withFullStop + " " + result.message, undo: trashed.isEmpty ? nil : { [weak model] in model?.putBack(trashed, unknown: unknown, as: before, forgotten: result.failed.isEmpty) })
            model.rescan()
        }
    }

    func putBack(_ trashed: [String: String], unknown: Int, as before: TrashUndo, forgotten: Bool) {
        enqueue { model in
            if let root = before.data.fontLibrary?.path, root != model.data.fontLibrary?.path, trashed.keys.contains(where: { $0.hasPrefix(root + "/") }) {
                return model.showToast(String(localized: "Cicero’s Library moved. Put the files back from the Trash in Finder."))
            }
            guard !model.awaitingPrivateLibrary else { return model.sharingChanged() }
            guard await model.prepareActivation() else { return }
            model.fileStage = .puttingBack
            defer { model.fileStage = nil }
            let outcome = await model.engine.putBack(trashed, off: before.off.union(before.onForNow))
            var note = ""
            let back = Set(outcome.back)
            var records = model.data.records
            for path in back {
                if let origin = before.data.records.installedCopies[path] { records.installedCopies[path] = origin }
                if let origin = before.data.records.appFolderOrigins[path] { records.appFolderOrigins[path] = origin }
            }
            model.data.records = records
            if forgotten && !back.isEmpty {
                let returned = before.removedFamilies.filter { !(before.files[$0] ?? []).isDisjoint(with: back) }
                model.data.restoreTrashed(returned, from: before.data, keeping: before.keeping)
            }
            if !back.isEmpty {
                guard let library = try? await model.scanner.scan(model.scanInput, progress: { _ in }) else {
                    model.rescan()
                    return model.showToast(String(localized: "Cicero put the files back but couldn’t check which fonts were on."))
                }
                let faces = library.families.flatMap(\.rows).flatMap { [$0] + $0.copies.map(\.libraryFace) }.filter { back.contains($0.face.path) }
                let listed = Set(faces.map(\.face.path))
                let gone = model.goneFolders
                let on = back.intersection(before.on).filter { path in listed.contains(path) || !gone.contains(where: path.hasPrefix) }
                let wishes = await model.engine.putBackWishes(on: on, off: back.intersection(before.off),
                                                              earlier: before.data.records, current: model.data.records)
                if !wishes.isEmpty {
                    let change = await model.applyWanted(wishes, summarizing: true)
                    let fallback = String(localized: "Cicero couldn’t turn some fonts back on or off.")
                    note = change?.result.restoreNote(wanted: [], fallback: fallback) ?? fallback
                }
                let forNow = faces.filter { before.onForNow.contains($0.face.path) && $0.canActivateTemporarily }
                if !forNow.isEmpty {
                    let result = await model.engine.activateTemporarily(forNow, records: model.data.records)
                    model.restoringTemporary { model.data.records = result.records }
                    if !result.failed.isEmpty { note = [note, result.message].filter { !$0.isEmpty }.map(\.withFullStop).joined(separator: " ") }
                }
            }
            model.rescan()
            let message = Self.putBackMessage(back: back.count, problems: outcome.problems, unknown: unknown)
            model.showToast(note.isEmpty ? message : message.withFullStop + " " + note)
        }
    }

    static func putBackMessage(back: Int, problems: [String: ActivationEngine.PutBackProblem], unknown: Int = 0) -> String {
        guard !problems.isEmpty || unknown > 0 else {
            return back == 1 ? String(localized: "Put back from the Trash") : String(localized: "Put back \(back.plain) files from the Trash")
        }
        let total = back + problems.count + unknown
        guard !problems.isEmpty else { return String(localized: "Put back \(back.plain) of \(total.plain) files") }
        let gone = problems.values.count { $0 == .notInTrash }, taken = problems.values.count { $0 == .pathTaken }
        if back == 0 && total == 1 {
            if gone > 0 { return String(localized: "Couldn’t put the file back: it’s no longer in the Trash") }
            if taken > 0 { return String(localized: "Couldn’t put the file back: another file is already in that location") }
            return String(localized: "Couldn’t put the file back: it couldn’t be moved")
        }
        let reasons = [gone > 0 ? String(localized: "\(gone.plain) no longer in the Trash") : nil,
                       taken > 0 ? String(localized: "\(taken.plain) blocked by an existing file") : nil,
                       problems.count - gone - taken > 0 ? String(localized: "\((problems.count - gone - taken).plain) couldn’t be moved") : nil]
            .compactMap { $0 }.joined(separator: ", ")
        return back == 0 ? String(localized: "Couldn’t put the files back: \(reasons)")
            : String(localized: "Put back \(back.plain) of \(total.plain) files: \(reasons)")
    }

    struct TrashUndo {
        let data: UserData
        let removedFamilies: [String]
        let keeping: Set<String>
        let files: [String: Set<String>]
        let on: Set<String>
        let onForNow: Set<String>
        let off: Set<String>

        init(plan: TrashPlan, data: UserData, library: Library, shared: String?) {
            self.data = data
            let paths = Set(plan.paths)
            var removed = Set(plan.removedFamilies)
            var local = Set<String>()
            if let shared {
                let sharedFamilies = plan.sharedRemovals(in: library, root: shared)
                local = removed.subtracting(sharedFamilies)
                removed.formUnion(sharedFamilies)
            }
            removedFamilies = Array(removed)
            keeping = local
            files = Dictionary(uniqueKeysWithValues: removed.map { name in
                let visible = library.family(name)?.faces.flatMap { [$0.face.path] + $0.otherCopies } ?? []
                return (name, Set(visible + (library.onlineOnlyFamilies[name] ?? [])))
            })
            var on: Set<String> = [], onForNow: Set<String> = [], off: Set<String> = []
            for face in library.families.lazy.flatMap(\.faces) {
                for copy in [face] + face.copies.map(\.libraryFace) where paths.contains(copy.face.path) {
                    switch (copy.position, copy.state.temporaryScope) {
                    case (.on, .untilQuit): onForNow.insert(copy.face.path)
                    case (.on, .whileAppsRun), (.off, _): off.insert(copy.face.path)
                    case (.on, nil): on.insert(copy.face.path)
                    case (.app, _): break
                    }
                }
            }
            (self.on, self.onForNow, self.off) = (on, onForNow, off)
        }
    }

    // MARK: Finder

    func reveal(_ families: [Family], in places: Set<SidebarItem>? = nil) {
        var seen = Set<String>()
        let urls = (families.flatMap(\.faces).filter { !$0.isMissingFile }.flatMap { [$0.face.path] + $0.otherCopies } + onlineOnlyStylePaths(of: families, in: places).sorted())
            .filter { seen.insert($0).inserted }
            .map { URL(fileURLWithPath: $0) }
        guard !urls.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }

    func reveal(paths: [String]) {
        guard !paths.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting(paths.map { URL(fileURLWithPath: $0) })
    }

    // MARK: Info panel

    func toggleInfo() {
        isInfoShown.toggle()
    }

    // MARK: Folders

    func presentAddFolderPanel() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = String(localized: "Add")
        panel.message = data.activatesLocationFonts
            ? String(localized: "Choose folders that contain fonts. They’re listed in your library and activated.")
            : String(localized: "Choose folders that contain fonts. They’re listed in your library without being activated.")
        guard panel.runModal() == .OK else { return }
        let urls = panel.urls
        Task { await addFolders(urls) }
    }

    @discardableResult func addFolders(_ urls: [URL]) async -> [WatchedFolder] {
        let inOffice = store.isReadOnly ? [] : await officePaths(among: urls)
        return addFolders(urls, inOffice: inOffice, relations: store.isReadOnly ? nil : await folderRelations(of: urls))
    }

    func folderRelations(of urls: [URL]) async -> FolderRelations? {
        await FolderRelations.current(of: urls.map(\.standardizedFileURL.path)) { data.folders + [data.fontLibrary].compactMap(\.self) }
    }

    @discardableResult func addFolders(_ urls: [URL], inOffice: Set<String>, relations: FolderRelations?) -> [WatchedFolder] {
        guard !store.isReadOnly else {
            showToast(store.readOnlyMessage)
            return []
        }
        guard job != .restoring else {
            showToast(LibraryJob.restoring.waitMessage)
            return []
        }
        guard let relations else { return [] }
        let paths = urls.map(\.standardizedFileURL.path)
        var added: [WatchedFolder] = []
        var absorbedNames: [String] = [], stopsFollowing = false
        var alreadyInside: (sub: String, outer: String, id: UUID, rel: String)?
        var alreadyExact: WatchedFolder?
        var inLibrary: (name: String, isLibrary: Bool)?
        var turnedOnAdobe = false
        let before = data
        let libraryID = data.fontLibraryLocation?.id

        for path in paths {
            if WatchedFolder.detectAppName(forPath: path) != nil {
                data.showAdobeAppFolders = true
                turnedOnAdobe = true
                continue
            }
            let url = URL(fileURLWithPath: path, isDirectory: true)
            if let existing = data.folders.first(where: { relations.relationship(between: $0.path, and: path) == .same }) {
                alreadyExact = existing
                continue
            }
            if let library = data.fontLibrary, let place = relations.relationship(between: library.path, and: path), place != .other {
                inLibrary = (url.lastPathComponent, place == .same)
                continue
            }
            if let outer = data.folders.first(where: { $0.id != libraryID && relations.relationship(between: $0.path, and: path) == .contains }),
               let rel = relations.relativePath(of: path, inside: outer.path) {
                let shown = rel.split(separator: "/").prefix(UserData.folderLevels - 1).joined(separator: "/")
                alreadyInside = (url.lastPathComponent, data.named(outer).localizedDisplayName, outer.id, shown)
                continue
            }
            var newFolder = WatchedFolder(path: path)
            let contained = data.folders.compactMap { inner in
                inner.id != libraryID && inner.isSwitched(like: newFolder) ? relations.relativePath(of: inner.path, inside: path).map { (folder: inner, path: $0) } : nil
            }
            if contained.isEmpty, inOffice.contains(path) { newFolder.inOffice = true }
            data.folders.append(newFolder)
            let outerIndex = data.folders.count - 1
            if !contained.isEmpty {
                let firstKey = "folder.\(contained[0].folder.id)"
                for (inner, rel) in contained {
                    data.absorb(inner, into: outerIndex, relativePath: rel)
                    absorbedNames.append(data.named(inner).localizedDisplayName)
                    if canKeepLibraryCurrent(inner.id) { stopsFollowing = true }
                }
                if var order = data.sidebar.order["folders"], let pos = order.firstIndex(of: firstKey) {
                    order[pos] = "folder.\(newFolder.id)"
                    data.sidebar.order["folders"] = order
                }
                let removedIDs = Set(contained.map(\.folder.id))
                data.folders.removeAll { removedIDs.contains($0.id) }
                for id in removedIDs {
                    data.folderNames[id.uuidString] = nil
                    data.sidebar.forget("folder.\(id)")
                }
                deselect { $0.location.map { removedIDs.contains($0.id) } ?? false }
            }
            data.sidebar.expanded.insert("folder.\(newFolder.id)")
            added.append(newFolder)
        }

        if !added.isEmpty {
            data.sidebar.hidden.remove(SidebarSection.folders.key)
            let scan = rescan()
            let outerName = data.named(added[0]).localizedDisplayName
            var message = if !absorbedNames.isEmpty, added.count == 1 {
                if absorbedNames.count == 1 {
                    String(localized: "“\(absorbedNames[0])” is now inside “\(outerName)”")
                } else if absorbedNames.count > 3 {
                    String(localized: "\(absorbedNames.count.plain) locations are now inside “\(outerName)”")
                } else {
                    String(localized: "\(absorbedNames.map { String(localized: "“\($0)”") }.listed()) are now inside “\(outerName)”")
                }
            } else if added.count == 1 {
                String(localized: "Added “\(added[0].url.lastPathComponent)” as a location")
            } else {
                String(localized: "Added \(added.count.plain) locations")
            }
            let prefixes = added.flatMap { FolderPath.prefixes(of: $0) }
            let leaving = facesLeaving.values.joined().filter { face in prefixes.contains(where: face.face.path.hasPrefix) }
            let onBefore = before.records.inPlace.subtracting(leaving.map(\.face.path))
            let after = data
            let takeOut = { (model: AppModel) in
                model.data.undoChange(from: before, to: after)
                let gone = added.filter { folder in !model.data.folders.contains { $0.id == folder.id } }
                if after.activatesLocationFonts { _ = model.keptFonts(in: gone, preserving: onBefore, turningOn: leaving) }
                model.deselect { item in item.location.map { location in gone.contains { $0.id == location.id } } ?? false }
                model.rescan()
            }
            let undo = { [weak self] in
                let ids = Set(added.map(\.id))
                guard let self, foldersLeaving.isDisjoint(with: ids), !refusesRemoval(of: ids) else { return }
                if !after.activatesLocationFonts || placesToLookUp(removing: ids, bringingBack: before.folders).isEmpty { return takeOut(self) }
                enqueueRemoval(of: ids, bringingBack: before.folders) { takeOut($0) }
            }
            if stopsFollowing { message += ". " + String(localized: "Cicero’s Library no longer follows its changes") }
            let locations = AddedLocations(scan: scan, folders: added, message: message, undo: undo)
            addedLocations = locations
            showToast(message, undo: undo)
            if data.activatesLocationFonts { turnOnAgain(leaving, added: locations) }
            return added
        }
        if let inside = alreadyInside {
            if let index = data.folders.firstIndex(where: { $0.id == inside.id }), !data.showsSubfolders(for: data.folders[index]) {
                data.folders[index].showsSubfolders = true
            }
            expandAncestors(of: inside.id, relativePath: inside.rel)
            if library.folderTree(for: inside.id)?.nodes[inside.rel] != nil {
                selection = .subfolder(inside.id, inside.rel)
                showToast(String(localized: "“\(inside.sub)” is already in “\(inside.outer)”"))
            } else {
                selection = .folder(inside.id)
                showToast(String(localized: "“\(inside.sub)” in “\(inside.outer)” has no fonts"))
            }
        } else if let existing = alreadyExact {
            selection = .folder(existing.id)
            showToast(paths.count == 1 ? String(localized: "“\(data.named(existing).localizedDisplayName)” is already a location") : String(localized: "These folders are already locations"))
        } else if turnedOnAdobe {
            data.sidebar.hidden.remove(SidebarSection.folders.key)
            rescan()
        } else if let inLibrary {
            let library = folderName(WatchedFolder.fontLibraryID)
            showToast(inLibrary.isLibrary ? String(localized: "Cicero already scans its Library") : String(localized: "“\(inLibrary.name)” is already in “\(library)”"))
        }
        return []
    }

    func removeFolders(_ ids: Set<UUID>) {
        let ids = ids.subtracting(foldersLeaving)
        guard !ids.isEmpty, !refusesRemoval(of: ids) else { return }
        enqueueRemoval(of: ids) { await $0.removeLocations(ids) }
    }

    func removeLocations(_ ids: Set<UUID>, after note: String = "") async {
        let removed = data.folders.filter { ids.contains($0.id) }
        guard !removed.isEmpty else {
            if !note.isEmpty { showToast(note) }
            return
        }
        guard !store.isReadOnly else { return showToast(store.readOnlyMessage) }
        guard let (before, bringBack) = await removingFolders(ids) else { return }
        let message = removed.count > 3 ? String(localized: "\(removed.count.plain) locations removed from the library")
            : String(localized: "\(removed.map { data.named($0).localizedDisplayName }.listed()) removed from the library")
        showToast([note, message].filter { !$0.isEmpty }.map(\.withFullStop).joined(separator: " ")) { [weak self, after = data] in
            guard let self else { return }
            self.data.undoChange(from: before, to: after)
            bringBack()
        }
    }

    private func removingFolders(_ ids: Set<UUID>) async -> (before: UserData, bringBack: () -> Void)? {
        let records = data.records
        let removed = data.folders.filter { ids.contains($0.id) }
        let keptOn = keptFonts(in: removed.filter { $0.appName == nil })
        let paths = Set(keptOn.map(\.face.path)).intersection(records.inPlace)
        if !paths.isEmpty {
            let on = library.families.flatMap(\.faces).flatMap(\.everyCopy).filter { paths.contains($0.face.path) }
            let beforeOff = await engine.captureVersions(on, records: records)
            let wishes = await UnsettledEntry.capture(paths, wantOn: false)
            let outcome = await applyWanted(wishes)
            await engine.rememberVersions(beforeOff, confirmed: outcome?.result.confirmedOff ?? [])
            guard let outcome, paths.isSubset(of: outcome.result.confirmedOff) else {
                rescan()
                showToast(String(localized: "Some fonts couldn’t be turned off, so the locations were kept."))
                return nil
            }
        }
        let left = data.records.office.keys.filter { path in
            removed.contains { $0.inOffice != nil && path.hasPrefix($0.path + "/") } && !data.records.inPlace.contains(path)
        }
        if !left.isEmpty { await dropCopies(Set(left)) }
        let before = data
        let values = Set(ids.map(\.uuidString))
        let prefixes = ids.map { $0.uuidString + "/" }
        for index in data.smartSets.indices {
            let matches = { (rule: SmartRule) in
                rule.field == .folder && (values.contains(rule.value) || prefixes.contains(where: rule.value.hasPrefix))
            }
            if data.smartSets[index].leafRules.contains(where: matches) {
                data.smartSets[index].removeRules(where: matches)
            }
        }
        forgetFolders(ids)
        let known = faces(in: removed) + keptOn
        let staying = Set(stillInLibrary(known).map(\.id))
        let own = known.filter { !staying.contains($0.id) }
        let read = removed.filter { folder in
            library.hasRead(folder.id) || quietLocations[folder.id] != nil || !hasScanned && library.families.isEmpty || !faces(in: [folder], of: own).isEmpty
        }
        rescan()
        return (before, { [weak self] in
            guard let self else { return }
            rescanQuietly(read.map(\.id))
            turnOnAgain(keptOn, records: records)
        })
    }

    func turnOnAgain(_ faces: [LibraryFace], records: ActivationRecords? = nil, added: AddedLocations? = nil) {
        guard !faces.isEmpty else { return }
        let paths = Set(faces.map(\.face.path))
        let isUndone = { (model: AppModel) in added.map { added in !model.data.folders.contains { folder in added.folders.contains { $0.id == folder.id } } } ?? false }
        let kept = { (faces: [LibraryFace], model: AppModel) in isUndone(model) ? [] : model.stillInLibrary(faces) }
        let returning = UUID()
        facesReturning[returning] = faces
        afterDownloading(paths, to: .turnOn, otherwise: { [self] in facesReturning[returning] = nil }) { [self] in
            let faces = kept(faces, self)
            guard !faces.isEmpty else {
                facesReturning[returning] = nil
                return
            }
            let operation = expect(faces, at: .on)
            let queued = enqueue { model in
                var on: [LibraryFace] = []
                if !kept(faces, model).isEmpty {
                    let library = (try? await model.scanner.scan(model.scanInput, progress: { _ in })) ?? model.library
                    on = library.families.flatMap(\.faces)
                        .filter { paths.contains($0.face.path) || $0.otherCopies.contains(where: paths.contains) }
                        .flatMap(\.everyCopy)
                        .filter { paths.contains($0.face.path) && $0.canActivate && $0.state.temporaryScope == nil }
                        // Without its copies, or activate would turn on an installed copy of it in ~/Library/Fonts in its place.
                        .map { LibraryFace(face: $0.face, state: $0.state, app: $0.app) }
                    on = kept(on, model)
                }
                var result = on.isEmpty ? ActivationResult(records: model.data.records, succeeded: 0, failed: [], message: "")
                    : await ActivationRunner.change(on, on: true, restoring: records, store: model.store, engine: model.engine, current: { model.data }, publish: model.publishActivation)
                _ = model.leaveOutGoingOff(on, from: &result, records: model.data.records)
                if isUndone(model) { result.message = "" }
                var undo: ((Int) -> Void)?
                if let added, !result.message.isEmpty, added.folders.allSatisfy({ folder in !model.foldersLeaving.contains(folder.id) && model.data.folders.contains { $0.id == folder.id } }) {
                    result.message = added.message.withFullStop + " " + result.message
                    undo = { _ in added.undo() }
                }
                let scan = model.finish(result, operation: operation, undo: undo)
                Task {
                    await model.waitForScan(scan)
                    model.facesReturning[returning] = nil
                }
            }
            if !queued { facesReturning[returning] = nil }
        }
    }

    func forgetFolders(_ ids: Set<UUID>) {
        var data = data
        data.folders.removeAll { ids.contains($0.id) }
        for id in ids {
            data.sidebar.forget("folder.\(id)")
            data.folderNames[id.uuidString] = nil
        }
        self.data = data
        deselect { $0.location.map { ids.contains($0.id) } ?? false }
    }

    func availability(ofFolder id: UUID) -> FolderAvailability? {
        library.unavailableFolders[id]
    }

    func onlineOnlyCount(inFolder id: UUID) -> Int {
        library.onlineOnlyFiles[id]?.count ?? 0
    }

    func onlineOnlyCount(inSubfolder rel: String, of id: UUID) -> Int {
        onlineOnlyFiles(in: DownloadScope(folder: id, relativePath: rel)).count
    }

    func onlineOnlyFiles(in scope: DownloadScope) -> [String] {
        let paths = library.onlineOnlyFiles[scope.folder] ?? []
        guard let rel = scope.relativePath, !paths.isEmpty else { return paths }
        guard let folder = folder(scope.folder) else { return [] }
        let prefixes = FolderPath.prefixes(of: folder, relativePath: rel)
        return paths.filter { path in prefixes.contains(where: path.hasPrefix) }
    }

    func downloadProgress(in scope: DownloadScope) -> WorkProgress? {
        if let progress = downloads[scope] { return progress }
        return downloads.first { running, _ in running.contains(scope) }?.value
    }

    func downloadOnlineOnlyFonts(in scope: DownloadScope) {
        let paths = onlineOnlyFiles(in: scope)
        guard !paths.isEmpty else { return }
        if scope.folder == WatchedFolder.fontLibraryID, let task = sharedTask, task.isCancelled {
            if scope.relativePath == nil {
                pendingDownload = paths
            } else {
                let root = data.fontLibrary
                Task {
                    await task.value
                    guard syncOn, !sharedPaused, data.fontLibrary?.url == root?.url else { return }
                    downloadOnlineOnlyFonts(in: scope)
                }
            }
            return
        }
        guard downloadProgress(in: scope) == nil else { return }
        if syncOn, scope.folder == WatchedFolder.fontLibraryID, scope.relativePath == nil {
            fetchSharedFonts(manual: paths)
            return
        }
        guard !isDownloading(any: paths) else { return showToast(String(localized: "Wait for the download to finish first")) }
        downloads[scope] = WorkProgress(done: 0, total: paths.count)
        let wanted = Set(paths).filter { library.neverOnDisk.contains($0) || data.records.inPlace.contains($0) }
        Task { [weak self] in
            guard let self else { return }
            let (failed, stopped) = await trackedDownload(paths, progress: { [weak self] state in
                if self?.downloads[scope]?.done != state.files { self?.downloads[scope]?.done = state.files }
            })
            if failed.count < paths.count {
                downloadedToTurnOn.formUnion(wanted.subtracting(failed))
                turnOnDownloaded()
                await waitForScan(rescan())
            }
            downloads[scope] = nil
            showDownloadToast(total: paths.count, failed: failed.count, stopped: stopped)
        }
    }

    func afterDownloading(_ paths: some Sequence<String>, to reason: DownloadReason,
                          copies: [String: OfficeCopy] = [:], otherwise: (() -> Void)? = nil, then work: @escaping () -> Void) {
        let paths = Array(paths)
        func go(_ online: (paths: [String], bytes: Int64)) {
            guard !online.paths.isEmpty else { return work() }
            Task { if await download(online, to: reason) { work() } else { otherwise?() } }
        }
        guard paths.count > 20 || paths.contains(where: { !Reachability.isOnLocalDisk($0) || copies[$0] != nil && Reachability.isOnlineOnly($0) }) else {
            return go(Reachability.onlineOnly(among: paths))
        }
        let folder = locations.userFonts
        Task { go(await Task.detached { Reachability.onlineOnly(among: paths, copies: copies, in: folder) }.value) }
    }

    func downloadFirst(_ paths: [String], files kind: DownloadedFiles = .fontFiles, to reason: DownloadReason, settingsRevision: Int? = nil, asking: () -> Void = {},
                       progress: (@MainActor (DownloadProgress) -> Void)? = nil) async -> Bool {
        let online = await Task.detached { Reachability.onlineOnly(among: paths) }.value
        guard !Task.isCancelled else { return false }
        guard !online.paths.isEmpty else { return true }
        guard canAskAboutSync(settingsRevision) else { return false }
        asking()
        return await download(online, files: kind, to: reason, progress: progress)
    }

    private func download(_ online: (paths: [String], bytes: Int64), files kind: DownloadedFiles = .fontFiles, to reason: DownloadReason,
                          progress: (@MainActor (DownloadProgress) -> Void)? = nil) async -> Bool {
        if reason == .turnOn, let batch = sharedBatch, !batch.paths.isDisjoint(with: online.paths) {
            guard await batch.prioritize(online.paths).isEmpty else {
                showToast(String(localized: "Couldn’t download the font file. Check your connection and try again"))
                return false
            }
            let rest = online.paths.filter { !batch.paths.contains($0) }
            return await downloadFirst(rest, files: kind, to: reason, progress: progress)
        }
        guard !isAskingToDownload else {
            showToast(String(localized: "Answer the download question first"))
            return false
        }
        guard !isDownloading(any: online.paths) else {
            showToast(String(localized: "Wait for the download to finish first"))
            return false
        }
        let count = online.paths.count
        let alert = NSAlert()
        alert.messageText = switch kind {
        case .fontFiles: count == 1 ? String(localized: "Download 1 Font File?") : String(localized: "Download \(count.plain) Font Files?")
        case .files: count == 1 ? String(localized: "Download 1 File?") : String(localized: "Download \(count.plain) Files?")
        case .backups: count == 1 ? String(localized: "Download 1 Backup?") : String(localized: "Download \(count.plain) Backups?")
        }
        alert.informativeText = reason.question(one: count == 1, size: online.bytes.formatted(.byteCount(style: .file)))
        alert.addButton(withTitle: reason.button)
        alert.addButton(withTitle: String(localized: "Cancel"))
        if !NSApp.isActive { NSApp.bringForward() }
        var window = NSApp.keyWindow.flatMap { $0 is NSPanel && $0.sheetParent == nil ? nil : $0 } ?? NSApp.mainWindow
        // A sheet on a window that already has one waits until that one closes, which never happens while the backup sheet waits for this answer.
        while let sheet = window?.attachedSheet { window = sheet }
        if let shown = window, !shown.isVisible || shown.isMiniaturized { window = nil }
        isAskingToDownload = true
        let response = if let window { await alert.beginSheetModal(for: window) } else { alert.runModal() }
        isAskingToDownload = false
        if waitingForWindow { fetchSharedFonts() }
        guard response == .alertFirstButtonReturn else { return false }
        guard !isDownloading(any: online.paths) else {
            showToast(String(localized: "Wait for the download to finish first"))
            return false
        }
        progress?(DownloadProgress(files: 0, totalFiles: count, bytes: 0, totalBytes: online.bytes))
        let (failed, stopped) = await trackedDownload(online.paths, progress: progress)
        guard !Task.isCancelled else { return false }
        guard !stopped else {
            showToast(String(localized: "Download stopped"))
            return false
        }
        guard failed.isEmpty else {
            showToast(count == 1
                ? String(localized: "Couldn’t download the file. Check your connection and try again")
                : String(localized: "Couldn’t download \(failed.count.plain) of \(count.plain) files. Check your connection and try again"))
            return false
        }
        return true
    }

    func trackedDownload(_ paths: [String], holding: Bool = true, automatic: Bool = false,
                         shared: SharedDownload? = nil,
                         progress: (@MainActor (DownloadProgress) -> Void)? = nil,
                         beforeEnd: (([String]) async -> Void)? = nil) async -> (failed: [String], stopped: Bool) {
        let id = UUID()
        if shared == nil { downloadingPaths[id] = Set(paths) }
        if automatic && paths.count < 20 {
            quietDownload = id
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(3))
                if self?.quietDownload == id { self?.quietDownload = nil }
            }
        }
        fileDownloads[id] = DownloadProgress(files: 0, totalFiles: paths.count, bytes: 0, totalBytes: 0)
        let task = Task { [weak self] in
            await Reachability.download(paths, shared: shared) { [weak self] state in
                Task { @MainActor in
                    guard let self, let shown = self.fileDownloads[id], state.sequence > shown.sequence else { return }
                    self.fileDownloads[id] = state
                    progress?(state)
                }
            }
        }
        fileDownloadTasks[id] = task
        let failed = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
        fileDownloads[id] = nil
        if quietDownload == id { quietDownload = nil }
        fileDownloadTasks[id] = nil
        FontLoader.shared.invalidate(paths: Set(paths).subtracting(failed))
        await beforeEnd?(failed)
        endDownload(id, failed: failed, holding: holding)
        return (failed, task.isCancelled)
    }

    func showDownloadToast(total: Int, failed: Int, stopped: Bool) {
        if stopped {
            showToast(String(localized: "Download stopped"))
        } else if failed == 0 {
            showToast(total == 1 ? String(localized: "Downloaded 1 font file") : String(localized: "Downloaded \(total.plain) font files"))
        } else {
            showToast(total == 1
                ? String(localized: "Couldn’t download the font file. Check your connection and try again")
                : String(localized: "Couldn’t download \(failed.plain) of \(total.plain) font files. Check your connection and try again"))
        }
    }

    func downloadForCommand(_ paths: [String]) async -> (failed: [String], stopped: Bool)? {
        guard !isDownloading(any: paths) else { return nil }
        if let batch = sharedBatch {
            let failed = await batch.prioritize(paths)
            let rest = paths.filter { !batch.paths.contains($0) }
            guard !rest.isEmpty else { return (failed, false) }
            let result = await trackedDownload(rest)
            return (failed + result.failed, result.stopped)
        }
        return await trackedDownload(paths)
    }

    func stopFileDownloads() {
        if sharedTask != nil {
            sharedDownloads.stopped = true
            pendingDownload = nil
            cancelSharedDownload()
        }
        for task in fileDownloadTasks.values { task.cancel() }
    }

    func openFilesAndFoldersSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders") else { return }
        NSWorkspace.shared.open(url)
    }

    func faces(in folders: [WatchedFolder], of listed: [LibraryFace]? = nil) -> [LibraryFace] {
        let prefixes = folders.flatMap { FolderPath.prefixes(of: $0) }
        guard !prefixes.isEmpty else { return [] }
        return (listed ?? library.families.flatMap(\.rows)).filter { face in
            prefixes.contains { face.face.path.hasPrefix($0) } && !locations.isInInactiveFolder(face.face.path)
        }
    }

    func keepOn(_ faces: [LibraryFace], added: AddedLocations? = nil, note: String? = nil) {
        let targets = faces.filter { $0.canActivate && !isExpected($0) }
        guard !targets.isEmpty else { return }
        performActivation(targets, note: note, automatic: true, added: added)
    }

    private func keptFonts(in folders: [WatchedFolder], preserving previous: Set<String>? = nil, turningOn: [LibraryFace] = [], leavingOutStaying: Bool = true) -> [LibraryFace] {
        let removed = folders.flatMap { FolderPath.prefixes(of: $0) }
        guard !removed.isEmpty else { return [] }
        let inRemoved = { (path: String) in previous?.contains(path) != true && removed.contains(where: path.hasPrefix) }
        let on = library.families.flatMap(\.faces)
            .filter { inRemoved($0.face.path) || $0.otherCopies.contains(where: inRemoved) }
            .flatMap(\.everyCopy)
            .filter { data.records.inPlace.contains($0.face.path) && ($0.state == .active(.inPlace) || isExpected($0)) }
        var seen = Set<FaceID>()
        let candidates = (on + turningOn + facesReturning.values.flatMap(\.self))
            .filter { $0.app == nil && inRemoved($0.face.path) && !locations.isInInactiveFolder($0.face.path) && seen.insert($0.id).inserted }
            .map { LibraryFace(face: $0.face, state: .active(.inPlace)) }
        guard !candidates.isEmpty, leavingOutStaying else { return candidates }
        let staying = Set(stillInLibrary(candidates, without: Set(folders.map(\.id))).map(\.id))
        let targets = candidates.filter { !staying.contains($0.id) }
        guard !targets.isEmpty else { return [] }
        if previous != nil {
            let goingOff = Set(targets.map(\.id))
            let rowsOff = library.families.flatMap(\.faces).filter { row in
                goingOff.contains(row.id) && !row.everyCopy.contains { $0.state != .inactive && !goingOff.contains($0.id) }
            }
            let operation = expect(rowsOff, at: .off)
            if enqueue({ model in
                model.filesGoingOff[operation] = nil
                let targets = targets.filter { model.data.records.inPlace.contains($0.face.path) }
                var result = await model.runWantedDeactivation(targets, intent: nil, removingLocation: true)
                if result.failed.isEmpty { result.message = "" }
                let scan = model.finish(result, operation: operation)
                Task {
                    await model.waitForScan(scan)
                    model.facesLeaving[operation] = nil
                }
            }) {
                filesGoingOff[operation] = Set(targets.map(\.face.path))
                facesLeaving[operation] = targets
            }
        }
        return targets
    }

    var addedFileURLs: [URL] {
        data.fontFiles.filter { FileManager.default.fileExists(atPath: $0) }.map { URL(fileURLWithPath: $0) }
    }

    func finderURLs(ofFolder id: UUID) -> [URL] {
        switch id {
        case WatchedFolder.adobeAppsID: WatchedFolder.appFontFolders().map(\.url)
        case WatchedFolder.addedFilesID: addedFileURLs
        default: folder(id).map { [$0.url] } ?? []
        }
    }

    func finderURLs(of item: SidebarItem) -> [URL] {
        switch item {
        case .folder(let id): finderURLs(ofFolder: id)
        case .subfolder(let id, let rel): folder(id).map { [$0.url.appendingPathComponent(rel, isDirectory: true)] } ?? []
        default: []
        }
    }

    func isRemovableFolder(_ id: UUID) -> Bool {
        data.folders.contains { $0.id == id }
    }

    func folder(_ id: UUID) -> WatchedFolder? {
        if id == WatchedFolder.fontLibraryID { return data.fontLibrary.map(data.named) }
        return data.folders.first { $0.id == id }.map(data.named)
    }

    func folderName(_ id: UUID) -> String {
        (folder(id) ?? data.named(WatchedFolder(id: id, path: ""))).localizedDisplayName
    }

    func renameFolder(_ id: UUID, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        var own = folder(id) ?? WatchedFolder(id: id, path: "")
        own.customName = nil
        data.folderNames[id.uuidString] = trimmed.isEmpty || trimmed == own.displayName ? nil : trimmed
    }

    // MARK: Sets

    func addSet(named name: String, parentID: UUID? = nil, with families: [Family] = [], styles: [String: [String]] = [:]) {
        data.addSet(named: name, parentID: parentID, families: families.map(\.id), styles: styles)
    }

    func renameSet(_ id: UUID, to name: String) {
        data.renameSet(id, to: name)
    }

    func deleteFolders(_ ids: Set<UUID>, smart: Set<UUID>) {
        guard !ids.isEmpty, !smart.isEmpty else {
            deleteSets(ids)
            return deleteSmartSets(smart)
        }
        guard !store.isReadOnly else { return showToast(store.readOnlyMessage) }
        let before = data
        let names = data.sets.filter { ids.contains($0.id) }.map(\.name) + data.smartSets.filter { smart.contains($0.id) }.map(\.name)
        deleteSets(ids, undoable: false)
        deleteSmartSets(smart)
        let after = data
        showToast(names.count > 3 ? String(localized: "\(names.count.plain) folders deleted") : String(localized: "\(names.listed()) deleted")) { [weak self] in
            self?.data.undoChange(from: before, to: after)
        }
    }

    func deleteSets(_ ids: Set<UUID>, undoable: Bool = true) {
        let removed = data.sets.filter { ids.contains($0.id) }
        guard !removed.isEmpty else { return }
        guard !store.isReadOnly else { return showToast(store.readOnlyMessage) }
        let before = data
        let deleted = data.deleteSets(ids)
        deselect { item in
            switch item {
            case .set(let id): deleted.sets.contains(id)
            case .smartSet(let id): deleted.smartSets.contains(id)
            default: false
            }
        }
        guard undoable else { return }
        let message = removed.count > 3 ? String(localized: "\(removed.count.plain) folders deleted") : String(localized: "\(removed.map(\.name).listed()) deleted")
        let after = data
        showToast(message) { [weak self] in
            self?.data.undoChange(from: before, to: after)
        }
    }

    func moveFolderItems(_ items: [SidebarItem], to parentID: UUID?) {
        var setIDs = Set<UUID>()
        var smartIDs = Set<UUID>()
        for item in items {
            switch item {
            case .set(let id): setIDs.insert(id)
            case .smartSet(let id): smartIDs.insert(id)
            default: break
            }
        }
        setIDs = setIDs.filter { id in data.ancestorIDs(ofSet: id).allSatisfy { !setIDs.contains($0) } }
        smartIDs = smartIDs.filter { id in
            guard let smart = data.smartSets.first(where: { $0.id == id }), let parent = smart.parentID else { return true }
            return !setIDs.contains(parent) && data.ancestorIDs(ofSet: parent).allSatisfy { !setIDs.contains($0) }
        }
        let validSets = setIDs.filter { data.canMove(set: $0, into: parentID) }
        guard !validSets.isEmpty || !smartIDs.isEmpty else { return }
        let movingKeys = items.compactMap { item -> String? in
            switch item {
            case .set(let id) where validSets.contains(id): "set.\(id)"
            case .smartSet(let id) where smartIDs.contains(id): "smartset.\(id)"
            default: nil
            }
        }
        var updated = data
        updated.moveSets(validSets, to: parentID)
        updated.moveSmartSets(smartIDs, to: parentID)
        if let parentID {
            updated.sidebar.collapsed.remove("set.\(parentID)")
            for ancestor in updated.ancestorIDs(ofSet: parentID) {
                updated.sidebar.collapsed.remove("set.\(ancestor)")
            }
        }
        let targetList = parentID.map { "sets.\($0)" } ?? SidebarSection.sets.rawValue
        for list in updated.sidebar.order.keys where list == SidebarSection.sets.rawValue || list.hasPrefix("sets.") {
            updated.sidebar.order[list]?.removeAll { movingKeys.contains($0) }
        }
        let currentSiblings = orderedFolderChildKeys(of: parentID, in: updated).filter { !movingKeys.contains($0) }
        updated.sidebar.setOrder(currentSiblings + movingKeys, of: targetList)
        data = updated
    }

    func canDropFolderItems(_ items: [SidebarItem], onto target: SidebarItem?) -> Bool {
        let parentID: UUID?
        switch target {
        case nil: parentID = nil
        case .set(let id): parentID = id
        default: return false
        }
        var anyChanges = false
        for item in items {
            switch item {
            case .set(let id):
                guard let set = data.sets.first(where: { $0.id == id }), data.canMove(set: id, into: parentID) else { return false }
                if set.parentID != parentID { anyChanges = true }
            case .smartSet(let id):
                guard let smart = data.smartSets.first(where: { $0.id == id }), parentID.map(data.canHoldFolders) ?? true else { return false }
                if smart.parentID != parentID { anyChanges = true }
            default:
                return false
            }
        }
        return anyChanges
    }

    private func orderedFolderChildKeys(of parentID: UUID?, in data: UserData) -> [String] {
        let keys = data.sets.filter { $0.parentID == parentID }.map { "set.\($0.id)" }
            + data.smartSets.filter { $0.parentID == parentID }.map { "smartset.\($0.id)" }
        let list = parentID.map { "sets.\($0)" } ?? SidebarSection.sets.rawValue
        return data.sidebar.ordered(keys, in: list) { $0 }
    }

    func moveFolderRows(_ source: IndexSet, to destination: Int, shown: [SidebarRow]) {
        let rawMoving = source.map { shown[$0] }
        let rawSetIDs = Set(rawMoving.compactMap(\.setID))
        let moving = rawMoving.filter { row in
            switch row.item {
            case .set(let id):
                return data.ancestorIDs(ofSet: id).allSatisfy { !rawSetIDs.contains($0) }
            case .smartSet(let id):
                guard let parent = data.smartSets.first(where: { $0.id == id })?.parentID else { return true }
                return !rawSetIDs.contains(parent) && data.ancestorIDs(ofSet: parent).allSatisfy { !rawSetIDs.contains($0) }
            default:
                return false
            }
        }
        guard !moving.isEmpty else { return }
        let targetRow = destination < shown.count ? shown[destination] : nil
        let rowAbove = destination > 0 ? shown[destination - 1] : nil
        let movingParents = Set(moving.map(\.parentKey))
        let staysBelowRowAbove = movingParents.count == 1 && rowAbove?.parentKey == movingParents.first
            && targetRow?.parentKey != rowAbove?.parentKey && targetRow?.parentKey != rowAbove?.key
        let parentKey = staysBelowRowAbove ? rowAbove?.parentKey : targetRow?.parentKey
        let targetParentID: UUID? = parentKey.flatMap { key in
            key.hasPrefix("set.") ? UUID(uuidString: String(key.dropFirst(4))) : nil
        }
        let movingKeys = moving.map(\.key)
        let movingSetIDs = Set(moving.compactMap(\.setID))
        let movingSmartIDs = Set(moving.compactMap(\.smartSetID))
        guard movingSetIDs.allSatisfy({ data.canMove(set: $0, into: targetParentID) }),
              movingSmartIDs.isEmpty || targetParentID.map(data.canHoldFolders) ?? true else { return }
        var updated = data
        updated.moveSets(movingSetIDs, to: targetParentID)
        updated.moveSmartSets(movingSmartIDs, to: targetParentID)
        for list in updated.sidebar.order.keys where list == SidebarSection.sets.rawValue || list.hasPrefix("sets.") {
            updated.sidebar.order[list]?.removeAll { movingKeys.contains($0) }
        }
        let targetList = targetParentID.map { "sets.\($0)" } ?? SidebarSection.sets.rawValue
        var siblings = orderedFolderChildKeys(of: targetParentID, in: updated).filter { !movingKeys.contains($0) }
        let isSibling = { (row: SidebarRow) in row.parentKey == parentKey && !movingKeys.contains(row.key) }
        if staysBelowRowAbove {
            let above = shown[..<destination].last(where: isSibling).flatMap { siblings.firstIndex(of: $0.key) }
            siblings.insert(contentsOf: movingKeys, at: above.map { $0 + 1 } ?? 0)
        } else if let next = shown[destination...].first(where: isSibling), let insertAt = siblings.firstIndex(of: next.key) {
            siblings.insert(contentsOf: movingKeys, at: insertAt)
        } else {
            siblings.append(contentsOf: movingKeys)
        }
        updated.sidebar.setOrder(siblings, of: targetList)
        data = updated
    }

    func moveLocationRows(_ source: IndexSet, to destination: Int, shown: [SidebarRow]) {
        let topShown = shown.filter { $0.depth == 0 }
        let movingKeys = Set(source.compactMap { shown[$0].depth == 0 ? shown[$0].key : nil })
        guard !movingKeys.isEmpty else { return }
        let topSource = IndexSet(topShown.indices.filter { movingKeys.contains(topShown[$0].key) })
        let topDestination = shown.prefix(destination).count { $0.depth == 0 }
        let allTop = topLevelLocationRows.map(\.key)
        data.sidebar.move(topSource, to: topDestination, shown: topShown.map(\.key), all: allTop, in: SidebarSection.folders.rawValue)
    }

    func isMember(_ family: Family, of setID: UUID) -> Bool {
        data.sets.first { $0.id == setID }?.families.contains(family.id) ?? false
    }

    func setMembership(_ member: Bool, for families: [Family], in setID: UUID) {
        data.setMembership(member, for: families.map(\.id), in: setID)
    }

    func isMember(_ face: LibraryFace, of family: Family, in setID: UUID) -> Bool {
        data.sets.first { $0.id == setID }?.contains(style: face.face.postScriptName, of: family.id) ?? false
    }

    func setMembership(_ member: Bool, for face: LibraryFace, of family: Family, in setID: UUID) {
        guard member || !refusesWhileReading([face]) else { return }
        guard let index = data.sets.firstIndex(where: { $0.id == setID }) else { return }
        if member {
            data.sets[index].add(style: face.face.postScriptName, of: family.id)
        } else {
            data.sets[index].remove(style: face.face.postScriptName, of: family.id, all: (library.family(family.id) ?? family).faces.map(\.face.postScriptName))
        }
    }

    func faces(in item: SidebarItem) -> [LibraryFace] {
        let families = families(in: item)
        if item == .temporary { return families.flatMap { $0.faces.filter(\.isOnUntilQuit) } }
        guard case .set(let id) = item, data.sets.contains(where: { $0.id == id }) else { return families.flatMap(\.faces) }
        let lookup = data.lookup(ofSetSubtree: id)
        return families.flatMap { family in family.faces.filter { lookup.contains(style: $0.face.postScriptName, of: family.id) } }
    }

    private func isGone(_ item: SidebarItem) -> Bool {
        item.location.map { place in !WatchedFolder.builtInIDs.contains(place.id) && !data.folders.contains { $0.id == place.id } } ?? false
    }

    func families(in item: SidebarItem) -> [Family] {
        guard !isGone(item) else { return [] }
        let test = filter(for: item)
        let families = library.families.filter { data.lists($0) && test($0) }
        switch item {
        case .folder, .subfolder:
            let only = onlyIn([item])
            return families.map { only[$0.id] ?? $0 }
        default:
            return families
        }
    }

    func faces(in items: [SidebarItem]) -> [LibraryFace] {
        guard items.count > 1 else { return items.first.map { faces(in: $0) } ?? [] }
        var seen = Set<FaceID>()
        return items.flatMap { faces(in: $0) }.filter { seen.insert($0.id).inserted }
    }

    func faces(in items: [SidebarItem], turningOn: Bool) -> [LibraryFace] {
        var seen = Set<FaceID>()
        var claimed = Set<FaceID>()
        return items.flatMap { item in
            guard case .folder(let id) = item, let folder = data.folders.first(where: { $0.id == id }) else { return turningOn ? firstCopies(faces(in: item), in: [item]) : faces(in: item) }
            return ownCopies(in: folder, turningOn: turningOn)
        }.filter { face in
            guard seen.insert(face.id).inserted else { return false }
            guard turningOn else { return true }
            let copies = [face.id] + face.copies.map(\.face.id)
            guard claimed.isDisjoint(with: copies) else { return false }
            claimed.formUnion(copies)
            return true
        }
    }

    func ownCopies(in folder: WatchedFolder, turningOn: Bool, forApps: Bool = false) -> [LibraryFace] {
        families(in: .folder(folder.id)).flatMap(\.faces).flatMap { face -> [LibraryFace] in
            let own = face.first().copies(inside: folder.path, records: data.records, locations: locations)
            guard turningOn else { return own }
            let paths = Set(own.map(\.face.path))
            let onElsewhere = face.everyCopy.contains { copy in
                copy.state.isActive && !paths.contains(copy.face.path) && !(forApps && data.records.temporary[copy.face.path]?.scope == .whileAppsRun)
            }
            guard let first = own.first, !onElsewhere else { return [] }
            return [forApps ? own.first(where: \.state.isActive) ?? first : first]
        }
    }

    func activationEngine(for faces: [LibraryFace], in places: Set<SidebarItem>) -> ActivationEngine {
        var engine = engine
        let inLocations = !places.isEmpty && places.allSatisfy { $0.location != nil }
        let gone = !goneFolders.isEmpty
        guard inLocations || gone else { return engine }
        var copies = faces.flatMap(\.copies)
        if inLocations {
            let matches = copyMatcher(for: places)
            copies.removeAll { matches?($0) != true }
        }
        copies += faces.filter { !$0.copies.isEmpty }.map { FaceCopy($0) }
        engine.allowedVersionPaths = Set(gone ? stillKept(copies.map(\.libraryFace)).map(\.face.path) : copies.map(\.face.path))
        return engine
    }

    func activateFonts(in rows: [SidebarRow], confirmed: Bool = false, known: Set<String>? = nil) {
        let names = rows.map { String(localized: "“\($0.title)”") }.listed(), items = rows.map(\.item)
        guard !refusesWhileReading() else { return }
        if !confirmed, known == nil, refusesGone(items, temporarily: false) { return }
        if !confirmed, known == nil, readsKnownFirst(items, then: { [weak self] in self?.activateFonts(in: rows, known: $0) }) { return }
        if !confirmed, askFirstAboutMany(in: items, also: known ?? [], temporarily: false, then: { [weak self] in
            self?.activateFonts(in: rows, confirmed: true, known: known)
        }) {
            return
        }
        afterDownloadingMembers(of: items, known: known) { [self] in
            guard !items.allSatisfy(isGone) else { return }
            let faces = faces(in: items, turningOn: true)
            if faces.isEmpty, toastUndo != nil, !goneFolders.isEmpty { return }
            guard !faces.isEmpty else { return showToast(self.faces(in: items).isEmpty ? String(localized: "There are no fonts in \(names)") : String(localized: "Already active")) }
            activate(faces, confirmed: confirmed, places: Set(items), waited: true)
        }
    }

    func activateFontsTemporarily(in items: [SidebarItem], confirmed: Bool = false, known: Set<String>? = nil) {
        guard !refusesWhileReading() else { return }
        if !confirmed, known == nil, refusesGone(items, temporarily: true) { return }
        if !confirmed, known == nil, readsKnownFirst(items, then: { [weak self] in self?.activateFontsTemporarily(in: items, known: $0) }) { return }
        if !confirmed, askFirstAboutMany(in: items, also: known ?? [], temporarily: true, then: { [weak self] in
            self?.activateFontsTemporarily(in: items, confirmed: true, known: known)
        }) {
            return
        }
        afterDownloadingMembers(of: items, known: known) { [self] in
            guard !items.allSatisfy(isGone) else { return }
            let faces = faces(in: items, turningOn: true)
            if faces.isEmpty, toastUndo != nil, !goneFolders.isEmpty { return }
            guard !faces.isEmpty else { return showToast(String(localized: "Nothing to activate")) }
            activateTemporarily(faces, confirmed: confirmed, places: Set(items), waited: true)
        }
    }

    private func askFirstAboutMany(in items: [SidebarItem], also known: Set<String>, temporarily: Bool,
                                   then run: @escaping () -> Void) -> Bool {
        guard data.asksBeforeActivatingMany else { return false }
        let online = knownOnlineOnlyPaths(in: items).union(known)
        let ids = online.isEmpty ? [] : library.onlineOnlyFamilies.filter { $0.value.contains(where: online.contains) }.map(\.key)
        return askFirstAboutMany(faces: faces(in: items, turningOn: true), alsoTurningOn: ids, temporarily: temporarily, then: run)
    }

    private func askFirstAboutMany(faces: [LibraryFace], alsoTurningOn ids: [String], temporarily: Bool,
                                   then run: @escaping () -> Void) -> Bool {
        let targets = faces.filter(temporarily ? \.canActivateTemporarily : \.canActivate)
        guard let prompt = ActivationQuestions.many(for: targets, alsoTurningOn: ids, temporarily: temporarily, data: data) else { return false }
        afterManyConfirmed[prompt.id] = run
        ask(overActivationSheets: true) { $0.manyActivationPrompt = prompt }
        return true
    }

    private func byFileFacts(_ items: [SidebarItem]) -> [SidebarItem] {
        items.filter { item in
            switch item {
            case .foundry, .classification, .characterSet, .smartSet: true
            default: false
            }
        }
    }

    private func unreadFamilies(for byFileFacts: [SidebarItem]) -> [String: [String]] {
        guard !byFileFacts.isEmpty else { return [:] }
        let bySmartSet = byFileFacts.contains { if case .smartSet = $0 { true } else { false } }
        return bySmartSet ? library.onlineOnlyFamilies : library.onlineOnlyFamilies.filter { library.family($0.key) == nil }
    }

    private func readsKnownFamilies(_ items: [SidebarItem]) -> Bool {
        let facts = byFileFacts(items)
        guard !facts.isEmpty else { return false }
        if facts.contains(where: { if case .smartSet = $0 { true } else { false } }) { return !library.onlineOnlyFamilies.isEmpty }
        return library.onlineOnlyFamilies.keys.contains { library.family($0) == nil }
    }

    private func downloadGuards(_ items: [SidebarItem]) -> (folders: Set<UUID>, styles: Set<String>) {
        var folders = Set<UUID>(), styles = Set<String>()
        for item in items {
            switch item {
            case .set(let id) where data.sets.contains(where: { $0.id == id }): folders.insert(id)
            case .folder(let id) where id == WatchedFolder.addedFilesID || data.folders.contains(where: { $0.id == id }): folders.insert(id)
            case .subfolder(let id, _) where data.folders.contains(where: { $0.id == id }): folders.insert(id)
            case .set, .folder, .subfolder: break
            case .tag(let name): styles.insert("tag." + name)
            default: styles.insert("item." + String(describing: item))
            }
        }
        return (folders, styles)
    }

    private func readsKnownFirst(_ items: [SidebarItem], then resume: @escaping (Set<String>) -> Void) -> Bool {
        guard data.asksBeforeActivatingMany, readsKnownFamilies(items) else { return false }
        let (folders, styles) = downloadGuards(items)
        guard turningOnFolders.isDisjoint(with: folders), fetchingStyles.isDisjoint(with: styles) else {
            showToast(String(localized: "Wait for the download to finish first"))
            return true
        }
        let keys = styles.union(folders.map(\.uuidString))
        guard readingKnown.isDisjoint(with: keys) else {
            showToast(String(localized: "Wait a moment and try again"))
            return true
        }
        readingKnown.formUnion(keys)
        Task { [weak self] in
            guard let self else { return }
            let known = await knownFamilyPaths(for: items)
            readingKnown.subtract(keys)
            resume(known)
        }
        return true
    }

    private func knownFamilyPaths(for items: [SidebarItem]) async -> Set<String> {
        let facts = byFileFacts(items), unread = unreadFamilies(for: facts)
        guard !unread.isEmpty else { return [] }
        let caches = locations.caches, added = Set(data.fontFiles), folders = data.folders + [data.fontLibrary].compactMap(\.self)
        var roots = Set<UUID>()
        for case .smartSet(let id) in facts {
            guard let smartSet = data.smartSets.first(where: { $0.id == id }) else { continue }
            for rule in smartSet.leafRules {
                if case .subfolder(let root, _) = rule.sidebarItem { roots.insert(root) }
            }
        }
        let snapshot = library.withWatchedFolders(data.folders)
        let known = await Task.detached { [roots] in
            for root in roots { _ = snapshot.folderTree(for: root) }
            return KnownFamilies.of(unread, caches: caches, listed: snapshot.families, folders: folders, addedFiles: added)
        }.value
        return onlineOnlyPaths(of: known, among: unread, in: facts, filters: familyFilters(on: snapshot))
    }

    func afterDownloadingMembers(of items: [SidebarItem], to reason: DownloadReason = .turnOn, known: Set<String>? = nil,
                                 then work: @escaping () -> Void) {
        if reason == .export, refusesWhileReading() { return }
        let (folders, tags) = downloadGuards(items)
        guard turningOnFolders.isDisjoint(with: folders), fetchingStyles.isDisjoint(with: tags) else { return showToast(String(localized: "Wait for the download to finish first")) }
        guard readingKnown.isDisjoint(with: tags.union(folders.map(\.uuidString))) else { return showToast(String(localized: "Wait a moment and try again")) }
        var unlisted = knownOnlineOnlyPaths(in: items)
        var listed: [String] = []
        for item in Set(items) {
            switch item {
            case .set(let id):
                guard data.sets.contains(where: { $0.id == id }) else { continue }
                let members = data.members(ofSet: id)
                for key in members.families {
                    guard let family = library.family(key) else { continue }
                    let styles = members.styles[key]
                    listed += family.faces.filter { styles?.contains($0.face.postScriptName) ?? true }.map(\.face.path)
                }
            case .folder(let id), .subfolder(let id, _):
                let location = data.folders.first { $0.id == id }
                if case .folder = item, let location {
                    listed += ownCopies(in: location, turningOn: false).map(\.face.path)
                } else if location != nil || item == .folder(WatchedFolder.addedFilesID) {
                    listed += faces(in: item).filter { !$0.isMissingFile }.map(\.face.path)
                }
            default:
                listed += families(in: item).flatMap(\.faces).map(\.face.path)
            }
        }
        unlisted.formUnion(known ?? [])
        let readsKnown = known == nil && readsKnownFamilies(items)
        if unlisted.isEmpty, !readsKnown, listed.count <= 200, listed.allSatisfy(Reachability.isOnLocalDisk), Reachability.onlineOnly(among: listed).paths.isEmpty { return work() }
        let reading = tags.union(folders.map(\.uuidString))
        if readsKnown {
            readingKnown.formUnion(reading)
        } else {
            turningOnFolders.formUnion(folders)
            fetchingStyles.formUnion(tags)
        }
        Task { [weak self, unlisted, listed] in
            guard let self else { return }
            var unlisted = unlisted
            if readsKnown {
                unlisted.formUnion(await knownFamilyPaths(for: items))
                readingKnown.subtract(reading)
                turningOnFolders.formUnion(folders)
                fetchingStyles.formUnion(tags)
            }
            defer {
                turningOnFolders.subtract(folders)
                fetchingStyles.subtract(tags)
            }
            let isGone = reason == .turnOn ? gonePaths() : { _ in false }
            var paths = unlisted.union(listed).filter { !isGone($0) }
            unlisted.formIntersection(paths)
            if reason == .turnOn {
                let faces = faces(in: items, turningOn: true)
                let replaced = replacedPaths(faces, by: await activationEngine(for: faces, in: Set(items)).lastActiveVersions(of: faces))
                unlisted.subtract(replaced)
                paths.subtract(replaced)
            }
            let online = await Task.detached { [paths] in Reachability.onlineOnly(among: Array(paths)) }.value
            if online.paths.isEmpty, unlisted.isEmpty { return work() }
            if !online.paths.isEmpty {
                guard !isDownloadingMembers else { return showToast(String(localized: "Wait for the download to finish first")) }
                isDownloadingMembers = true
                defer { isDownloadingMembers = false }
                guard await download(online, to: reason) else { return }
            }
            await waitForScan(rescanQuietly())
            work()
        }
    }

    private func knownOnlineOnlyPaths(in items: [SidebarItem]) -> Set<String> {
        guard !library.onlineOnlyFamilies.isEmpty || !library.onlineOnlyFiles.isEmpty else { return [] }
        var paths = Set<String>()
        for item in items {
            switch item {
            case .folder(let id) where id == WatchedFolder.addedFilesID || data.folders.contains(where: { $0.id == id }):
                paths.formUnion(library.onlineOnlyFiles[id] ?? [])
            case .subfolder(let id, let rel) where data.folders.contains(where: { $0.id == id }):
                paths.formUnion(onlineOnlyFiles(in: DownloadScope(folder: id, relativePath: rel)))
            case .set(let id) where data.sets.contains(where: { $0.id == id }):
                let members = data.members(ofSet: id)
                paths.formUnion(library.onlineOnlyPaths(ofMembers: members.families, styles: members.styles).values.joined())
            case .tag(let name):
                paths.formUnion(library.onlineOnlyPaths(ofMembers: data.families(tagged: name)).values.joined())
            case .set, .folder, .subfolder:
                break
            case .smartSet:
                paths.formUnion(onlineOnlyPathsOfUnlistedFamilies(in: item))
            default:
                paths.formUnion(families(in: item).flatMap { library.onlineOnlyFamilies[$0.id] ?? [] })
                paths.formUnion(onlineOnlyPathsOfUnlistedFamilies(in: item))
            }
        }
        return paths
    }

    private func onlineOnlyPaths(of known: [Family], among unread: [String: [String]], in items: [SidebarItem],
                                 filters: FamilyFilters) -> Set<String> {
        let tests = items.map(filters.filter(for:))
        var paths = Set<String>()
        for family in known where data.lists(family) && tests.contains(where: { $0(family) }) { paths.formUnion(unread[family.id] ?? []) }
        let read = Set(known.map(\.id))
        for (name, files) in unread where !read.contains(name) {
            if let listed = library.family(name) {
                if data.lists(listed), tests.contains(where: { $0(listed) }) { paths.formUnion(files) }
                continue
            }
            let matches = items.contains { item in
                switch item {
                case .foundry(let foundry): data.foundryOverrides[name] == foundry
                case .classification(let classification): data.classificationOverrides[name] == classification
                default: false
                }
            }
            if matches { paths.formUnion(files) }
        }
        return paths
    }

    private func onlineOnlyPathsOfUnlistedFamilies(in item: SidebarItem) -> Set<String> {
        switch item {
        case .all, .inactive:
            let unlisted = library.onlineOnlyFamilies.filter { library.family($0.key) == nil }.values.joined()
            return Set(unlisted).union(library.onlineOnlyFiles.values.joined())
        case .smartSet(let id):
            guard let smartSet = data.smartSets.first(where: { $0.id == id }), !smartSet.rules.isEmpty else { return [] }
            guard library.onlineOnlyFamilies.keys.contains(where: { library.family($0) == nil }) else { return [] }
            let matches = onlineOnlyMatcher(smartSet.rules, all: smartSet.matchAll)
            var paths = Set<String>()
            for (name, files) in library.onlineOnlyFamilies where library.family(name) == nil && matches(name, files) {
                paths.formUnion(files)
            }
            return paths
        default:
            return []
        }
    }

    private func onlineOnlyMatcher(_ rules: [SmartRule], all: Bool) -> (String, [String]) -> Bool {
        let checks = rules.map(onlineOnlyCheck)
        guard !checks.isEmpty else { return { _, _ in true } }
        return all ? { name, files in checks.allSatisfy { $0(name, files) } } : { name, files in checks.contains { $0(name, files) } }
    }

    private func onlineOnlyCheck(_ rule: SmartRule) -> (String, [String]) -> Bool {
        let value = rule.value, lower = value.lowercased(), negate = rule.comparison == .isNot
        let data = data
        switch rule.field {
        case .group:
            return onlineOnlyMatcher(rule.rules, all: rule.matchAll)
        case .name:
            switch rule.comparison {
            case .contains: return { name, _ in lower.isEmpty || name.lowercased().contains(lower) }
            case .doesNotContain: return { name, _ in lower.isEmpty || !name.lowercased().contains(lower) }
            case .beginsWith: return { name, _ in name.lowercased().hasPrefix(lower) }
            default: return { name, _ in name.lowercased() == lower }
            }
        case .tag:
            return { name, _ in (data.familyTags[name]?.contains(value) == true) != negate }
        case .set:
            let members = UUID(uuidString: value).map { data.members(ofSet: $0).families } ?? []
            return { name, _ in members.contains(name) != negate }
        case .folder:
            guard let location = rule.sidebarItem?.location else { return { _, _ in negate } }
            if location.id == WatchedFolder.addedFilesID, location.relativePath == nil {
                let added = Set(data.fontFiles)
                return { _, files in files.contains(where: added.contains) != negate }
            }
            guard let folder = folder(location.id) else { return { _, _ in negate } }
            let prefixes = FolderPath.prefixes(of: folder, relativePath: location.relativePath)
            return { _, files in files.contains { path in prefixes.contains(where: path.hasPrefix) } != negate }
        case .rating:
            let matches = data.ratingMatcher(for: rule)
            return { name, _ in matches(name) }
        case .hasNote:
            return { name, _ in (data.familyNotes[name] != nil) != negate }
        case .note:
            let contains = rule.comparison != .doesNotContain
            return { name, _ in
                guard let note = data.familyNotes[name]?.lowercased() else { return !contains }
                return (lower.isEmpty || note.contains(lower)) == contains
            }
        case .foundry:
            return { name, _ in
                guard let foundry = data.foundryOverrides[name] else { return false }
                return rule.comparison == .contains ? !lower.isEmpty && foundry.lowercased().contains(lower) : (foundry == value) != negate
            }
        case .classification:
            return { name, _ in
                guard let classification = data.classificationOverrides[name] else { return false }
                return (classification == value) != negate
            }
        default:
            return { _, _ in false }
        }
    }

    func deactivateFonts(in items: [SidebarItem]) {
        guard !refusesWhileReading() else { return }
        var seen = Set<FaceID>()
        let faces = items.flatMap { item in
            let own = faces(in: [item], turningOn: false)
            return item.location == nil ? own.withActiveCopies(untilQuit: item == .temporary) : own
        }.filter { seen.insert($0.id).inserted }
        guard !faces.isEmpty else { return showToast(String(localized: "Nothing to deactivate")) }
        deactivate(faces, onlyTheseFiles: true)
    }

    // MARK: Smart sets

    func saveSmartSet(_ smartSet: SmartSet) {
        if let index = data.smartSets.firstIndex(where: { $0.id == smartSet.id }) {
            data.smartSets[index] = smartSet
        } else {
            data.addSmartSet(smartSet)
            selection = .smartSet(smartSet.id)
            if smartSetFromSearch == smartSet.id { clearSearch() }
        }
        smartSetFromSearch = nil
    }

    func deleteSmartSets(_ ids: Set<UUID>) {
        data.deleteSmartSets(ids)
        deselect { if case .smartSet(let id) = $0 { ids.contains(id) } else { false } }
    }

    // MARK: Foundries

    func setFoundry(_ name: String?, for families: [Family]) {
        let value = name?.isEmpty == false ? name : nil
        var data = data
        for family in families {
            data.foundryOverrides[family.id] = value
        }
        self.data = data
    }

    func renameFoundry(_ old: String, to new: String) {
        let trimmed = new.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != old else { return }
        var data = data
        for family in library.families where family.manufacturer.map({ data.foundryRenames[$0] ?? $0 }) == old {
            if let raw = family.manufacturer { data.foundryRenames[raw] = trimmed }
        }
        for (family, foundry) in data.foundryOverrides where foundry == old { data.foundryOverrides[family] = trimmed }
        for set in data.smartSets.indices {
            data.smartSets[set].updateRules { rule in
                if rule.field == .foundry && rule.comparison != .contains && rule.value == old { rule.value = trimmed }
            }
        }
        data.sidebar.rename("foundry.\(old)", to: "foundry.\(trimmed)")
        if !store.isReadOnly { renameSearchPlace(.foundry(old), to: .foundry(trimmed)) }
        self.data = data
        renameSelection(.foundry(old), to: .foundry(trimmed))
    }

    // MARK: Character sets

    func saveCharacterSet(_ set: CustomCharacterSet) {
        if let index = data.customCharacterSets.firstIndex(where: { $0.id == set.id }) {
            data.customCharacterSets[index] = set
        } else {
            data.customCharacterSets.append(set)
            data.sidebar.hidden.remove(SidebarSection.characterSets.key)
        }
    }

    func deleteCharacterSets(_ ids: Set<UUID>) {
        let setIDs = Set(ids.map { "custom.\($0.uuidString)" })
        data.customCharacterSets.removeAll { ids.contains($0.id) }
        let matches = { (rule: SmartRule) in rule.field == .characterSet && setIDs.contains(rule.value) }
        for index in data.smartSets.indices where data.smartSets[index].leafRules.contains(where: matches) {
            data.smartSets[index].removeRules(where: matches)
        }
        for setID in setIDs {
            data.sidebar.forget("charset.\(setID)")
        }
        deselect { if case .characterSet(let id) = $0 { setIDs.contains(id) } else { false } }
    }

    // MARK: Drag and drop

    func takesFamilies(_ item: SidebarItem) -> Bool {
        switch item {
        case .set, .tag, .foundry, .classification: true
        default: false
        }
    }

    func handleDrop(_ drags: [FontDrag], on item: SidebarItem) {
        var seen = Set<String>()
        let families = drags.compactMap { family($0.family) }.filter { seen.insert($0.id).inserted }
        guard !families.isEmpty else { return }
        switch item {
        case .set(let id):
            var whole: [Family] = [], inWhole = Set<String>()
            for drag in drags {
                guard let family = family(drag.family) else { continue }
                if let style = drag.style, let face = family.faces.first(where: { $0.face.postScriptName == style }) {
                    setMembership(true, for: face, of: family, in: id)
                } else if inWhole.insert(family.id).inserted {
                    whole.append(family)
                }
            }
            if !whole.isEmpty { setMembership(true, for: whole, in: id) }
        case .tag(let name): setTag(name, true, for: families)
        case .foundry(let name): setFoundry(name, for: families)
        case .classification(let name): setClassification(name, for: families)
        default: break
        }
    }

    // MARK: Sidebar

    var sections: [SidebarSection] {
        data.sidebar.ordered(SidebarSection.allCases, in: "sections", key: \.key)
    }

    var libraryRows: [SidebarRow] {
        let rows = [
            SidebarRow(key: "library.all", title: String(localized: "All Fonts"), icon: "books.vertical", item: .all),
            SidebarRow(key: "library.active", title: String(localized: "Active"), icon: "checkmark.seal", item: .active),
            SidebarRow(key: "library.inactive", title: String(localized: "Inactive"), icon: "xmark.seal", item: .inactive),
            library.hasFacesOnUntilQuit || selectedItems.contains(.temporary) || !temporaryLists.earlier.isEmpty
                ? SidebarRow(key: "library.temporary", title: String(localized: "Temporary"), icon: "clock", item: .temporary) : nil,
            SidebarRow(key: "library.recent", title: String(localized: "Recents"), icon: "tray.and.arrow.down", item: .recent),
            data.showSystemFonts ? SidebarRow(key: "library.system", title: String(localized: "System Fonts"), icon: "apple.logo", item: .system) : nil,
            SidebarRow(key: "library.problems", title: String(localized: "Conflicts"), icon: "exclamationmark.triangle", item: .problems),
        ].compactMap { $0 }
        return data.sidebar.ordered(rows, in: "library", key: \.key)
    }

    func rows(for section: SidebarSection) -> [SidebarRow] {
        switch section {
        case .folders: return locationRows(expandedOnly: true)
        case .sets: return folderRows(expandedOnly: true)
        case .characterSets: return unorderedRows(for: section)
        default: return data.sidebar.ordered(unorderedRows(for: section), in: section.rawValue, key: \.key)
        }
    }

    func allRows(for section: SidebarSection) -> [SidebarRow] {
        switch section {
        case .folders: return locationRows(expandedOnly: false)
        case .sets: return folderRows(expandedOnly: false)
        default: return rows(for: section)
        }
    }

    var topLevelLocations: [WatchedFolder] {
        var folders = data.folders
        if ownFoldersWithFonts.contains(WatchedFolder.adobeAppsID) {
            folders.append(WatchedFolder(id: WatchedFolder.adobeAppsID, path: "", appName: "Adobe"))
        }
        if ownFoldersWithFonts.contains(WatchedFolder.adobeFontsID) {
            folders.append(WatchedFolder(id: WatchedFolder.adobeFontsID, path: ""))
        }
        if ownFoldersWithFonts.contains(WatchedFolder.addedFilesID) {
            folders.append(WatchedFolder(id: WatchedFolder.addedFilesID, path: ""))
        }
        return folders
    }

    var topLevelLocationRows: [SidebarRow] {
        let rows = topLevelLocations.map { folder -> SidebarRow in
            let icon = folder.id == WatchedFolder.addedFilesID ? "doc"
                : shownLibrary.unavailableFolders[folder.id] != nil || silentLocations[folder.id] != nil ? "questionmark.folder" : folder.apps.isEmpty ? "folder" : "app.badge.checkmark"
            let hasChildren = data.showsSubfolders(for: folder) && shownLibrary.unavailableFolders[folder.id] == nil && shownLibrary.hasSubfolders(in: folder)
            return SidebarRow(
                key: "folder.\(folder.id)", title: data.named(folder).localizedDisplayName, icon: icon, item: .folder(folder.id),
                depth: 0, hasChildren: hasChildren, isExpanded: hasChildren && isLocationExpanded(folder.id), canMove: true
            )
        }
        return data.sidebar.ordered(rows, in: SidebarSection.folders.rawValue, key: \.key)
    }

    private func locationRows(expandedOnly: Bool) -> [SidebarRow] {
        #if CICERO_MEASURE
        let measuring = Measurements.begin("sidebar.locationRows")
        defer { measuring.end(detail: expandedOnly ? "expanded" : "all") }
        #endif
        var result: [SidebarRow] = []
        for row in topLevelLocationRows {
            result.append(row)
            guard case .folder(let id) = row.item, row.hasChildren, !expandedOnly || row.isExpanded,
                  let tree = shownLibrary.folderTree(for: id) else { continue }
            func appendSubfolders(_ paths: [String], depth: Int, parentKey: String) {
                for rel in paths {
                    guard let node = tree.nodes[rel] else { continue }
                    let key = "folder.\(id)/\(rel)"
                    let hasChildren = !node.children.isEmpty && depth < UserData.folderLevels - 1
                    let expanded = hasChildren && isSubfolderExpanded(id, rel)
                    result.append(SidebarRow(
                        key: key, title: node.name, icon: "folder", item: .subfolder(id, rel),
                        depth: depth, hasChildren: hasChildren, isExpanded: expanded, canMove: false, parentKey: parentKey
                    ))
                    if hasChildren && (!expandedOnly || expanded) {
                        appendSubfolders(node.children, depth: depth + 1, parentKey: key)
                    }
                }
            }
            appendSubfolders(tree.rootChildren, depth: 1, parentKey: row.key)
        }
        return result
    }

    private func folderRows(expandedOnly: Bool) -> [SidebarRow] {
        var result: [SidebarRow] = []
        let setsByParent = Dictionary(grouping: data.sets, by: \.parentID)
        let smartByParent = Dictionary(grouping: data.smartSets, by: \.parentID)
        func appendChildren(of parentID: UUID?, depth: Int) {
            let parentKey = parentID.map { "set.\($0)" }
            let listKey = parentID.map { "sets.\($0)" } ?? SidebarSection.sets.rawValue
            let directSets = (setsByParent[parentID] ?? []).map { set -> SidebarRow in
                let hasChildren = !(setsByParent[set.id]?.isEmpty ?? true) || !(smartByParent[set.id]?.isEmpty ?? true)
                return SidebarRow(
                    key: "set.\(set.id)", title: set.name, icon: set.apps.isEmpty ? "folder" : "app.badge.checkmark", item: .set(set.id),
                    depth: depth, hasChildren: hasChildren, isExpanded: hasChildren && isSetExpanded(set.id), canMove: true, parentKey: parentKey
                )
            }
            let directSmart = (smartByParent[parentID] ?? []).map { smart in
                SidebarRow(
                    key: "smartset.\(smart.id)", title: smart.name, icon: "gearshape", item: .smartSet(smart.id),
                    depth: depth, hasChildren: false, isExpanded: false, canMove: true, parentKey: parentKey
                )
            }
            let ordered = data.sidebar.ordered(directSets + directSmart, in: listKey, key: \.key)
            for row in ordered {
                result.append(row)
                if case .set(let id) = row.item, row.hasChildren, !expandedOnly || row.isExpanded {
                    appendChildren(of: id, depth: depth + 1)
                }
            }
        }
        appendChildren(of: nil, depth: 0)
        return result
    }

    func orderedSetRows(parentID: UUID?) -> [(set: FontSet, hasChildren: Bool)] {
        let byParent = Dictionary(grouping: data.sets, by: \.parentID)
        let listKey = parentID.map { "sets.\($0)" } ?? SidebarSection.sets.rawValue
        let sets = data.sidebar.ordered(byParent[parentID] ?? [], in: listKey) { "set.\($0.id)" }
        return sets.map { ($0, byParent[$0.id] != nil) }
    }

    func isLocationExpanded(_ id: UUID) -> Bool { data.sidebar.expanded.contains("folder.\(id)") }

    func setLocationExpanded(_ id: UUID, _ expanded: Bool) {
        if expanded { data.sidebar.expanded.insert("folder.\(id)") } else { data.sidebar.expanded.remove("folder.\(id)") }
    }

    func isSubfolderExpanded(_ id: UUID, _ rel: String) -> Bool { data.sidebar.expanded.contains("folder.\(id)/\(rel)") }

    func setSubfolderExpanded(_ id: UUID, _ rel: String, _ expanded: Bool) {
        let key = "folder.\(id)/\(rel)"
        if expanded { data.sidebar.expanded.insert(key) } else { data.sidebar.expanded.remove(key) }
    }

    func expandAncestors(of id: UUID, relativePath: String) {
        data.sidebar.expanded.insert("folder.\(id)")
        for ancestor in FolderTree.ancestors(of: relativePath) {
            data.sidebar.expanded.insert("folder.\(id)/\(ancestor)")
        }
    }

    func isSetExpanded(_ id: UUID) -> Bool { !data.sidebar.collapsed.contains("set.\(id)") }

    func setSetExpanded(_ id: UUID, _ expanded: Bool) {
        if expanded { data.sidebar.collapsed.remove("set.\(id)") } else { data.sidebar.collapsed.insert("set.\(id)") }
    }

    func toggleExpanded(for row: SidebarRow) {
        guard row.hasChildren else { return }
        switch row.item {
        case .folder(let id): setLocationExpanded(id, !row.isExpanded)
        case .subfolder(let id, let rel): setSubfolderExpanded(id, rel, !row.isExpanded)
        case .set(let id): setSetExpanded(id, !row.isExpanded)
        default: break
        }
    }

    private func unorderedRows(for section: SidebarSection) -> [SidebarRow] {
        switch section {
        case .folders, .sets:
            return []
        case .tags:
            return data.tags.map { SidebarRow(key: "tag.\($0)", title: $0, icon: SidebarSection.tags.icon, item: .tag($0), color: data.tagColors[$0]) }
        case .foundries:
            return foundryNames.map { SidebarRow(key: "foundry.\($0)", title: $0, icon: "building.2", item: .foundry($0)) }
        case .classifications:
            return presentClassifications.map {
                SidebarRow(key: "classification.\($0)", title: Classification.localizedName($0), icon: classificationIcon($0), item: .classification($0))
            }
        case .characterSets:
            return characterSets.map(characterSetRow)
        }
    }

    var selectionTitle: String {
        if let name = similarName { return String(localized: "Similar to \(name)") }
        if let list = externalSimilar { return String(localized: "Similar to \(list.name)") }
        if let list = documentList { return String(localized: "Fonts in “\(list.name)”") }
        let item = selection ?? .all
        if selectedItems.count > 1 {
            return orderedSelectionRows.map(\.title).listed(String(localized: "and"))
        }
        if case .subfolder(_, let rel) = item { return (rel as NSString).lastPathComponent }
        let rows = if case .folder = item { topLevelLocationRows } else { rows(inList: sidebarList(of: item)) }
        return rows.first { $0.item == item }?.title ?? String(localized: "Fonts")
    }

    func isVisible(_ key: String) -> Bool { SidebarRow.alwaysShown.contains(key) || !data.sidebar.hidden.contains(key) }

    func setParents() -> [UUID: UUID?] {
        Dictionary(data.sets.map { ($0.id, $0.parentID) }, uniquingKeysWith: { first, _ in first })
    }

    func hasVisibleAncestors(_ row: SidebarRow, parents: [UUID: UUID?]) -> Bool {
        func chainVisible(from id: UUID?) -> Bool {
            var seen = Set<UUID>()
            var current = id
            while let set = current, seen.insert(set).inserted {
                guard isVisible("set.\(set)") else { return false }
                current = parents[set] ?? nil
            }
            return true
        }
        switch row.item {
        case .subfolder(let id, _):
            return isVisible("folder.\(id)")
        case .set(let id):
            return chainVisible(from: parents[id] ?? nil)
        case .smartSet:
            return chainVisible(from: row.parentKey.flatMap { $0.hasPrefix("set.") ? UUID(uuidString: String($0.dropFirst(4))) : nil })
        default:
            return true
        }
    }

    func setVisible(_ key: String, _ visible: Bool) {
        if visible { data.sidebar.hidden.remove(key) } else { hide([key]) }
    }

    func hide(_ keys: [String]) {
        data.sidebar.hidden.formUnion(keys.filter { !SidebarRow.alwaysShown.contains($0) })
        deselect(where: { !isShown($0) }, keepingSearch: true)
    }

    func menuTargets(of row: SidebarRow, selected: Set<SidebarItem>) -> [SidebarRow] {
        guard selected.count > 1, selected.contains(row.item) else { return [row] }
        let rows = rows(inList: sidebarList(of: row.item)).filter { selected.contains($0.item) }
        return rows.isEmpty ? [row] : rows
    }

    func dragOutOfSidebar(_ rows: [SidebarRow]) {
        let rows = rows.filter { row in row.folderID.map(foldersLeaving.contains) != true }
        let ids = Set(rows.compactMap(\.folderID)).filter(isRemovableFolder)
        guard !refusesRemoval(of: ids) else { return }
        enqueueRemoval(of: ids) { await $0.removeSidebarRows(rows) }
    }

    private func removeSidebarRows(_ rows: [SidebarRow]) async {
        let rows = rows.filter { $0.canHide && isVisible($0.key) }
        guard !rows.isEmpty else { return }
        guard !store.isReadOnly else { return showToast(store.readOnlyMessage) }
        var before = data
        var locations: [SidebarRow] = [], deleted: [SidebarRow] = [], hidden: [SidebarRow] = []
        for row in rows {
            switch row.item {
            case .folder(let id) where isRemovableFolder(id): locations.append(row)
            case .set, .smartSet, .tag: deleted.append(row)
            default: hidden.append(row)
            }
        }
        let ids = Set(locations.compactMap(\.folderID))
        var bringBack: (() -> Void)?
        if !ids.isEmpty {
            guard let removal = await removingFolders(ids) else { return }
            (before, bringBack) = removal
        }
        let sets = Set(deleted.compactMap(\.setID))
        if !sets.isEmpty { deleteSets(sets, undoable: false) }
        let smartSets = Set(deleted.compactMap(\.smartSetID))
        if !smartSets.isEmpty { deleteSmartSets(smartSets) }
        let tags = Set(deleted.compactMap(\.tagName))
        if !tags.isEmpty { deleteTags(tags) }
        if !hidden.isEmpty { hide(hidden.map(\.key)) }

        func names(_ rows: [SidebarRow], _ many: (String) -> String) -> String {
            rows.count > 3 ? many(rows.count.plain) : rows.map(\.title).listed()
        }
        let onlyTags = deleted.allSatisfy { if case .tag = $0.item { true } else { false } }
        let removedNames = names(locations) { String(localized: "\($0) locations") }
        let deletedNames = names(deleted) { onlyTags ? String(localized: "\($0) tags") : String(localized: "\($0) folders") }
        let hiddenNames = names(hidden) { String(localized: "\($0) items") }
        let message = switch (!locations.isEmpty, !deleted.isEmpty, !hidden.isEmpty) {
        case (true, false, false): String(localized: "\(removedNames) removed from the library")
        case (false, true, false): String(localized: "\(deletedNames) deleted")
        case (false, false, true): String(localized: "\(hiddenNames) hidden from the sidebar")
        case (true, true, false): String(localized: "\(removedNames) removed from the library and \(deletedNames) deleted")
        case (true, false, true): String(localized: "\(removedNames) removed from the library and \(hiddenNames) hidden from the sidebar")
        case (false, true, true): String(localized: "\(deletedNames) deleted and \(hiddenNames) hidden from the sidebar")
        case (true, true, true): String(localized: "\(removedNames) removed from the library and \(deletedNames) deleted and \(hiddenNames) hidden from the sidebar")
        case (false, false, false): ""
        }
        let after = data
        showToast(message) { [weak self, before] in
            guard let self else { return }
            self.data.undoChange(from: before, to: after)
            bringBack?()
        }
    }

    func renameSelection(_ old: SidebarItem, to new: SidebarItem) {
        if selectedItems.contains(old) {
            selectSidebarItems(Set(selectedItems.map { $0 == old ? new : $0 }))
        }
    }

    func selectSidebarItems(_ items: Set<SidebarItem>) {
        let items = sidebarSelection(items, from: selectedItems)
        guard let any = items.first else { selection = nil; return }
        let rows = sidebarList(of: any) == "library" ? libraryRows : SidebarSection.allCases.flatMap(allRows(for:))
        let primary = selection.flatMap { items.contains($0) ? $0 : nil }
            ?? rows.first { items.contains($0.item) }?.item ?? items.first
        if selection != primary { selection = primary }
        if selectedItems != items {
            releaseFocus?(true)
            selectedItems = items
            selectedIDs = []
            openFamilyID = nil
        }
    }

    func sidebarSelection(_ items: Set<SidebarItem>, from current: Set<SidebarItem>) -> Set<SidebarItem> {
        guard !items.isEmpty else { return [] }
        let added = items.subtracting(current)
        let anchor = added.count == 1 ? added.first! : selection.flatMap { items.contains($0) ? $0 : nil } ?? items.first!
        guard sidebarList(of: anchor) != "library" else { return [anchor] }
        return items.filter { sidebarList(of: $0) != "library" }
    }

    func deselect(where remove: (SidebarItem) -> Bool, keepingSearch: Bool = false) {
        if !keepingSearch { removeSearchPlaces(where: remove) }
        let kept = selectedItems.filter { !remove($0) }
        guard kept != selectedItems else { return }
        if kept.isEmpty { selection = .all } else { selectSidebarItems(kept) }
    }

    func sidebarList(of item: SidebarItem) -> String {
        switch item {
        case .all, .active, .inactive, .temporary, .system, .recent, .problems: "library"
        case .folder, .subfolder: SidebarSection.folders.rawValue
        case .set, .smartSet: SidebarSection.sets.rawValue
        case .tag: SidebarSection.tags.rawValue
        case .foundry: SidebarSection.foundries.rawValue
        case .classification: SidebarSection.classifications.rawValue
        case .characterSet: SidebarSection.characterSets.rawValue
        }
    }

    func rows(inList list: String) -> [SidebarRow] {
        if list == "library" { return libraryRows }
        return SidebarSection(rawValue: list).map(allRows(for:)) ?? []
    }

    private func characterSetRow(_ set: CharacterSetDefinition) -> SidebarRow {
        SidebarRow(key: "charset.\(set.id)", title: set.name, icon: set.isCustom ? "character.cursor.ibeam" : "textformat.abc", item: .characterSet(set.id))
    }

    var characterSetGroups: [(id: String, title: String, rows: [SidebarRow])] {
        var groups = characterSetCatalog.groups.map { (id: $0.id, title: $0.name, rows: $0.sets.map(characterSetRow)) }
        if !data.customCharacterSets.isEmpty {
            groups.append((id: CharacterSetDefinition.customGroupID, title: String(localized: "Your Coverage Sets"), rows: customCharacterSets.map(characterSetRow)))
        }
        let ordered = groups.map { (id: $0.id, title: $0.title, rows: data.sidebar.ordered($0.rows, in: "charsetgroup.\($0.id)", key: \.key)) }
        return data.sidebar.ordered(ordered, in: SidebarSection.characterSets.rawValue) { "charsetgroup.\($0.id)" }
    }

    func hideGroup(_ id: String) {
        guard let group = characterSetGroups.first(where: { $0.id == id }) else { return }
        hide(group.rows.map(\.key))
    }

    func isGroupExpanded(_ id: String) -> Bool { !data.sidebar.collapsed.contains("charsetgroup.\(id)") }

    func setGroupExpanded(_ id: String, _ expanded: Bool) {
        if expanded { data.sidebar.collapsed.remove("charsetgroup.\(id)") } else { data.sidebar.collapsed.insert("charsetgroup.\(id)") }
    }

    func showAllSidebarItems() {
        data.sidebar.hidden.removeAll()
    }

    var hasSidebarOrder: Bool { !data.sidebar.order.isEmpty }

    func resetSidebarOrder() {
        data.sidebar.order = [:]
    }

    private func isShown(_ item: SidebarItem) -> Bool {
        if let row = libraryRows.first(where: { $0.item == item }) { return isVisible(row.key) }
        if case .subfolder(let id, _) = item {
            return isVisible(SidebarSection.folders.key) && isVisible("folder.\(id)")
        }
        for section in SidebarSection.allCases {
            if let row = allRows(for: section).first(where: { $0.item == item }) {
                return isVisible(section.key) && isVisible(row.key) && hasVisibleAncestors(row, parents: section == .sets ? setParents() : [:])
            }
        }
        return true
    }

    func isExpanded(_ section: SidebarSection) -> Bool { !data.sidebar.collapsed.contains(section.rawValue) }

    func setExpanded(_ section: SidebarSection, _ expanded: Bool) {
        if expanded { data.sidebar.collapsed.remove(section.rawValue) } else { data.sidebar.collapsed.insert(section.rawValue) }
    }

    // MARK: Prompts

    func prompt(_ title: String, text: String = "", confirm: String, action: @escaping (String) -> Void) {
        ask { $0.textPrompt = TextPrompt(title: title, initialText: text, confirmTitle: confirm, action: action) }
    }

    // MARK: Compare

    static let compareLimit = 12

    var isCompareFull: Bool { compareEntries.count >= Self.compareLimit }

    func compare(_ families: [Family]) {
        compareEntries = []
        addToCompare(families.map(\.id))
    }

    func addToCompare(_ names: [String]) {
        addToCompare(names.map { (family: $0, style: nil) })
    }

    func addToCompare(_ drags: [FontDrag]) {
        addToCompare(drags.map { drag in
            (family: drag.family, style: family(drag.family)?.faces.first(where: drag.isStyle)?.id)
        })
    }

    private func addToCompare(_ wanted: [(family: String, style: FaceID?)]) {
        for (name, style) in wanted {
            guard let family = shownLibrary.family(name) else { continue }
            let shown = { (style: FaceID?) in (style.flatMap(family.face(matching:)) ?? family.regular).id }
            guard !compareEntries.contains(where: { $0.familyID == name && (style == nil || shown($0.style) == shown(style)) }) else { continue }
            guard !isCompareFull else {
                showToast(String(localized: "Compare holds up to \(Self.compareLimit.plain) styles"))
                break
            }
            compareEntries.append(CompareEntry(familyID: name, style: style, tint: nextCompareTint))
        }
    }

    func compare(styles: [(family: Family, face: LibraryFace)]) {
        compareEntries = []
        for style in styles.prefix(Self.compareLimit) {
            compareEntries.append(CompareEntry(familyID: style.family.id, style: style.face.id, tint: nextCompareTint))
        }
        if styles.count > Self.compareLimit {
            showToast(String(localized: "Compare holds up to \(Self.compareLimit.plain) styles"))
        }
    }

    func addStyleToCompare(_ family: Family, style: FaceID) {
        addToCompare([(family: family.id, style: style)])
    }

    func compareAnotherStyle(of id: UUID, besides shown: Set<FaceID>) {
        guard !isCompareFull, let index = compareEntries.firstIndex(where: { $0.id == id }),
              let family = shownLibrary.family(compareEntries[index].familyID) else { return }
        let style = family.faces.first { !shown.contains($0.id) }?.id
        compareEntries.insert(CompareEntry(familyID: family.id, style: style, tint: nextCompareTint), at: index + 1)
    }

    func setCompareStyle(_ style: FaceID?, of id: UUID) {
        guard let index = compareEntries.firstIndex(where: { $0.id == id }) else { return }
        compareEntries[index].style = style
    }

    func setCompareTint(_ tint: Int, of id: UUID) {
        guard let index = compareEntries.firstIndex(where: { $0.id == id }) else { return }
        compareEntries[index].tint = tint
    }

    func removeFromCompare(_ id: UUID) {
        compareEntries.removeAll { $0.id == id }
    }

    func toggleInCompare(_ familyID: String) {
        if compareEntries.contains(where: { $0.familyID == familyID }) {
            compareEntries.removeAll { $0.familyID == familyID }
        } else {
            addToCompare([familyID])
        }
    }

    func moveInCompare(_ id: UUID, to target: UUID) {
        guard let from = compareEntries.firstIndex(where: { $0.id == id }), let to = compareEntries.firstIndex(where: { $0.id == target }),
              from != to else { return }
        compareEntries.insert(compareEntries.remove(at: from), at: to)
    }

    private var nextCompareTint: Int {
        (0...).first { tint in !compareEntries.contains { $0.tint == tint } }!
    }

    // MARK: Font caches

    struct ClearedCaches {
        var system = false
        var any = false
        var leftSome = false
        var message: String?
    }

    func clearCaches(scopes: [SystemFontCaches.Scope], apps: [AppFontCaches.App]) async -> ClearedCaches {
        if let blocked = store.isReadOnly ? store.readOnlyMessage : job?.waitMessage { return ClearedCaches(leftSome: true, message: blocked.withFullStop) }
        guard startJob(.clearingCaches) else { return ClearedCaches(leftSome: true) }
        defer { endJob(.clearingCaches) }
        var trashed: [String] = []
        var movedSome = false
        var leftSome = false
        var failures = 0
        var messages: [String] = []
        for app in apps {
            let cleared = await Task.detached(priority: .userInitiated) { AppFontCaches.clear(app) }.value
            failures += cleared.failed
            if cleared.failed + cleared.refused > 0 { leftSome = true }
            if cleared.moved > 0 {
                movedSome = true
                if cleared.failed + cleared.refused == 0 {
                    trashed.append(app.title)
                } else {
                    messages.append(String(localized: "Moved only some of the \(app.title) font caches to the Trash"))
                }
            } else if cleared.failed + cleared.refused == 0 {
                messages.append(String(localized: "No \(app.title) font caches found"))
            }
            if cleared.refused > 0 {
                messages.append(String(localized: "macOS didn’t let Cicero clear Office’s caches. You can manage access in System Settings → Privacy & Security"))
            }
        }
        var clearedSystem = false, cancelled = false
        for scope in scopes {
            do {
                try await SystemFontCaches.clear(scope)
                clearedSystem = true
            } catch SystemFontCaches.Failure.cancelled {
                cancelled = true
            } catch {
                leftSome = true
                let message = String(localized: "Couldn’t clear the macOS font caches")
                if !messages.contains(message) { messages.append(message) }
            }
        }
        // Clearing them makes macOS forget the fonts Cicero uses where they are, for good or for a while: on again.
        if clearedSystem {
            await enqueued { model in
                let prior = model.data.records
                let result = await model.engine.registerAgain(prior)
                if result.records.temporary != prior.temporary {
                    var records = model.data.records
                    for (path, entry) in result.records.temporary where records.temporary[path] == prior.temporary[path] {
                        records.temporary[path] = entry
                    }
                    model.data.records = records
                }
                if !result.failed.isEmpty {
                    messages.append(result.failed.count == 1 ? String(localized: "Couldn’t reactivate 1 font") : String(localized: "Couldn’t reactivate \(result.failed.count.plain) fonts"))
                }
            }
        }
        if failures > 0 {
            messages.append(failures == 1 ? String(localized: "Couldn’t move 1 cache item to the Trash") : String(localized: "Couldn’t move \(failures.plain) cache items to the Trash"))
        }
        if cancelled, clearedSystem || movedSome || !messages.isEmpty {
            leftSome = true
            messages.append(String(localized: "The macOS font caches for all users weren’t cleared"))
        }
        if !trashed.isEmpty, !clearedSystem || !messages.isEmpty {
            messages.insert(String(localized: "Moved the \(trashed.listed()) font caches to the Trash"), at: 0)
        }
        if clearedSystem || movedSome { rebuildFontList() }
        return ClearedCaches(system: clearedSystem, any: clearedSystem || movedSome, leftSome: leftSome,
                             message: messages.isEmpty ? nil : messages.joined(separator: ". ").withFullStop)
    }

    // MARK: Problems

    func apply(_ fix: ProblemFix) {
        switch fix {
        case .reveal(let paths):
            reveal(paths: paths)
        case .deactivate(let ids):
            let ids = Set(ids)
            let faces = library.families.flatMap(\.faces).flatMap(\.everyCopy).filter { ids.contains($0.id) }
            if !faces.isEmpty { deactivate(faces, onlyTheseFiles: true) }
        case .forgetInPlace(let path):
            enqueue { model in
                model.data.records = await model.engine.forgetInPlace([path], records: model.data.records)
                model.updateProblems()
                model.rescan()
            }
        case .forgetInstalledCopy(let path):
            // Queued, so an operation already running can't write its older records back over it.
            enqueue { model in
                model.data.records.installedCopies[path] = nil
                model.updateProblems()
            }
        case .removeFromSet(let id, let family):
            guard !syncOn else { return }
            if let index = data.sets.firstIndex(where: { $0.id == id }) { data.sets[index].remove(families: [family]) }
            updateProblems()
        case .removeFromAdobeFonts(let paths):
            CreativeCloud.open(paths)
        }
    }

    func forgetAll(of problems: [Problem]) {
        var inPlace: [String] = [], copies: [String] = [], members: [(set: UUID, family: String)] = []
        for fix in problems.flatMap(\.fixes) {
            switch fix {
            case .forgetInPlace(let path): inPlace.append(path)
            case .forgetInstalledCopy(let path): copies.append(path)
            case .removeFromSet(let id, let family): if !syncOn { members.append((id, family)) }
            default: break
            }
        }
        for (id, members) in Dictionary(grouping: members, by: \.set) {
            if let index = data.sets.firstIndex(where: { $0.id == id }) { data.sets[index].remove(families: Set(members.map(\.family))) }
        }
        enqueue { model in
            if !copies.isEmpty {
                var data = model.data
                for path in copies { data.records.installedCopies[path] = nil }
                model.data = data
            }
            if !inPlace.isEmpty {
                model.data.records = await model.engine.forgetInPlace(inPlace, records: model.data.records)
                model.rescan()
            }
            model.updateProblems()
        }
    }

    func trashExtraCopies(of problems: [Problem], paths chosen: [String]) {
        guard !refusesWhileReading() else { return }
        var seen = Set<String>()
        let paths = chosen.filter { seen.insert($0).inserted }
        guard var plan = engine.spareCopiesTrashPlan(paths, families: Set(problems.compactMap(\.family)), in: library, office: data.records.office) else { return }
        plan.leavesOnlyAdobeFonts = problems.contains { !$0.leavesAdobeFonts.isDisjoint(with: plan.paths) }
        if !problems.contains(where: { [.unreadable, .withoutName].contains($0.kind) }) {
            plan.title = plan.paths.count == 1 ? String(localized: "1 Extra Copy") : String(localized: "\(plan.paths.count.plain) Extra Copies")
        }
        ask(about: plan)
    }
}

private final class FontLibraryFolderCheck: NSObject, NSOpenSavePanelDelegate {
    let refusal: (URL) -> String?

    init(refusal: @escaping (URL) -> String?) { self.refusal = refusal }

    func panel(_ sender: Any, validate url: URL) throws {
        if let reason = refusal(url.standardizedFileURL) {
            throw NSError(domain: "Cicero", code: 1, userInfo: [NSLocalizedDescriptionKey: reason])
        }
        guard let service = ActivationEngine.cloudService(syncing: url) else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        switch service {
        case .iCloudDrive:
            alert.messageText = String(localized: "“\(url.lastPathComponent)” Syncs With iCloud Drive")
            alert.informativeText = String(localized: "iCloud Drive can remove fonts from this Mac to save space, which can stop them from working in your apps. To keep them on this Mac, right-click Cicero’s Library in the Finder and choose Keep Downloaded.")
        case .dropbox, .googleDrive, .other:
            alert.messageText = String(localized: "“\(url.lastPathComponent)” Syncs With a Cloud Service")
            alert.informativeText = String(localized: "The service can remove fonts from this Mac to save space, which can stop them from working in your apps. To keep them on this Mac, right-click Cicero’s Library in the Finder and make it available offline.")
        }
        alert.addButton(withTitle: String(localized: "Choose Another Folder"))
        alert.addButton(withTitle: String(localized: "Use Anyway"))
        let response: NSApplication.ModalResponse
        if let panel = sender as? NSWindow {
            // A sheet on the panel, waited for here: the panel needs the answer before Choose goes on.
            alert.beginSheetModal(for: panel) { NSApp.stopModal(withCode: $0) }
            response = NSApp.runModal(for: alert.window)
        } else {
            response = alert.runModal()
        }
        guard response == .alertSecondButtonReturn else { throw CocoaError(.userCancelled) }
    }
}

private enum TrashSound {
    private static let sound: SystemSoundID? = {
        let url = URL(fileURLWithPath: "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/finder/move to trash.aif")
        var id: SystemSoundID = 0
        return AudioServicesCreateSystemSoundID(url as CFURL, &id) == noErr ? id : nil
    }()

    static func play() {
        guard UserDefaults.standard.object(forKey: "com.apple.sound.uiaudio.enabled") as? Bool ?? true, let sound else { return }
        AudioServicesPlaySystemSound(sound)
    }
}
