import AppKit
import CiceroCore
import UniformTypeIdentifiers

struct OpenedFiles {
    var scan: Int
    var paths: Set<String>
    var target: SidebarItem?
    var note: AddNote
    var folderAssignments: [(parentID: UUID, rootName: String?, groups: [(relativePath: String, paths: Set<String>, names: Set<String>)])] = []
}

struct AddedLocations {
    let scan: Int
    let folders: [WatchedFolder]
    let message: String
    let undo: () -> Void
}

struct AddNote {
    var message = ""
    var installedAll = false
}

extension AppModel {
    static let fontTypes: [UTType] = FontFormat.fileExtensions.sorted().compactMap { UTType(filenameExtension: $0) }

    // MARK: Adding

    func presentAddFontsPanel(intoSelection: Bool) {
        let target = intoSelection ? targetForAddedFiles : nil
        if let target, addPanelWait?.target == target { return }
        addPanelWait?.task.cancel()
        addPanelWait = nil
        guard let target, let name = placeName(of: target), data.installMethod != .inPlace else { return chooseFonts(into: target) }
        addPanelWait = (target, Task {
            let (location, isReadOnly) = await dropLocation(for: target)
            guard !Task.isCancelled else { return }
            guard let location else {
                addPanelWait = nil
                return showToast(refusal(of: name, isReadOnly: isReadOnly))
            }
            await Self.outsideTasks {
                guard self.addPanelWait?.target == target else { return }
                self.addPanelWait = nil
                if NSApp.modalWindow == nil { self.chooseFonts(into: target, at: location) }
            }
        })
    }

    private func chooseFonts(into target: SidebarItem?, at location: DropLocation? = nil) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = Self.fontTypes
        (panel.prompt, panel.message) = addPanelText(for: target, at: location)
        guard panel.runModal() == .OK else { return }
        open(panel.urls, into: target)
    }

    private static func copyPanelText(into location: DropLocation) -> String {
        let name = location.name
        if location.isActive { return String(localized: "Choose font files. Cicero copies them into “\(name)” and activates them. Originals stay where they are.") }
        guard let app = location.app else { return String(localized: "Choose font files. Cicero copies them into “\(name)” without activating them. Originals stay where they are.") }
        if app == "Adobe" { return String(localized: "Choose font files. Cicero copies them into “\(name)”, where Adobe apps use them. Originals stay where they are.") }
        return String(localized: "Choose font files. Cicero copies them into “\(name)”, where \(app) uses them. Originals stay where they are.")
    }

    private static func movePanelText(into location: DropLocation) -> String {
        let name = location.name
        if location.isActive { return String(localized: "Choose font files. Cicero moves them into “\(name)” and activates them. The folders they were in stay.") }
        guard let app = location.app else { return String(localized: "Choose font files. Cicero moves them into “\(name)” without activating them. The folders they were in stay.") }
        if app == "Adobe" { return String(localized: "Choose font files. Cicero moves them into “\(name)”, where Adobe apps use them. The folders they were in stay.") }
        return String(localized: "Choose font files. Cicero moves them into “\(name)”, where \(app) uses them. The folders they were in stay.")
    }

    private func addPanelText(for target: SidebarItem?, at location: DropLocation?) -> (prompt: String, message: String) {
        let installs = installsAddedFiles ? String(localized: "Install") : String(localized: "Add")
        let byMethod = switch data.installMethod {
        case .copy: importsIntoLibrary ? String(localized: "They’re copied into Cicero’s Library and activated. Originals stay where they are.")
            : String(localized: "They’re copied into ~/Library/Fonts and activated. Originals stay where they are.")
        case .move: importsIntoLibrary ? String(localized: "They’re moved into Cicero’s Library and activated.")
            : String(localized: "They’re moved into ~/Library/Fonts and activated.")
        case .inPlace: String(localized: "They’re listed in your library where they are, without being activated.")
        case .ask: importsIntoLibrary ? String(localized: "Cicero asks whether to copy them into Cicero’s Library, move them there or leave them where they are.")
            : String(localized: "Cicero asks whether to copy them into ~/Library/Fonts, move them there or leave them where they are.")
        }
        switch target {
        case .set(let id):
            guard let name = data.sets.first(where: { $0.id == id })?.name else { break }
            return (installs, String(localized: "Choose font files to add to “\(name)”. \(byMethod)"))
        case .tag(let name):
            return (installs, String(localized: "Choose font files to add to “\(name)”. \(byMethod)"))
        case .folder(WatchedFolder.addedFilesID):
            return (String(localized: "Add"), String(localized: "Choose font files. They’re listed under \(folderName(WatchedFolder.addedFilesID)), where they are, without being activated."))
        default:
            guard let location else { break }
            let message = switch data.installMethod {
            case .copy: Self.copyPanelText(into: location)
            case .move: Self.movePanelText(into: location)
            case .inPlace: String(localized: "Choose font files. \(byMethod)")
            case .ask: String(localized: "Choose font files. Cicero asks whether to copy them into “\(location.name)”, move them there or leave them where they are.")
            }
            return (String(localized: "Add"), message)
        }
        return (installs, String(localized: "Choose font files. \(byMethod)"))
    }

    func open(_ urls: [URL], into target: SidebarItem? = nil) {
        if let last = openQueue.batches.indices.last, openQueue.batches[last].target == target {
            openQueue.batches[last].urls += urls
        } else {
            openQueue.batches.append((urls, target))
        }
        openQueue.task?.cancel()
        openQueue.task = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            self?.openWaitingFiles()
        }
    }

    var targetForAddedFiles: SidebarItem? {
        guard openFamilyID == nil, similarFamilyID == nil, documentList == nil, externalSimilar == nil, selectedItems.count == 1, let selection else { return nil }
        switch selection {
        case .set(let id): return data.sets.contains { $0.id == id } ? selection : nil
        case .tag(let name): return data.tags.contains(name) ? selection : nil
        case .folder(let id):
            return [WatchedFolder.addedFilesID, WatchedFolder.adobeAppsID].contains(id) || data.folders.contains { $0.id == id } ? selection : nil
        case .subfolder(let id, _): return data.folders.contains { $0.id == id } ? selection : nil
        default: return nil
        }
    }

    private func dropLocation(for item: SidebarItem) async -> (location: DropLocation?, isReadOnly: Bool) {
        let (id, rel): (UUID, String?)
        switch item {
        case .folder(let folder): (id, rel) = (folder, nil)
        case .subfolder(let folder, let path): (id, rel) = (folder, path)
        default: return (nil, false)
        }
        guard library.unavailableFolders[id] == nil, silentDrive(ofFolder: id) == nil else { return (nil, false) }
        let isAdobes = id == WatchedFolder.adobeAppsID, listed = data.folders.filter { $0.id == id }
        let found = await Reachability.answer(within: .seconds(2)) { () -> (folder: WatchedFolder, url: URL, isWritable: Bool)? in
            let places = (isAdobes ? WatchedFolder.appFontFolders() : listed).map { folder in
                (folder: folder, url: rel.map { folder.url.appendingPathComponent($0, isDirectory: true) } ?? folder.url)
            }
            if let place = places.first(where: { FileManager.default.isWritableFile(atPath: $0.url.path) }) { return (place.folder, place.url, true) }
            return places.first { FileManager.default.fileExists(atPath: $0.url.path) }.map { ($0.folder, $0.url, false) }
        } ?? nil
        guard let found, isAdobes || data.folders.contains(where: { $0.id == id && $0.path == found.folder.path }) else { return (nil, false) }
        guard found.isWritable else { return (nil, true) }
        return (DropLocation(id: id, name: rel.map { ($0 as NSString).lastPathComponent } ?? folderName(id), folder: found.url,
                             isActive: !isAdobes && data.activatesLocationFonts && !linkedToApps()(found.url.path + "/"), app: found.folder.appName), false)
    }

    private func placeName(of target: SidebarItem) -> String? {
        switch target {
        case .folder(let id) where id != WatchedFolder.addedFilesID: folderName(id)
        case .subfolder(_, let rel): (rel as NSString).lastPathComponent
        default: nil
        }
    }

    private func refusal(of name: String, isReadOnly: Bool) -> String {
        isReadOnly ? String(localized: "Cicero can’t write to “\(name)”, so nothing was added")
            : String(localized: "“\(name)” isn’t available, so nothing was added")
    }

    static var pastedFiles: [URL] {
        NSPasteboard.general.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }

    func openOnSidebar(_ urls: [URL]) {
        let urls = urls.filter(\.isFileURL).map(\.standardizedFileURL)
        guard !urls.isEmpty else { return }
        Task {
            let (folders, rest) = await Task.detached(priority: .userInitiated) {
                var folders: [URL] = []
                var rest: [URL] = []
                for url in urls {
                    let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
                    if values?.isDirectory == true && values?.isPackage != true {
                        folders.append(url)
                    } else {
                        rest.append(url)
                    }
                }
                return (folders, rest)
            }.value
            if !folders.isEmpty {
                await addFolders(folders)
                if rest.isEmpty, folders.count == 1, let folder = data.folders.first(where: { $0.path == folders[0].path }) { selection = .folder(folder.id) }
            }
            if !rest.isEmpty { open(rest) }
        }
    }

    func dropFiles(_ urls: [URL], into setID: UUID) {
        let urls = urls.filter(\.isFileURL).map(\.standardizedFileURL)
        let folders = urls.filter { url in
            var isDirectory: ObjCBool = false
            return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
                && !NSWorkspace.shared.isFilePackage(atPath: url.path)
        }
        let rest = urls.filter { !folders.contains($0) }
        Task {
            let fonts = await Task.detached(priority: .userInitiated) { folders.flatMap(LibraryScanner.fontFiles(in:)) }.value
                + rest.map { $0.path(percentEncoded: false) }.filter(FontFormat.isFontFile)
            guard await downloadFirst(fonts, to: .add) else { return }
            if !rest.isEmpty { open(rest, into: .set(setID)) }
            if !folders.isEmpty { addFoldersIntoSet(folders, setID: setID) }
        }
    }

    private func addFoldersIntoSet(_ sources: [URL], setID: UUID) {
        guard data.sets.contains(where: { $0.id == setID }) else { return }
        Task {
            var found = await Task.detached(priority: .userInitiated) { sources.map(FolderCopy.fontStructure(in:)) }.value
            let places = pathLookup()
            for (index, source) in sources.enumerated() {
                let adobes = await ActivationEngine.adobeFiles(among: found[index].flatMap(\.fontPaths), in: source).filter { !places.isListed($0) }
                guard !adobes.isEmpty else { continue }
                for group in found[index].indices { found[index][group].fontPaths.removeAll(where: adobes.contains) }
                found[index].removeAll { $0.fontPaths.isEmpty }
            }
            // Fonts join the set by their names, which a file still online only doesn't give, also when it stays where it is.
            if !(await downloadFirst(found.flatMap { $0.flatMap(\.fontPaths) }, to: .add)) { return }
            let structures = await Task.detached(priority: .userInitiated) {
                zip(sources, found).map { source, groups in
                    let names = groups.map { Set(AddedDuplicates.faces(of: $0.fontPaths).values.joined().map(\.postScriptName)) }
                    return (name: source.lastPathComponent, groups: groups, names: names)
                }
            }.value
            let nonEmpty = structures.filter { !$0.groups.isEmpty }
            guard !nonEmpty.isEmpty else {
                return showToast(sources.count == 1
                    ? String(localized: "There are no fonts Cicero can read in “\(sources[0].lastPathComponent)”")
                    : String(localized: "There are no fonts Cicero can read in those folders"))
            }
            var allPaths: [String] = []
            var seen = Set<String>()
            let keepsFlat = !data.canHoldFolders(setID)
            var assignments: [(parentID: UUID, rootName: String?, groups: [(relativePath: String, paths: Set<String>, names: Set<String>)])] = []
            let lookup = pathLookup(includingLibraryPaths: false)
            for entry in nonEmpty {
                var mappedGroups: [(relativePath: String, paths: Set<String>, names: Set<String>)] = []
                for (group, names) in zip(entry.groups, entry.names) {
                    let paths = group.fontPaths.map { lookup.libraryPath(of: $0) }
                    for path in paths where seen.insert(path).inserted { allPaths.append(path) }
                    mappedGroups.append((group.relativePath, Set(paths), names))
                }
                assignments.append((setID, keepsFlat ? nil : entry.name, mappedGroups))
            }
            addCheckingDuplicates(allPaths) { model, paths, note in
                model.awaitingScan.append(OpenedFiles(scan: model.rescan(), paths: paths, target: .set(setID), note: note, folderAssignments: assignments))
            }
        }
    }

    func pasteFiles() {
        let urls = Self.pastedFiles
        if !urls.isEmpty { open(urls, into: targetForAddedFiles) }
    }

    func openWaitingFiles() {
        guard started, !openQueue.batches.isEmpty, hasScanned || !library.families.isEmpty else { return }
        let batches = openQueue.batches
        openQueue.batches = []
        for batch in batches { open(batch.urls, target: batch.target) }
    }

    private func open(_ urls: [URL], target: SidebarItem?) {
        let fileURLs = urls.filter(\.isFileURL).map(\.standardizedFileURL)
        let imports = importFiles(among: fileURLs)
        let candidates = fileURLs.filter { !imports.contains($0) }
        let readFolders = readFolders
        let totalCount = urls.count
        Task {
            let (folders, readable, seenFiles, documents, webFonts) = await Task.detached(priority: .userInitiated) { () -> (folders: [URL], files: [String], seen: Set<String>, documents: [URL], webFonts: Set<String>) in
                let realFolders = readFolders.compactMap { folder in Self.realPath(folder).map { (folder, $0) } }
                let lookup = PathLookup(addedFiles: [], libraryPaths: [], folders: readFolders, realFolders: realFolders)
                let fm = FileManager.default
                var folders: [URL] = []
                var files: [String] = []
                var seen = Set<String>()
                var documents: [URL] = []
                var webFonts: Set<String> = []
                for url in candidates {
                    var isDirectory: ObjCBool = false
                    guard fm.fileExists(atPath: url.path, isDirectory: &isDirectory) else { continue }
                    let pathExtension = url.pathExtension.lowercased()
                    if isDirectory.boolValue {
                        let isPackage = (try? url.resourceValues(forKeys: [.isPackageKey]))?.isPackage == true
                        if !isPackage { folders.append(url) }
                    } else if FontFormat.fileExtensions.contains(pathExtension) {
                        let path = lookup.libraryPath(of: url.path)
                        if seen.insert(path).inserted { files.append(path) }
                    } else if DocumentFonts.fileExtensions.contains(pathExtension) {
                        documents.append(url)
                    } else if ["woff", "woff2"].contains(pathExtension) {
                        webFonts.insert(pathExtension.uppercased())
                    }
                }
                return (folders, files, seen, documents, webFonts)
            }.value
            var files = readable
            if let document = documents.first { findFonts(in: document) }
            guard !folders.isEmpty || !files.isEmpty else {
                guard documents.isEmpty, imports.isEmpty else { return }
                if !webFonts.isEmpty { return showToast(String(localized: "Cicero doesn’t support web fonts like \(webFonts.sorted().listed())")) }
                return showToast(totalCount == 1 ? String(localized: "That isn’t a font Cicero can read") : String(localized: "Those aren’t fonts Cicero can read"))
            }
            var method: InstallMethod?
            var location: DropLocation?, isReadOnly = false
            let name = target.flatMap(placeName)
            if target == .folder(WatchedFolder.addedFilesID) {
                method = .inPlace
            } else if let target {
                (location, isReadOnly) = await dropLocation(for: target)
            }
            // Data loss: a place gone since it was named must never fall back to the Fonts folder, where Move would take the files from theirs.
            if let name, location == nil, data.installMethod != .inPlace {
                return showToast(refusal(of: name, isReadOnly: isReadOnly))
            }
            let listed = pathLookup()
            let adobes = Set(files.filter { !listed.isListed($0) && (WatchedFolder.isAdobes($0) || WatchedFolder.isAdobes(Self.realPath($0) ?? $0)) })
            if !adobes.isEmpty {
                files.removeAll(where: adobes.contains)
                if adobes.contains(where: { WatchedFolder.detectAppName(forPath: Self.realPath($0) ?? $0) != nil }) {
                    data.showAdobeAppFolders = true
                    data.sidebar.hidden.remove(SidebarSection.folders.key)
                    rescan()
                }
                showToast(String(localized: "Adobe’s fonts stay in their folder"))
                guard !files.isEmpty || !folders.isEmpty else { return }
            }
            let opened = folders.filter { WatchedFolder.detectAppName(forPath: $0.path) == nil }
            guard (method ?? data.installMethod) != .inPlace, !opened.isEmpty else {
                return add(files, folders: folders, method: method, location: location, target: target)
            }
            var expandedFiles = files
            var seen = seenFiles
            var found: [String] = []
            for folder in opened {
                let files = await Task.detached(priority: .userInitiated) { LibraryScanner.fontFiles(in: folder) }.value
                let adobes = await ActivationEngine.adobeFiles(among: files, in: folder)
                found += files.filter { !adobes.contains($0) }
            }
            let lookup = pathLookup(includingLibraryPaths: false)
            for raw in found {
                let path = lookup.libraryPath(of: raw)
                if seen.insert(path).inserted { expandedFiles.append(path) }
            }
            guard !expandedFiles.isEmpty || opened.count < folders.count else {
                return showToast(opened.count == 1 ? String(localized: "There are no fonts Cicero can read in “\(opened[0].lastPathComponent)”") : String(localized: "There are no fonts Cicero can read in those folders"))
            }
            add(expandedFiles, folders: folders.filter { !opened.contains($0) }, method: method, location: location, target: target)
        }
    }

    private func add(_ files: [String], folders: [URL], method: InstallMethod?, location: DropLocation?, target: SidebarItem?) {
        if !folders.isEmpty {
            Task {
                let added = await addFolders(folders)
                if files.isEmpty, added.count == 1 { selection = .folder(added[0].id) }
                add(files, folders: [], method: method, location: location, target: target)
            }
            return
        }
        guard !files.isEmpty else { return }
        let destination = installDestination
        let add = { [self] in
            addCheckingDuplicates(files, method: method, into: location, destination: destination) { model, paths, note in
                model.awaitingScan.append(OpenedFiles(scan: model.rescan(), paths: paths, target: target, note: note))
            }
        }
        // Fonts join a set or tag by their names, which a file still online only doesn't give, also when it stays where it is.
        switch target {
        case .set, .tag: afterDownloading(files, to: .add, then: add)
        default: add()
        }
    }

    var installDestination: InstallDestination {
        InstallDestination(intoLibrary: importsIntoLibrary, syncOn: syncOn, path: data.fontLibraryPath)
    }

    func keepsLibrary(_ root: String?, for destination: InstallDestination, into location: DropLocation? = nil) -> Bool {
        if root == data.fontLibrary?.path { return true }
        guard root == nil, destination.intoLibrary, destination == installDestination, !syncBusy else { return false }
        return location.map { !engine.isInFontLibrary($0.folder.path + "/") } ?? true
    }

    func addCheckingDuplicates(_ paths: [String], method: InstallMethod? = nil, into location: DropLocation? = nil,
                               destination: InstallDestination? = nil, then: @escaping (AppModel, Set<String>, AddNote) -> Void) {
        let destination = destination ?? installDestination
        let originalRoot = data.fontLibrary?.path
        let lookup = pathLookup()
        let new = paths.filter { !lookup.isListed($0) }
        guard !new.isEmpty, data.duplicateHandling != .addCopy else { return addFontFiles(paths, method: method, into: location, then: then, destination: destination) }
        // Duplicates are found by reading the files, and one online only reads as empty: it's down first unless it surely stays where it is.
        let reads = (method ?? data.installMethod) != .inPlace
        Task {
            checkingAdditions += 1
            defer { checkingAdditions -= 1 }
            if method == nil, data.installMethod == .ask, case let online = Set(await Task.detached { Reachability.onlineOnly(among: new) }.value.paths), !online.isEmpty {
                let onDisk = new.filter { !online.contains($0) }, library = self.library
                let found = onDisk.isEmpty ? [] : await Task.detached(priority: .userInitiated) {
                    AddedDuplicates.find(in: AddedDuplicates.faces(of: onDisk), library: library)
                }.value
                let handling = data.duplicateHandling
                let skipped = found.filter { $0.choice(for: handling) == .skip }
                let left = Set(skipped.flatMap(\.paths)).subtracting(found.filter { $0.choice(for: handling) != .skip }.flatMap(\.paths))
                    .union(found.filter { $0.choice(for: handling) == .replace && $0.canReplace }.flatMap(\.replacements).map(\.added))
                let offAdded = lookup.movableFiles(among: paths).filter { !self.library.activePaths.contains($0) }
                let asked = paths.filter { !left.contains($0) && (!lookup.isListed($0) || offAdded.contains($0)) }
                let prompt = InstallPrompt(destination: destination, files: asked, offersMove: asked.contains { !lookup.isInReadFolder($0) }, location: location) { model, method in
                    guard model.keepsLibrary(originalRoot, for: destination, into: location) else { return model.sharingChanged() }
                    model.addCheckingDuplicates(paths, method: method, into: location, destination: destination, then: then)
                }
                return offerInstall(prompt)
            }
            if reads, !(await downloadFirst(new, to: .add)) { return }
            let added = await Task.detached(priority: .userInitiated) { AddedDuplicates.faces(of: new) }.value
            var checked = self.library
            let offline = checked.filesToCheck(for: Set(added.values.joined().map(\.familyName)))
            if !offline.isEmpty {
                guard await downloadFirst(offline, to: .checkAdded) else { return }
                await waitForScan(rescanQuietly())
                checked = self.library
            }
            await waitForSharing()
            let target = checked, sharedRoot = self.sharedRoot
            let duplicates = await Task.detached(priority: .userInitiated) {
                AddedDuplicates.find(in: added, library: target, sharedRoot: sharedRoot)
            }.value
            let drives = await trashDrives(of: duplicates.filter(\.canReplace).flatMap(\.replacements).map(\.old))
            guard keepsLibrary(originalRoot, for: destination, into: location) else { return sharingChanged() }
            guard !duplicates.isEmpty else { return addFontFiles(paths, method: method, into: location, then: then, destination: destination) }
            let prompt = DuplicatePrompt(destination: destination, libraryRoot: originalRoot, paths: paths, duplicates: duplicates, handling: data.duplicateHandling, method: method,
                                         location: location, then: then, sharedRoot: sharedRoot, drives: drives)
            let handling = data.duplicateHandling
            let chosen = duplicates.map { $0.choice(for: handling) }
            guard !chosen.contains(nil) else {
                return ask { $0.duplicatePrompt = prompt }
            }
            if handling == .replace, duplicates.contains(where: { warnsBeforeReplacing($0, in: prompt) }) {
                return ask { $0.replacePrompt = prompt }
            }
            addFontFiles(paths, resolving: duplicates, choices: Dictionary(zip(duplicates.map(\.id), chosen.compactMap(\.self)), uniquingKeysWith: { first, _ in first }),
                         method: method, into: location, then: then, destination: destination)
        }
    }

    var openAppsKeepingFonts: [String] {
        let open = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        return [("com.adobe.InDesign", "InDesign"), ("com.adobe.illustrator", "Illustrator"), ("com.adobe.Photoshop", "Photoshop")]
            .filter { open.contains($0.0) }.map(\.1)
    }

    func replaceEverywhere(_ prompt: DuplicatePrompt) {
        guard keepsLibrary(prompt.libraryRoot, for: prompt.destination, into: prompt.location) else { return sharingChanged() }
        let choices = Dictionary(prompt.duplicates.map { ($0.id, $0.choice(for: .replace) ?? $0.suggestion) }, uniquingKeysWith: { first, _ in first })
        addFontFiles(prompt.paths, resolving: prompt.duplicates, choices: choices, method: prompt.method, into: prompt.location,
                     then: prompt.then, approvedRoot: prompt.sharedRoot, destination: prompt.destination, drives: prompt.drives)
    }

    var installsAddedFiles: Bool { data.installMethod == .copy || data.installMethod == .move }

    func addFontFiles(_ paths: [String], resolving duplicates: [AddedDuplicate] = [], choices: [String: DuplicateChoice] = [:],
                      method: InstallMethod? = nil, into location: DropLocation? = nil, then: ((AppModel, Set<String>, AddNote) -> Void)? = nil,
                      approvedRoot: String? = nil, askedAboutOpenApps: Bool = false, destination: InstallDestination? = nil, drives: TrashDrives? = nil) {
        let destination = destination ?? installDestination
        let originalRoot = data.fontLibrary?.path
        let skipped = duplicates.filter { choices[$0.id] == .skip }
        let replacements = duplicates.filter { choices[$0.id] == .replace && $0.canReplace }.flatMap(\.replacements)
        if !replacements.isEmpty, !askedAboutOpenApps, case let apps = openAppsKeepingFonts, !apps.isEmpty {
            let prompt = OpenAppsReplacePrompt(apps: apps) { model in
                guard model.keepsLibrary(originalRoot, for: destination, into: location) else { return model.sharingChanged() }
                model.addFontFiles(paths, resolving: duplicates, choices: choices, method: method, into: location, then: then,
                                   approvedRoot: approvedRoot, askedAboutOpenApps: true, destination: destination, drives: drives)
            }
            return ask(next: true) { $0.openAppsReplacePrompt = prompt }
        }
        let left = Set(skipped.flatMap(\.paths)).subtracting(duplicates.filter { choices[$0.id] != .skip }.flatMap(\.paths))
            .union(replacements.map(\.added))
        let lookup = pathLookup()
        let offAdded = lookup.movableFiles(among: paths).filter { !library.activePaths.contains($0) }
        if method == nil, data.installMethod == .ask,
           case let asked = paths.filter({ !left.contains($0) && (!lookup.isListed($0) || offAdded.contains($0)) }), !asked.isEmpty {
            let prompt = InstallPrompt(destination: destination, files: asked, offersMove: asked.contains { !lookup.isInReadFolder($0) }, location: location) { model, method in
                guard model.keepsLibrary(originalRoot, for: destination, into: location) else { return model.sharingChanged() }
                model.addFontFiles(paths, resolving: duplicates, choices: choices, method: method, into: location, then: then,
                                   approvedRoot: approvedRoot, askedAboutOpenApps: true, destination: destination, drives: drives)
            }
            return offerInstall(prompt)
        }
        let method = method ?? data.installMethod
        let installs = method == .copy || method == .move
        let paths = paths.filter { !left.contains($0) }
        let existing = Set(skipped.flatMap { $0.styles.map(\.face.path) })
        let skipNote = Self.skipNote(skipped)
        let movable = lookup.movableFiles(among: paths)
        let installing = !installs ? [] : paths.filter { path in
            !lookup.isListed(path) || movable.contains(path) && !library.activePaths.contains(path)
        }
        let moving = method == .move
        let new = installs ? [] : paths.filter { !lookup.isListed($0) }
        if !new.isEmpty {
            data.fontFiles += new
            data.sidebar.hidden.remove(SidebarSection.folders.key)
            data.sidebar.hidden.remove("folder.\(WatchedFolder.addedFilesID)")
        }
        guard !installing.isEmpty || !replacements.isEmpty else {
            let shown = Set(paths).union(existing)
            if let then, !shown.isEmpty { return then(self, shown, AddNote(message: skipNote)) }
            if !skipNote.isEmpty { showToast(skipNote) }
            if !new.isEmpty { rescan() }
            return
        }
        let intent = activeIntent
        checkingAdditions += 1
        afterDownloading(installing + replacements.map(\.added), to: replacements.isEmpty ? .add : .replace,
                         otherwise: { [self] in
                             checkingAdditions -= 1
                             if !new.isEmpty { rescan() }
                         }) { [self] in
            let shown = Set(paths).subtracting(installing)
            let queued = enqueue { model in
                model.checkingAdditions -= 1
                guard !model.awaitingPrivateLibrary, model.keepsLibrary(originalRoot, for: destination, into: location) else { return model.sharingChanged() }
                let isGone = model.gonePaths()
                let target = location.flatMap { !installing.isEmpty && isGone($0.folder.path + "/") ? $0.name : nil }
                // Data loss: a file in a location removed since the question must never go to the Trash.
                let old = replacements.first { isGone($0.old) }.map { URL(fileURLWithPath: $0.old).deletingLastPathComponent().lastPathComponent }
                if let name = target ?? old {
                    model.data.fontFiles.removeAll(where: new.contains)
                    return model.showToast(String(localized: "“\(name)” isn’t available, so nothing was added"))
                }
                model.fileStage = .preparing
                defer { model.fileStage = nil }
                var first: String?
                var installer = model.engine
                if !installing.isEmpty, location == nil {
                    guard destination.syncOn == model.syncOn, !destination.intoLibrary || destination.path == model.data.fontLibraryPath else {
                        return model.sharingChanged()
                    }
                    guard let start = await model.prepareLibraryForImport(installing, intoLibrary: destination.intoLibrary) else { return }
                    installer = start.engine
                    first = start.first
                }
                let sources = installing + replacements.map(\.added)
                let takesOriginal = moving && sources.contains(where: model.engine.isInFontLibrary)
                if replacements.contains(where: { model.engine.isInFontLibrary($0.old) }),
                   !(await model.sharingStillMatches(approvedRoot)) { return model.sharingChanged() }
                var moveFiles = moving
                if takesOriginal {
                    moveFiles = await model.sharingStillMatches(nil)
                }
                var messages: [String] = []
                var failed = Set<String>()
                var replaced = replacements.map(\.old)
                var copies: [String: String] = [:]
                if !installing.isEmpty {
                    model.fileStage = .copying(0, location == nil ? Set(installing).count : 0)
                    guard location != nil || destination.syncOn == model.syncOn else { return model.sharingChanged() }
                    let result = if let location {
                        await model.engine.place(installing, into: location.folder, named: location.name, moving: moveFiles, records: model.data.records)
                    } else {
                        await model.runWantedInstall(installing, moving: moveFiles, first: first, intent: intent, engine: installer)
                    }
                    model.fileStage = .finishing
                    if location != nil { model.data.records = result.records }
                    messages.append(result.message)
                    failed = Set(result.failed).union(result.retainedSources)
                    copies = result.placed
                    if moveFiles { model.forgetFollowed(Set(copies.keys).subtracting(failed)) }
                    if model.syncOn { await model.noteOrigins(Set(copies.values)) }
                }
                if !replacements.isEmpty {
                    guard await model.prepareActivation() else { return }
                    model.fileStage = .replacing
                    let engine = model.engine, records = model.data.records, moves = moveFiles
                    let result = await Trash.$asked.withValue(drives) { await engine.replace(replacements, moving: moves, records: records) }
                    model.fileStage = .finishing
                    model.finishReplacing(Set(replaced).subtracting(result.failed), records: result.records, placed: result.placed)
                    if result.failed.isEmpty {
                        messages.append(result.message)
                    } else {
                        model.ask { $0.replacementFailure = result.message }
                    }
                    if model.syncOn {
                        let done = Set(replaced).subtracting(result.failed)
                        await model.noteOrigins(Set(done.map { result.placed[$0] ?? $0 }))
                    }
                    replaced = replaced.map { result.placed[$0] ?? $0 }
                }
                model.data.forgetPlacedFiles(copies, retaining: failed.union(replaced))
                model.data.forgetInstalledAddedFiles()
                let message = (messages + [skipNote]).filter { !$0.isEmpty }.map(\.withFullStop).joined(separator: " ")
                let found = shown.union(copies.values).union(existing).union(replaced)
                guard let then, !found.isEmpty else {
                    if !message.isEmpty { model.showToast(message) }
                    model.rescan()
                    return
                }
                then(model, found, AddNote(message: message, installedAll: location == nil && !installing.isEmpty && failed.isEmpty
                                                                           && replacements.isEmpty && skipNote.isEmpty))
            }
            if !queued { checkingAdditions -= 1 }
        }
    }

    private func offerInstall(_ prompt: InstallPrompt) {
        ask(overActivationSheets: true) { model in
            guard let shown = model.installPrompt else { return model.installPrompt = prompt }
            guard shown.location == prompt.location else {
                return model.ask { model in
                    let method = model.data.installMethod
                    if method == .ask { model.offerInstall(prompt) } else { prompt.add(model, method) }
                }
            }
            guard shown.destination == prompt.destination else { return model.sharingChanged() }
            model.installPrompt = InstallPrompt(destination: shown.destination, files: shown.files + prompt.files.filter { !shown.files.contains($0) },
                                                offersMove: shown.offersMove || prompt.offersMove,
                                                location: shown.location) { model, method in
                shown.add(model, method)
                prompt.add(model, method)
            }
        }
    }

    private static func skipNote(_ skipped: [AddedDuplicate]) -> String {
        guard let names = FontNames.describe(families: skipped.map(\.family)) else { return "" }
        return String(localized: "Skipped \(names), already in your library")
    }

    nonisolated private struct PathLookup: Sendable {
        let addedFiles: Set<String>
        let libraryPaths: Set<String>
        let folders: [String]
        let realFolders: [(folder: String, real: String)]

        func libraryPath(of path: String) -> String {
            guard !folders.contains(where: { path.hasPrefix($0 + "/") }), let real = AppModel.realPath(path) else { return path }
            for (folder, realFolder) in realFolders where real.hasPrefix(realFolder + "/") {
                return folder + real.dropFirst(realFolder.count)
            }
            return path
        }

        func isInReadFolder(_ path: String) -> Bool {
            let normalized = libraryPath(of: path)
            return folders.contains { normalized.hasPrefix($0 + "/") }
        }

        func isListed(_ path: String) -> Bool {
            addedFiles.contains(path) || libraryPaths.contains(path) || isInReadFolder(path)
        }

        func movableFiles(among paths: [String]) -> Set<String> {
            Set(paths.filter { addedFiles.contains($0) && !isInReadFolder($0) && !WatchedFolder.isAdobes(AppModel.realPath($0) ?? $0) })
        }
    }

    private func pathLookup(includingLibraryPaths: Bool = true) -> PathLookup {
        let folders = readFolders
        let realFolders = folders.compactMap { folder in Self.realPath(folder).map { (folder, $0) } }
        var libraryPaths = Set<String>()
        if includingLibraryPaths {
            for family in library.families {
                for face in family.faces {
                    libraryPaths.insert(face.face.path)
                    libraryPaths.formUnion(face.otherCopies)
                }
            }
        }
        return PathLookup(addedFiles: Set(data.fontFiles), libraryPaths: libraryPaths, folders: folders, realFolders: realFolders)
    }

    private var readFolders: [String] {
        [locations.userFonts.path, locations.allUsersFonts.path] + locations.allInactiveFolders.map(\.path) + data.scannedFolders().map(\.path)
    }

    nonisolated private static func realPath(_ path: String) -> String? {
        guard let real = realpath(path, nil) else { return nil }
        defer { free(real) }
        return String(cString: real)
    }

    func showOpenedFiles(after id: Int) {
        let ready = awaitingScan.filter { $0.scan <= id }
        awaitingScan.removeAll { $0.scan <= id }
        for opened in ready { showOpenedFiles(opened) }
    }

    private func showOpenedFiles(_ opened: OpenedFiles) {
        let paths = opened.paths
        let found = library.families.filter { family in
            family.faces.contains { paths.contains($0.face.path) || $0.otherCopies.contains(where: paths.contains) }
        }
        let say = { (more: String) in
            let message = [opened.note.message, more].filter { !$0.isEmpty }.map(\.withFullStop).joined(separator: " ")
            if !message.isEmpty { self.showToast(message) }
        }
        guard !found.isEmpty else {
            let online = Set(library.onlineOnlyFiles.values.joined()).intersection(paths).count
            if online > 0 {
                let added = library.onlineOnlyFiles[WatchedFolder.addedFilesID, default: []].contains(where: paths.contains)
                let message = switch (online == 1, added) {
                case (true, true): String(localized: "1 font file is online only, so it isn’t listed. Download it in Added Fonts")
                case (true, false): String(localized: "1 font file is online only, so it isn’t listed")
                case (false, true): String(localized: "\(online.plain) font files are online only, so they aren’t listed. Download them in Added Fonts")
                case (false, false): String(localized: "\(online.plain) font files are online only, so they aren’t listed")
                }
                return say(message)
            }
            let name = paths.count == 1 ? URL(fileURLWithPath: paths.first!).lastPathComponent : nil
            return say(name.map { String(localized: "Couldn’t read “\($0)”") } ?? String(localized: "Couldn’t read these fonts"))
        }
        let families = found.filter(data.lists)
        guard !families.isEmpty else {
            let singular = found.count == 1
            return say(found[0].state == .system
                ? (singular ? String(localized: "That font comes with macOS, and system fonts are hidden (Preferences → General)")
                            : String(localized: "Those fonts come with macOS, and system fonts are hidden (Preferences → General)"))
                : (singular ? String(localized: "That font is from Adobe Fonts, which are hidden (Preferences → General)")
                            : String(localized: "Those fonts are from Adobe Fonts, which are hidden (Preferences → General)")))
        }
        let names = FontNames.describe(families: families.map(\.name)) ?? ""
        let joins = { (place: String) in
            opened.note.installedAll ? self.showToast(String(localized: "\(names) installed and added to “\(place)”")) : say(String(localized: "\(names) added to “\(place)”"))
        }
        if !opened.folderAssignments.isEmpty {
            var data = self.data
            var matching = opened.folderAssignments.map { $0.groups.map { _ in [String]() } }
            let groups = opened.folderAssignments.flatMap(\.groups)
            var byPath = [String: [(Int, Int)]](minimumCapacity: groups.reduce(0) { $0 + $1.paths.count })
            var byName = [String: [(Int, Int)]](minimumCapacity: groups.reduce(0) { $0 + $1.names.count })
            var byCopy: [String: [(Int, Int)]] = [:]
            for (index, assignment) in opened.folderAssignments.enumerated() {
                for (group, found) in assignment.groups.enumerated() {
                    let place = [(index, group)]
                    byPath.merge(found.paths.lazy.map { ($0, place) }) { $0 + $1 }
                    byName.merge(found.names.lazy.map { ($0, place) }) { $0 + $1 }
                }
            }
            for (copy, original) in data.records.installedCopies {
                if let places = byPath[original] { byCopy[copy] = places }
            }
            for family in families {
                func match(_ places: [(Int, Int)]?) {
                    for (index, group) in places ?? [] where matching[index][group].last != family.id { matching[index][group].append(family.id) }
                }
                for face in family.faces {
                    match(byName[face.face.postScriptName])
                    for path in [face.face.path] + face.otherCopies {
                        match(byPath[path])
                        match(byCopy[path])
                    }
                }
            }
            var children: [UUID: [String: UUID]] = [:]
            for set in data.sets.reversed() {
                if let parentID = set.parentID { children[parentID, default: [:]][set.name] = set.id }
            }
            var holdsFolders: [UUID: Bool] = [:]
            func ensureChildSet(named name: String, parentID: UUID) -> UUID {
                if let existing = children[parentID]?[name] {
                    data.sidebar.collapsed.remove("set.\(parentID)")
                    return existing
                }
                let canHold = holdsFolders[parentID] ?? data.canHoldFolders(parentID)
                holdsFolders[parentID] = canHold
                guard canHold, let added = data.addSet(named: name) else { return parentID }
                let index = data.sets.count - 1
                data.sets[index].parentID = parentID
                data.sidebar.collapsed.remove("set.\(parentID)")
                children[parentID, default: [:]].merge([data.sets[index].name: added]) { first, _ in first }
                return added
            }
            var members: [UUID: [String]] = [:]
            var firstCreated: UUID?
            for (assignment, matching) in zip(opened.folderAssignments, matching) where data.sets.contains(where: { $0.id == assignment.parentID }) {
                let rootID = assignment.rootName.map { ensureChildSet(named: $0, parentID: assignment.parentID) } ?? assignment.parentID
                if firstCreated == nil { firstCreated = rootID }
                for (group, groupFamilies) in zip(assignment.groups, matching) where !groupFamilies.isEmpty {
                    var targetID = rootID
                    if assignment.rootName != nil, !group.relativePath.isEmpty {
                        for part in group.relativePath.split(separator: "/") {
                            targetID = ensureChildSet(named: String(part), parentID: targetID)
                        }
                    }
                    members[targetID, default: []] += groupFamilies
                }
            }
            for index in data.sets.indices {
                if let families = members.removeValue(forKey: data.sets[index].id) { data.sets[index].add(families: families) }
            }
            if firstCreated != nil { self.data = data }
            if let firstCreated, let targetName = data.sets.first(where: { $0.id == opened.folderAssignments[0].parentID })?.name {
                joins(targetName)
                clearSearch()
                selection = .set(firstCreated)
                selectedIDs = [families[0].id]
                openFamilyID = nil
                jumpTargets = Set(families.map(\.id))
                return
            }
        }
        switch opened.target {
        case .set(let id) where data.sets.contains { $0.id == id }:
            setMembership(true, for: families, in: id)
            joins(data.sets.first { $0.id == id }!.name)
        case .tag(let tag) where data.tags.contains(tag):
            setTag(tag, true, for: families)
            joins(tag)
        default:
            say("")
        }
        let ids = Set(families.map(\.id))
        let isShown = { (families: [Family]) in Set(families.map(\.id)).isSubset(of: Set(self.visibleFamilies.map(\.id))) }
        let added = families.allSatisfy { $0.folderIDs.contains(WatchedFolder.addedFilesID) }
        var first = families[0]
        if let target = opened.target {
            let joined: [Family] = switch target {
            case .folder(let id): families.filter { $0.folderIDs.contains(id) }
            case .subfolder(let id, let rel):
                families.filter { library.folderTree(for: id)?.nodes[rel]?.families.contains($0.id) == true }
            default: families
            }
            if let shown = joined.first {
                first = shown
                if !isShown(joined) { clearSearch() }
            } else if added {
                clearSearch()
                selection = .folder(WatchedFolder.addedFilesID)
            } else {
                return
            }
        } else if added {
            clearSearch()
            selection = .folder(WatchedFolder.addedFilesID)
        } else if !isShown(families) {
            clearSearch()
            selection = .all
        }
        selectedIDs = [first.id]
        openFamilyID = nil
        jumpTargets = ids
    }

    // MARK: Removing

    func canRemoveFromLibrary(_ families: [Family]) -> Bool {
        let added = Set(data.fontFiles)
        return !families.isEmpty && families.allSatisfy { $0.faces.allSatisfy { added.contains($0.face.path) } }
    }

    func removeFromLibrary(_ families: [Family]) {
        guard !refusesWhileReading(families.flatMap(\.faces)) else { return }
        let families = families.map { library.family($0.id) ?? $0 }
        let paths = Set(families.flatMap(\.faces).flatMap { [$0.face.path] + $0.otherCopies })
            .union(families.flatMap { library.onlineOnlyFamilies[$0.id] ?? [] })
        data.fontFiles.removeAll(where: paths.contains)
        rescan()
    }
}
