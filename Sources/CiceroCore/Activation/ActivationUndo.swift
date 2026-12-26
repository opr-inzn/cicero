public struct ActivationUndo: Sendable {
    public private(set) var faces: [LibraryFace]
    public let scan: Int

    public init(_ faces: [LibraryFace], after scan: Int) {
        self.faces = faces
        self.scan = scan
    }

    public func ready(after applied: Int) -> Bool { applied >= scan }

    public mutating func supersede(_ styles: Set<String>) -> Bool {
        let count = faces.count
        faces.removeAll { styles.contains(SharedActivation.key($0.face)) }
        return count != faces.count
    }
}
