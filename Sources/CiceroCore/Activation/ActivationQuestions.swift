import Foundation

public enum ActivationQuestions {
    public static func many(for faces: [LibraryFace], title: String, temporarily: Bool, data: UserData) -> ManyActivationPrompt? {
        guard data.asksBeforeActivatingMany else { return nil }
        let families = Set(faces.map(\.face.familyName)).count
        guard families > UserData.manyFamilies else { return nil }
        return ManyActivationPrompt(title: title, faces: faces, families: families, temporarily: temporarily)
    }
}

public struct ManyActivationPrompt: Identifiable, Sendable {
    public let id = UUID()
    public var title: String
    public var faces: [LibraryFace]
    public var families: Int
    public var temporarily: Bool

    public init(title: String, faces: [LibraryFace], families: Int, temporarily: Bool) {
        self.title = title
        self.faces = faces
        self.families = families
        self.temporarily = temporarily
    }
}
