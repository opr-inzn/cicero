import Foundation

public struct KeptItemError: Error, Sendable {
    public var name: String
    public var isFolder: Bool
    public var noTrash = false
    var inTrash = false
    var isHidden = false
    var isUnseen = false
    var isBackup = false

    public var message: String {
        if isHidden, isUnseen {
            return isBackup ? String(localized: "Couldn’t write the backup. The old one may still be on the disk as a hidden file named “\(name)”.")
                : String(localized: "Couldn’t write the file. The old one may still be on the disk as a hidden file named “\(name)”.")
        }
        if isHidden {
            return isBackup ? String(localized: "Couldn’t write the backup. The old one is still on the disk as a hidden file named “\(name)”.")
                : String(localized: "Couldn’t write the file. The old one is still on the disk as a hidden file named “\(name)”.")
        }
        if inTrash { return String(localized: "The old file is in the Trash") }
        if noTrash {
            return isFolder
                ? String(localized: "“\(name)” isn’t empty and that disk has no Trash, so it wasn’t replaced. Choose another name or location.")
                : String(localized: "“\(name)” is a font and that disk has no Trash, so it wasn’t replaced. Choose another name or location.")
        }
        return isFolder
            ? String(localized: "“\(name)” contains fonts Cicero uses, so it wasn’t replaced. Choose another name or location.")
            : String(localized: "“\(name)” is a font Cicero uses, so it wasn’t replaced. Choose another name or location.")
    }
}

struct ItemReplacement {
    let destination: URL
    let staged: URL
    private let folder: URL
    private let kept: [String]
    private let appFolders: [WatchedFolder]

    init(for destination: URL, keeping kept: [String], appFolders: [WatchedFolder]) throws {
        try Self.check(destination, keeping: kept, appFolders: appFolders)
        let fm = FileManager.default
        let folder = (try? fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: destination.deletingLastPathComponent(), create: true))
            ?? fm.temporaryDirectory.appendingPathComponent("Cicero \(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        self.destination = destination
        self.folder = folder
        self.kept = kept
        self.appFolders = appFolders
        staged = folder.appendingPathComponent(destination.lastPathComponent, isDirectory: false)
    }

    func commit(isBackup: Bool = false, trash: (URL) throws -> URL?) throws -> String? {
        // The replaced item goes to the Trash, never under the new one, and never when it is, or holds, something Cicero must keep.
        try Self.check(destination, keeping: kept, appFolders: appFolders)
        let fm = FileManager.default
        var trashed: URL?
        if ActivationEngine.exists(destination.path) {
            do {
                trashed = try trash(destination)
            } catch let error where (error as? CocoaError)?.code == .featureUnsupported || !Self.hasTrash(for: destination) {
                return try replaceWithoutTrash(isBackup: isBackup)
            }
        }
        do {
            try fm.moveItem(at: staged, to: destination)
        } catch {
            if let trashed, (try? Trash.restore(trashed, to: destination)) == nil,
               FontFormat.fileExtensions.contains(destination.pathExtension.lowercased()) {
                throw KeptItemError(name: destination.lastPathComponent, isFolder: false, inTrash: true)
            }
            throw error
        }
        return nil
    }

    private func replaceWithoutTrash(isBackup: Bool) throws -> String? {
        let fm = FileManager.default
        var info = stat()
        let isFolder = lstat(destination.path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
        let isLink = info.st_mode & S_IFMT == S_IFLNK
        // Deleted for good with no Trash to take it, so never a font, nor a folder with anything in it.
        let folderItems = isFolder ? ((try? Reachability.listing({ try fm.contentsOfDirectory(atPath: destination.path) })) ?? [""]).filter { $0 != ".DS_Store" } : []
        let holdsFonts = !isLink && (isFolder ? !folderItems.isEmpty : FontFormat.fileExtensions.contains(destination.pathExtension.lowercased()))
        guard !holdsFonts else { throw KeptItemError(name: destination.lastPathComponent, isFolder: isFolder, noTrash: true) }
        let aside = destination.deletingLastPathComponent().appendingPathComponent(ActivationEngine.movingPrefix + UUID().uuidString)
        try fm.moveItem(at: destination, to: aside)
        do {
            try fm.moveItem(at: staged, to: destination)
        } catch {
            if (try? fm.moveItem(at: aside, to: destination)) == nil, !isFolder, case let isThere = Self.isThere(aside, on: info.st_dev), isThere != false {
                throw KeptItemError(name: aside.lastPathComponent, isFolder: false, isHidden: true, isUnseen: isThere == nil, isBackup: isBackup)
            }
            throw error
        }
        guard (try? fm.removeItem(at: aside)) == nil, !isFolder, case let isThere = Self.isThere(aside, on: info.st_dev), isThere != false else { return nil }
        let name = aside.lastPathComponent
        if isThere == nil {
            return isBackup ? String(localized: "The old backup may still be on the disk as a hidden file named “\(name)”.")
                : String(localized: "The old file may still be on the disk as a hidden file named “\(name)”.")
        }
        return isBackup ? String(localized: "The old backup is still on the disk as a hidden file named “\(name)”.")
            : String(localized: "The old file is still on the disk as a hidden file named “\(name)”.")
    }

    private static func isThere(_ file: URL, on disk: dev_t) -> Bool? {
        var info = stat()
        if lstat(file.path, &info) == 0 { return true }
        // A drive that is gone gives ENOENT too, and its mount folder can stay behind on the Mac’s own disk.
        guard errno == ENOENT, stat(file.deletingLastPathComponent().path, &info) == 0, info.st_dev == disk else { return nil }
        return false
    }

    private static func hasTrash(for url: URL) -> Bool {
        (try? FileManager.default.url(for: .trashDirectory, in: .userDomainMask, appropriateFor: url, create: false)) != nil
    }

    func discard() {
        try? FileManager.default.removeItem(at: folder)
    }

    static func check(_ destination: URL, keeping kept: [String], appFolders: [WatchedFolder]) throws {
        let path = destination.standardizedFileURL.path
        guard ActivationEngine.exists(path) else { return }
        let forms = Set([path, LibraryScanner.realPath(path)])
        var isFolder: ObjCBool = false
        FileManager.default.fileExists(atPath: path, isDirectory: &isFolder)
        let refusal = KeptItemError(name: destination.lastPathComponent, isFolder: isFolder.boolValue)
        // Adobe's proofing folders and all folders and fonts in them are kept even while hidden, or Replace could move them to the Trash.
        if isFolder.boolValue || forms.contains(where: FontFormat.isFontFile) {
            let places = forms.union([LibraryScanner.realPath((path as NSString).deletingLastPathComponent) + "/" + (path as NSString).lastPathComponent])
            let prefixes = appFolders.flatMap { FolderPath.prefixes(of: $0) }
            guard !places.contains(where: { prefixes.contains(where: $0.hasPrefix) }) else { throw refusal }
        }
        func holds(_ item: String) -> Bool { forms.contains { item == $0 || item.hasPrefix($0 + "/") } }
        var resolvedFolders: [String: String] = [:]
        for item in kept + appFolders.map(\.path) {
            let parent = (item as NSString).deletingLastPathComponent
            let resolved: String
            if let known = resolvedFolders[parent] {
                resolved = known
            } else {
                resolved = LibraryScanner.realPath(parent)
                resolvedFolders[parent] = resolved
            }
            let resolvedItem = resolved + "/" + (item as NSString).lastPathComponent
            if holds(item) || holds(resolvedItem) || (ActivationEngine.exists(item) && holds(LibraryScanner.realPath(item))) {
                throw refusal
            }
        }
    }
}
