import Foundation

public actor LibrarySync {
    public enum Problem: Error, Equatable, Sendable {
        case folderMissing
        case otherLibrary
        case noAccess
        case notDownloaded
        case damagedFile
        case cantWrite
        case newerVersion
        case needsJoin
        case largeDeletion(Int)
    }

    public enum Status: Equatable, Sendable {
        case off
        case on
        case problem(Problem)
    }

    public enum Start: Equatable, Sendable {
        case started
        case joins(SyncSession.Differences)
        case failed(Problem)
    }

    public enum Join: Sendable {
        case joined(UserData)
        case failed(Problem)
    }

    public struct Exchange: Sendable {
        public var status: Status
        public var data: UserData?
        public var wrote = false
        public var damaged: [String] = []
        public var notHere: [String] = []
    }

    private struct Seen {
        var stamp: SyncFolder.Stamp
        var library: UUID?
        var isNewer = false
        var name: String?
    }

    private struct Read {
        var library: Set<UUID> = []
        var damaged: [String] = []
        var notHere: [String] = []
        var isEmpty = true
    }

    public private(set) var status = Status.off
    public var otherMacs: [String] {
        let own = stored?.session.device
        return Set(seen.compactMap { key, item in
            key == own.map({ "\($0).\(SyncFolder.fileExtension)" }) ? nil : item.name
        }).sorted()
    }

    public var enabled: Bool { stored?.isOn == true }
    private let support: URL
    private let hardware: String
    private let name: String
    private var stored: StoredSync?
    private var before: (stored: StoredSync?, status: Status)?
    private var recorded: UserData?
    private var isSaved = true

    private var folder: SyncFolder?
    private var seen: [String: Seen] = [:]
    private var there = SyncState()
    private var isExchanged = false

    public init(support: URL, hardware: String, name: String) {
        self.support = support
        self.hardware = hardware
        self.name = name
    }

    // MARK: This Mac

    public func open(_ data: UserData, modified: Date, isWhole: Bool, now: Date = Date()) {
        forgetFolder()
        (before, recorded, isSaved) = (nil, nil, true)
        switch SyncStore.load(for: data, support: support) {
        case .none:
            (stored, status) = (nil, .off)
        case .damaged:
            (stored, status) = (nil, .problem(.needsJoin))
        case .newer:
            (stored, status) = (nil, .problem(.newerVersion))
        case .session(_, var stored):
            if stored.session.checkHardware(hardware) { isSaved = false }
            if !isWhole { (stored.needsJoin, isSaved) = (true, false) }
            self.stored = stored
            if !stored.needsJoin { recordUnlessLarge(data, at: min(modified, now)) }
            save()
            status = !stored.isOn ? .off : stored.needsJoin ? .problem(.needsJoin) : .on
        }
    }

    public func record(_ data: UserData, at date: Date = Date()) {
        guard before == nil, stored?.needsJoin == false, recordUnlessLarge(data, at: date) else { return }
        save()
    }

    @discardableResult
    private func recordUnlessLarge(_ data: UserData, at date: Date) -> Bool {
        guard recorded != data, stored?.session.changes(in: data).isLargeDeletion == false else { return false }
        return recordNow(data, at: date)
    }

    @discardableResult
    private func recordNow(_ data: UserData, at date: Date) -> Bool {
        recorded = data
        guard stored?.session.record(data, at: date) == true else { return false }
        (isSaved, isExchanged) = (false, false)
        return true
    }

    private func save() {
        guard !isSaved, let stored else { return }
        isSaved = SyncStore.save(stored, support: support)
    }

    @discardableResult
    public func stop() -> Bool {
        guard stored != nil else { return true }
        stored?.isOn = false
        isSaved = false
        save()
        guard isSaved else { stored?.isOn = true; return false }
        status = .off
        forgetFolder()
        return true
    }

    // MARK: Turning it on

    public func start(in library: URL, data: UserData, at date: Date = Date()) async -> Start {
        if status == .problem(.newerVersion), stored == nil { return .failed(.newerVersion) }
        forgetFolder()
        guard FileManager.default.fileExists(atPath: library.path) else { return .failed(.folderMissing) }
        let read: Read
        switch await readFolder(in: library) {
        case .success(let found): read = found
        case .failure(.folderMissing): read = Read()
        case .failure(let problem): return .failed(problem)
        }
        guard read.notHere.isEmpty else { return .failed(.notDownloaded) }
        if read.library.isEmpty && !read.damaged.isEmpty { return .failed(.damagedFile) }
        if read.library.count > 1 { return .failed(.otherLibrary) }
        if let stored, !stored.needsJoin {
            if read.isEmpty && stored.hasWritten { return .failed(.folderMissing) }
            if !read.library.isEmpty && read.library != [stored.library] { return .failed(.otherLibrary) }
        }
        if read.isEmpty {
            if status == .problem(.needsJoin) || stored?.needsJoin == true { return .failed(.folderMissing) }
            if stored == nil || stored?.needsJoin == true { stored = StoredSync(library: UUID(), session: SyncSession(hardware: hardware)) }
            recordNow(data, at: date)
            stored?.isOn = true
            stored?.hasWritten = false
            isSaved = false
            save()
            guard isSaved else { self.stored?.isOn = false; return .failed(.cantWrite) }
            status = .on
            return .started
        }
        if let stored, !stored.needsJoin, read.library == [stored.library], !stored.session.changes(in: data).isLargeDeletion {
            recordNow(data, at: date)
            self.stored?.isOn = true
            isSaved = false
            save()
            guard isSaved else { self.stored?.isOn = false; return .failed(.cantWrite) }
            status = .on
            return .started
        }
        guard read.library.count == 1 else { return .failed(.folderMissing) }
        return .joins(SyncSession.differences(joining: there, data: data))
    }

    public func join(in library: URL, data: UserData, prefersOwn: Bool, at date: Date = Date(),
                     appPath: @Sendable (_ bundleID: String, _ name: String) -> String = SyncSession.usualAppPath) async -> Join {
        let read: Read
        switch await readFolder(in: library) {
        case .success(let found): read = found
        case .failure(let problem): return .failed(problem)
        }
        guard read.notHere.isEmpty else { return .failed(.notDownloaded) }
        guard read.library.count == 1, let id = read.library.first else { return .failed(.folderMissing) }
        if let stored, !stored.needsJoin, stored.library != id { return .failed(.otherLibrary) }
        if data.hasSetup, !saveSnapshot(data, at: date) { return .failed(.cantWrite) }
        var joining = StoredSync(library: id, session: stored?.session ?? SyncSession(hardware: hardware))
        let joined = joining.session.join(there, data: data, prefersOwn: prefersOwn, at: date, appPath: appPath)
        guard SyncStore.save(joining, support: support, pending: true) else { return .failed(.cantWrite) }
        before = (stored, status)
        (stored, recorded, isSaved) = (joining, joined, false)
        status = .on
        return .joined(joined)
    }

    private func saveSnapshot(_ data: UserData, at date: Date) -> Bool {
        (try? LibraryBackup.saveSnapshot(data, named: "Before Sync", date: date, in: support.appendingPathComponent("Backups", isDirectory: true))) != nil
    }

    // MARK: Reading and writing

    // When `data` comes back, the library is saved with it first and `commit` called then, or `discard` when it changed meanwhile.
    public func exchange(_ data: UserData, in library: URL, sendsLargeDeletion: Bool = false, at date: Date = Date(),
                         appPath: @Sendable (_ bundleID: String, _ name: String) -> String = SyncSession.usualAppPath) async -> Exchange {
        guard before == nil, let stored, stored.isOn, !stored.needsJoin else { return Exchange(status: status) }
        let changes = recorded == data ? SyncSession.Changes() : stored.session.changes(in: data)
        if changes.isLargeDeletion, !sendsLargeDeletion {
            status = .problem(.largeDeletion(max(changes.removed, changes.removedMembers)))
            return Exchange(status: status)
        }
        if changes.hasChanges { recordNow(data, at: date) }
        save()

        guard isSaved else { return failed(.cantWrite) }
        let read: Read
        switch await readFolder(in: library) {
        case .success(let found): read = found
        case .failure(let problem): return failed(problem)
        }
        guard self.stored?.isOn == true, before == nil, var next = self.stored else { return Exchange(status: status) }
        guard !read.isEmpty || !next.hasWritten else { return failed(.folderMissing) }
        guard read.library.isEmpty || read.library == [next.library] else { return failed(.otherLibrary) }

        let fileName = "\(next.session.device).\(SyncFolder.fileExtension)"
        if isExchanged, seen[fileName]?.library != nil {
            status = .on
            return Exchange(status: .on, damaged: read.damaged, notHere: read.notHere)
        }
        let arrived = next.session.sync(data, with: [there], at: date, appPath: appPath)
        var exchange = Exchange(status: .on, damaged: read.damaged, notHere: read.notHere)
        if arrived != data {
            if self.stored!.session.changes(in: arrived).isLargeDeletion, !saveSnapshot(data, at: date) { return failed(.cantWrite) }
            guard SyncStore.save(next, support: support, pending: true) else { return failed(.cantWrite) }
            before = (self.stored, status)
            exchange.data = arrived
        }
        if there != next.session.state || seen[fileName]?.library == nil, let folder {
            let file = SyncFile(library: next.library, device: next.session.device, name: name, state: next.session.state, dataVersion: arrived.savedVersion)
            if folder.write(file, as: fileName) {
                exchange.wrote = true
                next.hasWritten = true
                there = next.session.state
                seen[fileName] = folder.stamp(fileName).map { Seen(stamp: $0, library: next.library) }
            } else {
                exchange.status = .problem(.cantWrite)
            }
        }
        (self.stored, recorded, isSaved, isExchanged) = (next, arrived, false, exchange.status == .on)
        if exchange.data == nil { save() } else { SyncStore.save(next, support: support, pending: true) }
        status = exchange.status
        return exchange
    }

    private func failed(_ problem: Problem) -> Exchange {
        status = .problem(problem)
        return Exchange(status: status)
    }

    public func commit() {
        guard before != nil else { return }
        before = nil
        save()
    }

    public func discard() {
        guard let before else { return }
        (stored, recorded, isSaved) = (before.stored, nil, false)
        status = before.status
        self.before = nil
        SyncStore.removePending(support: support)
        forgetFolder()
    }

    private func forgetFolder() {
        folder = nil
        seen = [:]
        there = SyncState()
        isExchanged = false
    }

    public func checkFolder(_ library: URL) async -> Problem? {
        defer { forgetFolder() }
        switch await readFolder(in: library) {
        case .failure(let problem): return problem
        case .success(let read):
            guard let stored, !read.library.isEmpty else { return .folderMissing }
            return read.library == [stored.library] ? nil : .otherLibrary
        }
    }

    private func readFolder(in library: URL) async -> Result<Read, Problem> {
        let folder = SyncFolder(library: library)
        if self.folder?.url != folder.url { forgetFolder() }
        self.folder = folder
        let names: [String]
        do {
            names = try folder.names()
        } catch {
            forgetFolder()
            guard error == .missing else { return .failure(.noAccess) }
            return stored?.hasWritten == true || stored == nil ? .failure(.folderMissing) : readNothing(folder)
        }
        // What only a file held that's gone now has to be written again.
        if !Set(seen.keys).isSubset(of: names) { (seen, there, isExchanged) = ([:], SyncState(), false) }
        var read = Read(isEmpty: names.isEmpty)
        for name in names {
            guard let stamp = folder.stamp(name) else { return .failure(.noAccess) }
            if seen[name]?.stamp != stamp {
                isExchanged = false
                switch await folder.read(name) {
                case .file(let file):
                    there.merge(file.state)
                    seen[name] = Seen(stamp: stamp, library: file.library, name: file.name)
                case .damaged: seen[name] = Seen(stamp: stamp)
                case .newer: seen[name] = Seen(stamp: stamp, isNewer: true)
                case .notHere:
                    seen[name] = nil
                    read.notHere.append(name)
                    continue
                }
            }
            if let library = seen[name]?.library { read.library.insert(library) } else { read.damaged.append(name) }
        }
        guard !names.contains(where: { seen[$0]?.isNewer == true }) else { return .failure(.newerVersion) }
        return .success(read)
    }

    private func readNothing(_ folder: SyncFolder) -> Result<Read, Problem> {
        self.folder = folder
        return .success(Read())
    }
}
