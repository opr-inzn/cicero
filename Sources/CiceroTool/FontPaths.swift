import CiceroCommands
import Foundation

enum FontPaths {
    private static let lists: Set<String> = ["styles", "samples", "failed", "problems"]
    private static let keys: Set<String> = ["path", "paths", "otherCopies"]

    static func namesOnly(_ answer: JSON) -> JSON {
        guard case .object(var object) = answer else { return answer }
        for field in object.fields where lists.contains(field.key) {
            guard case .array(let items) = field.value else { continue }
            object.set(field.key, items.map(item))
        }
        return .object(object)
    }

    private static func item(_ item: JSON) -> JSON {
        guard case .object(var object) = item else { return item }
        var folders = Set<String>()
        func name(_ value: JSON) -> JSON {
            switch value {
            case .string(let path) where path.hasPrefix("/"):
                let folder = (path as NSString).deletingLastPathComponent
                if folder != "/" { folders.formUnion([folder, (folder as NSString).abbreviatingWithTildeInPath]) }
                return .string((path as NSString).lastPathComponent)
            case .array(let values): return .array(values.map(name))
            default: return value
            }
        }
        for field in object.fields where keys.contains(field.key) { object[field.key] = name(field.value) }
        for field in object.fields where ["message", "reason"].contains(field.key) {
            guard case .string(var text) = field.value else { continue }
            for folder in folders.sorted(by: { $0.count > $1.count }) {
                text = text.replacingOccurrences(of: folder, with: (folder as NSString).lastPathComponent)
            }
            object.set(field.key, text)
        }
        return .object(object)
    }
}
