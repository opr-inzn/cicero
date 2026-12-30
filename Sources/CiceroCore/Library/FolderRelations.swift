import Foundation

public struct FolderRelations: Sendable {
    // By their bytes: a drive may have two folders named é, written in two ways, that are one String.
    private struct Pair: Hashable { let outer, inner: [UInt8] }

    private var known: [Pair: (relationship: FileManager.URLRelationship?, path: String?)] = [:]

    private init(of paths: [String], among folders: [String]) {
        for path in paths {
            for other in folders + paths {
                compare(path, inside: other)
                compare(other, inside: path)
            }
        }
    }

    @MainActor public static func current(of paths: [String], among folders: @MainActor () -> [WatchedFolder]) async -> FolderRelations? {
        while true {
            let asked = folders().map(\.path)
            guard let relations = await asking({ FolderRelations(of: paths, among: asked) }) else { return nil }
            if folders().map(\.path) == asked { return relations }
        }
    }

    // Nil when the task is canceled, also while the disk hasn't answered.
    public static func asking<Answer: Sendable>(_ question: @escaping @Sendable () -> Answer) async -> Answer? {
        let (answers, continuation) = AsyncStream<Answer>.makeStream()
        // A thread of its own: one that waits for a silent drive would keep one of the few that Swift has.
        Thread.detachNewThread {
            continuation.yield(question())
            continuation.finish()
        }
        for await answer in answers { return answer }
        return nil
    }

    public func relationship(between directory: String, and item: String) -> FileManager.URLRelationship? {
        known[Pair(outer: Array(directory.utf8), inner: Array(item.utf8))]?.relationship
    }

    public func relativePath(of item: String, inside directory: String) -> String? {
        known[Pair(outer: Array(directory.utf8), inner: Array(item.utf8))]?.path
    }

    private mutating func compare(_ item: String, inside directory: String) {
        let pair = Pair(outer: Array(directory.utf8), inner: Array(item.utf8))
        guard known[pair] == nil else { return }
        let outer = URL(fileURLWithPath: directory, isDirectory: true), inner = URL(fileURLWithPath: item, isDirectory: true)
        let relationship = FolderPath.relationship(between: outer, and: inner)
        known[pair] = (relationship, relationship == .contains ? FolderPath.relativePath(of: FolderPath.Place(inner), ifInside: FolderPath.Place(outer)) : nil)
    }
}
