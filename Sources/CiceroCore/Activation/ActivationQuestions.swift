import Foundation

public enum ActivationQuestions {
    public static func many(for faces: [LibraryFace], alsoTurningOn onlineOnly: [String] = [], temporarily: Bool, data: UserData) -> ManyActivationPrompt? {
        guard data.asksBeforeActivatingMany else { return nil }
        let families = Set(faces.map(\.face.familyName)).union(onlineOnly).count
        guard data.asksBeforeActivating(families) else { return nil }
        return ManyActivationPrompt(faces: faces, families: families, temporarily: temporarily)
    }
}

public struct ManyActivationPrompt: Identifiable, Sendable {
    public let id = UUID()
    public var faces: [LibraryFace]
    public var families: Int
    public var temporarily: Bool

    public init(faces: [LibraryFace], families: Int, temporarily: Bool) {
        self.faces = faces
        self.families = families
        self.temporarily = temporarily
    }
}
