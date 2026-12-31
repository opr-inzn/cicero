import CoreText
import Foundation
import os
import Security

public protocol FontRegistrar: Sendable {
    func register(_ urls: [URL], scope: CTFontManagerScope) async -> Set<String>
    func registerUnderSession(_ urls: [URL]) async -> (failed: Set<String>, already: Set<String>)
    func registerForSession(_ urls: [URL]) async -> (failed: Set<String>, already: Set<String>)
    func unregister(_ urls: [URL], scope: CTFontManagerScope) async -> Set<String>
    func unregisterNow(_ urls: [URL], scope: CTFontManagerScope)
    func setEnabled(_ urls: [URL], _ enabled: Bool) async -> Set<String>
    func disableNow(_ urls: [URL])
    func waitUntilForgotten(_ paths: [String], timeout: Duration, every: Duration) async -> Set<String>
    func activeFontURLs() -> [URL]
    func isActive(_ url: URL) -> Bool
    func isActive(_ url: URL, scope: CTFontManagerScope) -> Bool
    func offFontPaths() -> Set<String>
}

extension FontRegistrar {
    public func registerUnderSession(_ urls: [URL]) async -> (failed: Set<String>, already: Set<String>) {
        (await register(urls, scope: .persistent), [])
    }

    public func registerForSession(_ urls: [URL]) async -> (failed: Set<String>, already: Set<String>) {
        (await register(urls, scope: .session), [])
    }

    public func isActive(_ url: URL, scope: CTFontManagerScope) -> Bool { isActive(url) }
    public func offFontPaths() -> Set<String> { [] }
}

protocol ImportWaiting {
    func confirmed(on: Set<String>, off: Set<String>)
}

public struct CoreTextRegistrar: FontRegistrar, ImportWaiting {
    private let onLateCompletion: (@Sendable (Set<String>) -> Void)?

    private let waiting = OSAllocatedUnfairLock(initialState: [String: (count: Int, on: Bool)]())

    func timedOut(_ paths: Set<String>, enabling: Bool, failed: Set<String>) {
        guard onLateCompletion != nil else { return }
        waiting.withLock { state in
            for path in paths {
                state[path] = ((state[path]?.count ?? 0) + 1, enabling != failed.contains(path))
            }
        }
    }

    func confirmed(on: Set<String>, off: Set<String>) {
        waiting.withLock { state in
            for path in Array(state.keys) {
                if on.contains(path) { state[path]?.on = true }
                else if off.contains(path) { state[path]?.on = false }
            }
        }
    }

    func finishWaiting(_ paths: Set<String>, fallback: Set<String>) -> Set<String> {
        waiting.withLock { state in
            var on = fallback.intersection(paths).subtracting(state.keys)
            for path in paths {
                guard let entry = state[path] else { continue }
                if entry.on { on.insert(path) }
                if entry.count == 1 { state[path] = nil } else { state[path]?.count -= 1 }
            }
            return on
        }
    }

    func stillWaiting(_ paths: Set<String>) -> Set<String> {
        waiting.withLock { paths.intersection($0.keys) }
    }

    private func lateHandler(_ gate: DispatchGroup) -> (@Sendable (Set<String>) -> Void)? {
        guard let onLateCompletion else { return nil }
        return { paths in
            gate.notify(queue: .global(qos: .utility)) { onLateCompletion(paths) }
        }
    }

    public init(onLateCompletion: (@Sendable (Set<String>) -> Void)? = nil) {
        self.onLateCompletion = onLateCompletion
    }

    private static func fontdTimeout(for count: Int) -> TimeInterval { 15 + 0.05 * Double(count) }

    private static func deduplicated(_ urls: [URL]) -> [URL] {
        var seen = Set<String>()
        seen.reserveCapacity(urls.count)
        return urls.filter { seen.insert($0.path(percentEncoded: false)).inserted }
    }

    public func register(_ urls: [URL], scope: CTFontManagerScope) async -> Set<String> {
        await register(urls, scope: scope, underSession: false).failed
    }

    public func registerUnderSession(_ urls: [URL]) async -> (failed: Set<String>, already: Set<String>) {
        await register(urls, scope: .persistent, underSession: true)
    }

    public func registerForSession(_ urls: [URL]) async -> (failed: Set<String>, already: Set<String>) {
        await register(urls, scope: .session, underSession: false)
    }

    private func register(_ urls: [URL], scope: CTFontManagerScope, underSession: Bool) async -> (failed: Set<String>, already: Set<String>) {
        let unique = Self.deduplicated(urls)
        // fontd isn't held back by Cicero's stop on downloads: given a file a cloud service took off the Mac, it would download it.
        let online = Set(unique.lazy.map { $0.path(percentEncoded: false) }.filter(Reachability.isOnlineOnly))
        let urls = online.isEmpty ? unique : unique.filter { !online.contains($0.path(percentEncoded: false)) }
        guard !urls.isEmpty else { return (online, []) }
        let gate = DispatchGroup()
        gate.enter()
        defer { gate.leave() }
        let late = scope == .persistent ? lateHandler(gate) : nil
        let result = await Self.perform(urls, ignoring: underSession ? nil : .alreadyRegistered, undone: { underSession || !Self.isActive($0, scope: scope) }, onLate: late) { handler in
            CTFontManagerRegisterFontURLs(urls as CFArray, scope, true, handler)
        }
        let ignored = Self.given(result.ignored, among: urls)
        let failed = Self.given(result.failed, among: urls)
        if result.timedOut, scope == .persistent {
            timedOut(Set(urls.map { $0.path(percentEncoded: false) }), enabling: true, failed: failed)
        }
        guard scope == .persistent, !underSession else {
            return (failed.union(online), result.timedOut ? [] : ignored.subtracting(failed))
        }
        // A file turned off in macOS stays off when registered again, and so does a new one registered for good where a file turned off was a moment ago, until fontd notices the old one went.
        let candidates = urls.filter { url in
            let path = url.path(percentEncoded: false)
            return !failed.contains(path) && !isActive(url, scope: scope)
        }
        if !candidates.isEmpty {
            let off = Self.offListPaths()
            let disabled = candidates.filter { url in
                let path = url.path(percentEncoded: false)
                return ignored.contains(path) || off.contains(path) || LibraryScanner.linkedPaths(path).contains(where: off.contains)
            }
            if !disabled.isEmpty { _ = await setEnabled(disabled, true) }
        }
        return (failed.union(online), [])
    }

    public func unregister(_ urls: [URL], scope: CTFontManagerScope) async -> Set<String> {
        let urls = Self.deduplicated(urls)
        guard !urls.isEmpty else { return [] }
        let gate = DispatchGroup()
        gate.enter()
        defer { gate.leave() }
        let result = await Self.perform(urls, ignoring: .notRegistered, undone: { Self.isActive($0, scope: scope) }, onLate: scope == .persistent ? lateHandler(gate) : nil) { handler in
            CTFontManagerUnregisterFontURLs(urls as CFArray, scope, handler)
        }
        let failed = Self.given(result.failed, among: urls)
        if result.timedOut, scope == .persistent {
            timedOut(Set(urls.map { $0.path(percentEncoded: false) }), enabling: false, failed: failed)
        }
        return failed
    }

    public func unregisterNow(_ urls: [URL], scope: CTFontManagerScope) {
        let urls = Self.deduplicated(urls)
        guard !urls.isEmpty else { return }
        let finished = DispatchSemaphore(value: 0)
        CTFontManagerUnregisterFontURLs(urls as CFArray, scope) { _, done in
            if done { finished.signal() }
            return true
        }
        _ = finished.wait(timeout: .now() + 3)
    }

    public func setEnabled(_ urls: [URL], _ enabled: Bool) async -> Set<String> {
        let urls = Self.deduplicated(urls)
        guard !urls.isEmpty else { return [] }
        let gate = DispatchGroup()
        gate.enter()
        defer { gate.leave() }
        let allPaths = Set(urls.map { $0.path(percentEncoded: false) }), late = lateHandler(gate)
        let timedOut = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            let state = OSAllocatedUnfairLock(initialState: (resumed: false, timedOut: false))
            let resume: @Sendable (Bool) -> Bool = { timedOut in
                let first = state.withLock { s -> Bool in
                    if s.resumed { return false }
                    s.resumed = true; s.timedOut = timedOut; return true
                }
                if first { continuation.resume(returning: timedOut) }
                return first
            }
            DispatchQueue.global(qos: .userInitiated).async {
                Self.setEnabledNow(urls, enabled)
                if !resume(false), state.withLock(\.timedOut) { late?(allPaths) }
            }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + Self.fontdTimeout(for: urls.count)) { _ = resume(true) }
        }
        if timedOut {
            let failed = await Self.boundedPending(urls, enabled: enabled, timeout: 5)
            self.timedOut(allPaths, enabling: enabled, failed: failed)
            return failed
        }
        let parentLinks = Self.parentLinkedPrefixes(for: urls)
        var pending = urls.filter { Self.isActive($0, parentLinks: parentLinks) != enabled }
        let deadline = ContinuousClock.now + .seconds(1)
        while !pending.isEmpty, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(50))
            pending = pending.filter { Self.isActive($0, parentLinks: parentLinks) != enabled }
            if Task.isCancelled { break }
        }
        return Set(pending.map { $0.path(percentEncoded: false) })
    }

    private static func boundedPending(_ urls: [URL], enabled: Bool, timeout: TimeInterval) async -> Set<String> {
        await withCheckedContinuation { continuation in
            let resumed = OSAllocatedUnfairLock(initialState: false)
            let resume: @Sendable (Set<String>) -> Void = { result in
                if resumed.withLock({ let first = !$0; $0 = true; return first }) { continuation.resume(returning: result) }
            }
            let all = Set(urls.map { $0.path(percentEncoded: false) })
            // Asking about each file takes fontd too, which may not answer either.
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout) { resume(all) }
            DispatchQueue.global(qos: .utility).async {
                let parentLinks = Self.parentLinkedPrefixes(for: urls)
                resume(Set(urls.filter { Self.isActive($0, parentLinks: parentLinks) != enabled || enabled && Self.isActive($0, scope: .session) }.map { $0.path(percentEncoded: false) }))
            }
        }
    }

    public func disableNow(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        let finished = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .userInitiated).async {
            Self.setEnabledNow(urls, false)
            finished.signal()
        }
        _ = finished.wait(timeout: .now() + 3)
    }

    private static func setEnabledNow(_ urls: [URL], _ enabled: Bool) {
        let parentLinks = parentLinkedPrefixes(for: urls)
        // Each font by its file and PostScript name, never the descriptors CoreText makes from the file: those would turn off every file with fonts of those names in the Fonts folders too.
        let names: @Sendable (URL) -> [(path: String, name: String)] = { url in
            let path = url.path(percentEncoded: false)
            let paths = [path] + linkedPaths(for: path, parentLinks: parentLinks)
            return (CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor] ?? []).flatMap { font -> [(String, String)] in
                guard let name = CTFontDescriptorCopyAttribute(font, kCTFontNameAttribute) as? String else { return [] }
                return paths.map { ($0, name) }
            }
        }
        let pairs = urls.count > 4 ? urls.concurrentMap(names).flatMap { $0 } : urls.flatMap(names)
        let descriptors = pairs.map {
            CTFontDescriptorCreateWithAttributes([kCTFontURLAttribute: URL(fileURLWithPath: $0.path), kCTFontNameAttribute: $0.name] as CFDictionary)
        }
        guard !descriptors.isEmpty else { return }
        CTFontManagerEnableFontDescriptors(descriptors as CFArray, enabled)
    }

    private static func parentLinkedPrefixes(for urls: [URL]) -> [String: [String]] {
        var result: [String: [String]] = [:]
        for url in urls {
            let parent = (url.path(percentEncoded: false) as NSString).deletingLastPathComponent
            if result[parent] == nil {
                result[parent] = LibraryScanner.linkedPaths(parent).sorted()
            }
        }
        return result
    }

    private static func linkedPaths(for path: String, parentLinks: [String: [String]]) -> [String] {
        var info = stat()
        if lstat(path, &info) == 0, info.st_mode & S_IFMT != S_IFLNK {
            let ns = path as NSString
            let parent = ns.deletingLastPathComponent
            if let prefixes = parentLinks[parent] {
                guard !prefixes.isEmpty else { return [] }
                let name = ns.lastPathComponent
                return prefixes.map { ($0 as NSString).appendingPathComponent(name) }
            }
        }
        return LibraryScanner.linkedPaths(path).sorted()
    }

    public func waitUntilForgotten(_ paths: [String], timeout: Duration, every: Duration) async -> Set<String> {
        var left = Set(paths)
        let deadline = ContinuousClock.now + timeout
        while true {
            // Asked about the files, fontd runs, and it lets go of gone files only while it does.
            for path in left { _ = CTFontManagerGetScopeForURL(URL(fileURLWithPath: path) as CFURL) }
            let off = Self.offListPaths()
            left = left.filter { path in
                off.contains(path) || LibraryScanner.linkedPaths(path).contains(where: off.contains)
            }
            if left.isEmpty || ContinuousClock.now >= deadline || Task.isCancelled { return left }
            do { try await Task.sleep(for: every) } catch { return left }
        }
    }

    static func offListPaths() -> Set<String> {
        let domain = "com.apple.FontRegistry.user" as CFString
        CFPreferencesAppSynchronize(domain)
        let entries = CFPreferencesCopyAppValue("DisabledFonts" as CFString, domain) as? [String] ?? []
        var raw = Set<Substring>()
        raw.reserveCapacity(entries.count)
        for entry in entries {
            if let range = entry.range(of: "#postscript-name=", options: .backwards) {
                raw.insert(entry[..<range.lowerBound])
            } else {
                raw.insert(entry[...])
            }
        }
        var paths = Set<String>()
        paths.reserveCapacity(raw.count)
        for item in raw {
            if let path = URL(string: String(item))?.path(percentEncoded: false) { paths.insert(path) }
        }
        return paths
    }

    public func activeFontURLs() -> [URL] {
        CTFontManagerCopyAvailableFontURLs() as? [URL] ?? []
    }

    public func offFontPaths() -> Set<String> {
        Self.offListPaths()
    }

    public func isActive(_ url: URL) -> Bool {
        Self.isActive(url)
    }

    public func isActive(_ url: URL, scope: CTFontManagerScope) -> Bool {
        Self.isActive(url, scope: scope)
    }

    private static func isActive(_ url: URL) -> Bool {
        if CTFontManagerGetScopeForURL(url as CFURL) != .none { return true }
        // CoreText knows a file registered through a symlink only by its path with the symlink resolved.
        return LibraryScanner.linkedPaths(url.path(percentEncoded: false)).contains { path in
            CTFontManagerGetScopeForURL(URL(fileURLWithPath: path, isDirectory: false) as CFURL) != .none
        }
    }

    private static func isActive(_ url: URL, scope: CTFontManagerScope) -> Bool {
        if CTFontManagerGetScopeForURL(url as CFURL) == scope { return true }
        return LibraryScanner.linkedPaths(url.path(percentEncoded: false)).contains { path in
            CTFontManagerGetScopeForURL(URL(fileURLWithPath: path, isDirectory: false) as CFURL) == scope
        }
    }

    private static func isActive(_ url: URL, parentLinks: [String: [String]]) -> Bool {
        if CTFontManagerGetScopeForURL(url as CFURL) != .none { return true }
        return linkedPaths(for: url.path(percentEncoded: false), parentLinks: parentLinks).contains { path in
            CTFontManagerGetScopeForURL(URL(fileURLWithPath: path, isDirectory: false) as CFURL) != .none
        }
    }

    private static func given(_ named: Set<String>, among urls: [URL]) -> Set<String> {
        guard !named.isEmpty else { return named }
        // CoreText's errors name a file by its path with every symlink resolved.
        return Set(urls.map { $0.path(percentEncoded: false) }.filter { path in
            named.contains(path) || !LibraryScanner.linkedPaths(path).isDisjoint(with: named)
        })
    }

    private static func perform(
        _ urls: [URL], ignoring ignored: CTFontManagerError?, undone: @escaping @Sendable (URL) -> Bool,
        onLate: (@Sendable (Set<String>) -> Void)? = nil,
        _ start: @escaping @Sendable (@escaping (CFArray, Bool) -> Bool) -> Void
    ) async -> FailureCollector.Result {
        let allPaths = Set(urls.map { $0.path(percentEncoded: false) })
        return await withCheckedContinuation { continuation in
            let collector = FailureCollector(ignoring: ignored, allPaths: allPaths, onLate: onLate, continuation: continuation)
            DispatchQueue.global(qos: .userInitiated).async {
                guard collector.isWaiting else { return }
                start { errors, done in
                    collector.add(errors as! [CFError])
                    if done { collector.finish() }
                    return true
                }
            }
            // fontd can hang, and a call that never finishes would hold up every one after it.
            let timeout = Self.fontdTimeout(for: urls.count)
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout) {
                guard collector.isWaiting else { return }
                // Asking about each file takes fontd too, which may not answer either.
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 5) { collector.finish(failing: allPaths, timedOut: true) }
                collector.finish(failing: Set(urls.filter(undone).map { $0.path(percentEncoded: false) }), timedOut: true)
            }
        }
    }

    private final class FailureCollector: @unchecked Sendable {
        typealias Result = (failed: Set<String>, ignored: Set<String>, timedOut: Bool)

        private let lock = NSLock()
        private let ignoredCode: CTFontManagerError?
        private let allPaths: Set<String>
        private let onLate: (@Sendable (Set<String>) -> Void)?
        private var continuation: CheckedContinuation<Result, Never>?
        private var didTimeOut = false
        private var failed = Set<String>()
        private var ignored = Set<String>()

        init(ignoring: CTFontManagerError?, allPaths: Set<String>, onLate: (@Sendable (Set<String>) -> Void)?, continuation: CheckedContinuation<Result, Never>) {
            ignoredCode = ignoring
            self.allPaths = allPaths
            self.onLate = onLate
            self.continuation = continuation
        }

        var isWaiting: Bool {
            lock.withLock { continuation != nil }
        }

        func add(_ errors: [CFError]) {
            lock.withLock {
                for error in errors {
                    let info = CFErrorCopyUserInfo(error) as? [String: Any]
                    let paths = (info?[kCTFontManagerErrorFontURLsKey as String] as? [URL] ?? []).map { $0.path(percentEncoded: false) }
                    if ignoredCode == nil, paths.isEmpty {
                        failed.formUnion(allPaths)
                    } else if CFErrorGetCode(error) == (ignoredCode ?? .alreadyRegistered).rawValue {
                        ignored.formUnion(paths)
                    } else {
                        failed.formUnion(paths)
                    }
                }
            }
        }

        func finish(failing extra: Set<String> = [], timedOut: Bool = false) {
            enum Action { case resume(CheckedContinuation<Result, Never>, Result), notifyLate, ignore }
            let action: Action = lock.withLock {
                if let continuation {
                    self.continuation = nil
                    if timedOut { didTimeOut = true }
                    return .resume(continuation, (failed.union(extra), ignored, timedOut))
                }
                if !timedOut && didTimeOut { didTimeOut = false; return .notifyLate }
                return .ignore
            }
            switch action {
            case .resume(let continuation, let result): continuation.resume(returning: result)
            case .notifyLate: if let onLate { let paths = allPaths; DispatchQueue.global(qos: .utility).async { onLate(paths) } }
            case .ignore: break
            }
        }
    }
}

public struct ActivationResult: Sendable {
    public var records: ActivationRecords
    public var succeeded: Int
    public var failed: [String]
    public var message: String
    public var placed: [String: String] = [:]
    public var retainedSources = Set<String>()
    public var trashed: [String: String] = [:]
    public var switched: [FaceID: String] = [:]
    public var onlineOnly: [String] = []
    public var keptNote: String?
    public var heldByOtherApp = false

    public init(records: ActivationRecords, succeeded: Int, failed: [String], message: String) {
        self.records = records
        self.succeeded = succeeded
        self.failed = failed
        self.message = message
    }
}

public struct TrashPlan: Sendable, Identifiable {
    public fileprivate(set) var libraryRoot: String?
    public let id = UUID()
    public var title: String
    public var paths: [String]
    public var otherFamilies: [String]
    public var protectedCount: Int
    public var removedFamilies: [String]
    public var includesCopies = true
    public var drives: TrashDrives?
    public var spareCopiesOf: Library?
    var stamps: [String: SharedFontStamp] = [:]
    var unstamped: [String: SharedFontStamp.Attributes] = [:]
    var placeholders: [String: SharedFontStamp.Attributes] = [:]

    public var officeSources: [String: OfficeCopy] = [:]

    public var sharedPlaceholders: [String] {
        var required = Set(placeholders.keys)
        if let library = spareCopiesOf {
            let removed = Set(paths)
            let online = Set(library.onlineOnlyFiles[WatchedFolder.fontLibraryID] ?? [])
            for family in library.families {
                for face in family.faces {
                    let copies = [face.face.path] + face.otherCopies
                    if !removed.isDisjoint(with: copies) { required.formUnion(copies.filter(online.contains)) }
                }
            }
        }
        return Array(required)
    }

    mutating func verifyOfficeSources(_ current: [String: OfficeCopy]) -> Bool {
        for (path, placeholder) in placeholders where officeSources[path] == nil {
            guard let stamp = SharedFontStamp(path), placeholder.sameVersion(as: stamp.attributes) else { return false }
            stamps[path] = stamp
            placeholders[path] = nil
        }
        for (path, copy) in officeSources {
            guard current[path] == copy, let stamp = SharedFontStamp(path), stamp.digest == copy.digest else { return false }
            placeholders[path] = nil
            stamps[path] = stamp
        }
        return true
    }

    func unchanged(_ path: String) -> Bool {
        if let placeholder = placeholders[path] { return SharedFontStamp.Attributes(path, online: true) == placeholder }
        if let stamp = stamps[path] { return SharedFontStamp(path, previous: stamp) == stamp }
        return false
    }
    public var leavesOnlyAdobeFonts = false

    public func sharedRemovals(in library: Library, root: String) -> Set<String> {
        let trashed = Set(paths)
        guard paths.contains(where: { $0.hasPrefix(root + "/") }) else { return [] }
        var removed = Set<String>()
        for family in library.families {
            let files = family.faces.flatMap { [$0.face.path] + $0.otherCopies } + (library.onlineOnlyFamilies[family.id] ?? [])
            if files.allSatisfy(trashed.contains), files.contains(where: { $0.hasPrefix(root + "/") }) { removed.insert(family.id) }
        }
        return removed
    }

    public init(title: String, paths: [String], otherFamilies: [String], protectedCount: Int, removedFamilies: [String],
                includesCopies: Bool = true, spareCopiesOf: Library? = nil) {
        self.title = title
        self.paths = paths
        self.otherFamilies = otherFamilies
        self.protectedCount = protectedCount
        self.removedFamilies = removedFamilies
        self.includesCopies = includesCopies
        self.spareCopiesOf = spareCopiesOf
    }
}

public struct ActivationEngine: Sendable {
    let locations: Locations
    let registrar: any FontRegistrar
    public var trash: @Sendable (URL) throws -> URL?
    public var trashAsAdministrator: @Sendable ([URL]) async -> Set<String> = { await AdministratorTrash.move($0) }
    public var fontLibrary: URL?
    public var syncing = false
    public var ownSyncFile: String?
    var identityFolders: [WatchedFolder] = []
    public mutating func configureLibrary(_ data: UserData) {
        identityFolders = data.folders
        fontLibrary = data.fontLibrary?.url
        installsIntoFontLibrary = fontLibrary != nil
        importsIntoLibrary = data.importsIntoLibrary
        forcedOffice = nil
    }

    private(set) var forcedOffice: Bool? = false
    var officeEnabled: Bool {
        get { forcedOffice ?? (fontLibrary != nil && installsIntoFontLibrary) }
        set { forcedOffice = newValue }
    }
    public var installsIntoFontLibrary = false
    let importWatch = ImportWatch()
    var importHashHook: (@Sendable () -> Void)?
    public var importsIntoLibrary = true
    var usesLibraryForImports: Bool { installsIntoFontLibrary && importsIntoLibrary }
    public var appFontFolders: [URL] = []
    public var comparesOnlyLibrary = false
    public var confirmationWait: Duration = .seconds(2)
    public var forgetWait: Duration = .seconds(10)
    var officeReserve: Int64 = 5_000_000_000
    enum FirstImportPoint: CaseIterable, Sendable { case staged, saved, published }
    var firstImportHook: (@Sendable (FirstImportPoint) throws -> Void)?
    var settleFileHook: (@Sendable (_ action: SettleFileAction, _ after: Bool) throws -> Void)?

    let lastActive: LastActiveVersions?
    public var remembersOff = true
    public var allowedVersionPaths: Set<String>?
    public var versionChoices = [String: String]()
    var onlineOnlyFamilies = [String: [String]]()
    var libraryStamps = [String: SharedFontStamp]()
    let readStamps = VersionStamps()

    public init(locations: Locations, registrar: any FontRegistrar = CoreTextRegistrar(), versionDefaults: UserDefaults? = nil) {
        trash = { try Trash.move($0, support: locations.support) }
        lastActive = versionDefaults.map { LastActiveVersions(defaults: $0) }
        self.locations = locations
        self.registrar = registrar
    }

    @concurrent
    public func activate(_ faces: [LibraryFace], method: InstallMethod, records: ActivationRecords) async -> ActivationResult {
        let (result, deferredOffice) = await turnOn(faces, method: method, records: records)
        return await completingOffice(result, only: records.inPlace.symmetricDifference(result.records.inPlace),
                                      deferred: deferredOffice)
    }

    private func turnOn(_ rows: [LibraryFace], method: InstallMethod, records: ActivationRecords) async -> (ActivationResult, Set<String>) {
        let faces = rows.map { $0.first() }
        let signpost = Signposts.activation.beginInterval("Activate", "\(faces.count) faces")
        defer { Signposts.activation.endInterval("Activate", signpost) }
        var records = records
        followRenamedOrigins(of: faces, records: &records)
        var failed: [String] = []
        var toCopy: [(path: String, family: String)] = []
        var toRegister: [(path: String, original: String, record: Bool)] = []
        let versions = versionsToTurnOn(faces.map { installedCopy(of: $0, records: records) }, records: records)
        let chosen = Array(zip(rows.map(\.id), versions))
        let targets = Self.uniqueByPath(versions).filter(\.canActivate)
        guard await cancelTurningOff(targets.map(\.face.path)) else {
            return (ActivationResult(records: records, succeeded: 0, failed: targets.map(\.face.path), message: UserData.unreadableMessage), [])
        }
        // A session registration of the same file would shadow the permanent one. One of a file in a Fonts folder ends only once the file is on there (below), as ending it first would take the file off macOS's list of fonts it has off, and leave it off.
        let temporary = targets.map(\.face.path).filter { records.temporary[$0] != nil }
        let sessionOnly = temporary.filter { !isInsideFontsFolder($0) }
        var parked: [String: (TemporaryRecord, UnsettledEntry)] = [:]
        for path in sessionOnly where records.appFolderOrigins[path] != nil {
            if let prior = records.temporary[path] { parked[path] = (prior, .capture(path, wantOn: true)) }
        }
        let stuckInSession = sessionOnly.isEmpty ? [] : await registrar.unregister(sessionOnly.map(Self.url), scope: .session)
        for path in sessionOnly where !stuckInSession.contains(path) { records.temporary[path] = nil }
        failed.append(contentsOf: stuckInSession.sorted())
        var succeeded = 0
        for face in targets where !stuckInSession.contains(face.face.path) {
            let path = face.face.path
            if let copy = records.office[path], copy.owns(copy.path, in: locations.userFonts), SharedFontStamp(path) == nil {
                if await registerAndConfirm([copy.path], scope: .persistent).isEmpty {
                    records.inPlace.insert(path)
                    succeeded += 1
                } else { failed.append(path) }
            } else if needsCopy(face, method: method, records: records) {
                toCopy.append((path, face.face.familyName))
            } else if records.appFolderOrigins[path] != nil {
                do {
                    let destination = try moveBackToAppFolder(path, records: &records)
                    if let prior = parked.removeValue(forKey: path) {
                        parked[destination] = (prior.0, .capture(destination, wantOn: true))
                    }
                    toRegister.append((destination, path, true))
                } catch {
                    failed.append(path)
                }
            } else {
                toRegister.append((path, path, !isInsideFontsFolder(path)))
            }
        }
        let targetPaths = Set(targets.map(\.face.path))
        for path in toCopy.flatMap({ outdatedCopies(of: $0.path, keeping: targetPaths, records: records) }) where didTrash(Self.url(path)) {
            records.installedCopies[path] = nil
            removeEmptyFolders(around: path)
        }
        var copies: [PlacedCopy] = []
        Signposts.activation.withIntervalSignpost("Copy", "\(toCopy.count) files") {
            for (path, family) in toCopy {
                do {
                    copies.append(try placeCopy(of: path, family: family, records: records))
                } catch {
                    failed.append(path)
                }
            }
        }
        let inFontsFolders = (toRegister.map(\.path) + copies.filter { !$0.isNew }.map(\.destination)).filter(isInsideFontsFolder)
        let blocked = await cancelTurningOff(copies.filter { !$0.isNew }.map(\.destination)) ? Set<String>() : Set(copies.filter { !$0.isNew }.map(\.destination))
        let enabling = inFontsFolders.filter { !blocked.contains($0) }
        var stillOff = enabling.isEmpty ? Set<String>() : await registrar.setEnabled(enabling.map(Self.url), true)
        stillOff.formUnion(blocked)
        // One that was on for a while seems on either way. With its session registration ended, it's on only if it went on.
        let wereTemporary = temporary.filter { isInsideFontsFolder($0) && !stillOff.contains($0) }
        var stuckSession: Set<String> = []
        if !wereTemporary.isEmpty {
            stuckSession = await registrar.unregister(wereTemporary.map(Self.url), scope: .session)
            for path in wereTemporary where !stuckSession.contains(path) {
                records.temporary[path] = nil
                if !registrar.isActive(Self.url(path), scope: .persistent) { stillOff.insert(path) }
            }
        }
        let enabled = Set(inFontsFolders).subtracting(stillOff).subtracting(stuckSession)
        let allRegistering = (toRegister.map(\.path) + copies.map(\.destination)).filter { !enabled.contains($0) && !stuckSession.contains($0) }
        var officeDeferred = Set<String>()
        if officeEnabled {
            let candidates = allRegistering.filter { isInFontLibrary($0) && records.office[$0] == nil && records.temporary[$0] == nil }
            if !candidates.isEmpty { officeDeferred = Set(candidates) }
        }
        let registering = allRegistering.filter { !officeDeferred.contains($0) && !blocked.contains($0) }
        var stuck = registering.isEmpty ? Set<String>() : await registerAndConfirm(registering, scope: .persistent)
        stuck.formUnion(blocked)
        stuck.formUnion(stuckSession)
        for path in temporary where isInsideFontsFolder(path) && !stuck.contains(path) {
            records.temporary[path] = nil
        }
        for (path, original, record) in toRegister {
            if stuck.contains(path) {
                failed.append(original)
            } else {
                if record { records.inPlace.insert(path) }
                succeeded += 1
            }
        }
        let installed = keep(copies, stuck: stuck, records: &records, failed: &failed)
        for copy in installed { records.appFolderOrigins[copy.source] = nil }
        succeeded += installed.count
        if !parked.isEmpty {
            let refused = Set(failed).union(stuck)
            await restoreSessions(parked.filter { refused.contains($0.key) }, records: &records)
        }
        let done = Set(targets.map(\.face.path)).subtracting(failed)
        let message = Self.message("Activated", "activate", succeeded: succeeded, failed: failed.count,
                                   done: Self.names(of: versions, in: done), undone: Self.names(of: versions, in: Set(failed)))
        let removed = removeOriginals(of: installed.filter { copy in
            isInInactiveFolder(copy.source)
                && !records.installedCopies.contains { $0.key != copy.destination && $0.value == copy.source }
        })
        for copy in removed where isInInactiveFolder(copy.source) && !isInFontLibrary(copy.destination) {
            records.installedCopies[copy.destination] = nil
        }
        var result = ActivationResult(records: records, succeeded: succeeded, failed: failed, message: message)
        result.switched = Self.switches(chosen)
        return (result, officeDeferred)
    }

    @concurrent
    public func place(_ paths: [String], into folder: URL, named name: String, moving: Bool = false,
                      records: ActivationRecords) async -> ActivationResult {
        var failed: [String] = []
        var copies: [PlacedCopy] = []
        for path in Set(paths).sorted() {
            do {
                copies.append(try placeCopy(of: path, family: nil, into: folder))
            } catch {
                failed.append(path)
            }
        }
        let canMove = moving ? await cancelTurningOff(copies.map(\.source)) : true
        let completed = moving ? (canMove ? removeOriginals(of: copies) : []) : copies
        let removed = Set(completed.map(\.source))
        let left = copies.filter { !removed.contains($0.source) }
        let retained = left.filter(\.isNew)
        failed += left.filter { !$0.isNew }.map(\.source)
        var messages: [String] = []
        if !completed.isEmpty || !failed.isEmpty {
            let unmoved = completed.isEmpty || failed.isEmpty ? failed.count : failed.count + retained.count
            let message = Self.message(moving ? "Moved" : "Copied", moving ? "move" : "copy", succeeded: completed.count, failed: unmoved,
                                       done: FontNames.describe(FontNames.fonts(inFiles: completed.map(\.destination))),
                                       undone: FontNames.describe(FontNames.fonts(inFiles: failed)))
            messages.append(String(localized: "\(message) into “\(name)”"))
        }
        if !retained.isEmpty { messages.append(Self.retainedMessage(copies: retained.map(\.destination))) }
        var result = ActivationResult(records: records, succeeded: completed.count, failed: failed, message: messages.joined(separator: ". "))
        result.retainedSources = Set(retained.map(\.source))
        result.placed = Dictionary(copies.map { ($0.source, $0.destination) }, uniquingKeysWith: { first, _ in first })
        return result
    }

    public static func removeVerifiedDuplicate(_ path: String, keeping twin: String) -> Bool {
        let holding = Self.url(path).deletingLastPathComponent().appendingPathComponent(".cicero-rm-\(UUID().uuidString)", isDirectory: false).path
        return removeVerifiedDuplicate(path, keeping: twin, holding: holding)
    }

    static func removeVerifiedDuplicate(_ path: String, keeping twin: String, holding: String) -> Bool {
        guard canRemoveDuplicate(path, keeping: twin), renameExclusively(path, to: holding) else { return false }
        if removeHeldDuplicate(holding, keeping: twin) { return true }
        _ = renameExclusively(holding, to: path)
        return false
    }

    static func removeHeldDuplicate(_ holding: String, keeping twin: String) -> Bool {
        canRemoveDuplicate(holding, keeping: twin) && unlink(holding) == 0
    }

    private static func canRemoveDuplicate(_ path: String, keeping twin: String) -> Bool {
        let kept = realFile(url(twin)).path
        guard !isProtected(path), let copy = SharedFontStamp.Attributes(path), let original = SharedFontStamp.Attributes(kept),
              OfficeCopy.volumeUUID(for: path) != nil, OfficeCopy.volumeUUID(for: kept) != nil,
              isIdenticalCopy(path, of: kept), realFile(url(twin)).path == kept,
              let latestOriginal = SharedFontStamp.Attributes(kept), let latestCopy = SharedFontStamp.Attributes(path) else { return false }
        if latestOriginal == original && latestCopy == copy { return true }
        // File Provider can update the change time during the first read of a new file.
        guard latestOriginal.version == original.version, latestCopy.version == copy.version else { return false }
        return isIdenticalCopy(path, of: kept) && realFile(url(twin)).path == kept
            && SharedFontStamp.Attributes(kept) == latestOriginal && SharedFontStamp.Attributes(path) == latestCopy
    }

    public static func trashVerifiedDuplicate(_ path: String, keeping twin: String, trash: (URL) -> Bool = { Trash.moves($0) }) -> Bool {
        let realCopy = LibraryScanner.realPath(path)
        guard LibraryScanner.realPath(twin) != realCopy, OfficeCopy.volumeUUID(for: path) != nil, OfficeCopy.volumeUUID(for: twin) != nil, isIdenticalCopy(path, of: twin) else { return false }
        let url = Self.url(path), fm = FileManager.default
        let holdDir = url.deletingLastPathComponent().appendingPathComponent(".cicero-hold-\(UUID().uuidString)", isDirectory: true)
        guard (try? fm.createDirectory(at: holdDir, withIntermediateDirectories: false)) != nil else { return false }
        let holding = holdDir.appendingPathComponent(url.lastPathComponent, isDirectory: false).path
        guard renameExclusively(path, to: holding) else { _ = removeIfEmpty(holdDir.path); return false }
        var info = stat()
        if lstat(holding, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
           isIdenticalCopy(holding, of: twin), trash(Self.url(holding)) {
            _ = removeIfEmpty(holdDir.path)
            return true
        }
        _ = renameExclusively(holding, to: path)
        _ = removeIfEmpty(holdDir.path)
        return false
    }

    static func retainedMessage(copies: [String]) -> String {
        let families = FontNames.fonts(inFiles: copies).map(\.family)
        let names = FontNames.describe(families: families) ?? (copies.count == 1
            ? String(localized: "1 font") : String(localized: "\(copies.count.plain) fonts"))
        return copies.count == 1 ? String(localized: "Copied \(names). The original couldn’t be moved.")
            : String(localized: "Copied \(names). The originals couldn’t be moved.")
    }

    public static func installMessage(placed: [String], failed: [String]) -> String {
        Self.message("Installed", "install", succeeded: placed.count, failed: failed.count,
                     done: FontNames.describe(FontNames.fonts(inFiles: placed)),
                     undone: FontNames.describe(FontNames.fonts(inFiles: failed)))
    }

    public func placeForInstall(_ paths: [String], progress: (@MainActor @Sendable (Int, Int) -> Void)? = nil) async -> (placed: [String: String], new: Set<String>, failed: [String]) {
        var placed: [String: String] = [:], new = Set<String>(), failed: [String] = []
        let files = Set(paths).sorted()
        for (index, path) in files.enumerated() {
            do {
                let copy = try placeCopy(of: path, family: nil)
                placed[path] = copy.destination
                if copy.isNew { new.insert(copy.destination) }
            } catch { failed.append(path) }
            await progress?(index + 1, files.count)
        }
        return (placed, new, failed)
    }

    private func keep(_ copies: [PlacedCopy], stuck: Set<String>, records: inout ActivationRecords, failed: inout [String]) -> [PlacedCopy] {
        var kept: [PlacedCopy] = []
        for copy in copies {
            if stuck.contains(copy.destination) {
                failed.append(copy.source)
                if copy.isNew {
                    if Self.removeVerifiedDuplicate(copy.destination, keeping: copy.source) {
                        removeEmptyFolders(around: copy.destination)
                    }
                }
            } else {
                if isInFontLibrary(copy.destination) { records.inPlace.insert(copy.destination) }
                kept.append(copy)
            }
        }
        return kept
    }

    @discardableResult
    private func removeOriginals(of copies: [PlacedCopy]) -> [PlacedCopy] {
        copies.filter { Self.removeVerifiedDuplicate($0.source, keeping: $0.destination) }
    }

    @concurrent
    public func activateTemporarily(_ rows: [LibraryFace], records: ActivationRecords) async -> ActivationResult {
        let faces = rows.map { $0.first() }
        var records = records
        followRenamedOrigins(of: faces, records: &records)
        var failed: [String] = []
        var succeeded = 0
        var done = Set<String>()
        var toRegister: [String] = []
        let session = Self.currentSession()
        let versions = versionsToTurnOn(faces, records: records)
        let chosen = Array(zip(rows.map(\.id), versions))
        let targets = Self.uniqueByPath(versions)
        guard await cancelTurningOff(targets.map(\.face.path), untilQuit: true) else {
            return ActivationResult(records: records, succeeded: 0, failed: targets.map(\.face.path),
                                    message: Self.message("Activated", "activate", succeeded: 0, failed: targets.count))
        }
        // Never one of Creative Cloud's: one only Adobe apps load would be on in every app.
        for face in targets where !face.isAdobeFonts {
            let path = face.face.path
            if records.temporary[path] != nil, face.state.isActive {
                records.temporary[path]?.scope = .untilQuit
                records.temporary[path]?.session = session
                records.temporary[path]?.apps = nil
                done.insert(path)
                succeeded += 1
            } else if !face.state.isActive {
                toRegister.append(path)
            }
        }
        let stuck = await registerAndConfirm(toRegister, scope: .session)
        for path in toRegister {
            if stuck.contains(path) {
                records.temporary[path] = nil
                failed.append(path)
            } else {
                records.temporary[path] = TemporaryRecord(scope: .untilQuit, session: session)
                done.insert(path)
                succeeded += 1
            }
        }
        verifyDisabledSessions(toRegister, records: &records)
        for path in done { records.unsettled[path] = nil }
        let message: String
        if failed.isEmpty, let name = Self.names(of: versions, in: done) {
            message = String(localized: "\(name) activated until Cicero quits")
        } else if failed.isEmpty {
            message = succeeded <= 1 ? String(localized: "Activated until Cicero quits") : String(localized: "Activated \(succeeded.plain) files until Cicero quits")
        } else {
            message = Self.message("Activated", "activate", succeeded: succeeded, failed: failed.count,
                                   undone: Self.names(of: versions, in: Set(failed)))
        }
        var result = ActivationResult(records: records, succeeded: succeeded, failed: failed, message: message)
        result.switched = Self.switches(chosen)
        return result
    }

    private static func switches(_ chosen: [(FaceID, LibraryFace)]) -> [FaceID: String] {
        Dictionary(chosen.filter { $0.0.path != $0.1.face.path }.map { ($0.0, $0.1.face.path) }, uniquingKeysWith: { first, _ in first })
    }

    public func resolveActivationTargets(_ rows: [LibraryFace], records: inout ActivationRecords) -> (targets: [LibraryFace], switched: [FaceID: String]) {
        let faces = rows.map { $0.first() }
        followRenamedOrigins(of: faces, records: &records)
        let versions = versionsToTurnOn(faces.map { installedCopy(of: $0, records: records) }, records: records)
        return (Self.uniqueByPath(versions).filter(\.canActivate), Self.switches(Array(zip(rows.map(\.id), versions))))
    }

    @concurrent
    private func unregisterPersistent(_ paths: [String]) async -> Set<String> {
        let stuck = await registrar.unregister(paths.map(Self.url), scope: .persistent)
        guard !stuck.isEmpty else { return [] }
        let refused = await registrar.unregister(stuck.sorted().map(Self.url), scope: .session)
        return refused.union(stuck.filter { registrar.isActive(Self.url($0), scope: .persistent) })
    }

    public func deactivate(_ faces: [LibraryFace], records: ActivationRecords) async -> ActivationResult {
        // Moving a file out of a shared folder would take it away from everyone who shares it, so it stays and only its app keeps it on.
        let kept = Self.inSharedAppFolders(faces, records: records)
        var records = records
        var failed: [String] = []
        var locked: [String] = []
        var succeeded = 0
        var inFontsFolder: [String] = []
        var persistent: [String] = []
        var session: [String] = []
        var leaving: [String] = []
        for face in Self.uniqueByPath(faces) {
            let path = face.face.path
            if face.isAdobeFonts {
                locked.append(path)
                continue
            }
            if face.app != nil, records.appFolderOrigins[path] == nil {
                if !kept.contains(path) { leaving.append(path) }
                switch face.state.source {
                case .inPlace, .otherApp: persistent.append(path)
                case .temporary: session.append(path)
                default: break
                }
                continue
            }
            switch face.state.source {
            case nil:
                continue
            case .fontsFolder:
                inFontsFolder.append(path)
            case .temporary where isInsideFontsFolder(path):
                // Ending its session registration would take it off macOS's list of fonts it has off, and macOS would turn it on again later: it's turned off there, which ends the session registration too.
                inFontsFolder.append(path)
            case .inPlace, .otherApp:
                persistent.append(path)
            case .temporary:
                session.append(path)
            case .macOS, .allUsers, .app, .adobeFonts:
                locked.append(path)
            }
        }
        if !inFontsFolder.isEmpty {
            let stillOn = await registrar.setEnabled(inFontsFolder.map(Self.url), false)
            for path in inFontsFolder {
                if stillOn.contains(path) {
                    failed.append(path)
                } else {
                    records.temporary[path] = nil
                    succeeded += 1
                }
            }
            dropNotesOfOff(Set(inFontsFolder).subtracting(stillOn))
        }
        if !persistent.isEmpty {
            let originals = persistent.filter { records.office[$0] == nil || registrar.isActive(Self.url($0)) }
            let stuck = originals.isEmpty ? [] : await unregisterPersistent(originals)
            for path in persistent {
                if stuck.contains(path) {
                    failed.append(path)
                } else {
                    records.inPlace.remove(path)
                    if !leaving.contains(path), !kept.contains(path) { succeeded += 1 }
                }
            }
        }
        if !session.isEmpty {
            let alsoInPlace = session.filter { records.inPlace.contains($0) }
            let stuckForGood = alsoInPlace.isEmpty ? [] : await unregisterPersistent(alsoInPlace)
            for path in alsoInPlace where !stuckForGood.contains(path) { records.inPlace.remove(path) }
            let stuck = await registrar.unregister(session.map(Self.url), scope: .session)
            for path in session {
                if !stuck.contains(path) { records.temporary[path] = nil }
                if stuck.contains(path) || stuckForGood.contains(path) {
                    failed.append(path)
                } else if !leaving.contains(path), !kept.contains(path) {
                    succeeded += 1
                }
            }
        }
        let movingOut = leaving.filter { !failed.contains($0) }
        if !movingOut.isEmpty {
            let movedOut = moveOutOfAppFolders(movingOut, records: &records)
            succeeded += movedOut.succeeded
            failed += movedOut.failed
        }
        let done = Set(inFontsFolder + persistent + session + leaving).subtracting(failed).subtracting(kept)
        var message = failed.isEmpty && succeeded == 0 && !locked.isEmpty
            ? (locked.count == 1 ? String(localized: "This font is managed by macOS or another app") : String(localized: "These fonts are managed by macOS or another app"))
            : Self.message("Deactivated", "deactivate", succeeded: succeeded, failed: failed.count + locked.count,
                           done: Self.names(of: faces, in: done), undone: Self.names(of: faces, in: Set(failed + locked)))
        let notMoved = Set(failed + locked)
        if !notMoved.isEmpty, notMoved.isSubset(of: movingOut), notMoved.allSatisfy({ access(($0 as NSString).deletingLastPathComponent, W_OK) != 0 && errno == EACCES }) {
            let families = Set(faces.filter { notMoved.contains($0.face.path) }.map(\.face.familyName))
            let reason = notMoved.count == 1 || succeeded == 0 && families.count == 1 ? String(localized: "You don’t have permission to change the folder it’s in.") : String(localized: "You don’t have permission to change the folder they’re in.")
            message += ". \(reason)"
        }
        let keptOn = kept.subtracting(failed)
        let note = keptOn.isEmpty ? nil : Self.keptNote(faces.filter { keptOn.contains($0.face.path) })
        if let note {
            message = succeeded == 0 && failed.isEmpty && locked.isEmpty ? note : "\(message)\(message.hasSuffix(".") ? "" : ".") \(note)"
        }
        var result = ActivationResult(records: records, succeeded: succeeded, failed: failed + locked, message: message)
        result.keptNote = note
        return await completingOffice(result, only: Set(persistent + session).intersection(records.office.keys))
    }

    @concurrent
    public func useInAppOnly(_ faces: [LibraryFace], records: ActivationRecords) async -> ActivationResult {
        var records = records
        var failed: [String] = []
        var persistent: [String] = []
        var session: [String] = []
        var returning: [String] = []
        for face in Self.uniqueByPath(faces) where face.app != nil {
            let path = face.face.path
            if records.appFolderOrigins[path] != nil { returning.append(path) }
            switch face.state.source {
            case .inPlace, .otherApp: persistent.append(path)
            case .temporary: session.append(path)
            default: break
            }
        }
        if !persistent.isEmpty {
            let stuck = await unregisterPersistent(persistent)
            for path in persistent where !stuck.contains(path) { records.inPlace.remove(path) }
            failed += persistent.filter(stuck.contains)
        }
        if !session.isEmpty {
            let stuck = await registrar.unregister(session.map(Self.url), scope: .session)
            for path in session where !stuck.contains(path) { records.temporary[path] = nil }
            failed += session.filter(stuck.contains)
        }
        for path in returning where !failed.contains(path) {
            do {
                _ = try moveBackToAppFolder(path, records: &records)
            } catch {
                failed.append(path)
            }
        }
        let succeeded = Set(persistent + session + returning).subtracting(failed).count
        let app = faces.lazy.compactMap(\.app).first.map(FaceState.appDescription) ?? String(localized: "the app")
        let message = failed.isEmpty
            ? String(localized: "Active in \(app) only")
            : Self.message("Updated", "update", succeeded: succeeded, failed: failed.count)
        return ActivationResult(records: records, succeeded: succeeded, failed: failed, message: message)
    }

    public func trashPlan(for faces: [LibraryFace], onlineOnly: [String] = [], removing families: [String], in library: Library, title: String, office: [String: OfficeCopy] = [:]) -> TrashPlan? {
        var paths: [String] = []
        var set = Set<String>()
        var protectedCount = 0
        for path in faces.flatMap({ [$0.face.path] + $0.otherCopies }) + onlineOnly where !set.contains(path) {
            if Self.isProtected(path) {
                protectedCount += 1
            } else {
                paths.append(path)
                set.insert(path)
            }
        }
        guard !paths.isEmpty else { return nil }
        let removing = Set(families)
        let chosen = Set(faces.flatMap { [$0.id] + $0.copies.map(\.face.id) })
        var otherFamilies = library.families
            .filter { !removing.contains($0.id) && $0.rows.contains { set.contains($0.face.path) && !chosen.contains($0.id) } }
            .map(\.id)
        if !onlineOnly.isEmpty {
            otherFamilies += library.onlineOnlyFamilies
                .filter { name, files in !removing.contains(name) && !otherFamilies.contains(name) && files.contains(where: set.contains) }
                .keys.sorted()
        }
        // Forgetting a family with styles left online only or with a protected copy would delete its tags, folders, notes and ratings.
        let removed = families.filter { name in
            (library.family(name).map { $0.faces.allSatisfy { set.contains($0.face.path) && $0.otherCopies.allSatisfy(set.contains) } } ?? false)
                && (library.onlineOnlyFamilies[name] ?? []).allSatisfy(set.contains)
        }
        let includesCopies = faces.contains { face in
            let folders = Set(([face.face.path] + face.otherCopies).filter(set.contains).map { ($0 as NSString).deletingLastPathComponent })
            return folders.count > 1 && Set(folders.map(LibraryScanner.realPath)).count > 1
        }
        var plan = TrashPlan(title: title, paths: paths, otherFamilies: otherFamilies, protectedCount: protectedCount, removedFamilies: removed,
                             includesCopies: includesCopies)
        prepareTrash(&plan, in: library, office: office)
        return plan
    }

    func prepareTrash(_ plan: inout TrashPlan, in library: Library, office: [String: OfficeCopy]) {
        plan.libraryRoot = fontLibrary?.path
        for path in plan.paths {
            if library.unavailableOfficeSources.contains(path) { plan.officeSources[path] = office[path] }
            plan.stamps[path] = library.sharedStamps[path]
            if syncing && isInFontLibrary(path), plan.stamps[path] == nil {
                if let attributes = SharedFontStamp.Attributes(path) { plan.unstamped[path] = attributes }
                else { plan.placeholders[path] = SharedFontStamp.Attributes(path, online: true) }
            }
        }
    }

    public func spareCopiesTrashPlan(_ paths: [String], families: Set<String>, in library: Library, office: [String: OfficeCopy]) -> TrashPlan? {
        let allowed = paths.filter { !Self.isProtected($0) }
        guard !allowed.isEmpty else { return nil }
        let set = Set(allowed)
        let otherFamilies = library.families
            .filter { !families.contains($0.id) && $0.faces.contains { set.contains($0.face.path) || $0.otherCopies.contains(where: set.contains) } }
            .map(\.id)
        var plan = TrashPlan(
            title: allowed.count == 1 ? String(localized: "“\((allowed[0] as NSString).lastPathComponent)”") : String(localized: "\(allowed.count.plain) Files"),
            paths: allowed, otherFamilies: otherFamilies, protectedCount: paths.count - allowed.count, removedFamilies: [],
            includesCopies: false, spareCopiesOf: library
        )
        prepareTrash(&plan, in: library, office: office)
        return plan
    }

    @concurrent
    public func moveToTrash(_ plan: TrashPlan, records: ActivationRecords) async -> ActivationResult {
        var records = records
        var plan = plan
        guard plan.libraryRoot == fontLibrary?.path else {
            return ActivationResult(records: records, succeeded: 0, failed: plan.paths,
                                    message: String(localized: "The library’s sharing status changed. Try again."))
        }
        if !syncing, let fontLibrary, plan.paths.contains(where: isInFontLibrary), SyncPlace.isShared(fontLibrary, ownFile: ownSyncFile) {
            return ActivationResult(records: records, succeeded: 0, failed: plan.paths,
                                    message: String(localized: "The library is now shared. Check it before moving files to the Trash."))
        }
        for (path, attributes) in plan.unstamped {
            if let stamp = SharedFontStamp(path), stamp.attributes == attributes { plan.stamps[path] = stamp }
        }
        guard plan.verifyOfficeSources(records.office),
              !syncing || plan.paths.allSatisfy({ !isInFontLibrary($0) || plan.unchanged($0) }),
              plan.stamps.keys.allSatisfy(plan.unchanged), plan.drives?.filesUnchanged != false else {
            return ActivationResult(records: records, succeeded: 0, failed: plan.paths, message: String(localized: "A font file changed. Check it before moving it to the Trash."))
        }
        // Checked again right before trashing, as a copy may have gone since the plan was made.
        if let library = plan.spareCopiesOf {
            var copies = SpareCopies(library, countingAdobeFonts: plan.leavesOnlyAdobeFonts, shared: syncing ? fontLibrary?.path : nil)
            guard copies.areSpare(Set(plan.paths)) else {
                let message = plan.paths.count == 1 ? String(localized: "Kept the file: it holds the only copy of a font") : String(localized: "Kept the files: some hold the only copy of a font")
                return ActivationResult(records: records, succeeded: 0, failed: plan.paths, message: message)
            }
        }
        var failed: [String] = []
        var succeeded = 0
        guard await cancelTurningOff(plan.paths) else {
            return ActivationResult(records: records, succeeded: 0, failed: plan.paths, message: UserData.unreadableMessage)
        }
        // Not one that's off in the Fonts folder: one that stays would go on again.
        let persistent = plan.paths.filter { records.inPlace.contains($0) || isInsideUserFonts($0) && registrar.isActive(Self.url($0), scope: .persistent) }
        if !persistent.isEmpty {
            _ = await registrar.unregister(persistent.map(Self.url), scope: .persistent)
        }
        let session = plan.paths.filter { records.temporary[$0] != nil }
        if !session.isEmpty { _ = await endSessionRegistrations(session, records: records) }
        var inTrash: [String: String] = [:]
        func trashed(_ path: String) {
            records.installedCopies[path] = nil
            records.inPlace.remove(path)
            records.temporary[path] = nil
            records.appFolderOrigins[path] = nil
            removeEmptyFolders(around: path)
            succeeded += 1
        }
        var forbidden: [String] = []
        var batch = Trash.Batch()
        var skipped = false
        var copies = Set(records.office.keys).intersection(plan.paths)
        for path in plan.paths {
            let volume = plan.stamps[path]?.attributes.volume ?? plan.placeholders[path]?.volume
            let scope = volume.map(Trash.Batch.Scope.volume) ?? .folder((path as NSString).deletingLastPathComponent)
            if batch.stopped(scope) {
                skipped = true
                copies.remove(path)
                failed.append(path)
                continue
            }
            func verifySource() throws {
                guard plan.stamps[path] != nil || plan.placeholders[path] != nil, !plan.unchanged(path) else { return }
                if let fontLibrary, isInFontLibrary(path), FolderAvailability.of(fontLibrary.path) != nil {
                    throw POSIXError(.ENOTCONN)
                }
                throw CocoaError(.fileReadUnknown)
            }
            for attempt in 1...3 {
                do {
                    try verifySource()
                    if let copy = records.office[path] {
                        do {
                            try await removeOffice(copy, source: path)
                            records.office[path] = nil
                        } catch {
                            batch.record(error, in: scope)
                            failed.append(path)
                            break
                        }
                        try verifySource()
                    }
                    let location = try Trash.$asked.withValue(plan.drives) { try trash(Self.url(path)) }
                    if let location { inTrash[path] = location.path }
                    trashed(path)
                    batch.record(nil, in: scope)
                } catch CocoaError.fileWriteNoPermission where !Self.isLocked(path) && !Trash.isCloudItem(Self.url(path)) {
                    batch.record(nil, in: scope)
                    if syncing && isInFontLibrary(path) { failed.append(path) } else { forbidden.append(path) }
                } catch {
                    batch.record(error, in: scope)
                    if attempt < 3, await batch.canRetry(scope, path: path, original: plan.stamps[path]) { continue }
                    failed.append(path)
                }
                break
            }
        }
        if !forbidden.isEmpty {
            let moved = await trashAsAdministrator(forbidden.map(Self.url))
            for path in forbidden {
                if moved.contains(path) { trashed(path) } else { failed.append(path) }
            }
        }
        let kept = persistent.filter { failed.contains($0) && records.office[$0] == nil }
        records.inPlace.subtract(await registerAndConfirm(kept, scope: .persistent))
        let keptSession = session.filter(failed.contains)
        if !keptSession.isEmpty {
            for path in await registerAndConfirm(keptSession, scope: .session) { records.temporary[path] = nil }
            verifyDisabledSessions(keptSession, records: &records)
        }
        let message: String
        if failed.isEmpty {
            message = succeeded <= 1 ? String(localized: "Moved to the Trash") : String(localized: "Moved \(succeeded.plain) files to the Trash")
        } else if succeeded == 0 {
            message = failed.count == 1 ? String(localized: "Couldn’t move the file to the Trash") : String(localized: "Couldn’t move \(failed.count.plain) files to the Trash")
        } else {
            message = String(localized: "Couldn’t move \(failed.count.plain) of \((succeeded + failed.count).plain) files to the Trash")
        }
        var result = ActivationResult(records: records, succeeded: succeeded, failed: failed, message: message)
        result.trashed = inTrash
        if skipped { result.message += String(localized: ". Cicero stopped after repeated errors. Check the disk and try again.") }
        return await completingOffice(result, only: copies.intersection(failed))
    }

    public enum PutBackProblem: Sendable, Equatable {
        case notInTrash
        case pathTaken
        case failed
    }

    public func putBack(_ trashed: [String: String], off: Set<String> = []) async -> (back: [String], problems: [String: PutBackProblem]) {
        let fm = FileManager.default
        var back: [String] = []
        var problems: [String: PutBackProblem] = [:]
        var offInFontsFolder: [String: String] = [:]
        guard await cancelTurningOff(trashed.keys) else { return ([], trashed.mapValues { _ in .failed }) }
        for (path, location) in trashed.sorted(by: { $0.key < $1.key }) {
            guard Self.exists(location) else { problems[path] = .notInTrash; continue }
            guard Self.diskIsThere(path) else { problems[path] = .failed; continue }
            if isInFontLibrary(path), let fontLibrary, !Self.isFolder(fontLibrary.path) || syncing && !Self.isFolder(SyncFolder(library: fontLibrary).url.path) {
                problems[path] = .failed
                continue
            }
            guard !Self.exists(path) else { problems[path] = .pathTaken; continue }
            // macOS turns on whatever arrives in a Fonts folder, and turning a file off before macOS has it doesn't stick.
            if off.contains(path), isInsideFontsFolder(path) {
                offInFontsFolder[location] = path
                continue
            }
            do {
                try fm.createDirectory(at: Self.url(path).deletingLastPathComponent(), withIntermediateDirectories: true)
                try Trash.restore(Self.url(location), to: Self.url(path))
                back.append(path)
            } catch {
                problems[path] = .failed
            }
        }
        if !offInFontsFolder.isEmpty {
            let placed = await moveIntoFontsFolderOff(offInFontsFolder, exactly: true).placed
            for (location, path) in offInFontsFolder.sorted(by: { $0.value < $1.value }) {
                if placed[location] != nil { back.append(path) } else { problems[path] = .failed }
            }
        }
        return (back, problems)
    }

    func didTrash(_ url: URL) -> Bool {
        do {
            _ = try trash(url)
            return true
        } catch {
            return false
        }
    }

    @concurrent
    public func forgetInPlace(_ paths: [String], records: ActivationRecords) async -> ActivationRecords {
        var records = records
        _ = await registrar.unregister(paths.map(Self.url), scope: .persistent)
        records.inPlace.subtract(paths)
        return records
    }

    @concurrent
    public func reconcileTemporary(_ records: ActivationRecords) async -> ActivationRecords {
        var records = records
        let session = Self.currentSession()
        var leftovers: [String] = []
        var earlier: [String] = []
        for (path, record) in records.temporary {
            // Older sessions could take a file off the disabled list. Only a verified session can distinguish a later permanent activation.
            if record.session != session, record.disabledDuringSession == true, isInsideFontsFolder(path) {
                records.temporary[path] = nil
                continue
            }
            switch record.scope {
            case .untilQuit: leftovers.append(path)
            case .whileAppsRun: if record.session != session { earlier.append(path) }
            }
        }
        if !leftovers.isEmpty {
            let stillOn = await endSessionRegistrations(leftovers, records: records)
            for path in leftovers where !stillOn.contains(path) { records.temporary[path] = nil }
        }
        let stillOn = earlier.filter { isInsideFontsFolder($0) && registrar.isActive(Self.url($0)) }
        let failed = stillOn.isEmpty ? [] : await registrar.setEnabled(stillOn.map(Self.url), false)
        for path in earlier where !failed.contains(path) { records.temporary[path] = nil }
        return records
    }

    @concurrent
    public func registerAgain(_ records: ActivationRecords) async -> ActivationResult {
        func lost(_ path: String) -> Bool { FileManager.default.fileExists(atPath: path) && !registrar.isActive(Self.url(path)) }
        let persistent = records.inPlace.subtracting(records.office.keys).filter(lost).sorted()
        let session = records.temporary.keys.filter(lost).sorted()
        let failed = await registerAndConfirm(persistent, scope: .persistent).union(await registerAndConfirm(session, scope: .session))
        var records = records
        verifyDisabledSessions(session, records: &records)
        return ActivationResult(records: records, succeeded: persistent.count + session.count - failed.count, failed: failed.sorted(), message: "")
    }

    func verifyDisabledSessions(_ paths: [String], records: inout ActivationRecords) {
        let fonts = paths.filter { records.temporary[$0] != nil && isInsideFontsFolder($0) }
        let disabled = listedOff(fonts)
        for path in fonts {
            let verified = disabled.contains(path) && registrar.isActive(Self.url(path), scope: .session)
            records.temporary[path]?.disabledDuringSession = verified ? true : nil
        }
    }

    func listedOff(_ paths: [String]) -> Set<String> {
        guard !paths.isEmpty else { return [] }
        let off = registrar.offFontPaths()
        let prefix = locations.userFonts.path + "/"
        let aliases = LibraryScanner.linkedPaths(locations.userFonts.path).map { $0 + "/" }
        return Set(paths.filter { isListedOff($0, in: off, prefix: prefix, aliases: aliases) })
    }

    private func sessionCleanup(_ paths: [String], records: ActivationRecords?) -> (disable: [String], unregister: [String]) {
        let fonts = paths.filter(isInsideFontsFolder)
        let verified = fonts.filter { records?.temporary[$0]?.disabledDuringSession == true }
        // Unregistering erases the disabled entry. If it already disappeared during a verified session, disabling would undo a later activation in Font Book.
        let unlisted = Set(verified).subtracting(listedOff(verified))
        let enabled = unlisted.subtracting(notedToEndOff(unlisted))
        return (fonts.filter { !enabled.contains($0) }, paths.filter { !isInsideFontsFolder($0) || enabled.contains($0) })
    }

    func endSessionRegistrations(_ paths: [String], records: ActivationRecords? = nil) async -> Set<String> {
        let (inFontsFolders, elsewhere) = sessionCleanup(paths, records: records)
        var stillOn = inFontsFolders.isEmpty ? [] : await registrar.setEnabled(inFontsFolders.map(Self.url), false)
        dropNotesOfOff(Set(inFontsFolders).subtracting(stillOn))
        if !elsewhere.isEmpty { stillOn.formUnion(await registrar.unregister(elsewhere.map(Self.url), scope: .session)) }
        return stillOn
    }

    public func endUntilQuit(_ records: ActivationRecords) -> ActivationRecords {
        var records = records
        let paths = records.temporary.filter { $0.value.scope == .untilQuit }.map(\.key)
        guard !paths.isEmpty else { return records }
        let (inFontsFolders, elsewhere) = sessionCleanup(paths, records: records)
        if !inFontsFolders.isEmpty {
            registrar.disableNow(inFontsFolders.map(Self.url))
            dropNotesOfOff(inFontsFolders)
        }
        if !elsewhere.isEmpty { registrar.unregisterNow(elsewhere.map(Self.url), scope: .session) }
        for path in paths where !registrar.isActive(Self.url(path), scope: .session) { records.temporary[path] = nil }
        return records
    }

    public func isOn(_ path: String) -> Bool {
        registrar.isActive(Self.url(path))
    }

    public static func currentSession() -> String {
        var boot = timeval()
        var size = MemoryLayout<timeval>.size
        var name = [CTL_KERN, KERN_BOOTTIME]
        _ = sysctl(&name, 2, &boot, &size, nil, 0)
        var sessionID: SecuritySessionId = 0
        var attributes: SessionAttributeBits = []
        _ = SessionGetInfo(callerSecuritySession, &sessionID, &attributes)
        return "\(boot.tv_sec)-\(sessionID)"
    }

    public static func isProtected(_ path: String) -> Bool {
        ["/System/", "/Library/Application Support/Apple/", "/usr/", "/private/"].contains(where: path.hasPrefix)
            || path.contains(".app/") || ActiveSource.isAdobeFonts(path)
    }

    // MARK: Files

    static func url(_ path: String) -> URL {
        URL(fileURLWithPath: path, isDirectory: false)
    }

    private static func isLocked(_ path: String) -> Bool {
        (try? FileManager.default.attributesOfItem(atPath: path)[.immutable] as? Bool) == true
    }

    private static func uniqueByPath(_ faces: [LibraryFace]) -> [LibraryFace] {
        var seen = Set<String>()
        return faces.filter { seen.insert($0.face.path).inserted }
    }

    func isInsideUserFonts(_ path: String) -> Bool {
        path.hasPrefix(locations.userFonts.path + "/")
    }

    func isInsideFontsFolder(_ path: String) -> Bool {
        isInsideUserFonts(path) || path.hasPrefix(locations.allUsersFonts.path + "/")
    }

    func registerAndConfirm(_ paths: [String], scope: CTFontManagerScope, originals: Bool = false, promoting: Set<String> = []) async -> Set<String> {
        guard !paths.isEmpty else { return [] }
        let signpost = Signposts.activation.beginInterval("Register", "\(paths.count) files")
        // CoreText reports only one scope per file. Never hide another owner’s registration.
        let other: CTFontManagerScope = scope == .session ? .persistent : .session
        let occupied = Set(paths.concurrentFilter { registrar.isActive(Self.url($0), scope: other) })
        let available = paths.filter { !occupied.contains($0) }
        var refused = occupied
        if !available.isEmpty, scope == .session {
            let reply = await registrar.registerForSession(available.map(Self.url))
            refused.formUnion(reply.failed)
            let muted = listedOff(reply.already.filter { isInsideFontsFolder($0) && !registrar.isActive(Self.url($0)) }.sorted())
            if !muted.isEmpty { refused.formUnion(await registerMuted(muted.sorted())) }
        } else if !available.isEmpty {
            refused.formUnion(await registrar.register(available.map(Self.url), scope: scope))
        }
        let stuck = refused
        Signposts.activation.endInterval("Register", signpost)
        let confirming = Signposts.activation.beginInterval("Confirm")
        var pending = paths.concurrentFilter { !stuck.contains($0) && !registrar.isActive(Self.url($0), scope: scope) }
        // A file CoreText took without an error can show as on only a moment later.
        let deadline = ContinuousClock.now + confirmationWait
        while !pending.isEmpty, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(50))
            pending = pending.concurrentFilter { !registrar.isActive(Self.url($0), scope: scope) }
            if Task.isCancelled { break }
        }
        Signposts.activation.endInterval("Confirm", confirming)
        var failed = stuck.union(pending)
        if originals, scope == .persistent, !occupied.isEmpty {
            let hidden = occupied.filter { !isInsideFontsFolder($0) }
            if !hidden.isEmpty {
                let reply = await registrar.registerUnderSession(hidden.map(Self.url))
                // Already registered may mean just the session. Only our own can be released and checked again.
                let refused = reply.failed.union(reply.already.subtracting(promoting))
                failed.subtract(hidden.subtracting(refused).filter(isOn))
            }
        }
        return failed
    }

    private struct PlacedCopy {
        var destination: String
        var source: String
        var isNew: Bool
    }

    private func placeCopy(of path: String, family: String?, into folder: URL? = nil, records: ActivationRecords? = nil) throws -> PlacedCopy {
        let fm = FileManager.default
        let source = Self.url(path)
        let (folder, legacy) = folder.map { ($0, nil as URL?) } ?? installFolders(for: path, family: family)
        let original = source.lastPathComponent
        let name = isInFontLibrary(folder.appendingPathComponent(original).path) ? Self.libraryName(original) : original
        for parent in [folder, legacy].compactMap({ $0 }) {
            if let records, let earlier = earlierCopy(of: path, in: parent.path, records: records) {
                return PlacedCopy(destination: earlier, source: path, isNew: false)
            }
            if let existing = identicalFile(to: path, named: original, in: parent) ??
                (name == original ? nil : identicalFile(to: path, named: name, in: parent)) {
                return PlacedCopy(destination: existing, source: path, isNew: false)
            }
        }
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        // Copied into the staging folder first and then moved in, so macOS never sees a half-written file.
        let staged = try newStagedFile(named: name)
        defer { Self.removeStaged(staged) }
        let destination = Self.uniqueURL(for: name, in: folder)
        do {
            try fm.copyItem(at: Self.realFile(source), to: staged)
            try fm.moveItem(at: staged, to: destination)
        } catch {
            removeEmptyFolders(around: destination.path)
            throw error
        }
        if isInInactiveFolder(path), let added = Self.dateAdded(of: source) { Self.setDateAdded(added, of: destination) }
        return PlacedCopy(destination: destination.path, source: path, isNew: true)
    }

    private func earlierCopy(of path: String, in folder: String, records: ActivationRecords) -> String? {
        return records.installedCopies.filter { copy, origin in
            origin == path && (copy as NSString).deletingLastPathComponent == folder && Self.isIdenticalCopy(copy, of: path)
        }.keys.min()
    }

    private func needsCopy(_ face: LibraryFace, method: InstallMethod, records: ActivationRecords) -> Bool {
        let path = face.face.path
        if hasGoneAppFolder(path, records: records) { return true }
        return records.appFolderOrigins[path] == nil && !isInsideFontsFolder(path)
            && !(face.app != nil || isInFontLibrary(path) || method == .inPlace && !isInInactiveFolder(path))
    }

    private func outdatedCopies(of path: String, keeping targets: Set<String>, records: ActivationRecords) -> [String] {
        let candidates = records.installedCopies.filter { copy, origin in
            (!syncing || !isInFontLibrary(copy)) && origin == path && !targets.contains(copy) && Self.hasChanged(path, since: copy) && !registrar.isActive(Self.url(copy))
        }.keys.sorted()
        guard !candidates.isEmpty else { return [] }
        // Not while the file can't be read: it can't be copied either, and its old copies would go with nothing in their place.
        let names = Set(FontFileReader.faces(atPath: path).map(\.postScriptName))
        guard !names.isEmpty else { return [] }
        // Never a copy with a style the new version lacks, or one that can't be read: it may be the only file of that style.
        return candidates.filter { copy in
            let held = FontFileReader.faces(atPath: copy).map(\.postScriptName)
            return !held.isEmpty && held.allSatisfy(names.contains)
        }
    }

    private func installedCopy(of face: LibraryFace, records: ActivationRecords) -> LibraryFace {
        let path = face.face.path
        guard !face.state.isActive, face.app == nil, !isInsideFontsFolder(path), !isInFontLibrary(path), !isInInactiveFolder(path)
        else { return face }
        let copy = face.copies.filter { copy in
            records.installedCopies[copy.face.path] == path && !copy.state.isActive && copy.app == nil
                && Self.isIdenticalCopy(copy.face.path, of: path)
        }.min { $0.face.path < $1.face.path }
        return copy?.libraryFace ?? face
    }

    private func currentVersion(of face: LibraryFace, records: ActivationRecords) -> LibraryFace {
        let path = face.face.path
        guard let origin = records.installedCopies[path], let file = face.copies.first(where: { $0.face.path == origin }),
              Self.hasChanged(origin, since: path), !registrar.isActive(Self.url(path))
        else { return face }
        return file.libraryFace
    }

    private func versionsToTurnOn(_ faces: [LibraryFace], records: ActivationRecords) -> [LibraryFace] {
        let newest = faces.map { currentVersion(of: $0, records: records) }
        var going: [String: LibraryFace] = [:]
        for face in newest where going[face.face.path] == nil { going[face.face.path] = face }
        let olderCopies = Dictionary(grouping: going.keys.compactMap { copy in records.installedCopies[copy].map { (copy, $0) } }, by: \.1)
            .mapValues { $0.map(\.0).sorted() }
        var styles: [String: Set<String>] = [:]
        return newest.map { face in
            let older = olderCopies[face.face.path, default: []].first { copy in
                let held = styles[copy] ?? Set(FontFileReader.faces(atPath: copy).map(\.postScriptName))
                styles[copy] = held
                return held.contains(face.face.postScriptName)
            }
            guard let older, let kept = going[older] else { return face }
            return LibraryFace(face: face.face.at(older), state: kept.state, app: kept.app)
        }
    }

    private func followRenamedOrigins(of faces: [LibraryFace], records: inout ActivationRecords) {
        let fm = FileManager.default
        for face in faces {
            let files = [face.face.path] + face.copies.map(\.face.path)
            for copy in files {
                guard let origin = records.installedCopies[copy], !fm.fileExists(atPath: origin) else { continue }
                let folder = (origin as NSString).deletingLastPathComponent
                let successors = files.filter {
                    $0 != copy && records.installedCopies[$0] == nil && ($0 as NSString).deletingLastPathComponent == folder
                        && fm.fileExists(atPath: $0)
                }
                if successors.count == 1 { records.installedCopies[copy] = successors[0] }
            }
        }
    }

    private static func hasChanged(_ original: String, since copy: String) -> Bool {
        var copyInfo = stat(), originalInfo = stat()
        guard stat(copy, &copyInfo) == 0, stat(original, &originalInfo) == 0,
              copyInfo.st_mode & S_IFMT == S_IFREG, originalInfo.st_mode & S_IFMT == S_IFREG,
              copyInfo.st_dev != originalInfo.st_dev || copyInfo.st_ino != originalInfo.st_ino,
              // Never a file only in iCloud Drive or Dropbox and not downloaded: reading it to compare would download it.
              (copyInfo.st_flags | originalInfo.st_flags) & UInt32(SF_DATALESS) == 0
        else { return false }
        return !isIdenticalCopy(copy, of: original)
    }

    private func moveOutOfAppFolders(_ paths: [String], records: inout ActivationRecords) -> (succeeded: Int, failed: [String]) {
        guard let inactive = try? locations.inactiveFolderForNewFiles() else { return (0, paths) }
        var reserved = Set<String>()
        var plan: [(origin: String, destination: URL)] = []
        for path in paths {
            let name = Self.url(path).lastPathComponent
            let destination = Self.uniqueURL(for: name, in: inactive, taken: reserved)
            reserved.insert(destination.path.lowercased())
            plan.append((origin: path, destination: destination))
        }
        do {
            try AppFolderMoves.note(plan.map { (moved: $0.destination.path, origin: $0.origin) }, support: locations.support)
        } catch {
            return (0, paths)
        }
        var succeeded = 0
        var failed: [String] = []
        for item in plan {
            do {
                try move(Self.url(item.origin), to: item.destination)
                records.appFolderOrigins[item.destination.path] = item.origin
                succeeded += 1
            } catch {
                failed.append(item.origin)
            }
        }
        return (succeeded, failed)
    }

    func hasGoneAppFolder(_ path: String, records: ActivationRecords) -> Bool {
        guard let origin = records.appFolderOrigins[path] else { return false }
        return Reachability.isGone(Self.url(origin).deletingLastPathComponent().path)
    }

    private func moveBackToAppFolder(_ path: String, records: inout ActivationRecords) throws -> String {
        guard let origin = records.appFolderOrigins[path] else { return path }
        let original = Self.url(origin)
        let destination = FileManager.default.fileExists(atPath: origin)
            ? Self.uniqueURL(for: original.lastPathComponent, in: original.deletingLastPathComponent())
            : original
        try move(Self.url(path), to: destination)
        records.appFolderOrigins[path] = nil
        return destination.path
    }

    public static func isIdenticalCopy(_ path: String, of original: String) -> Bool {
        var copy = stat(), source = stat()
        guard stat(path, &copy) == 0, stat(original, &source) == 0,
              copy.st_mode & S_IFMT == S_IFREG, source.st_mode & S_IFMT == S_IFREG,
              // The same file reached twice, by a symbolic or a hard link, is no copy: trashing one would lose the font.
              copy.st_dev != source.st_dev || copy.st_ino != source.st_ino,
              copy.st_size == source.st_size,
              // A file iCloud has taken off the Mac is never read, which would download it.
              (copy.st_flags | source.st_flags) & UInt32(SF_DATALESS) == 0
        else { return false }
        return FileManager.default.contentsEqual(atPath: path, andPath: original)
    }

    func newStagedFile(named name: String) throws -> URL {
        let folder = locations.support.appendingPathComponent("Staging", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent(name, isDirectory: false)
    }

    static func removeStaged(_ staged: URL) {
        try? FileManager.default.removeItem(at: staged)
        _ = removeIfEmpty(staged.deletingLastPathComponent().path)
    }

    // A copy of a symbolic link would be a link, broken when it was relative.
    static func realFile(_ url: URL) -> URL {
        url.resolvingSymlinksInPath()
    }

    static func dateAdded(of url: URL) -> Date? {
        try? url.resourceValues(forKeys: [.addedToDirectoryDateKey]).addedToDirectoryDate
    }

    static func setDateAdded(_ date: Date, of url: URL) {
        var list = attrlist(bitmapcount: u_short(ATTR_BIT_MAP_COUNT), reserved: 0, commonattr: attrgroup_t(ATTR_CMN_ADDEDTIME),
                            volattr: 0, dirattr: 0, fileattr: 0, forkattr: 0)
        let seconds = date.timeIntervalSince1970.rounded(.down)
        var time = timespec(tv_sec: Int(seconds), tv_nsec: Int((date.timeIntervalSince1970 - seconds) * 1_000_000_000))
        _ = setattrlist(url.path, &list, &time, MemoryLayout<timespec>.size, 0)
    }

    static func uniqueURL(for name: String, in folder: URL, taken: Set<String> = []) -> URL {
        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        var candidate = folder.appendingPathComponent(name, isDirectory: false)
        var number = 2
        while taken.contains(candidate.path.lowercased()) || exists(candidate.path) {
            candidate = folder.appendingPathComponent(ext.isEmpty ? "\(base) \(number)" : "\(base) \(number).\(ext)", isDirectory: false)
            number += 1
        }
        return candidate
    }

    public static func activatedMessage(for faces: [LibraryFace], failed: (LibraryFace) -> Bool) -> String {
        guard !faces.isEmpty else { return "" }
        let paths = Set(faces.map(\.face.path)), undone = Set(faces.filter(failed).map(\.face.path))
        let done = paths.subtracting(undone)
        return message("Activated", "activate", succeeded: done.count, failed: undone.count, done: names(of: faces, in: done), undone: names(of: faces, in: undone))
    }

    public static func undoMessage(activated: Bool, deactivated: Bool, returningToApp: [SwitchPosition] = [], name: String?) -> String {
        let activated = activated || returningToApp.contains(.off)
        let deactivated = deactivated || returningToApp.contains(.on)
        if activated && deactivated { return String(localized: "Some fonts were activated and others deactivated.") }
        return activated ? message("Activated", "activate", succeeded: 1, failed: 0, done: name)
            : message("Deactivated", "deactivate", succeeded: 1, failed: 0, done: name)
    }

    static func message(_ past: String, _ verb: String, succeeded: Int, failed: Int,
                        done: @autoclosure () -> String? = nil, undone: @autoclosure () -> String? = nil) -> String {
        let total = succeeded + failed
        if failed == 0 {
            if let done = done() {
                return switch verb {
                case "activate": String(localized: "\(done) activated")
                case "deactivate": String(localized: "\(done) deactivated")
                case "install": String(localized: "\(done) installed")
                case "move": String(localized: "\(done) moved")
                case "copy": String(localized: "\(done) copied")
                default: "\(done) \(past.lowercased())"
                }
            }
            if succeeded <= 1 {
                return switch verb {
                case "activate": String(localized: "Activated")
                case "deactivate": String(localized: "Deactivated")
                case "install": String(localized: "Installed")
                case "move": String(localized: "Moved")
                case "copy": String(localized: "Copied")
                default: past
                }
            }
            return switch verb {
            case "activate": String(localized: "Activated \(succeeded.plain) files")
            case "deactivate": String(localized: "Deactivated \(succeeded.plain) files")
            case "install": String(localized: "Installed \(succeeded.plain) files")
            case "move": String(localized: "Moved \(succeeded.plain) files")
            case "copy": String(localized: "Copied \(succeeded.plain) files")
            default: "\(past) \(succeeded.plain) files"
            }
        }
        if succeeded == 0 {
            if let undone = undone() {
                return switch verb {
                case "activate": String(localized: "Couldn’t activate \(undone)")
                case "deactivate": String(localized: "Couldn’t deactivate \(undone)")
                case "install": String(localized: "Couldn’t install \(undone)")
                case "move": String(localized: "Couldn’t move \(undone)")
                case "copy": String(localized: "Couldn’t copy \(undone)")
                case "replace": String(localized: "Couldn’t replace \(undone)")
                default: "Couldn’t \(verb) \(undone)"
                }
            }
            if failed == 1 {
                return switch verb {
                case "activate": String(localized: "Couldn’t activate the font")
                case "deactivate": String(localized: "Couldn’t deactivate the font")
                case "install": String(localized: "Couldn’t install the font")
                case "move": String(localized: "Couldn’t move the font")
                case "copy": String(localized: "Couldn’t copy the font")
                case "switch": String(localized: "Couldn’t switch the font")
                case "update": String(localized: "Couldn’t update the font")
                case "replace": String(localized: "Couldn’t replace the font")
                default: "Couldn’t \(verb) the font"
                }
            }
            return switch verb {
            case "activate": String(localized: "Couldn’t activate \(failed.plain) files")
            case "deactivate": String(localized: "Couldn’t deactivate \(failed.plain) files")
            case "install": String(localized: "Couldn’t install \(failed.plain) files")
            case "move": String(localized: "Couldn’t move \(failed.plain) files")
            case "copy": String(localized: "Couldn’t copy \(failed.plain) files")
            case "switch": String(localized: "Couldn’t switch \(failed.plain) files")
            case "update": String(localized: "Couldn’t update \(failed.plain) files")
            case "replace": String(localized: "Couldn’t replace \(failed.plain) files")
            default: "Couldn’t \(verb) \(failed) files"
            }
        }
        return switch verb {
        case "activate": String(localized: "Couldn’t activate \(failed.plain) of \(total.plain) files")
        case "deactivate": String(localized: "Couldn’t deactivate \(failed.plain) of \(total.plain) files")
        case "install": String(localized: "Couldn’t install \(failed.plain) of \(total.plain) files")
        case "move": String(localized: "Couldn’t move \(failed.plain) of \(total.plain) files")
        case "copy": String(localized: "Couldn’t copy \(failed.plain) of \(total.plain) files")
        case "switch": String(localized: "Couldn’t switch \(failed.plain) of \(total.plain) files")
        case "update": String(localized: "Couldn’t update \(failed.plain) of \(total.plain) files")
        default: "Couldn’t \(verb) \(failed) of \(total) files"
        }
    }

    private static func keptNote(_ faces: [LibraryFace]) -> String? {
        guard let names = FontNames.describe(faces) else { return nil }
        let apps = Set(faces.compactMap(\.app))
        let folders = Set(faces.map { ($0.face.path as NSString).deletingLastPathComponent })
        let app = apps.count == 1 ? apps.first.map(FaceState.appDescription) : nil
        if folders.count == 1, let folder = folders.first.map({ ($0 as NSString).lastPathComponent }) {
            if let app {
                return String(localized: "Kept \(names) active in \(app), because “\(folder)” is shared")
            }
            return String(localized: "Kept \(names) active in their apps, because “\(folder)” is shared")
        }
        if let app {
            return String(localized: "Kept \(names) active in \(app), because their folders are shared")
        }
        return String(localized: "Kept \(names) active in their apps, because their folders are shared")
    }

    private static func names(of faces: [LibraryFace], in paths: Set<String>) -> String? {
        FontNames.describe(faces.filter { paths.contains($0.face.path) })
    }
}
