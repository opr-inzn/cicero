import Foundation
import Observation
import os

@MainActor public protocol SyncHost: AnyObject {
    var data: UserData { get }
    var canApplySync: Bool { get }
    var canSendSync: Bool { get }
    func receiveSync(_ incoming: UserData, revision: Int) async -> Bool
    func saveSync() async -> Bool
}

extension UserData {
    public mutating func takeSyncedFields(from source: UserData) {
        syncCommit = source.syncCommit
        sets = source.sets
        smartSets = source.smartSets
        tags = source.tags
        familyTags = source.familyTags
        tagColors = source.tagColors
        familyRatings = source.familyRatings
        familyNotes = source.familyNotes
        foundryOverrides = source.foundryOverrides
        foundryRenames = source.foundryRenames
        classifications = source.classifications
        classificationOverrides = source.classificationOverrides
        classificationRenames = source.classificationRenames
        customCharacterSets = source.customCharacterSets
        if sidebar.order != source.sidebar.order {
            for list in Set(sidebar.order.keys).union(source.sidebar.order.keys) where SyncState.syncs(order: list) {
                sidebar.order[list] = source.sidebar.order[list]
            }
        }
    }
}

@Observable @MainActor public final class SyncFlow {
    public enum Action: Equatable {
        case exchange, start, newLibrary(URL?), join(URL, selected: UUID? = nil), stop, replace, fresh, other(UUID?), answer(Bool)
    }

    public struct Question: Identifiable {
        public let id = UUID()
        let revision: Int
        let action: Action
        var snapshot: LibrarySync.Review?
        public var macs: [LibrarySync.Mac] = []
        public var differences = SyncSession.Differences()
        public var removed: [String: Int] = [:]
        public var fresh: Bool { action == .fresh }
    }

    public var status = LibrarySync.Status.off {
        didSet { if status != oldValue { failedJoin = nil } }
    }
    public private(set) var failedJoin: Action?

    public func forgetFailedJoin() {
        if !on, failedJoin != nil { status = .off }
    }

    private func fail(_ issue: LibrarySync.Problem, _ action: Action) {
        question = nil
        status = .problem(issue)
        if case .join = action { failedJoin = action }
    }

    public func failWaiting(for folder: URL, _ issue: LibrarySync.Problem) {
        (groupFolder, groups, damaged, damageIDs) = (folder, [:], [:], [:])
        status = .problem(issue)
    }

    public var keepOwn = false
    public var ownRows = Set<SyncSession.Differences.Row.ID>()
    public var question: Question? {
        didSet {
            guard question?.id != oldValue?.id else { return }
            keepOwn = false
            guard !ownRows.isEmpty else { return }
            let before = Dictionary(uniqueKeysWithValues: (oldValue?.differences.rows ?? []).map { ($0.id, $0) })
            ownRows.formIntersection((question?.differences.rows ?? []).filter { before[$0.id] == $0 }.map(\.id))
        }
    }

    public private(set) var joining: URL?
    public var networkAvailable = false
    public var busy = false
    private var quietExchange = false
    @ObservationIgnored private var waitingForExchange = [CheckedContinuation<Void, Never>]()
    public var controlsBusy: Bool { busy && (!quietExchange || showingProgress || providerStalled) }

    public func waitForFontWork(timeout: Duration = .seconds(10), while busy: () -> Bool) async -> Bool {
        let deadline = SuspendingClock.now.advanced(by: timeout)
        while busy() {
            guard SuspendingClock.now < deadline, !Task.isCancelled else { return false }
            try? await Task.sleep(for: .milliseconds(40))
        }
        return !Task.isCancelled
    }

    public func waitForExchange() async {
        guard quietExchange else { return }
        await withCheckedContinuation { waitingForExchange.append($0) }
    }

    public private(set) var ready = false
    public private(set) var on = false
    public var folderShared: Bool?
    public var ownSyncFile: String?
    public var libraryShared: Bool { on || (folderShared ?? (ownSyncFile != nil)) }

    public func confirmSharing(_ shared: Bool) -> Bool {
        let previous = libraryShared
        folderShared = shared
        return previous != libraryShared
    }

    public private(set) var revision = 0
    public private(set) var macs: [LibrarySync.Mac] = []
    public private(set) var groupFolder: URL?
    public private(set) var groups: [UUID: [String]] = [:]
    public private(set) var damageIDs: [String: String] = [:]
    public private(set) var damaged: [String: String] = [:]
    public private(set) var retry = false
    public private(set) var blocked = false
    public private(set) var automatic = false
    public var checking = false
    @ObservationIgnored private var firstSecond = false
    @ObservationIgnored private var checked = false
    private var hasExchanged = false
    public var lastExchange: Date? {
        didSet { if (lastExchange == nil) != (oldValue == nil) { hasExchanged = lastExchange != nil } }
    }
    private var showingProgress = false
    private var waitingForUpload = false
    @ObservationIgnored private var progressTask: Task<Void, Never>?
    @ObservationIgnored private var hideAfter: ContinuousClock.Instant?
    private var sending = false
    private var providerStalled = false
    @ObservationIgnored private(set) var sendingTimeout: Task<Void, Never>?
    @ObservationIgnored var providerSleep: @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0, clock: .suspending) }
    @ObservationIgnored var providerDelay: Duration = .seconds(60)
    @ObservationIgnored private var showUntil: SuspendingClock.Instant?
    @ObservationIgnored private(set) var uploadTask: Task<Void, Never>?
    @ObservationIgnored var uploadNow: () -> SuspendingClock.Instant = { .now }
    @ObservationIgnored var uploadSleep: (Duration) async throws -> Void = { try await Task.sleep(for: $0, clock: .suspending) }
    @ObservationIgnored var uploadAnswer: (URL) async -> Bool? = { file in
        await Task.detached(priority: .utility) { SyncFolder.uploaded(file.path) }.value
    }
    public private(set) var acceptedUpload: UUID?
    public var unmountedLibrary: String?
    @ObservationIgnored public var didRemount: (() -> Void)?

    public func libraryRead(_ path: String) {
        guard unmountedLibrary == path else { return }
        unmountedLibrary = nil
        didRemount?()
    }

    @ObservationIgnored public var didUpload: ((Date) -> Void)?
    @ObservationIgnored private var acceptAfter: SuspendingClock.Instant?
    @ObservationIgnored private var upload = UploadWait()
    @ObservationIgnored public private(set) var service: LibrarySync?
    @ObservationIgnored private var edited: Date?
    @ObservationIgnored private var incoming: (base: UserData, result: UserData)?
    @ObservationIgnored private var departure: URL?
    @ObservationIgnored private var pending = false
    @ObservationIgnored private var deletion: Question?
    @ObservationIgnored private var firstFailure: (LibrarySync.Status, Date)?
    @ObservationIgnored private var appPath: @Sendable (String, String) -> String

    public init(appPath: @escaping @Sendable (String, String) -> String = SyncSession.usualAppPath) {
        self.appPath = appPath
    }

    public enum Indicator {
        case synced, checking, syncing, waiting, upload, problem, fonts
    }

    public func indicator(waiting: Bool) -> Indicator? {
        if waiting { return .syncing }
        if case .problem = status { return .problem }
        if on && !damaged.isEmpty { return .problem }
        guard on else { return nil }
        if blocked || question != nil { return .waiting }
        if providerStalled || waitingForUpload { return .upload }
        if sending || showingProgress { return .syncing }
        if checking { return macs.isEmpty ? .waiting : .checking }
        return hasExchanged ? .synced : .waiting
    }

    func beginProgress() {
        progressTask?.cancel()
        guard !showingProgress else { return }
        progressTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled, let self else { return }
            showingProgress = true
            hideAfter = .now + .seconds(1)
        }
    }

    func endProgress() {
        progressTask?.cancel()
        guard showingProgress else { return }
        guard let hideAfter, hideAfter > .now else { showingProgress = false; return }
        progressTask = Task { [weak self] in
            try? await Task.sleep(until: hideAfter, clock: .continuous)
            if !Task.isCancelled { self?.showingProgress = false }
        }
    }

    struct UploadWait {
        private var file: URL?
        private(set) var deadline: SuspendingClock.Instant?

        mutating func observe(_ url: URL, at now: SuspendingClock.Instant) -> Bool {
            if file != url {
                file = url
                deadline = now + .seconds(60)
            }
            return deadline.map { now >= $0 } ?? false
        }
    }

    public func resetDetails() {
        uploadTask?.cancel()
        acceptAfter = nil
        showUntil = nil
        sending = false
        sendingTimeout?.cancel()
        sendingTimeout = nil
        upload = UploadWait()
        if waitingForUpload { waitingForUpload = false }
        checking = false
        if !macs.isEmpty { macs = [] }
        hasExchanged = false
        if lastExchange != nil { lastExchange = nil }
    }

    private func showSending() {
        sending = true
        showUntil = uploadNow() + .seconds(1)
        guard sendingTimeout == nil else { return }
        let deadline = SuspendingClock.now + providerDelay
        sendingTimeout = Task { [weak self] in
            do { try await Task.sleep(until: deadline, clock: .suspending) } catch { return }
            guard !Task.isCancelled, let self else { return }
            sendingTimeout = nil
            guard ready, on, sending, !blocked, question == nil, status == .on else { return }
            waitingForUpload = true
        }
    }

    private func askUpload(_ file: URL, version: Int) async -> Bool? {
        let delay = providerDelay, sleep = providerSleep
        let timeout = Task { [weak self] in
            do { try await sleep(delay) } catch { return }
            guard !Task.isCancelled, let self, ready, on, revision == version, !blocked, question == nil, status == .on else { return }
            waitingForUpload = true
        }
        defer { timeout.cancel() }
        return await uploadAnswer(file)
    }

    private func checkUpload(_ file: URL, host: any SyncHost, library: URL, version: Int, wrote: Bool, uploadID: UUID?) {
        if !wrote, let uploadTask, !uploadTask.isCancelled { return }
        if wrote { acceptedUpload = nil }
        if uploadID != nil, acceptedUpload != uploadID, acceptAfter == nil { acceptAfter = uploadNow() + .seconds(10) }
        let previous = uploadTask
        previous?.cancel()
        uploadTask = Task { [weak self, weak host] in
            await previous?.value
            var polls = 0
            var sawPending = await self?.service?.requiresConfirmation == true
            while !Task.isCancelled, let self, ready, on, revision == version, host?.data.fontLibrary?.url == library {
                let raw = await askUpload(file, version: version)
                let answer = sawPending ? raw : SyncPlace.uploadResult(raw, for: library.path)
                guard !Task.isCancelled, ready, on, version == revision, host?.data.fontLibrary?.url == library else { return }
                let now = uploadNow()
                if answer == false || sawPending && answer == nil {
                    if !sawPending, let uploadID {
                        await service?.waitForUpload(uploadID)
                        guard !Task.isCancelled, version == revision, ready, on else { return }
                    }
                    acceptedUpload = nil
                    sawPending = true
                    if !sending { showSending() }
                } else if sawPending || acceptAfter.map({ now >= $0 }) ?? true {
                    acceptAfter = nil
                    upload = UploadWait()
                    if answer == true, let uploadID {
                        await service?.confirmUpload(uploadID)
                        guard !Task.isCancelled, version == revision, ready, on else { return }
                        exchanged()
                    }
                    acceptedUpload = uploadID
                    let unknown = answer == nil && uploadID != nil && SyncPlace.providerName(for: library.path) != nil
                    sendingTimeout?.cancel()
                    sendingTimeout = nil
                    waitingForUpload = unknown
                    if !unknown { hasExchanged = true }
                    if let showUntil, showUntil > now {
                        do { try await uploadSleep(showUntil - now) } catch { return }
                    }
                    guard !Task.isCancelled, version == revision else { return }
                    sending = false
                    showUntil = nil
                    uploadTask = nil
                    return
                }
                if upload.observe(file, at: now) { waitingForUpload = true }
                let interval = Duration.seconds(polls < 10 ? 1 : waitingForUpload ? 15 : 5)
                let delay = upload.deadline.map { $0 > now ? min(interval, $0 - now) : interval } ?? interval
                polls += 1
                do { try await uploadSleep(delay) } catch { return }
            }
        }
    }

    private func recordExchange() {
        let date = Date()
        if let lastExchange, Calendar.current.isDate(lastExchange, equalTo: date, toGranularity: .minute) { return }
        lastExchange = date
        didUpload?(date)
    }

    private func exchanged() {
        if !blocked, damaged.isEmpty, status == .on, question == nil { recordExchange() }
        if let showUntil, uploadNow() >= showUntil {
            sending = false
            self.showUntil = nil
        }
    }

    public func open(_ service: LibrarySync, data: UserData, modified: Date, whole: Bool, expectsRecord: Bool = false) async {
        self.service = service
        await service.open(data, modified: modified, isWhole: whole, expectsRecord: expectsRecord)
        if edited == nil { edited = await service.heldDate }
        status = await service.status
        removing = await service.removalRoot != nil
        removalNotice = await service.removalNotice
        missingOnRemoval = await service.missingOnRemoval
        on = await service.enabled
        if on, SyncPlace.providerName(for: data.fontLibraryPath) != nil, await service.pendingUpload != nil {
            waitingForUpload = true
        }
        if on, data.fontLibrary == nil, await service.stop() {
            on = false
            status = .problem(.needsJoin)
        }
        ready = true
    }

    @discardableResult
    public func changed(from old: UserData, to data: UserData, at date: Date = Date()) -> Bool {
        var synced = old
        synced.takeSyncedFields(from: data)
        synced.syncCommit = old.syncCommit
        guard synced != old else { return false }
        if let incoming {
            var expected = old
            expected.takeSyncedFields(from: incoming.result)
            expected.syncCommit = old.syncCommit
            if synced == expected { return false }
        }
        revision &+= 1
        if on {
            uploadTask?.cancel()
            showSending()
        }
        edited = date
        return true
    }

    public func versionEdited() {
        revision &+= 1
        if edited == nil { edited = Date() }
    }

    public func quit(support: URL, data: UserData? = nil) {
        ready = false
        sendingTimeout?.cancel()
        progressTask?.cancel()
        uploadTask?.cancel()
        guard let service, let edited else { return }
        SyncStore.rememberEdit(edited, support: support)
        guard on, !busy, !pending, question == nil, let data, let root = data.fontLibrary?.url else { return }
        let done = DispatchSemaphore(value: 0)
        let task = Task.detached(priority: .utility) {
            defer { done.signal() }
            _ = await service.exchange(data, in: root, canApply: false, at: edited)
        }
        if done.wait(timeout: .now() + 2) == .timedOut { task.cancel() }
    }

    public func review() { question = deletion }

    private func finish(_ host: any SyncHost, _ service: LibrarySync) async -> Bool {
        guard pending else { return true }
        guard await host.saveSync(), await service.commit(leaving: departure) else {
            status = .problem(.cantWrite)
            return false
        }
        departure = nil
        pending = false
        question = nil
        on = await service.enabled
        if on { removalNotice = false }
        return true
    }

    public func canReceive(into current: UserData, revision: Int) -> Bool {
        guard self.revision == revision, let incoming else { return false }
        var expected = current
        expected.takeSyncedFields(from: incoming.base)
        return expected == current
    }

    private func apply(_ data: UserData, basedOn base: UserData, to host: any SyncHost, revision: Int, service: LibrarySync) async -> Bool {
        incoming = (base, data)
        defer { incoming = nil }
        guard ready, await host.receiveSync(data, revision: revision) else {
            Signposts.sync.notice("Incoming snapshot rejected by queue")
            await service.discard()
            retry = true
            return false
        }
        if self.revision == revision { edited = nil }
        pending = true
        failedJoin = nil
        return await finish(host, service)
    }

    private func readDetails(_ service: LibrarySync, in url: URL) async {
        groupFolder = url
        groups = await service.groups
        var notes: [String: String] = [:]
        var ids: [String: String] = [:]
        for file in await service.damagedFiles {
            notes[file] = await service.damagedName(file) ?? ""
            ids[file] = await service.damageID(file)
        }
        damageIDs = ids
        damaged = notes
    }

    public func leave(on host: any SyncHost, publish: () -> Bool) async -> Bool {
        guard ready, on, !busy, let service, let path = host.data.fontLibrary?.path else { return false }
        busy = true
        defer { busy = false }
        guard await finish(host, service), await service.stop(leavingFrom: path) else { return false }
        guard publish() else {
            await service.cancelLeaving()
            return false
        }
        stopped()
        return true
    }

    public private(set) var removing = false
    public private(set) var removalNotice = false
    public private(set) var missingOnRemoval = 0

    public func finishRemoval(_ root: String, missing: Int = 0) async -> Bool {
        guard removing, await service?.finishRemoval(root, missing: missing) == true else { return false }
        missingOnRemoval = missing
        removing = false
        removalNotice = true
        folderShared = false
        ownSyncFile = nil
        status = .off
        return true
    }

    public func dismissRemoval() async {
        if await service?.dismissRemoval() == true { removalNotice = false }
    }

    public func beginRemoval() {
        stopped()
        removing = true
        blocked = false
        retry = false
        deletion = nil
        status = .problem(.removed)
        uploadTask?.cancel()
        edited = nil
    }

    private func stopped() {
        resetDetails()
        progressTask?.cancel()
        if showingProgress { showingProgress = false }
        if on { folderShared = true }
        (on, status, question, damaged) = (false, .off, nil, [:])
    }

    public func checkForChanges(waitUntil: (Int) async throws -> Void, exchange: () -> Void) async {
        guard on, !Task.isCancelled else { return }
        checking = true
        firstSecond = true
        checked = false
        for seconds in [0, 1, 5, 15, 30, 45, 60] {
            do { try await waitUntil(seconds) } catch { return }
            guard !Task.isCancelled, on else { return }
            if seconds == 1 {
                firstSecond = false
                if checked { checking = false }
                continue
            }
            if seconds == 15 { checking = false }
            exchange()
        }
    }

    public func run(_ request: Action, on host: any SyncHost, quiet: Bool = false, omitting: [String: Data] = [:]) async {
        guard request == .exchange, ready, on, !busy else {
            await perform(request, on: host, quiet: quiet, omitting: omitting)
            return
        }
        let initial = revision
        let deadline = SuspendingClock.now + providerDelay
        let timeout = Task { [weak self] in
            do { try await Task.sleep(until: deadline, clock: .suspending) } catch { return }
            guard !Task.isCancelled, let self, ready, on, busy else { return }
            providerStalled = true
        }
        await perform(request, on: host, quiet: quiet, omitting: omitting)
        timeout.cancel()
        guard providerStalled else { return }
        providerStalled = false
        if initial != revision, ready, on, question == nil, host.canSendSync {
            await run(.exchange, on: host)
        }
    }

    private func perform(_ request: Action, on host: any SyncHost, quiet: Bool, omitting: [String: Data]) async {
        await performAction(request, on: host, quiet: quiet, omitting: omitting)
        if !removing, await service?.removalRoot != nil { beginRemoval() }
        if on { removalNotice = false }
    }

    private func performAction(_ request: Action, on host: any SyncHost, quiet: Bool, omitting: [String: Data]) async {
        guard ready, let service, !busy else {
            if busy && request == .exchange { Signposts.sync.notice("Exchange skipped while busy") }
            else if !ready { Signposts.sync.notice("Sync not ready") }
            else if service == nil { Signposts.sync.notice("Missing sync service") }
            retry = true
            return
        }
        if blocked && host.canApplySync { blocked = false }
        if request == .exchange && !on && status == .problem(.needsJoin) {
            Signposts.sync.notice("Exchange requires joining")
            return
        }
        if request == .exchange && question != nil && !pending {
            Signposts.sync.notice("Exchange skipped for a pending question")
            retry = false
            return
        }
        quietExchange = quiet && request == .exchange
        if quietExchange { beginProgress() }
        busy = true
        retry = false
        if request != .exchange { blocked = false }
        defer {
            busy = false
            if quietExchange {
                quietExchange = false
                endProgress()
                for waiter in waitingForExchange { waiter.resume() }
                waitingForExchange.removeAll()
            }
        }
        guard await finish(host, service) else {
            Signposts.sync.notice("Pending save failed")
            return
        }
        if request == .stop || request == .replace {
            guard await service.stop(replacing: request == .replace, folder: host.data.fontLibrary?.path) else { status = .problem(.cantWrite); return }
            stopped()
            return
        }
        var action = request
        var choice: Bool?
        if case .answer(let own) = request {
            guard let q = question else { return }
            action = q.action
            if q.revision == revision || q.action != .exchange && !q.fresh { choice = own }
            else if q.action == .exchange {
                guard let url = host.data.fontLibrary?.url else { return }
                let version = revision
                let current = host.data
                let removed = await service.removals(in: current)
                guard host.data.fontLibrary?.url == url else { return }
                if removed.isEmpty { question = nil; retry = true; return }
                deletion = Question(revision: version, action: .exchange, snapshot: await service.review(current, in: url), macs: await service.computers, removed: removed)
                review()
                return
            }
        } else if question != nil { return }
        let current = host.data, version = revision, date = edited ?? Date()
        if action == .exchange && !on {
            if await service.record(current, at: date), version == revision { edited = nil }
            return
        }
        if case .join(let target, _) = action { joining = target }
        else if action != .exchange { failedJoin = nil }
        defer { joining = nil }
        guard let url = joining ?? current.fontLibrary?.url else { status = .problem(.needsJoin); return }
        automatic = request == .exchange
        let startsLibrary: Bool
        switch action {
        case .start, .newLibrary: startsLibrary = true
        default: startsLibrary = false
        }
        if !startsLibrary && !host.canApplySync {
            guard automatic, host.canSendSync else {
                blocked = true
                if !host.canSendSync { Signposts.sync.notice("Exchange deferred for library job or startup") }
                else { Signposts.sync.notice("Manual change deferred for editor") }
                return
            }
        }
        var result: LibrarySync.Join
        switch action {
        case .exchange where choice == false:
            let snapshot = question?.snapshot
            question = nil
            result = await service.recover(current, in: url, expected: snapshot, at: date, appPath: appPath)
        case .exchange:
            if choice != nil { beginProgress() }
            defer { if choice != nil { endProgress() } }
            let started = ContinuousClock.now
            Signposts.sync.notice("Exchange started")
            defer {
                let elapsed = started.duration(to: .now).description
                Signposts.sync.notice("Exchange ended after \(elapsed, privacy: .public)")
            }
            let exchange = await service.exchange(current, in: url, canApply: host.canApplySync, sendsLargeDeletion: choice == true, expected: question?.snapshot,
                                                  at: date, checkInAt: networkAvailable ? Date() : nil, appPath: appPath)
            guard ready else { return }
            if exchange.wrote {
                uploadTask?.cancel()
                upload = UploadWait()
                acceptAfter = uploadNow() + .seconds(10)
                if !sending { showSending() }
            }
            blocked = exchange.deferred && !host.canApplySync
            if exchange.deferred {
                if !blocked { retry = true }
                Signposts.sync.notice("Incoming changes waiting for editor")
            }
            let others = await service.computers
            if exchange.status == .on && exchange.notHere.isEmpty && exchange.damaged.isEmpty {
                if others != macs { macs = others }
            }
            await readDetails(service, in: url)
            let next = exchange.status == .on && !exchange.notHere.isEmpty ? LibrarySync.Status.problem(.notDownloaded) : exchange.status
            if case .problem(.largeDeletion) = next {
                deletion = Question(revision: version, action: .exchange, snapshot: await service.review(current), macs: await service.computers, removed: await service.removals)
                if question != nil { review() }
            } else { question = nil }
            if let data = exchange.data {
                if !host.canApplySync {
                    Signposts.sync.notice("Incoming changes deferred for editor or busy library")
                    blocked = true
                    await service.discard()
                } else if !(await apply(data, basedOn: current, to: host, revision: version, service: service)) { return }
            }
            if next == .on, !exchange.recovered, !exchange.deferred, exchange.damaged.isEmpty, !blocked,
               exchange.data != nil {
                recordExchange()
            }
            if checking {
                checked = next == .on && exchange.damaged.isEmpty && !exchange.deferred && !exchange.recovered && !blocked
                if checked && !firstSecond { checking = false }
            }
            if [.problem(.folderMissing), .problem(.notDownloaded), .problem(.noAccess), .problem(.otherLibrary)].contains(next), next != status {
                if firstFailure?.0 != next { firstFailure = (next, Date()) }
                if let firstFailure, Date().timeIntervalSince(firstFailure.1) < 10 { retry = true; return }
            }
            firstFailure = nil
            failedJoin = nil
            if status != next { status = next }
            if next == .on {
                if !exchange.deferred, version == revision, host.data.fontLibrary?.url == url { libraryRead(url.path) }
                if exchange.recovered { retry = true }
                else if let file = await service.uploadFile(in: url), version == revision {
                    let id = await service.pendingUpload
                    if version == revision {
                        if !exchange.wrote, !exchange.deferred, !blocked, exchange.damaged.isEmpty, id == nil || id == acceptedUpload {
                            recordExchange()
                        }
                        checkUpload(file, host: host, library: url, version: version, wrote: exchange.wrote, uploadID: id)
                    }
                }
                if revision == version { edited = nil }
                deletion = nil
            }
            return
        case .fresh, .newLibrary:
            let former: URL?
            if case .newLibrary(let old) = action {
                guard !on else { return }
                former = old
            } else {
                guard choice == true else { question = Question(revision: version, action: action); return }
                former = nil
            }
            question = nil
            if case .failed(let issue) = await service.fresh(in: url, data: current, departing: former, omitting: omitting, at: date) {
                await readDetails(service, in: url)
                status = .problem(issue)
                return
            }
            if revision == version { edited = nil }
            resetDetails()
            (on, status, retry) = (true, .on, true)
            return
        case .start, .other, .join:
            let other: Bool
            let id: UUID?
            switch action {
            case .other(let selected): (other, id) = (true, selected)
            case .join(_, let selected): (other, id) = (selected != nil, selected)
            default: (other, id) = (false, nil)
            }
            var start = await service.start(in: url, data: current, replacingLibrary: other || joining != nil, selected: id, omitting: omitting, at: date)
            let until = ContinuousClock.now + .seconds(10)
            while [.failed(.notDownloaded), .failed(.folderMissing), .failed(.noAccess)].contains(start), ContinuousClock.now < until {
                try? await Task.sleep(for: .seconds(2))
                guard ready, !Task.isCancelled, action == .start || revision == version && host.canApplySync else { blocked = true; return }
                start = await service.start(in: url, data: current, replacingLibrary: other || joining != nil, selected: id, omitting: omitting, at: date)
            }
            await readDetails(service, in: url)
            switch start {
            case .failed(let issue): return fail(issue, action)
            case .started: resetDetails(); (on, status, question, retry) = (true, .on, nil, true); return
            case .joins(let differences):
                if version != revision {
                    busy = false
                    await run(request, on: host)
                    return
                }
                let snapshot = await service.review(current)
                if (differences.any || other || choice != nil) && (choice == nil || question?.differences != differences || question?.snapshot?.states != snapshot.states || question?.snapshot?.libraries != snapshot.libraries) {
                    question = Question(revision: version, action: action, snapshot: snapshot, macs: await service.computers(in: id), differences: differences)
                    return
                }
                guard host.canApplySync else { blocked = true; return }
                result = await service.join(in: url, data: current, prefersOwn: choice ?? false, ownRows: ownRows, replacingLibrary: other || joining != nil, selected: id, expected: snapshot, at: date, appPath: appPath)
            }
        default: return
        }
        switch result {
        case .changed:
            if action == .exchange {
                deletion = Question(revision: version, action: action, snapshot: await service.review(current), macs: await service.computers, removed: await service.removals(in: current))
                review()
            } else {
                question = nil
                busy = false
                await run(action, on: host)
            }
        case .failed(let issue): fail(issue, action)
        case .joined(let joined):
            if let joining, let old = current.fontLibrary?.url, old.path != joining.path { departure = old }
            guard await apply(joined, basedOn: current, to: host, revision: version, service: service) else {
                if !pending { departure = nil }
                blocked = !pending && !host.canApplySync
                return
            }
            if action != .exchange {
                resetDetails()
                var received = current
                received.takeSyncedFields(from: joined)
                received.syncCommit = current.syncCommit
                if received != current { recordExchange() }
            }
            (on, status, question, retry) = (true, .on, nil, true)
        }
    }
}
