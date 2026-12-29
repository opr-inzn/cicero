import CiceroCore
import CryptoKit
import Foundation
import Security

enum UsageStatistics {
    static let defaultsKey = "usageStatistics.isOn"
    private static let idKey = "usageStatistics.id"
    private nonisolated static let newMacKey = "usageStatistics.countedAsNew"
    private nonisolated static let appID = "E1677081-90F9-4658-91F1-B9C63EFDAEAD"
    private nonisolated static let sessionID = UUID().uuidString

    static var isOn: Bool {
        UserDefaults.standard.object(forKey: defaultsKey) as? Bool ?? true
    }

    static func sendLaunch(_ model: AppModel?) {
        guard let (id, version, build) = sender() else { return }
        let isNew = !UserDefaults.standard.bool(forKey: newMacKey)
        var signals = [Signal(type: "TelemetryDeck.Session.started")]
        if isNew {
            let today = ISO8601DateFormatter.string(from: .now, timeZone: .current, formatOptions: .withFullDate)
            signals.insert(Signal(type: "TelemetryDeck.Acquisition.newInstallDetected",
                                  parameters: ["TelemetryDeck.Acquisition.firstSessionDate": today]), at: 0)
        }
        let library = model.flatMap { $0.store.isReadOnly ? nil : (data: $0.data, support: $0.locations.support) }
        DispatchQueue.global(qos: .utility).async { [signals] in
            var signals = signals
            if let (data, support) = library {
                let hasLibrary = data.fontLibrary != nil
                let syncs = hasLibrary && SyncStore.isOn(support: support, data: data)
                signals[signals.count - 1].parameters = [
                    "Cicero.newFontsGoTo": syncs ? "sync" : data.importsIntoLibrary ? "library" : "fontsFolder",
                    "Cicero.hasLibrary": "\(hasLibrary)",
                ]
            }
            send(signals, id: id, version: version, build: build) {
                if isNew { UserDefaults.standard.set(true, forKey: newMacKey) }
            }
        }
    }

    static func sendProblems(_ type: String, notes: [[String: String]]) {
        guard !notes.isEmpty, let (id, version, build) = sender() else { return }
        let signals = notes.map { Signal(type: type, parameters: $0) }
        DispatchQueue.global(qos: .utility).async { send(signals, id: id, version: version, build: build) {} }
    }

    private nonisolated struct Signal: Sendable {
        var type: String
        var parameters: [String: String] = [:]
    }

    private static func sender() -> (id: String, version: String, build: String)? {
        let defaults = UserDefaults.standard
        guard isOn, !appID.isEmpty, Bundle.main.bundleURL.pathExtension == "app",
              let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String,
              let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String else { return nil }
        let id = defaults.string(forKey: idKey) ?? UUID().uuidString
        defaults.set(id, forKey: idKey)
        return (id, version, build)
    }

    private nonisolated static func send(_ signals: [Signal], id: String, version: String, build: String, onSuccess: @escaping @Sendable () -> Void) {
        let system = ProcessInfo.processInfo.operatingSystemVersion
        let clientUser = SHA256.hash(data: Data(id.utf8)).map { String(format: "%02x", $0) }.joined()
        let isTestMode = isTestBuild
        var languages: [String] = []
        for language in Locale.preferredLanguages {
            let parsed = Locale.Language.Components(identifier: language)
            guard let code = parsed.languageCode?.identifier else { continue }
            let name = parsed.script.map { "\(code)-\($0.identifier)" } ?? code
            if !languages.contains(name) { languages.append(name) }
            if languages.count == 2 { break }
        }
        var payload = [
            "TelemetryDeck.AppInfo.version": version,
            "TelemetryDeck.AppInfo.buildNumber": build,
            "TelemetryDeck.Device.platform": "macOS",
            "TelemetryDeck.Device.systemVersion": ProblemReports.macOSVersion,
            "TelemetryDeck.Device.systemMajorVersion": "macOS \(system.majorVersion)",
            "TelemetryDeck.UserPreference.language": languages.first ?? "zz",
        ]
        if languages.count > 1 { payload["Cicero.secondLanguage"] = languages[1] }
        let body: [[String: Any]] = signals.map {
            ["appID": appID, "clientUser": clientUser, "sessionID": sessionID, "type": $0.type, "isTestMode": isTestMode,
             "payload": payload.merging($0.parameters) { $1 }]
        }
        var request = URLRequest(url: URL(string: "https://nom.telemetrydeck.com/v2/")!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        let session = URLSession(configuration: .ephemeral)
        session.dataTask(with: request) { _, response, _ in
            guard let response = response as? HTTPURLResponse, (200..<300).contains(response.statusCode) else { return }
            onSuccess()
        }.resume()
        session.finishTasksAndInvalidate()
    }

    static func forgetID() {
        UserDefaults.standard.removeObject(forKey: idKey)
    }

    nonisolated static var isTestBuild: Bool {
        #if CICERO_DEV
        return true
        #else
        var code: SecCode?
        var staticCode: SecStaticCode?
        var information: CFDictionary?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode,
              SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &information) == errSecSuccess
        else { return true }
        return (information as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] == nil
        #endif
    }
}
