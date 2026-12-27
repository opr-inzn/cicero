import FileProvider
import Foundation

public actor FontUploads {
    enum Refusal {
        case refused, full

        init?(_ error: NSError?) {
            guard let error, error.domain == NSFileProviderErrorDomain else { return nil }
            switch error.code {
            case NSFileProviderError.cannotSynchronize.rawValue: self = .refused
            case NSFileProviderError.insufficientQuota.rawValue: self = .full
            default: return nil
            }
        }
    }

    enum Reply: Equatable {
        case uploaded, waiting, unknown, failure(Refusal)

        init(uploading: Bool?, uploaded: Bool?, error: NSError?) {
            if uploading == true { self = .waiting }
            else if let refusal = Refusal(error) { self = .failure(refusal) }
            else if error != nil || uploaded == false { self = .waiting }
            else if uploaded == true { self = .uploaded }
            else { self = .unknown }
        }
    }

    struct Retries {
        private var entries = [String: (due: SuspendingClock.Instant, seconds: Int, unknown: Int)]()

        mutating func forget(_ path: String) { entries[path] = nil }

        mutating func record(_ path: String, _ reply: Reply, at now: SuspendingClock.Instant) {
            switch reply {
            case .uploaded: forget(path)
            case .failure: entries[path] = (now + .seconds(30), 30, 0)
            case .waiting, .unknown:
                let previous = entries[path]
                let unknown = reply == .unknown ? (previous?.unknown ?? 0) + 1 : 0
                guard unknown < 3 else { return forget(path) }
                let seconds = min(600, (previous?.seconds ?? 15) * 2)
                entries[path] = (now + .seconds(seconds), seconds, unknown)
            }
        }

        func due(at now: SuspendingClock.Instant) -> Set<String> {
            let ready = entries.filter { $0.value.due <= now }
            return Set(ready.sorted { $0.value.due < $1.value.due }.prefix(128).map(\.key))
        }

        func delay(at now: SuspendingClock.Instant) -> Duration? {
            entries.values.lazy.map(\.due).min().map { max(.seconds(30), $0 - now) }
        }
    }

    struct History {
        private var first = [String: (Refusal, SuspendingClock.Instant)]()
        private(set) var confirmed = [String: Refusal]()

        mutating func forget(_ path: String) {
            first[path] = nil
            confirmed[path] = nil
        }

        mutating func observe(_ path: String, _ refusal: Refusal?, at now: SuspendingClock.Instant) {
            guard let refusal else { return forget(path) }
            guard let (previous, since) = first[path], previous == refusal else {
                first[path] = (refusal, now)
                confirmed[path] = nil
                return
            }
            if now - since >= .seconds(30) { confirmed[path] = refusal }
        }
    }

    private static let slots = DispatchSemaphore(value: 3)
    private let reads = SyncSearch<Reply>()
    private var retries = Retries()
    private var checked = [String: SharedFontStamp]()
    private var folders = Set<String>()
    private var history = History()
    private let root: String
    private let providerPath: String

    public init(root: String, providerPath: String) {
        self.root = root
        self.providerPath = providerPath
    }

    static func detail(root: String, full: Bool, names: [String]) -> String? {
        let provider = SyncPlace.providerName(for: root)
        let service = provider ?? String(localized: "The cloud service")
        if full { return String(localized: "\(service) is full, so your other Macs don’t get new fonts.") }
        guard let first = names.first else { return nil }
        let check = provider ?? String(localized: "the cloud service")
        if names.count == 1 {
            return String(localized: "\(service) couldn’t upload “\(first)”, so your other Macs don’t have it. Check \(check).")
        }
        return String(localized: "\(service) couldn’t upload \(names.count.plain) fonts, so your other Macs don’t have them: \(FontNames.trashList(names)). Check \(check).")
    }

    private func read(_ path: String, folder: Bool) async {
        let result = await reads.read(path, timeout: .seconds(2)) {
            guard Self.slots.wait(timeout: .now()) == .success else { throw CancellationError() }
            defer { Self.slots.signal() }
            let url = URL(fileURLWithPath: path, isDirectory: folder)
            let values = try url.resourceValues(forKeys: [.ubiquitousItemUploadingErrorKey, .ubiquitousItemIsUploadingKey, .ubiquitousItemIsUploadedKey])
            return Reply(uploading: values.ubiquitousItemIsUploading, uploaded: values.ubiquitousItemIsUploaded, error: values.ubiquitousItemUploadingError)
        }
        let now = SuspendingClock.now
        retries.record(path, result ?? .waiting, at: now)
        guard let result else { return }
        if case .failure(let refusal) = result {
            history.observe(path, refusal, at: now)
            if history.confirmed[path] != nil { retries.forget(path) }
        } else { history.forget(path) }
    }

    public func inspect(_ library: Library, exchange: Bool) async -> (message: String?, retry: Duration?)? {
        let local = await SyncSearch<Bool>().read(root) { [root] in
            guard Self.slots.wait(timeout: .now()) == .success else { throw CancellationError() }
            defer { Self.slots.signal() }
            let url = URL(fileURLWithPath: root, isDirectory: true)
            guard let local = try url.resourceValues(forKeys: [.volumeIsLocalKey]).volumeIsLocal else { throw CocoaError(.fileReadUnknown) }
            return local
        }
        guard let local else { return nil }
        guard local else { return (nil, nil) }
        let due = retries.due(at: .now)
        func needsCheck(_ path: String) -> Bool {
            due.contains(path) || exchange && history.confirmed[path] != nil
        }
        let files = library.sharedStamps
        var next = Set<String>()
        var paths = [String]()
        var parents = Set<String>()
        for path in Array(checked.keys) where files[path] == nil {
            checked[path] = nil
            retries.forget(path)
            history.forget(path)
        }
        let prefix = root + "/"
        for (path, stamp) in files where path.hasPrefix(prefix) {
            let folder = (path as NSString).deletingLastPathComponent
            let changed = checked[path]?.attributes != stamp.attributes
            if folder != root {
                next.insert(folder)
                if changed || !folders.contains(folder) || needsCheck(folder) { parents.insert(folder) }
            }
            if changed || needsCheck(path) {
                if changed {
                    history.forget(path)
                    retries.forget(path)
                }
                paths.append(path)
            }
        }
        for folder in folders.subtracting(next) {
            history.forget(folder)
            retries.forget(folder)
        }
        folders.formIntersection(next)
        paths.append(contentsOf: parents)
        for (index, path) in paths.enumerated() {
            if Task.isCancelled { return nil }
            if index > 0 && index.isMultiple(of: 32) {
                do { try await Task.sleep(for: .milliseconds(50)) } catch { return nil }
            }
            let folder = next.contains(path)
            await read(path, folder: folder)
            if folder { folders.insert(path) }
            else { checked[path] = files[path] }
        }
        let issues = history.confirmed
        var names = Set<String>()
        if !issues.isEmpty {
            for family in library.families {
                for row in family.faces {
                    for face in [row.face] + row.copies.map(\.face) where files[face.path] != nil {
                        if issues[face.path] != nil || issues[(face.path as NSString).deletingLastPathComponent] != nil {
                            names.insert(family.name)
                        }
                    }
                }
            }
        }
        return (Self.detail(root: providerPath, full: issues.values.contains(.full), names: names.sorted()), retries.delay(at: .now))
    }
}
