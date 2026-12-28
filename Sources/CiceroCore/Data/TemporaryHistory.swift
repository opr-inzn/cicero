import Foundation

public struct TemporaryHistory: Equatable, Sendable {
    public struct Entry: Codable, Equatable, Sendable {
        public var activated: Date
        public var ended: Date?
        public var run: UUID
        public var turnedOff = false
    }

    public static let keptDays = 7

    public private(set) var entries: [String: Entry] = [:]
    private var replaced: [String: Entry] = [:]
    private let run = UUID()
    private var lastRun: UUID?

    public init(entries: [String: Entry] = [:], at now: Date = Date()) {
        self.entries = entries.mapValues { entry in
            var entry = entry
            if entry.ended == nil { entry.ended = now }
            return entry
        }
        prune(at: now)
        lastRun = self.entries.values.filter { !$0.turnedOff }.max { ($0.ended ?? now) < ($1.ended ?? now) }?.run
    }

    public func wasOnLastSession(_ path: String) -> Bool {
        guard let lastRun, let entry = entries[path] else { return false }
        return entry.run == lastRun && !entry.turnedOff
    }

    public mutating func note(from old: [String: TemporaryRecord], to new: [String: TemporaryRecord],
                              quitting: Bool = false, undoing: Bool = false, at now: Date = Date()) {
        for (path, record) in new where record.scope == .untilQuit && old[path]?.scope != .untilQuit {
            let former = entries[path]
            if !undoing { replaced[path] = former }
            entries[path] = Entry(activated: undoing ? former?.activated ?? now : now, run: run)
        }
        for (path, record) in old where record.scope == .untilQuit && new[path]?.scope != .untilQuit {
            guard entries[path]?.run == run else { continue }
            if undoing {
                entries[path] = replaced.removeValue(forKey: path)
            } else {
                entries[path]?.ended = now
                entries[path]?.turnedOff = !quitting
            }
        }
        for (path, entry) in entries where entry.ended == nil && entry.run == run && new[path]?.scope != .untilQuit {
            entries[path]?.ended = now
            entries[path]?.turnedOff = !quitting
        }
        prune(at: now)
    }

    public mutating func move(from old: String, to new: String) {
        move { $0.hasPrefix(old + "/") ? new + $0.dropFirst(old.count) : $0 }
    }

    public mutating func move(placed: [String: String], replacing files: Set<String> = []) {
        let stale = Set(placed.values).subtracting(placed.keys).subtracting(files)
        entries = entries.filter { !stale.contains($0.key) }
        replaced = replaced.filter { !stale.contains($0.key) }
        move { placed[$0] ?? $0 }
    }

    public mutating func move(_ moved: (String) -> String) {
        entries = Dictionary(entries.map { (moved($0.key), $0.value) }, uniquingKeysWith: { first, second in
            if (first.ended == nil) != (second.ended == nil) { return first.ended == nil ? first : second }
            return first.activated > second.activated ? first : second
        })
        replaced = Dictionary(replaced.map { (moved($0.key), $0.value) }, uniquingKeysWith: { first, _ in first })
    }

    public mutating func prune(at now: Date = Date()) {
        let cutoff = now.addingTimeInterval(-Double(Self.keptDays) * 86_400)
        entries = entries.filter { $0.value.ended.map { $0 > cutoff } ?? true }
    }
}

public final class TemporaryHistoryFile: Sendable {
    private let support: URL
    private let queue = DispatchQueue(label: "cicero.temporary-history", qos: .utility)
    private var url: URL { support.appendingPathComponent("temporary-history.json", isDirectory: false) }

    public init(support: URL) {
        self.support = support
    }

    public func load() -> TemporaryHistory {
        guard let data = try? Data(contentsOf: url),
              let entries = try? JSONDecoder().decode([String: TemporaryHistory.Entry].self, from: data) else { return TemporaryHistory() }
        return TemporaryHistory(entries: entries)
    }

    public func save(_ history: TemporaryHistory) {
        let entries = history.entries
        queue.async { [support, url] in
            guard let data = try? JSONEncoder().encode(entries) else { return }
            _ = UserDataStore.writeAtomically(data, to: url, in: support, syncDirectory: false)
        }
    }

    public func flush() {
        queue.sync {}
    }
}
