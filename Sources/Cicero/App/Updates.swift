import AppKit
import Foundation
import Observation
import Sparkle

@Observable
final class Updates {
    enum Track: String, CaseIterable, Identifiable {
        case stable, nightly
        var id: Self { self }
        var title: String { self == .stable ? String(localized: "Stable") : String(localized: "Nightly") }
    }

    enum Status: Equatable {
        case idle, checking, upToDate
        case available(String)
        case failed(String)
    }

    struct Release: Equatable {
        let version: String
        let build: String
        let url: URL
        let signature: String
        var isNightly: Bool { Channels.isNightly(version) }
    }

    #if CICERO_TRIAL
    let isAvailable = false
    #else
    let isAvailable = Bundle.main.bundleURL.pathExtension == "app"
    #endif
    private(set) var canCheckForUpdates = false
    private(set) var sessionInProgress = false
    private(set) var sessionIsLong = false
    var locksTrack: Bool { sessionInProgress && readyVersion == nil || switching != nil }
    var showsTrackLockedReason: Bool { locksTrack && sessionIsLong }
    static let trackLockedReason = String(localized: "An update is in progress.")
    private(set) var status: Status = .idle
    private(set) var readyVersion: String?
    private(set) var readyNotes: ReleaseNotes?
    private(set) var available: Release?
    private(set) var availableNotes: ReleaseNotes?
    private(set) var newer: Release?
    private(set) var newerNotes: ReleaseNotes?
    var offeredVersion: String? { newer?.version ?? readyVersion ?? available?.version }
    var offeredNotes: ReleaseNotes? { newer != nil ? newerNotes : readyVersion != nil ? readyNotes : availableNotes }
    var offeredIsDownloaded: Bool { newer == nil && readyVersion != nil }
    var restartsToUpdate: Bool { readyVersion != nil || newer != nil }
    private(set) var showsReadyNotes = false
    @ObservationIgnored private var isOverButton = false
    @ObservationIgnored private var isOverCard = false
    @ObservationIgnored private var hoverTask: Task<Void, Never>?
    var switchOffer: Release?
    var showsGeneralSettings = false
    private(set) var switching: Switching?
    var switchFailure: (release: Release, message: String)?

    var checksAutomatically: Bool {
        didSet { controller.updater.automaticallyChecksForUpdates = checksAutomatically }
    }
    var installsAutomatically: Bool {
        didSet { controller.updater.automaticallyDownloadsUpdates = installsAutomatically }
    }
    var track: Track {
        didSet {
            guard track != oldValue else { return }
            UserDefaults.standard.set(track == .nightly, forKey: Channels.key)
            UserDefaults.standard.set(version, forKey: Channels.trackChosenKey)
            trackChanged()
        }
    }

    let version = Channels.version
    let build = Channels.build
    var isNightly: Bool { Channels.isNightly(version) }
    var runsOtherTrack: Bool { !matchesTrack(isNightly) }
    var olderOnTrack: Release? { latest[track].flatMap { Channels.isOlder($0.build, than: build) ? $0 : nil } }

    @ObservationIgnored private let channels = Channels()
    @ObservationIgnored private let controller: SPUStandardUpdaterController
    @ObservationIgnored private var observation: NSKeyValueObservation?
    @ObservationIgnored private var sessionObservation: NSKeyValueObservation?
    @ObservationIgnored private var sessionChanges = 0
    @ObservationIgnored private var checkWhenReady = false
    @ObservationIgnored private var checkTrackWhenReady = false
    @ObservationIgnored private var checkOnLaunch = false
    @ObservationIgnored private var installReady: (() -> Void)?
    @ObservationIgnored private var readyBuild: String?
    @ObservationIgnored private var downloadNewestWhenReady = false
    @ObservationIgnored private var installWhenReady = false
    @ObservationIgnored private var isInstalling = false
    @ObservationIgnored private var installTimeout: DispatchWorkItem?
    @ObservationIgnored private var isRemovingInstaller = false
    @ObservationIgnored private var isReplacing = false
    @ObservationIgnored private var isLooking = false
    @ObservationIgnored private var removal: Task<Void, Never>?
    @ObservationIgnored private var removals = 0
    @ObservationIgnored private var lastLook = Date()
    @ObservationIgnored private var lookTimer: Timer?
    @ObservationIgnored private var wakeObserver: NSObjectProtocol?
    private(set) var latest: [Track: Release] = [:]
    @ObservationIgnored private var checkingNewTrack = false
    @ObservationIgnored private var showsTrackResult = false
    @ObservationIgnored private var openSettings: (() -> Void)?
    @ObservationIgnored private var removedInstaller = false

    init() {
        let controller = SPUStandardUpdaterController(
            startingUpdater: false, updaterDelegate: channels, userDriverDelegate: nil)
        self.controller = controller
        checksAutomatically = controller.updater.automaticallyChecksForUpdates
        installsAutomatically = controller.updater.automaticallyDownloadsUpdates
        #if CICERO_DEV
        let followsVersion = UserDefaults.standard.object(forKey: Channels.key) == nil
        #else
        let followsVersion = UserDefaults.standard.string(forKey: Channels.trackChosenKey) != Channels.version
        #endif
        if followsVersion {
            UserDefaults.standard.set(Channels.isNightly(Channels.version), forKey: Channels.key)
            UserDefaults.standard.removeObject(forKey: Channels.trackChosenKey)
        }
        track = Channels.getsNightlies ? .nightly : .stable
        channels.owner = self
        #if CICERO_DEV && !CICERO_TRIAL
        if let preview = ProcessInfo.processInfo.environment["CICERO_PREVIEW_UPDATE"], !preview.isEmpty {
            readyVersion = preview
            readyNotes = ReleaseNotes.bundled?.first?.notes
        }
        #endif
        guard isAvailable else { return }
        controller.startUpdater()
        if checksAutomatically, controller.updater.canCheckForUpdates {
            status = .checking
            checkOnLaunch = true
            DispatchQueue.main.async { [weak self] in self?.checkIfWaiting() }
        }
        lookTimer = Timer.scheduledTimer(withTimeInterval: 600, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.lookIfDue() }
        }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.lookIfDue() }
            }
        observation = controller.updater.observe(\.canCheckForUpdates, options: [.initial, .new]) { [weak self] _, _ in
            DispatchQueue.main.async {
                guard let self else { return }
                self.canCheckForUpdates = self.controller.updater.canCheckForUpdates
                self.checkIfWaiting()
            }
        }
        sessionObservation = controller.updater.observe(\.sessionInProgress, options: [.initial, .new]) { [weak self] _, _ in
            DispatchQueue.main.async {
                guard let self else { return }
                self.sessionChanges += 1
                self.sessionInProgress = self.controller.updater.sessionInProgress
                guard self.sessionInProgress else {
                    self.sessionIsLong = false
                    return self.checkIfWaiting()
                }
                let change = self.sessionChanges
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                    guard change == self.sessionChanges else { return }
                    self.sessionIsLong = self.controller.updater.sessionInProgress
                }
            }
        }
    }

    func connect(openSettings: @escaping () -> Void) {
        self.openSettings = openSettings
    }

    private func showSettings() {
        showsGeneralSettings = true
        openSettings?()
    }

    func checkForUpdates() {
        if runsOtherTrack, available == nil, newer == nil, readyVersion == nil, !controller.updater.sessionInProgress,
           latest[track] == nil || olderOnTrack != nil {
            checkTrackWhenReady = true
            showsTrackResult = true
        } else {
            checkWhenReady = true
        }
        checkIfWaiting()
    }

    func restartToUpdate() {
        guard canQuitNow(), switching == nil, restartsToUpdate || available != nil else { return }
        let track = track
        switching = Switching(full: String(localized: "Checking for a newer version…"))
        Task {
            await lookForNewer()
            guard self.track == track, canQuitNow() else {
                switching = nil
                return
            }
            if newer == nil, let installReady {
                return installNow(installReady)
            }
            if installReady == nil, sessionInProgress, controller.updater.canCheckForUpdates, !isRemovingInstaller, !downloadNewestWhenReady {
                switching = nil
                return checkForUpdates()
            }
            if installReady != nil || sessionInProgress || isRemovingInstaller || downloadNewestWhenReady {
                return getNewest(thenInstall: true)
            }
            guard let release = newer ?? available, matchesTrack(release.isNightly) else {
                switching = nil
                return
            }
            do { try await replace(with: release) } catch { checkForUpdates() }
        }
    }

    private func installNow(_ installReady: () -> Void) {
        isInstalling = true
        switching = Switching(full: String(localized: "Restarting to install Cicero \(readyVersion ?? "")…"))
        installTimeout?.cancel()
        let timeout = DispatchWorkItem { [weak self] in self?.stopInstalling() }
        installTimeout = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + 35, execute: timeout)
        installReady()
    }

    func quitCanceled() {
        if isInstalling { stopInstalling() }
    }

    private func stopInstalling() {
        installTimeout?.cancel()
        installTimeout = nil
        isInstalling = false
        switching = nil
    }

    private func switchDirectly(to release: Release) {
        switching = Switching(full: String(localized: "Downloading Cicero \(release.version)…"))
        Task {
            await removal?.value
            guard matchesTrack(release.isNightly) else {
                switching = nil
                return
            }
            do {
                try await replace(with: release)
            } catch {
                AppDelegate.launchModel?.showToast(String(localized: "Couldn’t update to Cicero \(release.version). \(error.localizedDescription)"))
            }
        }
    }

    private func getNewest(thenInstall: Bool) {
        checkWhenReady = false
        if readyVersion != nil { dropReadyUpdate() }
        guard controller.updater.automaticallyDownloadsUpdates else {
            installWhenReady = false
            downloadNewestWhenReady = false
            guard thenInstall else { return }
            guard let release = newer ?? available else {
                switching = nil
                return
            }
            return switchDirectly(to: release)
        }
        installWhenReady = thenInstall
        if thenInstall, let version = newer?.version ?? available?.version {
            switching = Switching(full: String(localized: "Downloading Cicero \(version)…"))
        }
        downloadNewestWhenReady = true
        checkIfWaiting()
    }

    private func lookIfDue() {
        guard checksAutomatically, readyBuild != nil, switching == nil, !isInstalling, !isLooking,
              Date().timeIntervalSince(lastLook) >= max(controller.updater.updateCheckInterval, 3600) else { return }
        isLooking = true
        Task {
            if await replaceStaleReadyUpdate() { lastLook = Date() }
            isLooking = false
        }
    }

    @discardableResult
    private func replaceStaleReadyUpdate() async -> Bool {
        guard await lookForNewer() else { return false }
        if newer != nil, readyVersion != nil, switching == nil, !isInstalling { getNewest(thenInstall: false) }
        return true
    }

    @discardableResult
    private func lookForNewer() async -> Bool {
        guard let baseline = readyBuild ?? available?.build, let feed = controller.updater.feedURL else { return false }
        let track = track
        let request = URLRequest(url: feed, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode ?? 200 == 200,
              let items = Channels.items(in: data) else { return false }
        guard readyBuild ?? available?.build == baseline, self.track == track else { return false }
        let best = items.filter { Channels.isOffered($0, on: track) && Channels.isOlder(baseline, than: $0.release.build) }
            .max { Channels.isOlder($0.release.build, than: $1.release.build) }
        newer = best?.release
        newerNotes = best.flatMap { Channels.notes($0.description, version: $0.release.version) }
        return true
    }

    private func canQuitNow() -> Bool {
        guard let model = AppDelegate.launchModel, let message = model.quitWaitMessage else { return true }
        model.showToast(message)
        return false
    }

    private func checkIfWaiting() {
        guard controller.updater.canCheckForUpdates, !isRemovingInstaller else { return }
        let sessionOpen = controller.updater.sessionInProgress
        if checkWhenReady {
            checkWhenReady = false
            downloadNewestWhenReady = false
            if !sessionOpen {
                checkTrackWhenReady = false
                showsTrackResult = false
                status = .checking
            }
            controller.checkForUpdates(nil)
        } else if downloadNewestWhenReady, !sessionOpen {
            downloadNewestWhenReady = false
            controller.updater.checkForUpdatesInBackground()
        } else if checkTrackWhenReady, !sessionOpen {
            checkTrackWhenReady = false
            checkingNewTrack = true
            status = .checking
            controller.updater.checkForUpdateInformation()
        } else if checkOnLaunch, !sessionOpen {
            checkOnLaunch = false
            if checksAutomatically {
                controller.updater.checkForUpdatesInBackground()
            } else if status == .checking {
                status = .idle
            }
        }
    }

    private func matchesTrack(_ isNightly: Bool) -> Bool {
        isNightly == (track == .nightly)
    }

    private func trackChanged() {
        switchOffer = nil
        showsTrackResult = false
        newer = nil
        newerNotes = nil
        if let readyVersion, !matchesTrack(Channels.isNightly(readyVersion)) { dropReadyUpdate() }
        if let available, !matchesTrack(available.isNightly) {
            self.available = nil
            availableNotes = nil
            if case .available = status { status = .idle }
        }
        guard readyVersion == nil else {
            Task { await replaceStaleReadyUpdate() }
            return
        }
        checkTrackWhenReady = true
        checkIfWaiting()
    }

    // MARK: Sparkle's answers

    fileprivate func loaded(_ latest: [Track: Release]) {
        self.latest = latest
    }

    fileprivate func found(_ version: String, release: Release?, notes: ReleaseNotes?) {
        let isNightly = release?.isNightly ?? Channels.isNightly(version.split(separator: " ").first.map(String.init) ?? version)
        guard matchesTrack(isNightly) else { return }
        status = .available(version)
        available = release
        availableNotes = notes
        if let newer, let release, !Channels.isOlder(release.build, than: newer.build) {
            self.newer = nil
            newerNotes = nil
        }
        if checkingNewTrack, showsTrackResult {
            showsTrackResult = false
            checkWhenReady = true
        }
        checkingNewTrack = false
    }

    fileprivate func foundNone() {
        status = .upToDate
        available = nil
        availableNotes = nil
        newer = nil
        newerNotes = nil
        guard checkingNewTrack else { return }
        checkingNewTrack = false
        let showsResult = showsTrackResult
        showsTrackResult = false
        if readyVersion == nil, switching == nil, let release = olderOnTrack {
            switchOffer = release
        }
        if showsResult { showSettings() }
    }

    fileprivate func ready(_ version: String, build: String, notes: ReleaseNotes?, install: @escaping () -> Void) {
        guard !isReplacing || installWhenReady, matchesTrack(Channels.isNightly(version)) else { return dropReadyUpdate() }
        readyVersion = version
        readyBuild = build
        readyNotes = notes
        installReady = install
        lastLook = Date()
        if let newer, !Channels.isOlder(build, than: newer.build) {
            self.newer = nil
            newerNotes = nil
        }
        downloadNewestWhenReady = false
        guard installWhenReady else { return }
        installWhenReady = false
        if let newer {
            dropReadyUpdate()
            return switchDirectly(to: newer)
        }
        guard canQuitNow() else {
            switching = nil
            return
        }
        installNow(install)
    }

    fileprivate func finished(error: Error?) {
        checkOnLaunch = false
        let wasCheckingTrack = checkingNewTrack
        checkingNewTrack = false
        let removedInstaller = self.removedInstaller
        self.removedInstaller = false
        if readyVersion != nil, !removedInstaller { clearReady() }
        if wasCheckingTrack, showsTrackResult {
            showsTrackResult = false
            showSettings()
        }
        guard let error = error as NSError? else {
            if isInstalling { stopInstalling() }
            if status == .checking { status = .idle }
            if installWhenReady, readyVersion == nil, !downloadNewestWhenReady {
                installWhenReady = false
                switching = nil
            }
            return
        }
        if removedInstaller, error.domain == SUSparkleErrorDomain, error.code == Int(SUError.installationError.rawValue) { return }
        let noUpdate = error.domain == SUSparkleErrorDomain && error.code == Int(SUError.noUpdateError.rawValue)
        let canceled = error.domain == SUSparkleErrorDomain && error.code == Int(SUError.installationCanceledError.rawValue)
        if isInstalling {
            stopInstalling()
            if !noUpdate, !canceled { AppDelegate.launchModel?.showToast(String(localized: "Couldn’t install the update. \(error.localizedDescription)")) }
        }
        if installWhenReady, !downloadNewestWhenReady {
            installWhenReady = false
            switching = nil
            if !noUpdate { AppDelegate.launchModel?.showToast(String(localized: "Couldn’t download the update. \(error.localizedDescription)")) }
        }
        if noUpdate {
            if status == .checking { status = .upToDate }
            return
        }
        switch status {
        case .available: break
        case .idle, .checking, .upToDate, .failed: status = .failed(error.localizedDescription)
        }
    }

    private func clearReady() {
        readyVersion = nil
        readyBuild = nil
        readyNotes = nil
        installReady = nil
        hideReadyNotes()
    }

    func hoverReadyNotes(button: Bool? = nil, card: Bool? = nil) {
        if let button { isOverButton = button }
        if let card { isOverCard = card && showsReadyNotes }
        let shows = isOverButton || isOverCard
        hoverTask?.cancel()
        guard shows != showsReadyNotes else { return }
        hoverTask = Task {
            try? await Task.sleep(for: .milliseconds(shows ? 150 : 300))
            guard !Task.isCancelled else { return }
            showsReadyNotes = shows
        }
    }

    func hideReadyNotes() {
        hoverTask?.cancel()
        isOverButton = false
        isOverCard = false
        showsReadyNotes = false
    }

    private func dropReadyUpdate() {
        clearReady()
        if sessionInProgress { removedInstaller = true }
        isRemovingInstaller = true
        let labels = ["updater", "progress"].map { "\(Bundle.main.bundleIdentifier ?? "")-sparkle-\($0)" }
        let previous = removal
        removals += 1
        let number = removals
        removal = Task {
            await previous?.value
            await Task.detached {
                for label in labels { _ = Self.launchctl("remove", label) }
                for _ in 0..<50 {
                    guard labels.contains(where: { Self.launchctl("list", $0) }) else { break }
                    try? await Task.sleep(for: .milliseconds(100))
                }
            }.value
            guard number == removals else { return }
            isRemovingInstaller = false
            checkIfWaiting()
        }
    }

    nonisolated private static func launchctl(_ arguments: String...) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return false }
        process.waitUntilExit()
        return process.terminationStatus == 0
    }

    // MARK: Switching

    struct Switching {
        let full: String
    }

    func switchTo(_ release: Release) async {
        guard isAvailable, readyVersion == nil, switching == nil, canQuitNow() else { return }
        do {
            try await replace(with: release)
        } catch {
            switchFailure = (release, error.localizedDescription)
        }
    }

    private func replace(with release: Release) async throws {
        isReplacing = true
        switching = Switching(full: String(localized: "Downloading Cicero \(release.version)…"))
        var staged: URL?
        do {
            let copied = try await VersionSwitch.stage(release) { [weak self] step in
                let full = switch step {
                case .checking: String(localized: "Checking Cicero \(release.version)…")
                case .copying: String(localized: "Copying Cicero \(release.version)…")
                }
                self?.switching = Switching(full: full)
            }
            staged = copied
            guard matchesTrack(release.isNightly) else {
                try? FileManager.default.removeItem(at: copied)
                switching = nil
                isReplacing = false
                return trackChanged()
            }
            await removal?.value
            switching = Switching(full: String(localized: "Opening Cicero \(release.version)…"))
            try VersionSwitch.replaceAfterQuit(current: Bundle.main.bundleURL, with: copied)
            NSApp.terminateFromRunLoop(ifCancelled: { [weak self] in
                VersionSwitch.cancelReplace()
                try? FileManager.default.removeItem(at: copied)
                self?.switching = nil
                self?.isReplacing = false
            })
        } catch {
            if let staged { try? FileManager.default.removeItem(at: staged) }
            switching = nil
            isReplacing = false
            guard matchesTrack(release.isNightly) else { return trackChanged() }
            throw error
        }
    }
}

private final class Channels: NSObject, SPUUpdaterDelegate {
    static let key = "getsNightlyUpdates"
    static let trackChosenKey = "updateTrackChosenOnVersion"
    static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    static let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""

    weak var owner: Updates?

    static func isNightly(_ version: String) -> Bool {
        version.wholeMatch(of: /[0-9.]+-nightly\.[0-9]+(\.[0-9]+)?/) != nil
    }

    static func isOlder(_ a: String, than b: String) -> Bool {
        SUStandardVersionComparator.default.compareVersion(a, toVersion: b) == .orderedAscending
    }

    static func isOlderVersion(_ a: String, than b: String) -> Bool {
        func nightly(_ version: String) -> String? {
            version.firstMatch(of: /-nightly\.([0-9.]+)$/).map { String($0.1) }
        }
        let order = SUStandardVersionComparator.default.compareVersion(baseVersion(a), toVersion: baseVersion(b))
        guard order == .orderedSame else { return order == .orderedAscending }
        switch (nightly(a), nightly(b)) {
        case let (a?, b?): return isOlder(a, than: b)
        case (.some, nil): return true
        default: return false
        }
    }

    static var getsNightlies: Bool {
        if UserDefaults.standard.object(forKey: key) != nil { return UserDefaults.standard.bool(forKey: key) }
        return isNightly(version)
    }

    func allowedChannels(for updater: SPUUpdater) -> Set<String> {
        Self.getsNightlies ? ["nightly"] : []
    }

    static func baseVersion(_ version: String) -> String {
        version.split(separator: "-", maxSplits: 1).first.map(String.init) ?? version
    }

    func bestValidUpdate(in appcast: SUAppcast, for updater: SPUUpdater) -> SUAppcastItem? {
        guard Self.getsNightlies else { return nil }
        let eligible = appcast.items.filter { item in
            Self.isOlder(Self.build, than: item.versionString)
                && Self.isOffered(channel: item.channel, on: .nightly)
        }
        return eligible.max { Self.isOlder($0.versionString, than: $1.versionString) } ?? SUAppcastItem.empty()
    }

    static func isOffered(channel: String?, on track: Updates.Track) -> Bool {
        switch track {
        case .stable: channel == nil
        case .nightly: channel == "nightly"
        }
    }

    static func isOffered(_ item: FeedItem, on track: Updates.Track) -> Bool {
        isOffered(channel: item.channel, on: track)
            && isOlder(build, than: item.release.build)
            && item.minimumSystem.map { !isOlder(currentSystem, than: $0) } ?? true
    }

    private static var currentSystem: String {
        let system = ProcessInfo.processInfo.operatingSystemVersion
        return "\(system.majorVersion).\(system.minorVersion).\(system.patchVersion)"
    }

    struct FeedItem {
        let release: Updates.Release
        let channel: String?
        let minimumSystem: String?
        let description: String?
    }

    static func items(in feed: Data) -> [FeedItem]? {
        guard let document = try? XMLDocument(data: feed, options: .nodeLoadExternalEntitiesNever),
              let nodes = try? document.nodes(forXPath: "/rss/channel/item") else { return nil }
        return nodes.compactMap { node in
            guard let item = node as? XMLElement else { return nil }
            func text(_ name: String) -> String? {
                item.elements(forName: name).first?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            guard let build = text("sparkle:version"), let enclosure = item.elements(forName: "enclosure").first,
                  let url = enclosure.attribute(forName: "url")?.stringValue.flatMap(URL.init(string:)),
                  let signature = enclosure.attribute(forName: "sparkle:edSignature")?.stringValue else { return nil }
            let release = Updates.Release(version: text("sparkle:shortVersionString") ?? build, build: build, url: url, signature: signature)
            return FeedItem(release: release, channel: text("sparkle:channel"), minimumSystem: text("sparkle:minimumSystemVersion"),
                            description: item.elements(forName: "description").first?.stringValue)
        }
    }

    func updater(_ updater: SPUUpdater, didFinishLoading appcast: SUAppcast) {
        var latest: [Updates.Track: Updates.Release] = [:]
        for item in appcast.items where item.minimumOperatingSystemVersionIsOK {
            guard let release = Self.release(item) else { continue }
            let track: Updates.Track = item.channel == "nightly" ? .nightly : .stable
            if let known = latest[track], !Self.isOlder(known.build, than: release.build) { continue }
            latest[track] = release
        }
        owner?.loaded(latest)
    }

    func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        let version = "\(item.displayVersionString) (\(item.versionString))"
        owner?.found(version, release: Self.release(item), notes: Self.notes(item.itemDescription, version: item.displayVersionString))
    }

    func updaterDidNotFindUpdate(_ updater: SPUUpdater) {
        owner?.foundNone()
    }

    func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem, immediateInstallationBlock immediateInstallHandler: @escaping () -> Void) -> Bool {
        owner?.ready(item.displayVersionString, build: item.versionString,
                     notes: Self.notes(item.itemDescription, version: item.displayVersionString), install: immediateInstallHandler)
        return true
    }

    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: (any Error)?) {
        owner?.finished(error: error)
    }

    static func notes(_ description: String?, version itemVersion: String) -> ReleaseNotes? {
        guard let description else { return nil }
        let sections = ReleaseNotes.sources(description)
        guard !sections.isEmpty else {
            return ReleaseNotes.sources("## \(itemVersion)\n\(description)").first?.notes
        }
        let newer = sections.filter { isOlderVersion(version, than: $0.version) }
            .sorted { isOlderVersion($1.version, than: $0.version) }
        guard let newest = newer.first else { return nil }
        var merged = ReleaseNotes.Source(version: newest.version)
        for section in newer {
            merged.paragraphs += section.paragraphs.filter { !merged.paragraphs.contains($0) }
            merged.items += section.items.filter { !merged.items.contains($0) }
        }
        let smallFixes = "Small fixes and changes."
        merged.items = merged.items.filter { $0 != smallFixes } + merged.items.filter { $0 == smallFixes }
        return merged.notes
    }

    private static func release(_ item: SUAppcastItem) -> Updates.Release? {
        guard let url = item.fileURL, let enclosure = item.propertiesDictionary["enclosure"] as? [String: Any],
              let signature = enclosure["sparkle:edSignature"] as? String else { return nil }
        return Updates.Release(version: item.displayVersionString, build: item.versionString, url: url, signature: signature)
    }
}
