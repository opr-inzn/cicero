import Foundation

public struct ActiveFont: Hashable, Sendable {
    public let style: String
    public var on: Bool
    public let stamp: SyncStamp

    public enum Action { case turnOn, turnOff, wait, done }

    public func action(active: Bool, temporary: Bool, blocked: Bool) -> Action {
        if on { return active && !temporary ? .done : .turnOn }
        if temporary || !active { return .done }
        return blocked ? .wait : .turnOff
    }

    public func path(_ paths: Set<String>, active: Set<String>, chosen: String?) -> String? {
        let used = paths.intersection(active)
        if !used.isEmpty { return used.count == 1 ? used.first : nil }
        if let chosen { return paths.contains(chosen) ? chosen : nil }
        return paths.count == 1 ? paths.first : nil
    }

    public static func asks(_ families: Int, preference: Bool) -> Bool { preference && families > 100 }
}

extension SyncState {
    var activeFonts: [ActiveFont] {
        entries.compactMap { key, entry in
            guard key.text.hasPrefix("active/"), entry.shown == "0" || entry.shown == "1" else { return nil }
            return ActiveFont(style: String(key.text.dropFirst(7)), on: entry.value == "1", stamp: entry.stamp)
        }
    }
}

extension StoredSync {
    var followsActive: Bool { isOn && !needsJoin && activeDisabled != true }

    mutating func baselineActive() {
        seenActive = Dictionary(uniqueKeysWithValues: session.state.activeFonts.map { ($0.style, $0.stamp) })
    }
}

extension SyncStore {
    public static func publishActive(_ edits: [String: Bool], at date: Date, data: UserData, support: URL) -> Bool {
        guard case .session(_, var record) = load(for: data, support: support), record.followsActive,
              record.lastFolder == data.fontLibrary?.path else { return true }
        record.session.setActive(edits, at: date)
        return save(record, support: support)
    }
}
