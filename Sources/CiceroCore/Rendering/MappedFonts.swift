import CoreText
import Darwin
import Foundation
import Synchronization

public enum MappedFonts {
    private struct State {
        var copies = false
        var folders: [String: String] = [:]
        var leaving = Set<String>()
        var reads: [String: Int] = [:]

        func volume(of path: String) -> String? {
            guard copies else { return nil }
            if let volume = folders[MappedFonts.folder(of: path)] { return volume.isEmpty ? nil : volume }
            return path.hasPrefix("/Volumes/") ? "/Volumes/" + path.dropFirst(9).prefix { $0 != "/" } : nil
        }
    }

    private static let state = Mutex(State())

    private static func folder(of path: String) -> String {
        path.utf8.lastIndex(of: UInt8(ascii: "/")).map { String(path[..<$0]) } ?? ""
    }

    public static func copyFromDrives() { state.withLock { $0.copies = true } }

    static func volume(of path: String) -> String? { state.withLock { $0.volume(of: path) } }

    public static func paths(_ known: some Sequence<String>, on volume: String) -> Set<String> {
        state.withLock { state in Set(known.filter { state.volume(of: $0) == volume }) }
    }

    // Follows every link, which takes the disk, so never on the main thread. volume(of:) only looks it up.
    @concurrent public static func learn(_ paths: some Sequence<String> & Sendable) async {
        guard state.withLock({ $0.copies }), Reachability.hasDrive else { return }
        var folders: [String: String] = [:]
        for folder in Set(paths.map(folder(of:))) { folders[folder] = Reachability.drive(of: folder) }
        state.withLock { $0.folders.merge(folders) { $1 } }
    }

    public static func readUnlessLeaving<Value>(_ path: String, _ read: () -> Value) -> Value? {
        let (volume, isLeaving) = state.withLock { state -> (String?, Bool) in
            guard let volume = state.volume(of: path), !state.leaving.contains(volume) else { return (nil, state.volume(of: path) != nil) }
            state.reads[volume, default: 0] += 1
            return (volume, false)
        }
        defer { if let volume { state.withLock { $0.reads[volume]! -= 1 } } }
        return isLeaving ? nil : read()
    }

    static func readWhenStaying<Value>(_ path: String, _ read: () -> Value) -> Value {
        while true {
            if let value = readUnlessLeaving(path, read) { return value }
            usleep(50_000)
        }
    }

    public static func holdsFonts(on volume: String) -> Bool {
        state.withLock { $0.reads[volume] != nil || $0.folders.values.contains(volume) }
    }

    public static func leave(_ volume: String) { state.withLock { _ = $0.leaving.insert(volume) } }
    public static func stay(_ volume: String) { state.withLock { _ = $0.leaving.remove(volume) } }

    private static func paths(on volume: String) -> Set<String> {
        let prefix = volume + "/", size = Int32(MemoryLayout<proc_regionwithpathinfo>.size)
        var paths = Set<String>(), info = proc_regionwithpathinfo(), address: UInt64 = 0
        while proc_pidinfo(getpid(), PROC_PIDREGIONPATHINFO, address, &info, size) == size {
            let path = withUnsafeBytes(of: &info.prp_vip.vip_path) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            if path.hasPrefix(prefix) { paths.insert(path) }
            let next = info.prp_prinfo.pri_address &+ info.prp_prinfo.pri_size
            guard next > address else { break }
            address = next
        }
        return paths
    }

    // CoreText keeps the last 48 font files it read mapped, and every file this process turned on, which makes macOS refuse to eject their drive. Reading more files than that of macOS's own pushes the first out. The second go when the file is registered for this process alone and taken off again, which leaves macOS's own registration, and so the font in every app, on.
    public static func letGo(of volume: String, until deadline: ContinuousClock.Instant) {
        while state.withLock({ $0.reads[volume] ?? 0 > 0 }), ContinuousClock.now < deadline { usleep(10_000) }
        let folder = "/System/Library/Fonts/Supplemental/"
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder))?.filter { $0.hasSuffix(".ttf") } ?? []
        var left = paths(on: volume), tries = 0
        while !left.isEmpty, tries < 3 {
            for path in left {
                guard ContinuousClock.now < deadline else { return }
                let url = URL(fileURLWithPath: path, isDirectory: false) as CFURL
                guard CTFontManagerGetScopeForURL(url) != .none, CTFontManagerRegisterFontsForURL(url, .process, nil) else { continue }
                CTFontManagerUnregisterFontsForURL(url, .process, nil)
            }
            for name in names.prefix(64) {
                guard ContinuousClock.now < deadline else { return }
                autoreleasepool { _ = FontFiles.descriptors(at: folder + name) }
            }
            let now = paths(on: volume)
            tries = now.count < left.count ? 0 : tries + 1
            left = now
        }
    }
}
