import Foundation
import Synchronization

public struct TrashDrives: Equatable, Sendable {
    public var none: [String: String] = [:]
    public var unknown: Set<String> = []
    public var silent: Set<String> = []
    var files: [String: SharedFontStamp.Attributes] = [:]

    public init() {}

    private static let asking = Mutex<Set<String>>([])

    public var changesTrash: Bool { !none.isEmpty || !unknown.isEmpty || !silent.isEmpty }

    public func limited(to paths: Set<String>) -> TrashDrives {
        var part = self
        part.none = none.filter { paths.contains($0.key) }
        part.unknown.formIntersection(paths)
        part.silent.formIntersection(paths)
        return part
    }

    var filesUnchanged: Bool {
        files.allSatisfy { path, file in SharedFontStamp.Attributes(path)?.sameFile(as: file) == true }
    }

    public static func check(_ paths: [String], wait: Duration = .seconds(2)) async -> TrashDrives {
        let drives = await Reachability.answer(within: .milliseconds(500)) { Reachability.networkDrives(of: paths) } ?? Reachability.networkDrives(of: paths, followingLinks: false)
        return await withTaskGroup(of: TrashDrives.self) { group in
            for (drive, paths) in Dictionary(grouping: drives.keys, by: { drives[$0]! }) {
                group.addTask { await check(drive, paths: paths, wait: wait) }
            }
            return await group.reduce(into: TrashDrives()) { result, found in
                result.none.merge(found.none) { first, _ in first }
                result.unknown.formUnion(found.unknown)
                result.silent.formUnion(found.silent)
                result.files.merge(found.files) { first, _ in first }
            }
        }
    }

    private static func check(_ drive: String, paths: [String], wait: Duration) async -> TrashDrives {
        var silent = TrashDrives()
        silent.silent = Set(paths)
        // A silent drive keeps its thread until macOS gives up on it, so each drive has one at most.
        guard asking.withLock({ $0.insert(drive).inserted }) else { return silent }
        return await Reachability.answer(within: wait) {
            defer { asking.withLock { _ = $0.remove(drive) } }
            var result = TrashDrives(), folders: [String: Bool] = [:]
            let affected = paths.filter { path in
                let url = URL(fileURLWithPath: path), folder = (path as NSString).deletingLastPathComponent
                let canDelete = folders[folder] ?? Trash.canCopyHere(from: url.deletingLastPathComponent())
                folders[folder] = canDelete
                guard canDelete, let file = SharedFontStamp.Attributes(path) else { return false }
                result.files[path] = file
                return true
            }
            guard !affected.isEmpty else { return result }
            switch Trash.lacksTrash(URL(fileURLWithPath: affected[0]), on: drive) {
            case true?: for path in affected { result.none[path] = drive }
            case nil: result.unknown = Set(affected)
            case false?: result.files = [:]
            }
            return result
        } ?? silent
    }
}
