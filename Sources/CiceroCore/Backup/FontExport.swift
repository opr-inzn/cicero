import Foundation

public enum FontExportFormat: String, CaseIterable, Sendable {
    case folder, zip

    public var title: String {
        switch self {
        case .folder: String(localized: "Folder")
        case .zip: String(localized: "ZIP Archive")
        }
    }
}

public struct FontExportPlan: Sendable {
    public struct Item: Sendable {
        public var family: String
        public var folder: [String] = []
        public var paths: [String]
    }

    public var items: [Item]
    public var exportedFamilies: [String]
    public var protectedCount: Int

    public init(families: [Family], including: (Family, LibraryFace) -> Bool = { _, _ in true }, folders: (Family, LibraryFace) -> [[String]] = { _, _ in [[]] }) {
        var seen = Set<[String]>()
        var counted = Set<String>()
        var items: [Item] = []
        var exportedFamilies: [String] = []
        var protectedCount = 0
        for family in families {
            var paths: [[String]: [String]] = [:]
            var shown: [[String]: [String]] = [:]
            var order: [[String]] = []
            var exported = false
            for face in family.faces where !face.isMissingFile && including(family, face) {
                let path = face.face.path
                if ActivationEngine.isProtected(path) {
                    if counted.insert(path).inserted { protectedCount += 1 }
                    continue
                }
                exported = true
                for named in folders(family, face) {
                    let folder = named.map { ActivationEngine.folderName(forFamily: $0) }
                    // The same folder on a disk that ignores case, like the Mac's own.
                    let key = folder.map { $0.lowercased() }
                    guard seen.insert(key + [path]).inserted else { continue }
                    if paths[key] == nil { order.append(key); shown[key] = folder }
                    paths[key, default: []].append(path)
                }
            }
            if exported { exportedFamilies.append(family.name) }
            items += order.map { Item(family: family.name, folder: shown[$0] ?? $0, paths: paths[$0] ?? []) }
        }
        self.items = items
        self.exportedFamilies = exportedFamilies
        self.protectedCount = protectedCount
    }

    public var isEmpty: Bool { items.isEmpty }

    public var completionMessage: String {
        let described = FontNames.describe(families: exportedFamilies)
        var message = described.map { String(localized: "Exported \($0)") } ?? String(localized: "Exported the fonts")
        if protectedCount > 0 {
            message += protectedCount == 1
                ? String(localized: ". Skipped 1 font file that comes with macOS or an app.")
                : String(localized: ". Skipped \(protectedCount.plain) font files that come with macOS or an app.")
        }
        return message
    }
}

public struct FontExporter: Sendable {
    public var trash: @Sendable (URL) throws -> URL?

    private let support: URL

    public init(support: URL = Locations.standard.support) {
        self.support = support
        trash = { try Trash.move($0, support: support) }
    }

    @concurrent
    public func export(_ plan: FontExportPlan, to destination: URL, format: FontExportFormat, keeping kept: [String] = [],
                       appFolders: [WatchedFolder]? = nil) async throws -> URL {
        let fm = FileManager.default
        let replacement = try ItemReplacement(for: destination, keeping: Self.keptPaths(kept, exporting: plan),
                                              appFolders: appFolders ?? WatchedFolder.appFontFolders())
        defer { replacement.discard() }
        switch format {
        case .folder:
            try Self.copy(plan, into: replacement.staged)
        case .zip:
            let staging = fm.temporaryDirectory.appendingPathComponent("Cicero Export \(UUID().uuidString)", isDirectory: true)
            defer { try? fm.removeItem(at: staging) }
            let folder = staging.appendingPathComponent(destination.deletingPathExtension().lastPathComponent, isDirectory: true)
            try Self.copy(plan, into: folder)
            try await Archive.zip(folder, to: replacement.staged)
        }
        try Task.checkCancellation()
        try replacement.commit(support: support, trash: trash)
        return destination
    }

    public static func checkReplacing(_ destination: URL, with plan: FontExportPlan, keeping kept: [String], appFolders: [WatchedFolder]) throws {
        try ItemReplacement.check(destination, keeping: keptPaths(kept, exporting: plan), appFolders: appFolders)
    }

    // The exported files are kept too: replacing a folder that holds them would move the library's own fonts to the Trash.
    private static func keptPaths(_ kept: [String], exporting plan: FontExportPlan) -> [String] {
        kept + plan.items.flatMap(\.paths)
    }

    // An export or backup must never move any of these to the Trash to make room.
    public static func keptPaths(in library: Library, data: UserData, locations: Locations) -> [String] {
        var paths = [locations.userFonts.path, locations.allUsersFonts.path, locations.support.path, locations.inactiveFolder.path]
            + data.scannedFolders(appFolders: []).map(\.path)
        for family in library.families {
            for face in family.faces { paths += [face.face.path] + face.otherCopies }
        }
        paths += data.fontFiles
        paths += library.onlineOnlyFiles.values.joined()
        let records = data.records
        paths += records.inPlace
        paths += records.installedCopies.flatMap { [$0.key, $0.value] }
        paths += records.appFolderOrigins.flatMap { [$0.key, $0.value] }
        return paths
    }

    private static func copy(_ plan: FontExportPlan, into folder: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let single = plan.items.count == 1 && plan.items[0].folder.isEmpty
        for item in plan.items {
            let place = item.folder.reduce(folder) { $0.appendingPathComponent($1, isDirectory: true) }
            let target = single ? folder : place.appendingPathComponent(folderName(for: item.family), isDirectory: true)
            try fm.createDirectory(at: target, withIntermediateDirectories: true)
            for path in item.paths {
                try Task.checkCancellation()
                let source = URL(fileURLWithPath: path, isDirectory: false)
                let destination = ActivationEngine.uniqueURL(for: source.lastPathComponent, in: target)
                try fm.copyItem(at: ActivationEngine.realFile(source), to: destination)
                ActivationEngine.unlock(destination)
            }
        }
    }

    static func folderName(for name: String) -> String {
        ActivationEngine.folderName(forFamily: name)
    }
}

extension Family {
    public static func mergedForExport(_ families: [Family]) -> [Family] {
        var order: [String] = []
        var parts: [String: [Family]] = [:]
        for family in families {
            if parts[family.id] == nil { order.append(family.id) }
            parts[family.id, default: []].append(family)
        }
        return order.compactMap { id in
            guard let same = parts[id], let first = same.first, same.count > 1 else { return parts[id]?.first }
            let all = same.flatMap(\.faces)
            let canExport = { (face: LibraryFace) in !face.isMissingFile && !ActivationEngine.isProtected(face.face.path) }
            var claimed = Set<FaceID>()
            let faces = (all.filter(canExport) + all.filter { !canExport($0) }).filter { face in
                let copies = [face.id] + face.copies.map(\.face.id)
                guard claimed.isDisjoint(with: copies) else { return false }
                claimed.formUnion(copies)
                return true
            }
            return Family(name: id, faces: faces, state: LibraryScanner.familyState(of: faces), folderIDs: first.folderIDs, manufacturer: first.manufacturer)
        }
    }
}
