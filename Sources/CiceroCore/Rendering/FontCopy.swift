import CoreText
import Darwin
import Foundation
import Synchronization

final class FontCopy: Sendable {
    private static let held = Mutex(0)

    private let address: UInt
    let count: Int

    private init(address: UInt, count: Int) {
        (self.address, self.count) = (address, count)
    }

    deinit {
        munmap(UnsafeMutableRawPointer(bitPattern: address), count)
        Self.held.withLock { $0 -= count }
    }

    enum Failure: Error { case full(Int), changed, unreadable }

    static func make(of path: String) throws(Failure) -> FontCopy {
        let file = open(path, O_RDONLY | O_CLOEXEC | O_NONBLOCK)
        guard file >= 0 else { throw .unreadable }
        defer { close(file) }
        var before = stat(), now = stat(), copied = stat()
        guard fstat(file, &before) == 0, before.st_mode & S_IFMT == S_IFREG, before.st_size > 0,
              !Reachability.dataless(path, flags: before.st_flags) else { throw .unreadable }
        let count = Int(before.st_size), folder = NSTemporaryDirectory()
        var disk = statfs()
        guard statfs(folder, &disk) == 0 else { throw .unreadable }
        let limit = min(1 << 30, Int(clamping: disk.f_bavail) / 10 * Int(disk.f_bsize))
        guard count <= limit else { throw .unreadable }
        guard held.withLock({ held in
            guard count <= limit - held else { return false }
            held += count
            return true
        }) else { throw .full(count) }
        var address = MAP_FAILED
        defer { if address == MAP_FAILED { held.withLock { $0 -= count } } }
        let name = folder + "Cicero \(UUID().uuidString)"
        let copy = open(name, O_RDWR | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard copy >= 0 else { throw .unreadable }
        defer { close(copy) }
        // Font files are licensed: without a name before its first byte, none can stay behind, not even after a crash.
        guard unlink(name) == 0 else { throw .unreadable }
        guard fcopyfile(file, copy, nil, copyfile_flags_t(COPYFILE_DATA)) == 0 else { throw errno == ENOSPC ? .full(count) : .unreadable }
        // By its path, not the open file: a font saved anew is another file under the same name.
        guard stat(path, &now) == 0, now.st_dev == before.st_dev, now.st_ino == before.st_ino, now.st_size == before.st_size,
              now.st_mtimespec.tv_sec == before.st_mtimespec.tv_sec, now.st_mtimespec.tv_nsec == before.st_mtimespec.tv_nsec,
              fstat(copy, &copied) == 0, copied.st_size == before.st_size else { throw .changed }
        address = mmap(nil, count, PROT_READ, MAP_PRIVATE, copy, 0)
        guard let start = address, start != MAP_FAILED else { throw .unreadable }
        return FontCopy(address: UInt(bitPattern: start), count: count)
    }

    var descriptors: [CTFontDescriptor] {
        let data = Data(bytesNoCopy: UnsafeMutableRawPointer(bitPattern: address)!, count: count, deallocator: .custom { [self] _, _ in withExtendedLifetime(self) {} })
        return CTFontManagerCreateFontDescriptorsFromData(data as CFData) as? [CTFontDescriptor] ?? []
    }
}
