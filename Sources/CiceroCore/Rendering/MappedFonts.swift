import CoreText
import Darwin
import Foundation
import Synchronization

public enum MappedFonts {
    private static let leaving = Mutex<[String: Set<String>]>([:])

    public static func isLeaving(_ path: String) -> Bool {
        leaving.withLock { volumes in volumes.values.contains { $0.contains { path.hasPrefix($0) } } }
    }

    public static func leave(_ volume: String, prefixes: Set<String>) { leaving.withLock { $0[volume] = prefixes } }

    @discardableResult
    public static func stay(_ volume: String) -> Bool { leaving.withLock { $0.removeValue(forKey: volume) != nil } }

    static func waitWhileLeaving(_ path: String) {
        while isLeaving(path) { usleep(50_000) }
    }

    private static let reading = Mutex(0)

    static func whileStaying<Value>(_ path: String, _ read: () throws(FontCopy.Failure) -> Value) throws(FontCopy.Failure) -> Value {
        while true {
            waitWhileLeaving(path)
            reading.withLock { $0 += 1 }
            defer { reading.withLock { $0 -= 1 } }
            if !isLeaving(path) { return try read() }
        }
    }

    static func paths(on volume: String) -> [String] {
        let prefix = volume + "/", size = Int32(MemoryLayout<proc_regionwithpathinfo>.size)
        var paths = Set<String>(), info = proc_regionwithpathinfo(), address: UInt64 = 0
        while proc_pidinfo(getpid(), PROC_PIDREGIONPATHINFO, address, &info, size) == size {
            let path = withUnsafeBytes(of: &info.prp_vip.vip_path) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            if path.hasPrefix(prefix) { paths.insert(path) }
            let next = info.prp_prinfo.pri_address + info.prp_prinfo.pri_size
            guard next > address else { break }
            address = next
        }
        return Array(paths)
    }

    // CoreText keeps the last 48 font files it read mapped, and every file this process turned on, which makes macOS refuse to eject their drive. Reading more files than that of macOS's own pushes the first out. The second go when the file is registered for this process alone and taken off again, which leaves macOS's own registration, and so the font in every app, on.
    public static func letGo(on volume: String, until deadline: ContinuousClock.Instant) -> Bool {
        let left = paths(on: volume)
        guard !left.isEmpty else { return reading.withLock { $0 == 0 } }
        for path in left where ContinuousClock.now < deadline {
            let url = URL(fileURLWithPath: path, isDirectory: false) as CFURL
            guard CTFontManagerGetScopeForURL(url) != .none, CTFontManagerRegisterFontsForURL(url, .process, nil) else { continue }
            CTFontManagerUnregisterFontsForURL(url, .process, nil)
        }
        let folder = "/System/Library/Fonts/Supplemental/"
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder))?.filter { $0.hasSuffix(".ttf") } ?? []
        for name in names.prefix(64) { autoreleasepool { _ = FontFiles.descriptors(at: folder + name) } }
        return paths(on: volume).isEmpty && reading.withLock { $0 == 0 }
    }
}
