import Foundation

public struct ActiveFont: Hashable, Sendable {
    public let style: String
    public var on: Bool
    public let stamp: SyncStamp

    public enum Action: Sendable { case turnOn, turnOff, wait, done }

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

public struct ActiveIntent: Sendable {
    private let date = Date()
    private let publish: @MainActor @Sendable ([String: Bool], Date) async -> Void

    public init(_ publish: @escaping @MainActor @Sendable ([String: Bool], Date) async -> Void) {
        self.publish = publish
    }

    @concurrent func record(on: Set<String>, off: Set<String>, engine: ActivationEngine) async {
        var edits = [String: Bool]()
        for path in off.union(on) where engine.isInFontLibrary(path) {
            for face in FontFileReader.faces(atPath: path) {
                let key = SharedActivation.key(face)
                edits[key] = edits[key] == true || on.contains(path)
            }
        }
        if !edits.isEmpty { await publish(edits, date) }
    }
}

extension ActiveFont {
    public struct Match: Sendable {
        public let edits: [ActiveFont]
        public let faces: [LibraryFace]
        public let action: Action
        public var path: String { faces[0].face.path }
    }

    @concurrent public static func matches(_ edits: [ActiveFont], library: Library, versions: SharedVersions,
                                           records: ActivationRecords, engine: ActivationEngine) async -> [Match] {
        let groups = Dictionary(uniqueKeysWithValues: versions.groups.map { ($0.id, $0) })
        var found = [String: [ActiveFont]]()
        for edit in edits {
            guard let paths = library.sharedPaths[edit.style], library.unavailableStyles[edit.style] == nil else { continue }
            let group = groups[edit.style]
            guard let path = edit.path(paths, active: library.activePaths, chosen: group?.chosen?.path),
                  group == nil || group?.chosen != nil || library.activePaths.contains(path),
                  records.unsettled[path] == nil, engine.isInFontLibrary(path) else { continue }
            found[path, default: []].append(edit)
        }
        let faces = Dictionary(grouping: library.versionFaces(at: Set(found.keys)), by: { $0.face.path })
        var matches = [Match]()
        for (path, changes) in found {
            guard let edit = changes.max(by: { $0.stamp < $1.stamp }),
                  let rows = faces[path], !rows.isEmpty, let stamp = library.sharedStamps[path],
                  SharedFontStamp(path, previous: stamp) == stamp,
                  Set(FontFileReader.faces(atPath: path).map(SharedActivation.key)) == library.sharedNames[path],
                  SharedFontStamp(path, previous: stamp) == stamp else { continue }
            let active = engine.isOn(records.office[path]?.path ?? path)
            let action = edit.action(active: active, temporary: records.temporary[path] != nil, blocked: false)
            matches.append(Match(edits: changes, faces: rows, action: action))
        }
        return matches
    }
}
