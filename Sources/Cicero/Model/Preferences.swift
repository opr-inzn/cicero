import AppKit
import Observation
import CiceroCore
import SwiftUI

@Observable
final class PreviewSettings {
    static let presets = ["Sphinx of black quartz, judge my vow.", "Lorem ipsum dolor sit amet", "Hamburgefonstiv", "0123456789 €$£¥ %&@"]
    static let tileSample = "Aa Gg 123"
    static let sizes: ClosedRange<Double> = 24...200
    static let lineSpacings: ClosedRange<Double> = 80...200
    static let listSizes: ClosedRange<Double> = 12...96

    var sampleText: String { didSet { SavedSoon.set(sampleText, forKey: Keys.sampleText) } }
    var savedPresets: [String] { didSet { defaults.set(savedPresets, forKey: Keys.savedPresets) } }
    var size: Double { didSet { SavedSoon.set(size, forKey: Keys.size) } }
    var lineSpacing: Double { didSet { SavedSoon.set(lineSpacing, forKey: Keys.lineSpacing) } }
    var gridLineSpacing: Double { didSet { SavedSoon.set(gridLineSpacing, forKey: Keys.gridLineSpacing) } }
    var listSize: Double { didSet { SavedSoon.set(listSize, forKey: Keys.listSize) } }
    var paneSize: Double { didSet { SavedSoon.set(paneSize, forKey: Keys.paneSize) } }
    var paneLineSpacing: Double { didSet { SavedSoon.set(paneLineSpacing, forKey: Keys.paneLineSpacing) } }
    var paneMultipleLines: Bool { didSet { SavedSoon.set(paneMultipleLines, forKey: Keys.paneMultipleLines) } }

    @ObservationIgnored private let defaults = UserDefaults.standard

    private enum Keys {
        static let sampleText = "preview.sampleText"
        static let savedPresets = "preview.savedPresets"
        static let size = "preview.size"
        static let lineSpacing = "preview.lineSpacing"
        static let gridLineSpacing = "preview.gridLineSpacing"
        static let listSize = "preview.listSize"
        static let paneSize = "preview.paneSize"
        static let paneLineSpacing = "preview.paneLineSpacing"
        static let paneMultipleLines = "preview.paneMultipleLines"
    }

    init() {
        sampleText = defaults.string(forKey: Keys.sampleText) ?? ""
        savedPresets = defaults.stringArray(forKey: Keys.savedPresets) ?? []
        let size = min(max(defaults.object(forKey: Keys.size) as? Double ?? 32, Self.sizes.lowerBound), Self.sizes.upperBound)
        let gridLineSpacing = min(max(defaults.object(forKey: Keys.gridLineSpacing) as? Double ?? 120, Self.lineSpacings.lowerBound),
                                  Self.lineSpacings.upperBound)
        self.size = size
        lineSpacing = min(max(defaults.object(forKey: Keys.lineSpacing) as? Double ?? 120, Self.lineSpacings.lowerBound),
                          Self.lineSpacings.upperBound)
        self.gridLineSpacing = gridLineSpacing
        listSize = min(max(defaults.object(forKey: Keys.listSize) as? Double ?? 17, Self.listSizes.lowerBound), Self.listSizes.upperBound)
        paneSize = min(max(defaults.object(forKey: Keys.paneSize) as? Double ?? size, Self.sizes.lowerBound), Self.sizes.upperBound)
        paneLineSpacing = min(max(defaults.object(forKey: Keys.paneLineSpacing) as? Double ?? gridLineSpacing, Self.lineSpacings.lowerBound),
                              Self.lineSpacings.upperBound)
        paneMultipleLines = defaults.object(forKey: Keys.paneMultipleLines) as? Bool ?? false
        if defaults.object(forKey: Keys.paneSize) == nil { defaults.set(paneSize, forKey: Keys.paneSize) }
        if defaults.object(forKey: Keys.paneLineSpacing) == nil { defaults.set(paneLineSpacing, forKey: Keys.paneLineSpacing) }
    }

    func isSavedPreset(_ text: String) -> Bool { savedPresets.contains(text) }

    func canSavePreset(_ text: String) -> Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !Self.presets.contains(text) && !isSavedPreset(text)
    }

    func text(for family: Family, face: FontFace) -> String {
        sampleText.isEmpty ? family.name : PreviewVariable.filled(sampleText, family: family.name, face: face)
    }
}

nonisolated enum PreviewVariable: String, CaseIterable {
    case family
    case style
    case name

    static let inMenu: [PreviewVariable] = [.family, .style]

    var token: String { "{\(rawValue)}" }

    var title: String {
        switch self {
        case .family: String(localized: "Family Name")
        case .style: String(localized: "Style Name")
        case .name: String(localized: "Font Name")
        }
    }

    static func filled(_ text: String, family: String, face: FontFace) -> String {
        filled(text, family: family, style: face.styleName, name: face.fullName)
    }

    static func filled(_ text: String, family: String, style: String, name: String) -> String {
        guard text.contains("{") else { return text }
        var filled = "", rest = Substring(text)
        while let open = rest.firstIndex(of: "{") {
            filled += rest[..<open]
            rest = rest[open...]
            guard let variable = allCases.first(where: { rest.prefix($0.token.count).lowercased() == $0.token }) else {
                filled += "{"
                rest = rest.dropFirst()
                continue
            }
            let typed = rest.prefix(variable.token.count)
            let value = switch variable {
            case .family: family
            case .style: style
            case .name: name
            }
            filled += typed == variable.token.uppercased() ? value.uppercased() : value
            rest = rest.dropFirst(typed.count)
        }
        return filled + rest
    }
}

enum SavedSoon {
    // Only in memory until saved: read a value from where it's kept (`PreviewSettings`, `SavedSoon.Value`), never from the defaults.
    private static var pending: [String: Any?] = [:]
    private static var save: Timer?
    private static var observesQuit = false

    static func set(_ value: Any?, forKey key: String) {
        pending[key] = .some(value)
        if !observesQuit {
            observesQuit = true
            NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { flush() }
            }
        }
        save?.invalidate()
        // SwiftUI draws every view with an `@AppStorage` again whenever anything is saved to the defaults, whatever the key, and `.default` mode keeps that out of open menus, where rebuilding commands flashes and enables every Edit item.
        let timer = Timer(timeInterval: 1, repeats: false) { _ in
            MainActor.assumeIsolated { flush() }
        }
        RunLoop.main.add(timer, forMode: .default)
        save = timer
    }

    static func flush() {
        save?.invalidate()
        save = nil
        let values = pending
        pending = [:]
        for (key, value) in values {
            if let value { UserDefaults.standard.set(value, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) }
        }
    }

    @Observable
    final class Value<Stored> {
        @ObservationIgnored let key: String
        var value: Stored { didSet { SavedSoon.set(value, forKey: key) } }

        init(_ key: String, default value: Stored) {
            self.key = key
            self.value = UserDefaults.standard.object(forKey: key) as? Stored ?? value
        }
    }

    static let compareText = Value("compare.text", default: "")
    static let toolboxText = Value("toolbox.text", default: "")
}

enum SampleAlignment: String, CaseIterable {
    case leading, center, trailing

    var icon: String {
        switch self {
        case .leading: "text.alignleft"
        case .center: "text.aligncenter"
        case .trailing: "text.alignright"
        }
    }

    var paragraph: NSTextAlignment {
        switch self {
        case .leading: .natural
        case .center: .center
        case .trailing: .right
        }
    }
}

enum Appearance: String, CaseIterable, Identifiable {
    case system, light, dark

    static let defaultsKey = "appearance"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: String(localized: "System")
        case .light: String(localized: "Light")
        case .dark: String(localized: "Dark")
        }
    }

    func apply() {
        // On NSApp, so every window, sheet and popover follows.
        NSApp.appearance = switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }

    static func applySaved() {
        (UserDefaults.standard.string(forKey: defaultsKey).flatMap(Appearance.init) ?? .system).apply()
    }
}

enum BrowserMode: String, CaseIterable {
    case list, grid

    var title: String {
        switch self {
        case .list: String(localized: "List")
        case .grid: String(localized: "Grid")
        }
    }

    var icon: String {
        switch self {
        case .list: "list.triangle"
        case .grid: "square.grid.2x2"
        }
    }
}

enum WindowID {
    static let main = "main"
    static let toolbox = "toolbox"
    static let compare = "compare"
    static let whatsNew = "whatsNew"
}
