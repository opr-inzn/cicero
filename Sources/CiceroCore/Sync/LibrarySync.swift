import Foundation
import os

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
        case removed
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

    public struct Review: Equatable, Sendable {
        let states: [String: SyncState]
        let libraries: [String: UUID]
        let removed: Set<String>
    }

    func review(_ data: UserData) -> Review {
        Review(states: seen.compactMapValues(\.state), libraries: seen.compactMapValues(\.library),
               removed: stored?.session.removedKeys(in: data) ?? [])
    }

    func review(_ data: UserData, in library: URL) async -> Review {
        _ = await readFolder(in: library, current: data.fontLibrary?.url)
        return review(data)
    }

    public enum Join: Sendable {
        case changed
        case joined(UserData)
        case failed(Problem)
    }

    public struct Exchange: Sendable {
        public var status: Status
        public var data: UserData?
        public var wrote = false
        var deferred = false
        var recovered = false
        public var damaged: [String] = []
        public var notHere: [String] = []
    }

    private struct Seen {
        var stamp: SyncFolder.Stamp
        var file: SyncFile?
        var name: String?
        var changed: Date?
        var library: UUID? { file?.library }
        var unreadable: (SyncFolder.Header, SyncFile.Failure)?
        var ignored = false
        var accepted: [String: SyncEntry]?
        var state: SyncState? {
            guard !ignored, var state = file?.state else { return nil }
            if let accepted {
                for (key, entry) in state.entries where key.text.hasPrefix("removed/") && accepted[String(key.text.dropFirst(8))] != entry {
                    state.entries[key] = nil
                }
            }
            return state
        }

        func needsCheckIn(at date: Date?) -> Bool {
            guard let date, let file, !stamp.onlineOnly else { return false }
            let last = file.checkedIn ?? Date(timeIntervalSince1970: stamp.modified)
            return date.timeIntervalSince(last) + stamp.modified.ulp >= 86_400
        }

        var nextDownload: ContinuousClock.Instant?
        var delay = 10
    }

    private struct Read {
        var library: Set<UUID> = []
        var damaged: [String] = []
        var notHere: [String] = []
        var isEmpty = true
    }

    public private(set) var status = Status.off
    public struct Mac: Identifiable, Equatable, Sendable {
        public let id: String
        public let name: String
        public let changed: Date?
        public let device: String
    }

    var computers: [Mac] {
        var newest = [String: Mac]()
        for (key, item) in seen {
            guard let device = item.file?.device, device != stored?.session.device, !item.ignored,
                  item.library == stored?.library, let name = item.name else { continue }
            if let old = newest[device], (old.changed ?? .distantPast, old.id) >= (item.changed ?? .distantPast, key) { continue }
            newest[device] = Mac(id: key, name: name, changed: item.changed, device: device)
        }
        return newest.values.sorted { ($0.name, $0.id) < ($1.name, $1.id) }
    }

    public var otherMacs: [String] { computers.map(\.name) }

    var pendingUpload: UUID? { stored?.pendingUpload }

    var requiresConfirmation: Bool { stored?.needsUploadConfirmation == true }

    func waitForUpload(_ id: UUID) {
        guard stored?.pendingUpload == id, !requiresConfirmation else { return }
        stored?.needsUploadConfirmation = true
        before?.stored?.needsUploadConfirmation = true
        isSaved = false
        if before == nil { save() }
    }

    func confirmUpload(_ id: UUID) {
        guard before == nil, stored?.pendingUpload == id else { return }
        stored?.pendingUpload = nil
        stored?.needsUploadConfirmation = nil
        isSaved = false
        save()
    }

    func uploadFile(in library: URL) -> URL? {
        guard let stored, stored.isOn else { return nil }
        return SyncFolder(library: library).url.appendingPathComponent(stored.session.device + "." + SyncFolder.fileExtension)
    }

    public var ownFile: String? {
        guard let stored, stored.hasWritten, UUID(uuidString: stored.session.device) != nil else { return nil }
        return stored.session.device + "." + SyncFolder.fileExtension
    }

    public func ownFile(in folder: URL) -> String? { stored?.ownFile(in: folder) }

    public var hasRecord: Bool { stored != nil }
    public var deviceID: String? { stored?.session.device }
    private var returning: StoredSync?
    public private(set) var unreadableHistory = false

    private func clearHistory() {
        removalNotice = false
        returning = nil
        unreadableHistory = false
        SyncStore.forgetHistory(support)
    }
    public var libraryID: UUID? { stored?.library ?? returning?.library }
    public var removalRoot: String? { stored?.removedHere == true ? stored?.lastFolder : nil }
    public private(set) var removalNotice = false
    public private(set) var missingOnRemoval = 0
    private var freshActive = false
    public var enabled: Bool { stored?.isOn == true }
    private let support: URL
    private let hardware: String
    private let name: String
    private let clickClock = OSAllocatedUnfairLock<SyncStamp?>(initialState: nil)
    private var stored: StoredSync? {
        didSet {
            let clock = stored?.session.activeClock
            clickClock.withLock { old in
                if let old, let clock, old.device == clock.device, old >= clock { return }
                old = clock
            }
        }
    }

    nonisolated public func reserveActive(at date: Date) -> SyncStamp? {
        clickClock.withLock { clock in
            clock = clock?.reserving(at: date)
            return clock
        }
    }

    var activeSession: SyncSession? { stored?.session }

    func acceptsActive(_ click: ActiveClick) -> Bool {
        stored?.session.accepts(click) == true
    }
    private var leavingStatus: Status?
    private var before: (stored: StoredSync?, status: Status)?
    private var recorded: UserData?
    public private(set) var heldDate: Date?
    private var isSaved = true

    private var folder: SyncFolder?
    private var seen: [String: Seen] = [:]
    private var there = SyncState()
    private var isExchanged = false
    private var generation = 0
    private var snapshot: URL?
    private var originCache: (library: UUID, hashes: Set<String>)?
    public private(set) var removals: [String: Int] = [:]
    public func removals(in data: UserData) -> [String: Int] { stored?.session.removals(in: data, excluding: stored?.heldRemovals ?? []) ?? [:] }
    public var groups: [UUID: [String]] {
        var groups: [UUID: [String]] = [:]
        for (file, item) in seen {
            if let id = item.library, let name = item.name, file != stored.map({ "\($0.session.device).cicerosync" }) {
                groups[id, default: []].append(name)
            }
        }
        return groups
    }

    public func damageID(_ file: String) -> String? {
        guard let stamp = seen[file]?.stamp, folder?.stamp(file) == stamp else { return nil }
        return "\(file):\(stamp.file):\(stamp.modified):\(stamp.size)"
    }

    public var damagedFiles: [String] { seen.filter { !$0.value.ignored && $0.value.library == nil }.keys.sorted() }

    public func damagedName(_ file: String) -> String? { seen[file]?.name }


    private func advance() -> Int {
        generation &+= 1
        return generation
    }

    public init(support: URL, hardware: String, name: String) {
        self.support = support
        self.hardware = hardware
        self.name = name
    }

    // MARK: This Mac

    public func open(_ data: UserData, modified: Date, isWhole: Bool, expectsRecord: Bool = false, now: Date = Date()) {
        forgetFolder()
        generation &+= 1
        leavingStatus = nil
        (before, recorded, isSaved) = (nil, nil, true)
        heldDate = nil
        removalNotice = false
        returning = nil
        unreadableHistory = false
        switch SyncStore.load(for: data, support: support) {
        case .none:
            if isWhole { returning = SyncStore.history(support) }
            if returning?.session.checkHardware(hardware) == true { returning?.released = nil }
            unreadableHistory = returning == nil && SyncStore.hasHistory(support)
            (stored, status) = (nil, expectsRecord ? .problem(.needsJoin) : .off)
        case .damaged:
            (stored, status) = (nil, .problem(.needsJoin))
        case .newer:
            (stored, status) = (nil, .problem(.newerVersion))
        case .session(_, var stored):
            if let notice = stored.removalNotice {
                if isWhole && stored.needsJoin {
                    if stored.session.checkHardware(hardware) { stored.released = nil }
                    returning = stored
                }
                missingOnRemoval = stored.missingOnRemoval ?? 0
                removalNotice = notice
                (self.stored, status) = (nil, .off)
                return
            }
            if stored.session.checkHardware(hardware) { stored.released = nil; isSaved = false }
            if !isWhole { (stored.needsJoin, isSaved) = (true, false) }
            self.stored = stored
            if !stored.needsJoin {
                let date = min(SyncStore.quitDate(support) ?? modified, now)
                if stored.needsReview(data) { heldDate = date; pause(data) }
                else { recordNow(data, at: date) }
            }
            save()
            if isSaved && heldDate == nil { SyncStore.forgetEdit(support) }
            status = stored.removedHere == true ? .problem(.removed) : !stored.isOn ? .off : stored.needsJoin ? .problem(.needsJoin) : .on
        }
    }

    @discardableResult
    public func record(_ data: UserData, at date: Date = Date()) -> Bool {
        generation &+= 1
        guard before == nil, stored?.needsJoin == false else { return false }
        recordUnlessLarge(data, at: date)
        save()
        return isSaved && recorded == data
    }

    private func pause(_ data: UserData) {
        guard let keys = stored?.session.removedKeys(in: data), keys != stored?.pausedRemovals else { return }
        stored?.pausedRemovals = keys
        isSaved = false
        save()
    }

    @discardableResult
    private func recordUnlessLarge(_ data: UserData, at date: Date) -> Bool {
        guard recorded != data, let stored else { return false }
        if stored.needsReview(data) { pause(data); return false }
        return recordNow(data, at: date)
    }

    @discardableResult
    private func recordNow(_ data: UserData, at date: Date) -> Bool {
        if stored?.pausedRemovals != nil { stored?.pausedRemovals = nil; isSaved = false }
        recorded = data
        let held = stored?.heldRemovals ?? []
        guard stored?.session.record(data, at: date, keepingRemoved: held) == true else { return false }
        (isSaved, isExchanged) = (false, false)
        return true
    }

    private func save() {
        guard !isSaved, let stored else { return }
        isSaved = SyncStore.save(stored, support: support)
        if isSaved, heldDate != nil, recorded != nil {
            heldDate = nil
            SyncStore.forgetEdit(support)
        }
    }

    public var omissions: [String: Data] { stored?.omittedFonts ?? [:] }

    public func pruneOmissions(keeping paths: Set<String>, library: UUID) {
        guard !omissions.isEmpty else { return }
        let kept = omissions.filter { paths.contains($0.key) || FileManager.default.fileExists(atPath: $0.key) }
        if kept.count != omissions.count { _ = rememberOmissions(kept, library: library) }
    }

    public func rememberOmissions(_ fonts: [String: Data], library: UUID) -> Bool {
        guard var next = stored, next.isOn, next.library == library, before == nil else { return false }
        if omissions == fonts { return true }
        next.omittedFonts = fonts.isEmpty ? nil : fonts
        guard SyncStore.save(next, support: support) else { return false }
        stored = next
        return true
    }

    @discardableResult
    public func rememberFolder(_ library: URL) -> Bool {
        guard stored?.isOn == true, before == nil else { return false }
        if stored?.lastFolder != library.path {
            stored?.lastFolder = library.path
            isSaved = false
        }
        save()
        return isSaved
    }

    @discardableResult
    public func stop(replacing: Bool = false, leavingFrom: String? = nil, folder: String? = nil) -> Bool {
        generation &+= 1
        guard before == nil else { return false }
        guard let old = stored, old.isOn || replacing else { return true }
        if let leavingFrom {
            var next = old
            next.isOn = false
            next.leavingFrom = leavingFrom
            guard SyncStore.save(next, support: support) else { return false }
            leavingStatus = status
            stored = next
            isSaved = true
            status = .off
            return true
        }
        if replacing { stored?.needsJoin = true }
        stored?.lastFolder = folder ?? old.lastFolder ?? recorded?.fontLibrary?.path
        stored?.heldRemovals = nil
        stored?.omittedFonts = nil
        stored?.isOn = false
        stored?.resetActive()
        stored?.leavingFrom = nil
        isSaved = false
        save()
        guard isSaved else { stored = old; return false }
        if old.heldRemovals != nil { recorded = nil }
        forgetFolder()
        status = .off
        return true
    }

    func cancelLeaving() {
        guard stored?.leavingFrom != nil else { return }
        stored?.leavingFrom = nil
        stored?.isOn = true
        status = leavingStatus ?? .on
        leavingStatus = nil
        isSaved = false
        save()
    }

    public func finishLeaving(retire: Bool = true) {
        guard let old = stored, let path = old.leavingFrom else { return }
        leavingStatus = nil
        forgetFolder()
        if old.heldRemovals != nil { recorded = nil }
        stored?.heldRemovals = nil
        stored?.omittedFonts = nil
        stored?.lastFolder = path
        stored?.removedHere = nil
        stored?.resetActive()
        stored?.leavingFrom = nil
        isSaved = false
        save()
        if isSaved && retire && old.removedHere != true { SyncFolder(library: URL(fileURLWithPath: path)).retire(old) }
    }

    public func fresh(in library: URL, data: UserData, departing: URL? = nil, omitting: [String: Data] = [:], at date: Date = Date()) async -> Start {
        guard before == nil, status != .problem(.newerVersion) else { return .failed(.newerVersion) }
        let token = advance()
        forgetFolder()
        let result = await readFolder(in: library, current: data.fontLibrary?.url)
        guard generation == token else { return .failed(.noAccess) }
        let folder = SyncFolder(library: library)
        switch result {
        case .success(let read):
            guard read.notHere.isEmpty else { return .failed(.notDownloaded) }
            guard read.library.isEmpty else { return .failed(.otherLibrary) }
        case .failure(.folderMissing): break
        case .failure(let issue): return .failed(issue)
        }
        guard FileManager.default.fileExists(atPath: library.path) else { return .failed(.folderMissing) }
        if departing != nil && (stored?.isOn == true || !seen.isEmpty) { return .failed(.otherLibrary) }
        var fresh = StoredSync(library: UUID(), session: SyncSession(hardware: hardware))
        if !omitting.isEmpty { fresh.omittedFonts = omitting }
        fresh.lastFolder = library.path
        fresh.session.record(data, at: date)
        if !seen.isEmpty {
            guard (try? folder.names()) == seen.keys.sorted(), seen.allSatisfy({ folder.stamp($0.key) == $0.value.stamp }) else { return .failed(.notDownloaded) }
            let file = SyncFile(library: fresh.library, device: fresh.session.device, name: name, state: fresh.session.state)
            fresh.pendingUpload = UUID()
            guard SyncStore.save(fresh, support: support, pending: true) else { return .failed(.cantWrite) }
            guard await folder.replace(file, as: fresh.session.device + ".cicerosync", expected: nil, create: false) != nil, generation == token else { return .failed(.cantWrite) }
            fresh.hasWritten = true
        }
        guard SyncStore.save(fresh, support: support) else { return .failed(.cantWrite) }
        forgetFolder()
        heldDate = nil
        SyncStore.forgetEdit(support)
        if let departing, let old = stored, departing.resolvingSymlinksInPath().path != library.resolvingSymlinksInPath().path {
            SyncFolder(library: departing).retire(old)
        }
        clearHistory()
        (stored, recorded, isSaved, status) = (fresh, data, true, .on)
        return .started
    }

    public func recover(_ data: UserData, in library: URL, reviewing: Bool = true, expected: Review? = nil, at date: Date = Date(), appPath: @Sendable (String, String) -> String) async -> Join {
        guard before == nil, var old = stored, !old.needsJoin else { return .failed(.needsJoin) }
        let token = advance()
        let read = await readFolder(in: library, current: data.fontLibrary?.url)
        guard token == generation else { return .failed(.notDownloaded) }
        let files: Read
        switch read {
        case .failure(let problem):
            if problem == .removed { return .failed(problem) }
            if let expected, expected.removed == old.session.removedKeys(in: data) {
                old.heldRemovals = expected.removed
                old.pausedRemovals = nil
                stored = old
                isSaved = false
                recordNow(data, at: date)
                save()
            }
            return .failed(problem)
        case .success(let result): files = result
        }
        guard files.notHere.isEmpty else { return .failed(.notDownloaded) }
        if files.library.isEmpty && !files.damaged.isEmpty { return .failed(.damagedFile) }
        if files.isEmpty && old.hasWritten { return .failed(.folderMissing) }
        guard files.library == [old.library] || files.isEmpty && !old.hasWritten else { return .failed(.otherLibrary) }
        if let expected, expected != review(data) { return .changed }
        if reviewing || old.heldRemovals == nil {
            old.heldRemovals = old.session.removedKeys(in: data)
            stored = old
            isSaved = false
        }
        recordNow(data, at: date)
        guard let current = stored else { return .failed(.needsJoin) }
        old = current
        save()
        guard isSaved else { return .failed(.cantWrite) }
        var recovering = old
        recovering.heldRemovals = nil
        let restored = recovering.session.recover(data, keeping: old.heldRemovals ?? [], from: there, at: date, appPath: appPath)
        return stage(data, joining: recovering, joined: restored, date: date)
    }

    // MARK: Turning it on

    public func start(in library: URL, data: UserData, replacingLibrary: Bool = false, selected: UUID? = nil, omitting: [String: Data] = [:], at date: Date = Date()) async -> Start {
        guard removalRoot == nil else { return .failed(.removed) }
        guard before == nil else { return .failed(.cantWrite) }
        if status == .problem(.newerVersion), stored == nil { return .failed(.newerVersion) }
        let token = advance()
        forgetFolder()
        do {
            _ = try FileManager.default.attributesOfItem(atPath: library.path)
        } catch CocoaError.fileReadNoSuchFile {
            return .failed(.folderMissing)
        } catch CocoaError.fileNoSuchFile {
            return .failed(.folderMissing)
        } catch {
            return .failed(.noAccess)
        }
        let result = await readFolder(in: library, current: data.fontLibrary?.url)
        guard generation == token else { return .failed(.noAccess) }
        let read: Read
        switch result {
        case .success(let found): read = found
        case .failure(.folderMissing): read = Read()
        case .failure(let problem): return .failed(problem)
        }
        guard read.notHere.isEmpty else { return .failed(.notDownloaded) }
        if read.library.isEmpty && !read.damaged.isEmpty { return .failed(.damagedFile) }
        if let stored = stored ?? returning, (replacingLibrary && !stored.needsJoin || returning != nil), read.library.contains(stored.library),
           selected.map({ $0 == stored.library }) ?? (read.library.count == 1) {
            return .joins(SyncSession.Differences())
        }
        if let selected, replacingLibrary {
            guard read.library.contains(selected) else { return .failed(.otherLibrary) }
            return .joins(SyncSession.differences(joining: combined(selected), data: data))
        }
        if read.library.count > 1 { return .failed(.otherLibrary) }
        if replacingLibrary {
            guard read.library.count == 1 else { return .failed(.folderMissing) }
            return .joins(SyncSession.differences(joining: there, data: data))
        }
        if let stored, !stored.needsJoin {
            if read.isEmpty && stored.hasWritten { return .failed(.folderMissing) }
            if !read.library.isEmpty && read.library != [stored.library] { return .failed(.otherLibrary) }
        }
        if read.isEmpty {
            if status == .problem(.needsJoin) || stored?.needsJoin == true { return .failed(.folderMissing) }
            if stored == nil { stored = StoredSync(library: UUID(), session: SyncSession(hardware: hardware)) }
            recordUnlessLarge(data, at: date)
            stored?.lastFolder = library.path
            stored?.resetActive()
            stored?.isOn = true
            stored?.hasWritten = false
            if !omitting.isEmpty { stored?.omittedFonts = omitting }
            isSaved = false
            save()
            guard isSaved else { self.stored?.isOn = false; return .failed(.cantWrite) }
            clearHistory()
            status = .on
            return .started
        }
        if let stored, !stored.needsJoin, read.library == [stored.library], stored.heldRemovals != nil || !stored.isOn || !stored.session.changes(in: data).isLargeDeletion {
            if !stored.isOn, !saveSnapshot(data, at: date) { return .failed(.cantWrite) }
            snapshot = nil
            recordUnlessLarge(data, at: date)
            self.stored?.lastFolder = library.path
            if !stored.isOn { self.stored?.resetActive() }
            self.stored?.isOn = true
            isSaved = false
            save()
            guard isSaved else { self.stored?.isOn = false; return .failed(.cantWrite) }
            clearHistory()
            status = .on
            return .started
        }
        guard read.library.count == 1 else { return .failed(.folderMissing) }
        return .joins(SyncSession.differences(joining: there, data: data))
    }

    public func join(in library: URL, data: UserData, prefersOwn: Bool, replacingLibrary: Bool = false, selected: UUID? = nil, expected: Review? = nil, at date: Date = Date(),
                     appPath: @Sendable (_ bundleID: String, _ name: String) -> String = SyncSession.usualAppPath) async -> Join {
        guard removalRoot == nil else { return .failed(.removed) }
        guard before == nil else { return .failed(.cantWrite) }
        if status == .problem(.newerVersion), stored == nil { return .failed(.newerVersion) }
        let token = advance()
        let result = await readFolder(in: library, current: data.fontLibrary?.url)
        guard generation == token else { return .failed(.noAccess) }
        let read: Read
        switch result {
        case .success(let found): read = found
        case .failure(let problem): return .failed(problem)
        }
        guard read.notHere.isEmpty else { return .failed(.notDownloaded) }
        guard let id = selected ?? read.library.first, read.library.contains(id), read.library.count == 1 || selected != nil else { return .failed(.otherLibrary) }
        if !replacingLibrary, let stored, !stored.needsJoin, stored.library != id { return .failed(.otherLibrary) }
        if let expected, expected != review(data) { return .changed }
        let state = selected == nil ? there : combined(id)
        if var previous = stored ?? returning, (replacingLibrary && !previous.needsJoin || returning != nil), previous.library == id {
            previous.needsJoin = false
            previous.removalNotice = nil
            previous.missingOnRemoval = nil
            previous.lastFolder = library.path
            if !previous.isOn { previous.resetActive() }
            previous.isOn = true
            previous.chosenLibrary = groups.count > 1 ? id : nil
            let wait = previous.heldRemovals != nil || previous.needsReview(data)
            if wait && previous.heldRemovals == nil { previous.pausedRemovals = previous.session.removedKeys(in: data) }
            let resumed = wait ? data : previous.session.sync(data, with: [state], at: date, appPath: appPath)
            return stage(data, joining: previous, joined: resumed, date: date)
        }
        return stage(data, in: library, id: id, state: state, prefersOwn: prefersOwn, written: true, date: date, appPath: appPath)
    }

    private func combined(_ id: UUID) -> SyncState {
        var state = SyncState()
        for item in seen.values where item.library == id {
            if let part = item.state { state.merge(part) }
        }
        return state
    }

    private func stage(_ data: UserData, in library: URL, id: UUID, state: SyncState, prefersOwn: Bool, written: Bool, date: Date, appPath: @Sendable (String, String) -> String) -> Join {
        var joining = StoredSync(library: id, session: stored?.session ?? SyncSession(hardware: hardware))
        if stored?.removedHere == true || state.removed(joining.session.device) { joining.session = SyncSession(hardware: hardware) }
        joining.activeDisabled = stored?.activeDisabled
        joining.lastFolder = library.path
        joining.hasWritten = written
        joining.chosenLibrary = groups.count > 1 ? id : nil
        let joined = joining.session.join(state, data: data, prefersOwn: prefersOwn, at: date, appPath: appPath)
        return stage(data, joining: joining, joined: joined, date: date)
    }

    private func stage(_ data: UserData, joining: StoredSync, joined: UserData, date: Date) -> Join {
        var joined = joined, joining = joining
        joining.syncCommit = UUID()
        joined.syncCommit = joining.syncCommit
        if data.hasSetup || stored?.isOn == false, !saveSnapshot(data, at: date) { return .failed(.cantWrite) }
        guard SyncStore.save(joining, support: support, pending: true) else { removeSnapshot(); return .failed(.cantWrite) }
        before = (stored, status)
        (stored, recorded, isSaved) = (joining, joined, false)
        forgetFolder()
        status = .on
        return .joined(joined)
    }

    private func removeSnapshot() {
        if let snapshot { try? FileManager.default.removeItem(at: snapshot) }
        snapshot = nil
    }

    private func saveSnapshot(_ data: UserData, at date: Date) -> Bool {
        if snapshot != nil { return true }
        snapshot = try? LibraryBackup.saveSnapshot(data, named: "Before Sync \(UUID().uuidString.prefix(6))", date: date, in: support.appendingPathComponent("Backups", isDirectory: true))
        return snapshot != nil
    }

    // MARK: Reading and writing

    // When `data` comes back, the library is saved with it first and `commit` called then, or `discard` when it changed meanwhile.
    public func exchange(_ data: UserData, in library: URL, canApply: Bool = true, sendsLargeDeletion: Bool = false, expected: Review? = nil, at date: Date = Date(),
                         checkInAt: Date? = nil, appPath: @Sendable (_ bundleID: String, _ name: String) -> String = SyncSession.usualAppPath) async -> Exchange {
        let token = advance()
        guard before == nil, let stored, stored.isOn, !stored.needsJoin else { return Exchange(status: status) }
        freshActive = false
        let changes = recorded == data && stored.pausedRemovals == nil ? SyncSession.Changes() : stored.session.changes(in: data, excluding: stored.heldRemovals ?? [])
        var inspected: Result<Read, Problem>?
        if expected != nil || changes.isLargeDeletion || stored.pausedRemovals != nil {
            inspected = await readFolder(in: library)
            if case .failure(.removed) = inspected { return failed(.removed) }
            guard token == generation else { return Exchange(status: status) }
            if expected != nil {
                if case .failure(let issue) = inspected { return failed(issue) }
                if case .success(let read) = inspected {
                    guard read.notHere.isEmpty else { return failed(.notDownloaded) }
                    guard !read.isEmpty || !stored.hasWritten else { return failed(.folderMissing) }
                    guard read.library.isEmpty || read.library == [stored.library] else { return failed(.otherLibrary) }
                }
            }
        }
        let stale = expected.map { $0 != review(data) } ?? false
        if stale || !sendsLargeDeletion && (changes.isLargeDeletion || stored.pausedRemovals != nil && stored.needsReview(data)) {
            pause(data)
            removals = stored.session.removals(in: data, excluding: stored.heldRemovals ?? [])
            status = .problem(.largeDeletion(max(changes.removed, changes.removedMembers)))
            return Exchange(status: status)
        }
        if stored.heldRemovals != nil {
            guard canApply else { return Exchange(status: .on, deferred: true) }
            switch await recover(data, in: library, reviewing: false, at: date, appPath: appPath) {
            case .failed(let issue): return failed(issue)
            case .changed: return failed(.notDownloaded)
            case .joined(let joined): return Exchange(status: .on, data: joined, recovered: true)
            }
        }
        if changes.hasChanges || stored.pausedRemovals != nil { recordNow(data, at: date) }
        save()

        guard isSaved else { return failed(.cantWrite) }
        let result = if let inspected { inspected } else { await readFolder(in: library) }
        guard generation == token else { return Exchange(status: status) }
        let read: Read
        switch result {
        case .success(let found): read = found
        case .failure(let problem): return failed(problem)
        }
        guard self.stored?.isOn == true, before == nil, var next = self.stored else { return Exchange(status: status) }
        next.lastFolder = library.path
        guard !read.isEmpty || !next.hasWritten else { return failed(.folderMissing) }
        guard read.library.isEmpty || read.library == [next.library] else { return failed(.otherLibrary) }

        let fileName = "\(next.session.device).\(SyncFolder.fileExtension)"
        if read.notHere.contains(fileName) || read.library.isEmpty && !read.notHere.isEmpty { return failed(.notDownloaded) }
        if read.library.isEmpty && read.damaged.contains(where: { $0 != fileName }) { return failed(.damagedFile) }
        let due = seen[fileName]?.needsCheckIn(at: checkInAt) == true
        let baseline = next.followsActive && next.seenActive == nil && read.notHere.isEmpty
        if isExchanged, !baseline, !due, seen[fileName]?.library == next.library {
            freshActive = read.notHere.isEmpty
            status = .on
            return Exchange(status: .on, damaged: read.damaged, notHere: read.notHere)
        }
        var arrived = next.session.sync(data, with: [there], at: date, appPath: appPath)
        var exchange = Exchange(status: .on, damaged: read.damaged, notHere: read.notHere)
        if arrived != data && !canApply {
            next.session = self.stored!.session
            next.session.receiveLater(there)
            exchange.deferred = true
            arrived = data
        }
        if baseline && !exchange.deferred {
            next.baselineActive()
            next.damagedBaseline = Set(read.damaged)
        } else if let damaged = next.damagedBaseline, !damaged.isEmpty, !exchange.deferred {
            for name in damaged {
                guard let file = seen[name]?.file, file.library == next.library else { continue }
                for edit in file.state.activeFonts where edit.stamp.device == file.device && next.session.state.entries[SyncKey(text: "active/" + edit.style)]?.stamp == edit.stamp {
                    next.seenActive?[edit.style] = edit.stamp
                }
                next.damagedBaseline?.remove(name)
            }
        }
        if next.followsActive, !exchange.deferred, read.notHere.isEmpty {
            next.rememberQuestion(enabled: data.asksBeforeActivatingMany)
        }
        let publish = there != next.session.state || seen[fileName]?.library != next.library
        if !publish, due, let folder, let own = seen[fileName], var file = own.file,
           file.device == next.session.device, !Task.isCancelled {
            file.checkedIn = checkInAt
            let written = await folder.replace(file, as: fileName, expected: own.stamp, create: false)
            guard generation == token else { return Exchange(status: status) }
            guard let written else { return failed(.cantWrite) }
            seen[fileName] = Seen(stamp: written, file: file, name: file.name)
        }
        if publish, var saved = self.stored {
            let id = UUID()
            saved.pendingUpload = id
            saved.needsUploadConfirmation = nil
            guard SyncStore.save(saved, support: support) else { return failed(.cantWrite) }
            self.stored = saved
            next.pendingUpload = id
            next.needsUploadConfirmation = nil
        }
        if arrived != data {
            if self.stored!.session.changes(in: arrived).isLargeDeletion, !saveSnapshot(data, at: date) { return failed(.cantWrite) }
            next.syncCommit = UUID()
            arrived.syncCommit = next.syncCommit
            guard SyncStore.save(next, support: support, pending: true) else { removeSnapshot(); return failed(.cantWrite) }
            before = (self.stored, status)
            exchange.data = arrived
        }
        if publish, let folder {
            let file = SyncFile(library: next.library, device: next.session.device, name: name, state: next.session.state)
            let started = ContinuousClock.now
            let written = await folder.replace(file, as: fileName, expected: seen[fileName]?.stamp, create: !next.hasWritten)
            guard generation == token else { return Exchange(status: status) }
            if let written {
                let elapsed = started.duration(to: .now).description
                Signposts.sync.notice("Sync file written in \(elapsed, privacy: .public)")
                exchange.wrote = true
                next.hasWritten = true
                if before != nil {
                    before?.stored?.hasWritten = true
                    before?.stored?.session.receiveLater(there)
                }
                there = next.session.state
                seen[fileName] = Seen(stamp: written, file: file, name: file.name)
            } else {
                exchange.status = .problem(.cantWrite)
            }
        }
        (self.stored, recorded, isSaved, isExchanged) = (next, arrived, false, exchange.status == .on && !exchange.deferred)
        if exchange.data == nil {
            save()
            if !isSaved { exchange.status = .problem(.cantWrite) }
        } else if !SyncStore.save(next, support: support, pending: true) {
            exchange.status = .problem(.cantWrite)
        }
        freshActive = exchange.status == .on && !exchange.deferred && read.notHere.isEmpty
        status = exchange.status
        return exchange
    }

    private func failed(_ problem: Problem) -> Exchange {
        status = .problem(problem)
        return Exchange(status: status)
    }

    @discardableResult
    public func commit(leaving: URL? = nil) -> Bool {
        generation &+= 1
        save()
        guard isSaved else { return false }
        if enabled && (returning != nil || removalNotice || unreadableHistory) { clearHistory() }
        if let leaving, let old = before?.stored, old.removedHere != true, old.library != stored?.library {
            SyncFolder(library: leaving).retire(old)
        }
        before = nil
        snapshot = nil
        return true
    }

    public func discard() {
        generation &+= 1
        guard let before else { return }
        (stored, recorded, isSaved) = (before.stored, nil, false)
        status = before.status
        self.before = nil
        removeSnapshot()
        save()
        SyncStore.removePending(support: support)
        forgetFolder()
    }

    private func forgetFolder() {
        freshActive = false
        folder = nil
        seen = [:]
        there = SyncState()
        isExchanged = false
    }

    public func filesChanged() -> Bool {
        guard let folder, (try? folder.names()) == seen.keys.sorted() else { return true }
        return seen.contains { name, item in
            guard let stamp = folder.stamp(name) else { return true }
            return needsRead(name, stamp, item)
        }
    }

    private func needsRead(_ name: String, _ stamp: SyncFolder.Stamp, _ cached: Seen?) -> Bool {
        guard let cached, stamp.sameVersion(as: cached.stamp) else { return true }
        guard stamp.onlineOnly else { return false }
        if name == ownFile, cached.library == stored?.library, cached.state != nil { return false }
        return cached.nextDownload.map { $0 <= .now } ?? true
    }

    public func checkFolder(_ library: URL) async -> Problem? {
        let token = advance()
        let result = await readFolder(in: library)
        guard generation == token else { return .noAccess }
        defer { forgetFolder() }
        switch result {
        case .failure(let problem): return problem
        case .success(let read):
            if !read.notHere.isEmpty { return .notDownloaded }
            if read.library.isEmpty && !read.damaged.isEmpty { return .damagedFile }
            guard let stored, !read.library.isEmpty else { return .folderMissing }
            return read.library == [stored.library] ? nil : .otherLibrary
        }
    }

    private func readFolder(in library: URL, current local: URL? = nil, retries: Int = 2) async -> Result<Read, Problem> {
        let token = generation
        let folder = SyncFolder(library: library)
        var files = self.folder?.url == folder.url ? seen : [:]
        let names: [String]
        do {
            names = try folder.names()
        } catch {
            forgetFolder()
            guard error == .missing else { return .failure(.noAccess) }
            guard stored?.hasWritten == false else { return .failure(.folderMissing) }
            self.folder = folder
            return .success(Read())
        }
        let own = stored.map { "\($0.session.device).\(SyncFolder.fileExtension)" }
        var changed = files.count != names.count || self.folder?.url != folder.url
        var read = Read(isEmpty: names.isEmpty)
        var current: [String: Seen] = [:]
        for name in names {
            guard let stamp = folder.stamp(name) else {
                changed = true
                read.notHere.append(name)
                continue
            }
            if needsRead(name, stamp, files[name]) {
                let evicted = stamp.onlineOnly
                let previous = files[name]
                changed = true
                let started = ContinuousClock.now
                let result = await folder.read(name)
                guard generation == token else { return .failure(.noAccess) }
                guard let (contents, stamp) = result else {
                    if Task.isCancelled || ContinuousClock.now - started >= .seconds(10) { return .failure(.notDownloaded) }
                    read.notHere.append(name)
                    continue
                }
                switch contents {
                case .file(let file):
                    let latest = file.state.entries.values.lazy.map(\.stamp).filter { $0.device == file.device }.map(\.time).max()
                    let edit = latest.map { Date(timeIntervalSince1970: Double($0) / 1000) }
                    let changed = file.checkedIn.map { max($0, edit ?? $0) } ?? edit ?? Date(timeIntervalSince1970: stamp.modified)
                    files[name] = Seen(stamp: stamp, file: file, name: file.name, changed: changed)
                case .unreadable(let header, let failure):
                    files[name] = Seen(stamp: stamp, unreadable: (header, failure))
                case .damaged: files[name] = Seen(stamp: stamp, name: files[name]?.name)
                case .newer: return .failure(.newerVersion)
                }
                if evicted, stamp.sameVersion(as: previous?.stamp) {
                    let delay = min(180, (previous?.delay ?? 10) * 2)
                    files[name]?.nextDownload = .now + .seconds(delay)
                    files[name]?.delay = delay
                }
            } else { files[name]?.stamp = stamp }
            current[name] = files[name]
            if let id = files[name]?.library {
                if name != own { read.library.insert(id) }
            } else {
                read.damaged.append(name)
            }
        }
        if changed {
            guard let latest = try? folder.names() else { return .failure(.folderMissing) }
            if latest != names || !current.allSatisfy({ $0.value.stamp.sameVersion(as: folder.stamp($0.key)) }) {
                guard retries > 0 else { return .failure(.notDownloaded) }
                return await readFolder(in: library, current: local, retries: retries - 1)
            }
        }
        if read.library.isEmpty, let own, let id = current[own]?.library { read.library.insert(id) }
        if self.folder?.url != folder.url && !read.library.isEmpty { folder.hide() }
        if let id = stored?.chosenLibrary, read.library.contains(id) {
            read.library = [id]
        }
        if changed {
            let libraries = Dictionary(grouping: current.values.compactMap(\.file), by: \.library)
            var removedByLibrary = [UUID: Set<String>]()
            for (id, peers) in libraries {
                var states = peers.map { ($0.device, $0.state) }
                if let stored, stored.library == id, stored.removedHere != true { states.append((stored.session.device, stored.session.state)) }
                let accepted = SyncState.acceptedRemovals(states)
                let removed = Set(accepted.keys)
                if var next = stored, next.library == id, next.session.acceptRemovals(accepted) {
                    self.stored = next
                    isSaved = false
                }
                removedByLibrary[id] = removed
                if var next = stored, next.library == id, next.removedHere != true, removed.contains(next.session.device) {
                    if !next.isOn, local.map({ !SyncPlace.sameFolder($0, library) }) ?? true {
                        next.session.leave()
                        next.hasWritten = false
                        next.pendingUpload = nil
                        next.resetActive()
                        guard SyncStore.save(next, support: support) else { return .failure(.cantWrite) }
                        self.stored = next
                        isSaved = true
                    } else {
                        next.omittedFonts = nil
                        next.removedHere = true
                        next.lastFolder = next.lastFolder ?? library.path
                        next.isOn = false
                        next.needsJoin = true
                        next.resetActive()
                        self.stored = next
                        isSaved = false
                        save()
                        forgetFolder()
                        status = .problem(.removed)
                        return .failure(.removed)
                    }
                }
                for (name, item) in current where item.library == id {
                    guard let file = item.file else { continue }
                    current[name]?.accepted = accepted.isEmpty ? nil : accepted
                    current[name]?.ignored = removed.contains(file.device)
                    current[name]?.name = removed.contains(file.device) ? nil : file.name
                }
            }
            for (name, item) in current {
                guard let (header, failure) = item.unreadable else { continue }
                if removedByLibrary[header.library]?.contains(header.device) == true {
                    current[name]?.ignored = true
                } else if failure == .newer { return .failure(.newerVersion) }
            }
            var merged = SyncState()
            for item in current.values {
                guard let id = item.library, read.library == [id], let state = item.state else { continue }
                merged.merge(state)
            }
            there = merged
            isExchanged = false
        }
        read.damaged.removeAll { current[$0]?.ignored == true }
        self.folder = folder
        seen = current
        return .success(read)
    }
}

extension LibrarySync {
    public var versionStatus: (FontDecisions, Bool, UUID?) { (stored?.session.state.fontDecisions ?? FontDecisions(), isExchanged, pendingUpload) }

    public func hasChoice(_ key: String, answer: String, root: String) -> Bool {
        guard before == nil, let stored, stored.isOn, stored.lastFolder == root else { return false }
        return stored.session.state.entries[SyncKey(text: "fontChoice/" + key)]?.shown == answer
    }

    private func origins(_ library: UUID) -> Set<String> {
        if let originCache, originCache.library == library { return originCache.hashes }
        let url = support.appendingPathComponent("origins-" + library.uuidString)
        let hashes = (try? JSONDecoder().decode(Set<String>.self, from: Data(contentsOf: url))) ?? []
        originCache = (library, hashes)
        return hashes
    }

    public func addedFonts(_ paths: Set<String>, in root: String) async {
        guard let stored, stored.isOn, stored.lastFolder == root else { return }
        let hashes = await Task.detached(priority: .utility) { paths.compactMap(SharedVersions.Item.digest) }.value
        guard !hashes.isEmpty, self.stored?.library == stored.library else { return }
        var saved = origins(stored.library)
        saved.formUnion(hashes)
        originCache = (stored.library, saved)
        let url = support.appendingPathComponent("origins-" + stored.library.uuidString)
        try? JSONEncoder().encode(saved).write(to: url, options: .atomic)
    }

    public func decide(_ answers: [String: String], at date: Date, in root: String, candidates: Set<String> = [], expected: [String: String]? = nil) -> Bool {
        guard before == nil, var next = stored, next.isOn, next.lastFolder == root else { return false }
        let current = next.session.state.fontDecisions.choices
        if let expected, !answers.keys.allSatisfy({ current[$0] == expected[$0] }) { return false }
        let answers = answers.filter { current[$0.key] != $0.value }
        let matches = candidates.isEmpty ? Set<String>() : candidates.intersection(origins(next.library))
        guard !answers.isEmpty || !matches.isEmpty else { return false }
        next.session.choose(answers, at: date, origins: matches)
        guard next.session.state != stored?.session.state, SyncStore.save(next, support: support) else { return false }
        generation &+= 1
        stored = next
        isExchanged = false
        return true
    }
}

extension LibrarySync {
    public enum DiscardFailure: String, Sendable {
        case choice, eligibility, revision, exchange, upload, file, attributes, active, records, save, move

        public func report() {
            Signposts.sync.error("Unused version kept at step \(rawValue, privacy: .public)")
        }
    }

    public func discardVersion(_ item: SharedVersions.Item, group: SharedVersions.Group, root: String,
                               answer: String, accepted: UUID?, engine: ActivationEngine) async -> DiscardFailure? {
        guard let chosen = group.chosen, hasChoice(group.id, answer: answer, root: root) else { return .choice }
        var decisions = FontDecisions()
        decisions.choices[group.id] = answer
        guard !item.active else { return .active }
        guard item.available else { return .file }
        guard group.canDiscard(item, decisions: decisions) else { return .eligibility }
        let revision = generation
        let paths = [chosen, item]
        let verified = await Task.detached(priority: .utility) {
            let folder = URL(fileURLWithPath: root).resolvingSymlinksInPath().path
            return paths.compactMap { file -> SharedFontStamp.Attributes? in
                guard let stamp = SharedFontStamp(file.path), stamp.digest.base64EncodedString() == file.digest,
                      URL(fileURLWithPath: file.path).resolvingSymlinksInPath().path.hasPrefix(folder + "/"),
                      FontFileReader.faces(atPath: file.path).count == 1 else { return nil }
                return stamp.attributes
            }
        }.value
        guard verified.count == paths.count else { return .file }
        let url = URL(fileURLWithPath: item.path)
        for attempt in 0...1 {
            guard hasChoice(group.id, answer: answer, root: root) else { return .choice }
            guard isExchanged else { return .exchange }
            guard pendingUpload == nil || pendingUpload == accepted && !requiresConfirmation else { return .upload }
            guard revision == generation else { return .revision }
            guard !engine.isOn(item.path) else { return .active }
            guard paths.compactMap({ SharedFontStamp.Attributes($0.path) }) == verified else { return .attributes }
            do {
                try Trash.move(url, support: support)
                return nil
            } catch let error as NSError {
                let cause = error.userInfo[NSUnderlyingErrorKey] as? NSError
                Signposts.sync.error("Trash failed: \(error.domain, privacy: .public) \(error.code, privacy: .public), underlying \(cause?.domain ?? "none", privacy: .public) \(cause?.code ?? 0, privacy: .public)")
                guard attempt == 0, Trash.permissionDenied(error), Trash.isCloudItem(url),
                      (try? url.bookmarkData(options: .minimalBookmark)) != nil else { return .move }
            }
        }
        return .move
    }
}

extension LibrarySync {
    public var activeEnabled: Bool { stored?.activeDisabled != true }

    public var activeChanges: [ActiveFont] {
        guard freshActive, before == nil, let stored, stored.followsActive, let seen = stored.seenActive else { return [] }
        return stored.session.state.activeFonts.filter { $0.stamp.device != stored.session.device && seen[$0.style] != $0.stamp }
    }

    private func editActive(_ root: String, _ edit: (inout StoredSync) -> Bool) -> Bool {
        guard before == nil, var next = stored, next.isOn, next.lastFolder == root,
              edit(&next), SyncStore.save(next, support: support) else { return false }
        generation &+= 1
        stored = next
        return true
    }

    public func setActiveSync(_ enabled: Bool, root: String) -> Bool {
        let saved = editActive(root) { next in
            next.activeDisabled = !enabled
            next.resetActive()
            return true
        }
        if saved { isExchanged = false }
        return saved
    }

    public func publishActive(_ values: [String: Bool], at date: Date, stamp: SyncStamp? = nil, root: String, current: UserData? = nil) -> Bool {
        if let before, let current, var next = stored, next.followsActive, next.lastFolder == root,
           before.stored?.library == next.library {
            if current.syncCommit == next.syncCommit, next.syncCommit != before.stored?.syncCommit {
                next.session.setActive(values, at: date, stamp: stamp)
                guard SyncStore.save(next, support: support, pending: true) else { return false }
                stored = next
                isExchanged = false
                return true
            }
            discard()
        }
        let saved = editActive(root) { next in
            guard next.followsActive, !values.isEmpty else { return false }
            next.session.setActive(values, at: date, stamp: stamp)
            return true
        }
        if saved { isExchanged = false }
        return saved
    }

    public var requiresActiveAnswer: Bool {
        stored?.awaitingActive?.isEmpty == false
    }

    public var unapprovedActive: [ActiveFont] {
        activeChanges.filter { $0.on && stored?.approvedActive?[$0.style] != $0.stamp }
    }

    public func approveActive(_ batch: [ActiveFont], root: String) -> Bool {
        editActive(root) { next in
            guard next.followsActive else { return false }
            if next.approvedActive == nil { next.approvedActive = [:] }
            for item in batch where next.session.state.entries[SyncKey(text: "active/" + item.style)]?.stamp == item.stamp {
                next.awaitingActive?[item.style] = nil
                next.approvedActive?[item.style] = item.stamp
            }
            return true
        }
    }

    public func undoable(_ changes: [ActiveFont.Match], library: UUID, root: String,
                         records: ActivationRecords, engine: ActivationEngine) -> [String: UnsettledEntry] {
        guard before == nil, let stored, stored.library == library, stored.followsActive, stored.lastFolder == root else { return [:] }
        var wishes = [String: UnsettledEntry]()
        for change in changes {
            guard change.edits.allSatisfy({ stored.session.state.entries[SyncKey(text: "active/" + $0.style)]?.stamp == $0.stamp }) else { continue }
            var wish = UnsettledEntry.capture(change.path, wantOn: change.action == .turnOff)
            guard wish.inode != nil, change.canUndo(records: records, engine: engine) else { continue }
            if wish.wantOn { wish.useCopy = change.usedCopy }
            wishes[change.path] = wish
        }
        return wishes
    }

    public func currentActive(_ batch: [ActiveFont], root: String) -> Bool {
        guard freshActive, before == nil, let stored, stored.followsActive, stored.lastFolder == root else { return false }
        return batch.allSatisfy {
            stored.session.state.entries[SyncKey(text: "active/" + $0.style)]?.stamp == $0.stamp && stored.seenActive?[$0.style] != $0.stamp
        }
    }

    public func consumeActive(_ batch: [ActiveFont], root: String) -> Bool {
        editActive(root) { next in
            guard next.followsActive, next.seenActive != nil else { return false }
            var consumed = false
            for item in batch {
                guard next.session.state.entries[SyncKey(text: "active/" + item.style)]?.stamp == item.stamp else { continue }
                next.awaitingActive?[item.style] = nil
                next.approvedActive?[item.style] = nil
                next.seenActive?[item.style] = item.stamp
                consumed = true
            }
            return consumed
        }
    }
}

extension LibrarySync {
    public func prepareRemoval() -> String? {
        save()
        return isSaved ? removalRoot : nil
    }

    public var released: [OfficeCopy]? { enabled && before == nil ? stored?.released : nil }

    public func reclaimed(_ copies: [OfficeCopy], waiting: [OfficeCopy], root: String) {
        guard released == copies, stored?.lastFolder == root else { return }
        stored?.released = waiting.isEmpty ? nil : waiting
        isSaved = false
        save()
    }

    public func finishRemoval(_ root: String, missing: Int = 0, released: [OfficeCopy]? = nil) -> Bool {
        guard root == removalRoot, isSaved, before == nil, let stored = self.stored else { return false }
        var history = StoredSync(library: stored.library, session: stored.session)
        history.session.leave()
        history.activeDisabled = stored.activeDisabled
        history.omittedFonts = nil
        history.isOn = false
        history.needsJoin = true
        history.removalNotice = true
        history.released = released
        history.missingOnRemoval = missing
        missingOnRemoval = missing
        guard SyncStore.save(history, support: support) else { return false }
        returning = history
        removalNotice = true
        generation &+= 1
        forgetFolder()
        (self.stored, recorded, heldDate, status, isSaved) = (nil, nil, nil, .off, true)
        SyncStore.forgetEdit(support)
        return true
    }

    public func dismissRemoval() -> Bool {
        guard removalNotice, stored == nil, before == nil else { return false }
        guard SyncStore.archive(support) else { return false }
        removalNotice = false
        return true
    }

    public func removeMac(_ fileName: String, root: String) -> Bool {
        guard isExchanged, before == nil, var next = stored, next.isOn, next.lastFolder == root,
              let item = seen[fileName], let file = item.file, file.library == next.library,
              file.device != next.session.device, UUID(uuidString: file.device) != nil,
              !item.ignored,
              !item.stamp.onlineOnly, folder?.stamp(fileName) == item.stamp,
              !next.session.state.removed(file.device), !filesChanged() else { return false }
        var merged = next.session.state
        for peer in seen.values where peer.library == next.library && peer.file?.device == file.device {
            guard let state = peer.state, !merged.merge(state) else { return false }
        }
        next.session.removeMac(file.device)
        guard SyncStore.save(next, support: support) else { return false }
        generation &+= 1
        stored = next
        forgetFolder()
        return true
    }

}

extension SyncState {
    static func acceptedRemovals(_ states: [(String, SyncState)]) -> [String: SyncEntry] {
        var votes = [(carrier: String, target: String, entry: SyncEntry)]()
        for (carrier, state) in states {
            for (key, entry) in state.entries where key.text.hasPrefix("removed/") && entry.shown == "1" {
                let target = String(key.text.dropFirst(8))
                guard target != entry.stamp.device, target != carrier, UUID(uuidString: target) != nil else { continue }
                votes.append((carrier, target, entry))
            }
        }
        votes.sort { ($0.entry.stamp, $0.target, $0.carrier) < ($1.entry.stamp, $1.target, $1.carrier) }
        var direct = [String: [String: SyncStamp]]()
        for vote in votes where vote.carrier == vote.entry.stamp.device {
            if direct[vote.carrier]?[vote.target] == nil { direct[vote.carrier, default: [:]][vote.target] = vote.entry.stamp }
        }
        votes.removeAll { vote in
            let sender = vote.entry.stamp.device
            guard let own = direct[sender]?[vote.target], let reverse = direct[vote.target]?[sender] else { return false }
            return reverse < own
        }
        var accepted = [String: SyncEntry]()
        while let first = votes.first {
            let targets = Set(votes.map(\.target))
            let vote = votes.first { !targets.contains($0.carrier) && !targets.contains($0.entry.stamp.device) } ?? first
            accepted[vote.target] = vote.entry
            votes.removeAll { $0.carrier == vote.target || $0.entry.stamp.device == vote.target || $0.target == vote.target || $0.target == vote.carrier }
        }
        return accepted
    }

    mutating func setRemovals(_ accepted: [String: SyncEntry]) {
        for key in entries.keys where key.text.hasPrefix("removed/") { entries[key] = nil }
        for (target, entry) in accepted { entries[SyncKey(text: "removed/" + target)] = entry }
    }

    func removed(_ device: String) -> Bool {
        entries[SyncKey(text: "removed/" + device)]?.shown == "1"
    }
}
