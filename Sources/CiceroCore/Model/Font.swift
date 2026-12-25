import Foundation
import Synchronization

public struct FaceID: Hashable, Codable, Sendable, Comparable, CustomStringConvertible {
    public let path: String
    public let index: Int

    public init(path: String, index: Int) {
        self.path = path
        self.index = index
    }

    public var description: String { "\(path)#\(index)" }

    public static func < (a: FaceID, b: FaceID) -> Bool { (a.path, a.index) < (b.path, b.index) }
}

struct FaceKey: Hashable, Sendable {
    let family: String
    let postScriptName: String
    // Some fonts’ italics are named exactly like their uprights, so the name alone doesn’t make two files copies.
    let isItalic: Bool

    init(_ face: FontFace) {
        family = face.familyName
        postScriptName = face.postScriptName
        isItalic = face.isItalic
    }
}

public struct WeightAxis: Hashable, Codable, Sendable {
    public var minimum: Double
    public var maximum: Double
    public var defaultValue: Double

    public init(minimum: Double, maximum: Double, defaultValue: Double) {
        self.minimum = minimum
        self.maximum = maximum
        self.defaultValue = defaultValue
    }

    // One font's weight axis runs from 0.48 to 3.2, with its Regular at 1.
    var hasOwnScale: Bool { maximum < 100 }
}

public struct VariationAxis: Hashable, Codable, Sendable {
    public var tag: String
    public var name: String
    public var value: Double

    public init(tag: String, name: String, value: Double) {
        self.tag = tag
        self.name = AxisTag.name(of: tag, given: name)
        self.value = value
    }

    public var localizedName: String { AxisTag.localizedName(of: tag, name: name) }
}

public struct AxisRange: Hashable, Sendable, Identifiable {
    public var tag: String
    public var name: String
    public var minimum: Double
    public var maximum: Double
    public var defaultValue: Double
    public var isHidden: Bool

    public var id: String { tag }

    public var localizedName: String { AxisTag.localizedName(of: tag, name: name) }

    public init(tag: String, name: String, minimum: Double, maximum: Double, defaultValue: Double, isHidden: Bool = false) {
        self.tag = tag
        self.name = name
        self.minimum = minimum
        self.maximum = maximum
        self.defaultValue = defaultValue
        self.isHidden = isHidden
    }
}

public enum Embedding: String, CaseIterable, Codable, Sendable {
    case installable
    case editable
    case previewAndPrint
    case restricted

    public var title: String {
        switch self {
        case .installable: String(localized: "Installable")
        case .editable: String(localized: "Editable")
        case .previewAndPrint: String(localized: "Preview & Print")
        case .restricted: String(localized: "Restricted")
        }
    }

    public var rank: Int { Self.allCases.firstIndex(of: self)! }

    public init(fsType: UInt16) {
        // Files from before version 3 of the OS/2 table can set more than one. The least restrictive applies.
        self = fsType & 0x0008 != 0 ? .editable
            : fsType & 0x0004 != 0 ? .previewAndPrint
            : fsType & 0x0002 != 0 ? .restricted
            : .installable
    }
}

// Saved by their place in this list, so new ones go at its end.
public enum OpenTypeFeature: String, CaseIterable, Sendable {
    case smallCaps = "smcp", capitalsToSmallCaps = "c2sc", petiteCaps = "pcap"
    case oldStyleFigures = "onum", liningFigures = "lnum", tabularFigures = "tnum", proportionalFigures = "pnum"
    case fractions = "frac", superscript = "sups", `subscript` = "subs", ordinals = "ordn", slashedZero = "zero"
    case caseSensitiveForms = "case", standardLigatures = "liga", discretionaryLigatures = "dlig"
    case contextualAlternates = "calt", stylisticAlternates = "salt"
    case stylisticSets = "ss"
    case characterVariants = "cv"
    case swashes = "swsh"
    case titling = "titl", historicalForms = "hist", localizedForms = "locl"

    public var title: String {
        switch self {
        case .smallCaps: String(localized: "Small Capitals")
        case .capitalsToSmallCaps: String(localized: "Capitals to Small Capitals")
        case .petiteCaps: String(localized: "Petite Capitals")
        case .oldStyleFigures: String(localized: "Old-Style Figures")
        case .liningFigures: String(localized: "Lining Figures")
        case .tabularFigures: String(localized: "Tabular Figures")
        case .proportionalFigures: String(localized: "Proportional Figures")
        case .fractions: String(localized: "Fractions")
        case .superscript: String(localized: "Superscript")
        case .subscript: String(localized: "Subscript")
        case .ordinals: String(localized: "Ordinals")
        case .slashedZero: String(localized: "Slashed Zero")
        case .caseSensitiveForms: String(localized: "Case-Sensitive Forms")
        case .standardLigatures: String(localized: "Standard Ligatures")
        case .discretionaryLigatures: String(localized: "Discretionary Ligatures")
        case .contextualAlternates: String(localized: "Contextual Alternates")
        case .stylisticAlternates: String(localized: "Stylistic Alternates")
        case .stylisticSets: String(localized: "Stylistic Sets")
        case .characterVariants: String(localized: "Character Variants")
        case .swashes: String(localized: "Swashes")
        case .titling: String(localized: "Titling Alternates")
        case .historicalForms: String(localized: "Historical Forms")
        case .localizedForms: String(localized: "Localized Forms")
        }
    }

    public init?(tag: String) {
        guard tag.count == 4 else { return nil }
        if tag == "cswh" {
            self = .swashes
        } else if let number = Int(tag.dropFirst(2)), tag.hasPrefix("ss") || tag.hasPrefix("cv") {
            guard (1...(tag.hasPrefix("ss") ? 20 : 99)).contains(number) else { return nil }
            self = tag.hasPrefix("ss") ? .stylisticSets : .characterVariants
        } else if let feature = Self(rawValue: tag) {
            self = feature
        } else {
            return nil
        }
    }
}

public struct OpenTypeFeatures: OptionSet, Hashable, Codable, Sendable {
    public let rawValue: UInt64

    public init(rawValue: UInt64) {
        self.rawValue = rawValue
    }

    public init(_ feature: OpenTypeFeature) {
        rawValue = 1 << UInt64(OpenTypeFeature.allCases.firstIndex(of: feature)!)
    }

    public init(tags: some Sequence<String>) {
        self = tags.reduce(into: []) { features, tag in
            if let feature = OpenTypeFeature(tag: tag) { features.insert(Self(feature)) }
        }
    }

    public func contains(_ feature: OpenTypeFeature) -> Bool {
        contains(Self(feature))
    }
}

public struct Figures: OptionSet, Hashable, Codable, Sendable {
    public let rawValue: UInt8

    public init(rawValue: UInt8) {
        self.rawValue = rawValue
    }

    public static let tabular = Figures(rawValue: 1)
    public static let oldStyle = Figures(rawValue: 2)
    public static let proportional = Figures(rawValue: 4)
    public static let lining = Figures(rawValue: 8)
}

public struct FontFace: Hashable, Codable, Sendable, Identifiable {
    public let id: FaceID
    public var postScriptName: String
    public var familyName: String
    public var styleName: String
    public var fullName: String
    public var weight: Int
    public var isItalic: Bool
    public var isMonospaced: Bool
    public var isColor: Bool
    public var familyClass: Int
    public var panose: Classification?
    public var letterShape: Classification?
    public var manufacturer: String?
    public var version: String?
    public var designer: String?
    public var vendorID: String?
    public var weightAxis: WeightAxis?
    public var width: Int
    public var axes: [VariationAxis]
    public var isAtOrigin: Bool
    public var year: Int?
    public var embedding: Embedding?
    public var features: OpenTypeFeatures
    public var figures: Figures
    public var localizedFamilyNames: [String: String]
    public var outlines: FontOutlines?
    public var isInCollection: Bool

    public init(
        id: FaceID, postScriptName: String, familyName: String, styleName: String, fullName: String,
        weight: Int, isItalic: Bool, isMonospaced: Bool, isColor: Bool = false, familyClass: Int, panose: Classification? = nil, letterShape: Classification? = nil,
        manufacturer: String?, version: String?, designer: String? = nil, vendorID: String? = nil,
        weightAxis: WeightAxis?, width: Int = 5, axes: [VariationAxis] = [], isAtOrigin: Bool = false, year: Int? = nil,
        embedding: Embedding? = nil, features: OpenTypeFeatures = [], figures: Figures = [], localizedFamilyNames: [String: String] = [:],
        outlines: FontOutlines? = nil, isInCollection: Bool = false
    ) {
        self.id = id
        self.postScriptName = postScriptName
        self.familyName = familyName
        self.styleName = styleName
        self.fullName = fullName
        self.weight = weight
        self.isItalic = isItalic
        self.isMonospaced = isMonospaced
        self.isColor = isColor
        self.familyClass = familyClass
        self.panose = panose
        self.letterShape = letterShape
        self.manufacturer = manufacturer
        self.version = version
        self.designer = designer
        self.vendorID = vendorID
        self.weightAxis = weightAxis
        self.width = width
        self.axes = axes
        self.isAtOrigin = isAtOrigin
        self.year = year
        self.embedding = embedding
        self.features = features
        self.figures = figures
        self.localizedFamilyNames = localizedFamilyNames
        self.outlines = outlines
        self.isInCollection = isInCollection
    }

    public func isFormat(_ format: FontFormat) -> Bool {
        if format == .collection, isInCollection { return true }
        if format == .openTypePostScript2 { return outlines == .postScript2 }
        return (outlines?.format ?? FontFormat.of(path: path)) == format
    }

    public var formatTitle: String {
        let title = outlines?.title ?? FontFormat.of(path: path).title
        return isInCollection && title != FontFormat.collection.title ? "\(title), \(FontFormat.collection.title)" : title
    }

    public var kind: String {
        switch outlines {
        case .trueType: isInCollection ? "TTC" : "TTF"
        case .postScript, .postScript2: isInCollection ? "OTC" : "OTF"
        case .bitmap, nil: FontFormat.fileExtension(of: path).uppercased()
        }
    }

    public var isOrnaments: Bool { isOrnaments(nil) }

    public var hasOpticalSize: Bool {
        axes.contains { $0.tag == "opsz" }
    }

    public var displayFamilyName: String {
        LocalizedNames.name(in: localizedFamilyNames) ?? familyName
    }

    public var styleWeight: Double {
        axes.first { $0.tag == "wght" }?.value ?? Double(weight)
    }

    public func drawnWeight(_ weight: Double) -> Double {
        weightAxis?.hasOwnScale == true ? styleWeight : weight
    }

    public var styleWidth: Double {
        if let value = axes.first(where: { $0.tag == "wdth" })?.value { return value }
        return [50, 62.5, 75, 87.5, 100, 112.5, 125, 150, 200][min(max(width, 1), 9) - 1]
    }

    public func styleValue(on tag: String) -> Double? {
        tag == "wdth" ? styleWidth : axes.first { $0.tag == tag }?.value
    }

    public var path: String { id.path }
    public var url: URL { URL(fileURLWithPath: id.path, isDirectory: false) }

    public static func displayVersion(_ version: String) -> String {
        var value = version.trimmingCharacters(in: .whitespaces)
        if value.lowercased().hasPrefix("version ") { value = String(value.dropFirst("version ".count)) }
        if let end = value.firstIndex(of: ";") { value = String(value[..<end]) }
        return value.trimmingCharacters(in: .whitespaces)
    }
}

// MARK: - State

public enum TemporaryScope: String, Codable, Sendable, CaseIterable {
    case untilQuit
    case whileAppsRun

    public init(from decoder: Decoder) throws {
        // A scope a later version adds ends when Cicero quits here, rather than a file that doesn't load.
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .untilQuit
    }
}

public enum ActiveSource: Hashable, Sendable {
    case macOS
    case allUsers
    case app
    case adobeFonts
    case fontsFolder
    case inPlace
    case temporary(TemporaryScope)
    case otherApp

    public var canDeactivate: Bool {
        switch self {
        case .fontsFolder, .inPlace, .temporary, .otherApp: true
        case .macOS, .allUsers, .app, .adobeFonts: false
        }
    }

    public static func isAdobeFonts(_ path: String) -> Bool {
        path.utf8.withContiguousStorageIfAvailable { bytes in
            coreSyncMarker.withUnsafeBufferPointer { marker in
                memmem(bytes.baseAddress, bytes.count, marker.baseAddress, marker.count) != nil
            }
        } ?? path.contains("/Adobe/CoreSync/")
    }

    private static let coreSyncMarker = Array("/Adobe/CoreSync/".utf8)
}

public enum FaceState: Hashable, Sendable {
    case active(ActiveSource)
    case inactive
    case appOnly(String)

    public var isActive: Bool {
        if case .active = self { return true }
        return false
    }

    public var source: ActiveSource? {
        if case .active(let source) = self { return source }
        return nil
    }

    public var temporaryScope: TemporaryScope? {
        if case .active(.temporary(let scope)) = self { return scope }
        return nil
    }

    public static func appDescription(_ app: String) -> String {
        app == "Adobe" ? String(localized: "Adobe apps") : app
    }

    public var label: String {
        switch self {
        case .active(.macOS): String(localized: "Installed with macOS")
        case .active(.allUsers): String(localized: "Installed for all users")
        case .active(.app): String(localized: "Comes with an app")
        case .active(.adobeFonts): String(localized: "Adobe Fonts")
        case .active(.temporary(.untilQuit)): String(localized: "Active until Cicero quits")
        case .active(.temporary(.whileAppsRun)): String(localized: "Active while its app is open")
        case .active: String(localized: "Active")
        case .inactive: String(localized: "Inactive")
        case .appOnly(let app): String(localized: "Active in \(FaceState.appDescription(app))")
        }
    }
}

public struct LibraryFace: Identifiable, Hashable, Sendable {
    public let face: FontFace
    public let state: FaceState
    public let otherCopies: [String]
    public let copies: [FaceCopy]
    public let dateAdded: Date?
    public let app: String?
    public let folderIDs: Set<UUID>
    public let isAdobeFonts: Bool
    public let isMissingFile: Bool

    public init(face: FontFace, state: FaceState, otherCopies: [String] = [], copies: [FaceCopy] = [], dateAdded: Date? = nil, app: String? = nil,
                folderIDs: Set<UUID> = [], isMissingFile: Bool = false) {
        self.face = face
        self.state = state
        self.otherCopies = copies.isEmpty ? otherCopies : copies.map(\.face.path)
        self.copies = copies
        self.dateAdded = dateAdded
        self.app = app
        self.folderIDs = folderIDs
        isAdobeFonts = ActiveSource.isAdobeFonts(face.path)
        self.isMissingFile = isMissingFile
    }

    public var id: FaceID { face.id }
    public var canActivate: Bool { !isMissingFile && !isAdobeFonts && (!state.isActive || state.temporaryScope != nil) }
    public var canActivateTemporarily: Bool { !isMissingFile && !isAdobeFonts && (!state.isActive || state.temporaryScope == .whileAppsRun) }
    public var canDeactivate: Bool {
        guard !isMissingFile else { return false }
        if case .appOnly = state { return !isAdobeFonts }
        return state.source?.canDeactivate ?? false
    }

    public var position: SwitchPosition {
        if state.isActive { return .on }
        return app != nil && state != .inactive ? .app : .off
    }
}

public enum SwitchPosition: Sendable {
    case off, app, on

    init(_ positions: some Sequence<SwitchPosition>) {
        let all = Set(positions)
        self = all == [.on] ? .on : all.isEmpty || all == [.off] ? .off : .app
    }
}

public enum FamilyState: Hashable, Sendable {
    case active
    case partial
    case inactive
    case appOnly(String)
    case system
}

public enum Classification: String, CaseIterable, Codable, Sendable {
    case serif = "Serif"
    case sansSerif = "Sans Serif"
    case monospaced = "Monospaced"
    case script = "Script"
    case ornamental = "Ornamental"
    case symbol = "Symbol"
    case unclassified = "Unclassified"

    public var title: String {
        switch self {
        case .serif: String(localized: "Serif")
        case .sansSerif: String(localized: "Sans Serif")
        case .monospaced: String(localized: "Monospaced")
        case .script: String(localized: "Script")
        case .ornamental: String(localized: "Ornamental")
        case .symbol: String(localized: "Symbol")
        case .unclassified: String(localized: "Unclassified")
        }
    }

    public static func localizedName(_ name: String) -> String {
        Classification(rawValue: name)?.title ?? name
    }
}

public enum FontOutlines: UInt8, Codable, Sendable {
    case trueType = 1, postScript, postScript2, bitmap

    public var format: FontFormat {
        switch self {
        case .trueType: .openTypeTrueType
        case .postScript, .postScript2: .openTypePostScript
        case .bitmap: .other
        }
    }

    public var title: String {
        switch self {
        case .trueType, .postScript: format.title
        case .postScript2: FontFormat.openTypePostScript2.title
        case .bitmap: "Bitmap"
        }
    }
}

public enum FontFormat: String, CaseIterable, Codable, Sendable {
    case openTypePostScript = "OpenType PostScript"
    case openTypePostScript2 = "OpenType PostScript (CFF2)"
    case openTypeTrueType = "OpenType TrueType"
    case collection = "Font Collection"
    case other = "Other"

    public var title: String {
        switch self {
        case .openTypePostScript: String(localized: "OpenType PostScript")
        case .openTypePostScript2: "\(FontFormat.openTypePostScript.title) (CFF2)"
        case .openTypeTrueType: String(localized: "OpenType TrueType")
        case .collection: String(localized: "Font Collection")
        case .other: String(localized: "Other")
        }
    }

    public static let fileExtensions: Set<String> = ["otf", "ttf", "ttc", "otc"]

    public static func fileExtension(of path: String) -> Substring {
        let utf8 = path.utf8
        let baseStart = utf8.lastIndex(of: UInt8(ascii: "/")).map { utf8.index(after: $0) } ?? utf8.startIndex
        guard let dot = utf8.lastIndex(of: UInt8(ascii: ".")), dot > baseStart else { return "" }
        return path[utf8.index(after: dot)...]
    }

    public static func isFontFile(_ path: String) -> Bool {
        let ext = fileExtension(of: path)
        guard !ext.isEmpty else { return false }
        return fileExtensions.contains(ext.lowercased())
    }

    public static func of(path: String) -> FontFormat {
        switch fileExtension(of: path).lowercased() {
        case "otf": .openTypePostScript
        case "ttf": .openTypeTrueType
        case "ttc", "otc": .collection
        default: .other
        }
    }
}

public struct Family: Identifiable, Hashable, Sendable {
    private let storage: Storage

    private final class Storage: Sendable {
        let fields: Fields
        private let cachedPicks: Mutex<[StylePick]?>

        init(_ fields: Fields, picks: [StylePick]? = nil) {
            self.fields = fields
            cachedPicks = Mutex(picks)
        }

        func picks() -> [StylePick] {
            if let existing = cachedPicks.withLock({ $0 }) { return existing }
            let computed = fields.faces.map { StylePick($0.face) }
            return cachedPicks.withLock { current in
                if let existing = current { return existing }
                current = computed
                return computed
            }
        }
    }

    private struct Fields: Hashable, Sendable {
        let id: String
        let name: String
        let faces: [LibraryFace]
        let state: FamilyState
        let folderIDs: Set<UUID>
        let manufacturer: String?
        let dateAdded: Date?
        let classification: Classification
        let mixesSerifAndSans: Bool
        let isVariable: Bool
        let isMonospaced: Bool
        let hasItalics: Bool
        let hasOpticalSize: Bool
        let isColor: Bool
        let rangeLabel: String
        let app: String?
        let isAdobeFonts: Bool
        let position: SwitchPosition
        let regularIndex: Int
        let activeCount: Int
        let hasActive: Bool
        let hasActivatable: Bool
        let hasTemporarilyActivatable: Bool
        let hasDeactivatable: Bool
        let temporaryScope: TemporaryScope?
        let fileKinds: String

        var regular: LibraryFace { faces[regularIndex] }

        init(name: String, faces: [LibraryFace], state: FamilyState, folderIDs: Set<UUID>, manufacturer: String?,
             regularIndex: Int, classification: Classification, mixesSerifAndSans: Bool, rangeLabel: String, fileKinds: String) {
            precondition(!faces.isEmpty, "A family has at least one face")
            id = name
            self.regularIndex = regularIndex
            let regular = faces[regularIndex]
            self.name = LocalizedNames.name(in: regular.face.localizedFamilyNames)
                ?? faces.lazy.compactMap { LocalizedNames.name(in: $0.face.localizedFamilyNames) }.first ?? name
            self.faces = faces
            self.state = state
            self.folderIDs = folderIDs
            self.manufacturer = manufacturer
            self.classification = classification
            self.mixesSerifAndSans = mixesSerifAndSans
            self.rangeLabel = rangeLabel
            self.fileKinds = fileKinds
            var maxDate: Date?
            var variable = false
            var mono = false
            var italic = false
            var opticalSize = false
            var color = false
            var allAdobe = true
            var firstApp: String?
            var singleApp = true
            var hasAppPosition = false
            var active = 0
            var activatable = false
            var tempActivatable = false
            var deactivatable = false
            var firstScope: TemporaryScope?
            var hasActiveScope = false
            var singleScope = true
            for (index, face) in faces.enumerated() {
                if let date = face.dateAdded, maxDate == nil || date > maxDate! { maxDate = date }
                if !face.face.axes.isEmpty { variable = true }
                if face.face.isMonospaced { mono = true }
                if face.face.isItalic { italic = true }
                if face.face.hasOpticalSize { opticalSize = true }
                if face.face.isColor { color = true }
                if !face.isAdobeFonts { allAdobe = false }
                if index == 0 {
                    firstApp = face.app
                } else if face.app != firstApp {
                    singleApp = false
                }
                if face.position == .app { hasAppPosition = true }
                if face.state.isActive {
                    active += 1
                    let scope = face.state.temporaryScope
                    if !hasActiveScope {
                        hasActiveScope = true
                        firstScope = scope
                    } else if scope != firstScope {
                        singleScope = false
                    }
                }
                if face.canActivate { activatable = true }
                if face.canActivateTemporarily { tempActivatable = true }
                if face.canDeactivate { deactivatable = true }
            }
            dateAdded = maxDate
            isVariable = variable
            isMonospaced = mono
            hasItalics = italic
            hasOpticalSize = opticalSize
            isColor = color
            app = singleApp ? firstApp : nil
            isAdobeFonts = allAdobe
            position = app == nil ? (active > 0 ? .on : hasAppPosition ? .app : .off) : SwitchPosition(faces.map(\.position))
            activeCount = active
            hasActive = active > 0
            hasActivatable = activatable
            hasTemporarilyActivatable = tempActivatable
            hasDeactivatable = deactivatable
            temporaryScope = hasActiveScope && singleScope ? firstScope : nil
        }
    }

    public var id: String { storage.fields.id }
    public var name: String { storage.fields.name }
    public var faces: [LibraryFace] { storage.fields.faces }
    public var state: FamilyState { storage.fields.state }
    public var folderIDs: Set<UUID> { storage.fields.folderIDs }
    public var manufacturer: String? { storage.fields.manufacturer }
    public var dateAdded: Date? { storage.fields.dateAdded }
    public var classification: Classification { storage.fields.classification }
    public var mixesSerifAndSans: Bool { storage.fields.mixesSerifAndSans }
    public var isVariable: Bool { storage.fields.isVariable }
    public var isMonospaced: Bool { storage.fields.isMonospaced }
    public var hasItalics: Bool { storage.fields.hasItalics }
    public var hasOpticalSize: Bool { storage.fields.hasOpticalSize }
    public var isColor: Bool { storage.fields.isColor }
    public var rangeLabel: String { Self.localizedRangeLabel(storage.fields.rangeLabel) }
    var storedRangeLabel: String { storage.fields.rangeLabel }
    public var app: String? { storage.fields.app }
    public var isAdobeFonts: Bool { storage.fields.isAdobeFonts }
    public var position: SwitchPosition { storage.fields.position }
    public var regular: LibraryFace { storage.fields.regular }
    var regularIndex: Int { storage.fields.regularIndex }
    public var activeCount: Int { storage.fields.activeCount }
    public var hasActive: Bool { storage.fields.hasActive }
    public var hasActivatable: Bool { storage.fields.hasActivatable }
    public var hasTemporarilyActivatable: Bool { storage.fields.hasTemporarilyActivatable }
    public var hasDeactivatable: Bool { storage.fields.hasDeactivatable }
    public var temporaryScope: TemporaryScope? { storage.fields.temporaryScope }
    public var fileKinds: String { storage.fields.fileKinds }

    public static func == (a: Family, b: Family) -> Bool {
        a.storage === b.storage || a.storage.fields == b.storage.fields
    }

    public func hash(into hasher: inout Hasher) { hasher.combine(storage.fields) }

    public func isIdentical(to other: Family) -> Bool { storage === other.storage }

    public static func areIdentical(_ a: [Family], _ b: [Family]) -> Bool { a.elementsEqual(b) { $0.isIdentical(to: $1) } }

    func with(manufacturer: String?) -> Family {
        guard manufacturer != self.manufacturer else { return self }
        return Family(
            name: id, faces: faces, state: state, folderIDs: folderIDs, manufacturer: manufacturer,
            regularIndex: regularIndex, classification: classification, mixesSerifAndSans: mixesSerifAndSans,
            rangeLabel: storedRangeLabel, fileKinds: fileKinds
        )
    }

    public var stylesLabel: String { faces.count == 1 ? String(localized: "1 Style") : String(localized: "\(faces.count) Styles") }
    public var styleAxes: [(tag: String, name: String)] {
        var names = ["wdth": String(localized: "Width"), "slnt": String(localized: "Slant"), "ital": String(localized: "Italic")]
        var tags: [String] = []
        for axis in faces.lazy.flatMap(\.face.axes) where !tags.contains(axis.tag) {
            tags.append(axis.tag)
            names[axis.tag] = axis.localizedName
        }
        let designers = tags.filter { $0.first?.isUppercase == true }
        let registered = tags.filter { $0.first?.isUppercase != true && !["wght", "wdth", "ital", "slnt"].contains($0) }
        return (designers + ["wdth", "slnt", "ital"] + registered)
            .filter { tag in Set(faces.compactMap { $0.face.styleValue(on: tag) }).count > 1 }
            .map { (tag: $0, name: names[$0] ?? $0) }
    }
    public var stylesDifferInWeight: Bool { Set(faces.map { Int($0.face.styleWeight.rounded()) }).count > 1 }
    public var year: Int? { faces.lazy.compactMap(\.face.year).min() }
    public var lastAdded: Date? {
        faces.lazy.filter { $0.state.source != .macOS && $0.state.source != .app }.compactMap(\.dateAdded).max()
    }

    public static func latestFirst(_ families: [Family]) -> [Family] {
        let times = families.map { $0.lastAdded ?? .distantPast }
        let arrival = times.indices.sorted { times[$0] < times[$1] }
        var batch = Array(repeating: 0, count: times.count)
        for (previous, index) in zip(arrival, arrival.dropFirst()) {
            batch[index] = batch[previous] + (times[index].timeIntervalSince(times[previous]) < 600 ? 0 : 1)
        }
        return families.indices.sorted { batch[$0] != batch[$1] ? batch[$0] > batch[$1] : $0 < $1 }.map { families[$0] }
    }
    public var embedding: Embedding? { faces.lazy.compactMap(\.face.embedding).max { $0.rank < $1.rank } }
    public var features: OpenTypeFeatures { faces.reduce([]) { $0.union($1.face.features) } }

    public init(name: String, faces: [LibraryFace], state: FamilyState, folderIDs: Set<UUID>, manufacturer: String?) {
        precondition(!faces.isEmpty, "A family has at least one face")
        let picks = faces.map { StylePick($0.face) }
        let regularIndex = Family.nearestIndex(400, in: faces, picks: picks)
        let rangeLabel = Family.rangeLabel(of: faces.map(\.face))
        let classification = Classification.of(name: name, faces: faces)
        let mixesSerifAndSans = Set(Classification.judged(faces).compactMap(\.letterShape)).isSuperset(of: [.serif, .sansSerif])
        var kinds: [String] = []
        for face in faces where !kinds.contains(face.face.kind) { kinds.append(face.face.kind) }
        let fileKinds = kinds.sorted().joined(separator: ", ")
        let fields = Fields(
            name: name, faces: faces, state: state, folderIDs: folderIDs, manufacturer: manufacturer,
            regularIndex: regularIndex, classification: classification, mixesSerifAndSans: mixesSerifAndSans,
            rangeLabel: rangeLabel, fileKinds: fileKinds
        )
        storage = Storage(fields, picks: picks)
    }

    init(name: String, faces: [LibraryFace], state: FamilyState, folderIDs: Set<UUID>, manufacturer: String?,
         regularIndex: Int, classification: Classification, mixesSerifAndSans: Bool, rangeLabel: String, fileKinds: String) {
        let fields = Fields(
            name: name, faces: faces, state: state, folderIDs: folderIDs, manufacturer: manufacturer,
            regularIndex: regularIndex, classification: classification, mixesSerifAndSans: mixesSerifAndSans,
            rangeLabel: rangeLabel, fileKinds: fileKinds
        )
        storage = Storage(fields, picks: nil)
    }

    public func position(overriding faces: [FaceID: SwitchPosition], anyCopy: Bool = false) -> SwitchPosition {
        let positions = self.faces.map { face -> SwitchPosition in
            if let own = faces[face.id] { return own }
            if anyCopy, let copy = face.copies.compactMap({ faces[$0.face.id] }).first(where: { $0 == .on }) { return copy }
            return face.position
        }
        return app == nil ? (positions.contains(.on) ? .on : positions.contains(.app) ? .app : .off) : SwitchPosition(positions)
    }

    public func face(nearestWeight weight: Double) -> LibraryFace {
        weight == 400 || regular.face.weightAxis != nil ? regular : faces[Self.nearestIndex(weight, in: faces, picks: storage.picks())]
    }

    private static func nearestIndex(_ weight: Double, in faces: [LibraryFace], picks: [StylePick]) -> Int {
        // Not a style of ornaments, which ties with the Regular in Hoefler Text, unless that's all there is.
        let letters = faces.indices.filter { !faces[$0].face.isOrnaments }
        let candidates = letters.isEmpty ? Array(faces.indices) : letters
        let hasUpright = candidates.contains { !faces[$0].face.isItalic }
        var best: Int?
        var variable: Int?
        // A variable font without a weight axis has all its instances at one weight: the one at its origin, rather than the first one listed, which can be at the end of every axis.
        func rank(_ index: Int) -> (Int, Int, Int, Int, Double, Double) {
            let pick = picks[index], face = faces[index].face, distance = abs(pick.weight - weight)
            return (pick.isCompanion ? 1 : 0, Int(distance / 100), pick.weightIsNamed ? 0 : 1, (face.isAtOrigin ? 0 : 10) + abs(pick.width - 5),
                    distance, abs(Double(face.weight) - weight))
        }
        for index in candidates where !hasUpright || !faces[index].face.isItalic {
            let candidate = faces[index]
            if candidate.face.weightAxis != nil {
                // The instance at the font's origin, the regular weight of those there, rather than the first one, which in SF Pro is Compressed.
                guard let foundIndex = variable else { variable = index; continue }
                let found = faces[foundIndex]
                let regular = candidate.face.weightAxis.flatMap { $0.hasOwnScale ? $0.defaultValue : nil } ?? 400
                if candidate.face.isAtOrigin && (!found.face.isAtOrigin
                    || abs(candidate.face.styleWeight - regular) < abs(found.face.styleWeight - regular)) {
                    variable = index
                }
            } else if best.map({ rank(index) < rank($0) }) ?? true {
                best = index
            }
        }
        return variable ?? best ?? 0
    }

    static func rangeLabel(of faces: [FontFace]) -> String {
        let styleNames = faces.map { StyleName($0.styleName) }
        func value(_ face: FontFace, _ tag: String) -> Double? { face.axes.first { $0.tag == tag }?.value }
        // Names come first: a variable font may nudge an instance off the round value, as Skia's Black Condensed is lighter than its Black.
        let rawWeights = faces.map { value($0, "wght") ?? Double($0.weight) }
        var namedByRaw: [Double: [Double]] = [:]
        for (name, raw) in zip(styleNames, rawWeights) {
            if let weight = name.weight { namedByRaw[raw, default: []].append(Double(weight)) }
        }
        let weights: [Double] = zip(styleNames, rawWeights).map { name, raw in
            if let weight = name.weight { return Double(weight) }
            if let named = namedByRaw[raw]?.min(by: { abs($0 - raw) < abs($1 - raw) }) { return named }
            return name.isRegular ? 400 : raw
        }
        // A width class other than normal was set on purpose, while normal is often just left.
        let widthGroups = Self.groups(zip(faces, styleNames).map { face, name in
            if let raw = value(face, "wdth") { return (raw, name.widthWords.isEmpty ? nil : name.widthWords) }
            return (Double(face.width == 5 ? name.width ?? 5 : face.width), nil)
        })
        var parts: [String] = []
        let weightCount = Set(weights).count, widthCount = Set(widthGroups).count
        if weightCount > 1 { parts.append("\(weightCount) Weights") }
        if widthCount > 1 { parts.append("\(widthCount) Widths") }
        let told = Set(faces.indices.map { [weights[$0], Double(widthGroups[$0])] })
        if told.count < faces.count || parts.isEmpty { parts.append(faces.count == 1 ? "1 Style" : "\(faces.count) Styles") }
        return parts.joined(separator: " · ")
    }

    static func localizedRangeLabel(_ label: String) -> String {
        label.components(separatedBy: " · ").map { part in
            let words = part.split(separator: " ", maxSplits: 1).map(String.init)
            guard words.count == 2, let count = Int(words[0]) else { return part }
            return switch words[1] {
            case "Weights": String(localized: "\(count) Weights")
            case "Widths": String(localized: "\(count) Widths")
            case "Style" where count == 1: String(localized: "1 Style")
            case "Styles": String(localized: "\(count) Styles")
            default: part
            }
        }.joined(separator: " · ")
    }

    private static func groups<Word: Hashable>(_ keys: [(place: Double, word: Word?)]) -> [Int] {
        var parent = Array(keys.indices)
        func root(_ index: Int) -> Int {
            var index = index
            while parent[index] != index { index = parent[index] }
            return index
        }
        var byPlace: [Double: Int] = [:]
        var byWord: [Word: Int] = [:]
        for (index, key) in keys.enumerated() {
            if let other = byPlace[key.place] { parent[root(index)] = root(other) } else { byPlace[key.place] = index }
            guard let word = key.word else { continue }
            if let other = byWord[word] { parent[root(index)] = root(other) } else { byWord[word] = index }
        }
        return keys.indices.map(root)
    }
}

struct StylePick: Hashable, Sendable {
    var weight: Double
    var weightIsNamed: Bool
    var width: Int
    var isCompanion: Bool

    // Older families give every font of a group of four the style name Regular, so the PostScript name's style part goes first: a Bold styled Regular, a Thin whose PostScript name is SansThin-Regular.
    init(_ face: FontFace) {
        let postScript = Self.postScriptStyle(of: face)
        let postScriptName = postScript.map(StyleName.init)
        let names = [postScriptName, StyleName(face.styleName)].compactMap { $0 }
        var weights = names.compactMap(\.weight)
        if let own = postScriptName, own.weight == nil, own.hasOther { weights.removeAll { $0 == 400 } }
        let named = weights.first { $0 != 400 } ?? weights.first
        weight = Double(named ?? face.weight)
        weightIsNamed = named != nil
        width = names.lazy.compactMap(\.width).first ?? face.width
        let words = [face.styleName, postScript ?? ""].flatMap { name in
            StyleName.spaced(name).lowercased().split { !$0.isLetter }.map(String.init)
        }
        isCompanion = !Self.companionWords.isDisjoint(with: words) || !face.isItalic && names.contains(where: \.hasSlope)
    }

    // Lig is also short for Light, so ligatures only in full.
    private static let companionWords: Set<String> = [
        "sc", "caps", "smallcaps", "expert", "exp", "alt", "alts", "alternate", "alternates", "alternative", "swash",
        "swashes", "ligatures", "ornaments", "orn", "pi", "euro", "fractions", "initials", "dingbats", "symbols",
        "outline", "inline", "shadow", "shaded", "stencil", "hollow",
    ]

    private static func postScriptStyle(of face: FontFace) -> String? {
        guard let hyphen = face.postScriptName.firstIndex(of: "-") else { return nil }
        let style = face.postScriptName[face.postScriptName.index(after: hyphen)...]
        return style.isEmpty ? nil : String(style)
    }
}

// Many files give every style the same classes, Bold and Light at 400 or Extended at normal width, so the name tells styles apart more reliably.
struct StyleName {
    var weight: Int?
    var weightWord: String?
    var width: Int?
    var widthWord: String?
    var widthWords: [String] = []
    private(set) var hasSlope = false
    private(set) var hasOther = false
    // A word Cicero doesn't know may be a weight, like Buch in "Buch Kursiv".
    var isRegular: Bool { weight == nil && !hasOther && (width != nil || hasSlope) }

    init(_ name: String) {
        var run = ""
        for word in Self.words(name) {
            if word.allSatisfy({ $0 == "x" }) {
                run += word
                continue
            }
            let written = run + word
            run = ""
            if let value = Self.weights[written] {
                if weight == nil { weight = value; weightWord = written }
            } else if let value = Self.weights[word] {
                if weight == nil { weight = value; weightWord = word }
            } else if let value = Self.widths[written] {
                if width == nil { width = value; widthWord = written }
                widthWords.append(written)
            } else if let value = Self.widths[word] {
                if width == nil { width = value; widthWord = word }
                widthWords.append(written)
            } else if Self.slopes.contains(word) {
                hasSlope = true
            } else {
                hasOther = true
            }
        }
        if !run.isEmpty { hasOther = true }
    }

    static func isOrnaments(_ name: String) -> Bool {
        let name = name.lowercased()
        return name.contains("ornament") || name.contains("dingbat")
    }

    private static let slopes: Set<String> = ["italic", "it", "ital", "oblique", "obl", "slanted", "slant", "inclined", "kursiv", "backslant"]

    static func words(_ name: String) -> [String] {
        var words: [String] = []
        var word = ""
        for character in name {
            if !character.isLetter || character.isUppercase && word.last?.isLowercase == true {
                if !word.isEmpty { words.append(word.lowercased()) }
                word = ""
            }
            if character.isLetter { word.append(character) }
        }
        if !word.isEmpty { words.append(word.lowercased()) }
        var joined: [String] = []
        for word in words {
            if let last = joined.last, prefixes.contains(last), weights[last + word] != nil || widths[last + word] != nil {
                joined[joined.count - 1] = last + word
            } else {
                joined.append(word)
            }
        }
        return joined
    }

    private static let prefixes: Set<String> = ["extra", "ultra", "semi", "demi", "super", "x", "xx", "u"]

    // Old-style figures' OsF stays one word: "RegularSCOsF" is Regular SC Osf.
    static func spaced(_ name: String) -> String {
        let characters = Array(name.replacingOccurrences(of: "OsF", with: "Osf"))
        var spaced = ""
        for (index, character) in characters.enumerated() {
            if index > 0, character.isUppercase {
                let previous = characters[index - 1], next = index + 1 < characters.count ? characters[index + 1] : nil
                if previous.isLowercase || previous.isUppercase && next?.isLowercase == true { spaced.append(" ") }
            }
            spaced.append(character)
        }
        return spaced
    }

    static let weights: [String: Int] = [
        "hairline": 50, "extrathin": 70, "xthin": 70, "ultrathin": 80, "lazer": 85, "lz": 85, "thin": 100, "th": 100,
        "ultralight": 190, "ultralt": 190, "ult": 190, "extralight": 200, "extralt": 200, "xlight": 200, "xlt": 200,
        "light": 300, "lt": 300, "semilight": 340, "book": 350, "bk": 350,
        "regular": 400, "rg": 400, "reg": 400, "roman": 400, "normal": 400, "plain": 400,
        "medium": 500, "md": 500, "med": 500,
        "semibold": 600, "semibd": 600, "sbd": 600, "demibold": 610, "demi": 610,
        "bold": 700, "bd": 700,
        "extrabold": 800, "extrabd": 800, "xbold": 800, "xbd": 800, "ultrabold": 810, "ultrabd": 810, "ubd": 810, "heavy": 850, "hv": 850,
        "black": 900, "bl": 900, "blk": 900, "extrablack": 950, "extrablk": 950, "xblack": 950, "ultrablack": 960, "ultrablk": 960,
        "ultra": 960, "super": 1000, "nord": 950, "fat": 950,
    ]

    static let widths: [String: Int] = [
        "ultracondensed": 1, "ultracompressed": 1, "ultranarrow": 1, "supercondensed": 1, "supercompressed": 1,
        "xxcondensed": 1, "xxcompressed": 1, "xxnarrow": 1, "xcm": 1,
        "extracondensed": 2, "extracompressed": 2, "extranarrow": 2, "xcondensed": 2, "xcompressed": 2, "xnarrow": 2,
        "compressed": 2, "comp": 2, "cm": 2,
        "condensed": 3, "cond": 3, "cn": 3, "narrow": 3, "nar": 3, "slim": 3,
        "semicondensed": 4, "semicompressed": 4, "seminarrow": 4, "semicond": 4, "compact": 4,
        "semiextended": 6, "semiexpanded": 6, "semiwide": 6, "semiext": 6, "semiexp": 6,
        "extended": 7, "ext": 7, "expanded": 7, "exp": 7, "wide": 7,
        "extraextended": 8, "extraexpanded": 8, "extrawide": 8, "xextended": 8, "xexpanded": 8, "xwide": 8, "xext": 8,
        "ultraextended": 9, "ultraexpanded": 9, "ultrawide": 9, "superextended": 9, "superexpanded": 9, "superwide": 9,
        "xxextended": 9, "xxexpanded": 9, "xxwide": 9, "xexp": 9,
    ]

    static let familyWidthWords: Set<String> = [
        "ultracondensed", "ultracompressed", "ultranarrow", "supercondensed", "supercompressed",
        "extracondensed", "extracompressed", "extranarrow", "compressed", "condensed", "narrow", "slim",
        "semicondensed", "semicompressed", "seminarrow", "compact",
        "semiextended", "semiexpanded", "semiwide", "extended", "expanded", "wide",
        "extraextended", "extraexpanded", "extrawide", "ultraextended", "ultraexpanded", "ultrawide",
        "superextended", "superexpanded", "superwide",
    ]

    static func familyWidthWord(of name: String) -> String? {
        for word in words(name) where familyWidthWords.contains(word) {
            if widths[word] != nil { return word }
        }
        return nil
    }

    static func familyWidth(of name: String) -> Int? {
        familyWidthWord(of: name).flatMap { widths[$0] }
    }
}

extension Classification {
    static func of(name: String, faces: [LibraryFace]) -> Classification {
        if faces.contains(where: { $0.face.isMonospaced }) { return .monospaced }
        let judged = judged(faces)
        if let byClass = judged.lazy.compactMap({ Classification(familyClass: $0.familyClass) }).first { return byClass }
        let name = name.lowercased()
        let words = Set(name.split { !$0.isLetter }.map(String.init))
        let hints: [(Classification, [String])] = [
            (.monospaced, ["mono", "code"]),
            (.ornamental, ["stencil", "inline", "outline", "fraktur", "blackletter"]),
            (.sansSerif, ["sans", "grotesk", "grotesque", "gothic"]),
            (.serif, ["serif", "slab", "garamond", "antiqua", "didone", "old style", "oldstyle", "transitional"]),
            (.script, ["script", "brush", "hand", "calligraph"]),
            // Symbol fonts' letters, when they have any, are often plain.
            (.symbol, ["symbol", "dingbat", "emoji", "wingding", "webding", "pictogram", "braille"]),
        ]
        for (classification, hints) in hints where hints.contains(where: name.contains) { return classification }
        if words.contains("icons") { return .symbol }
        func agreed(_ answers: [Classification?]) -> Classification? {
            let found = Set(answers.compactMap { $0 })
            return found.count == 1 ? found.first : nil
        }
        if judged.allSatisfy({ $0.letterShape == .monospaced }) { return .monospaced }
        let shapes = judged.map(\.letterShape).filter { $0 != .monospaced }
        // PANOSE digits are often copied from another font: where they and the letters differ, the letters are right.
        return agreed(shapes) ?? agreed(judged.map(\.panose)) ?? .unclassified
    }

    init?(familyClass: Int) {
        switch familyClass {
        case 1, 2, 3, 4, 5, 7: self = .serif
        case 8: self = .sansSerif
        case 9: self = .ornamental
        case 10: self = .script
        case 12: self = .symbol
        default: return nil
        }
    }

    static func judged(_ faces: [LibraryFace]) -> [FontFace] {
        let letters = faces.map(\.face).filter { !$0.isOrnaments }
        let candidates = letters.isEmpty ? faces.map(\.face) : letters
        let uprights = candidates.filter { !$0.isItalic }
        return uprights.isEmpty ? candidates : uprights
    }
}
