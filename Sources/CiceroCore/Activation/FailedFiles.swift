import Foundation

public struct FailedFiles: Sendable {
    private let failed: Set<String>
    private let own: Set<String>
    private let switched: [FaceID: String]
    private let installedCopies: [[String: String]]

    public init(_ result: ActivationResult, faces: [LibraryFace], records: ActivationRecords) {
        failed = Set(result.failed)
        own = Set(faces.map(\.face.path))
        switched = result.switched
        installedCopies = [records.installedCopies, result.records.installedCopies]
    }

    public func paths(of face: LibraryFace) -> [String] {
        if let target = switched[face.id] { return failed.contains(target) ? [target] : [] }
        let path = face.face.path
        let copies = face.copies.map(\.face.path).filter { copy in
            failed.contains(copy) && !own.contains(copy) && installedCopies.contains { $0[copy] == path || $0[path] == copy }
        }
        return (failed.contains(path) ? [path] : []) + copies
    }
}
