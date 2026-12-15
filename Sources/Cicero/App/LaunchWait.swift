import AppKit
import CiceroCore

@MainActor
enum LaunchWait {
    static let quietly: Duration = .seconds(1)
    private(set) static var showedMessage = false

    static func lock(support: URL) -> AppLock? {
        let holder = AppLock.Holder.app(name: Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "Cicero")
        let deadline = ContinuousClock.now + quietly
        while ContinuousClock.now < deadline {
            switch AppLock.attempt(support: support, holder: holder) {
            case .taken(let lock): return lock
            case .unavailable: return nil
            case .held: Thread.sleep(forTimeInterval: 0.05)
            }
        }
        return showingMessage(support: support, holder: holder)
    }

    private final class Outcome {
        var lock: AppLock?
        var shown: AppLock.Holder?
    }

    private static func showingMessage(support: URL, holder: AppLock.Holder) -> AppLock? {
        showedMessage = true
        let app = NSApplication.shared
        let alert = NSAlert()
        alert.addButton(withTitle: String(localized: "Quit"))
        let outcome = Outcome()
        let show: @MainActor @Sendable (AppLock.Holder) -> Void = { other in
            guard other != outcome.shown else { return }
            outcome.shown = other
            (alert.messageText, alert.informativeText) = message(other)
            alert.layout()
        }
        show(AppLock.holder(support: support))
        let timer = Timer(timeInterval: 0.1, repeats: true) { _ in
            MainActor.assumeIsolated {
                switch AppLock.attempt(support: support, holder: holder) {
                case .taken(let lock):
                    outcome.lock = lock
                    app.abortModal()
                case .unavailable:
                    app.abortModal()
                case .held:
                    show(AppLock.holder(support: support))
                }
            }
        }
        RunLoop.main.add(timer, forMode: .modalPanel)
        app.activate()
        let response = alert.runModal()
        timer.invalidate()
        alert.window.close()
        if response == .alertFirstButtonReturn { exit(0) }
        return outcome.lock
    }

    private static func message(_ holder: AppLock.Holder) -> (String, String) {
        switch holder {
        case .command:
            (String(localized: "Waiting for the Cicero CLI"), String(localized: "The Cicero CLI is making a change. Cicero will open as soon as it’s done."))
        case .app(let name):
            (String(localized: "Another Copy of Cicero Is Open"), String(localized: "“\(name)” uses the same fonts and data. Quit it to open this copy of Cicero."))
        case .unknown:
            (String(localized: "Waiting for Cicero’s Data"), String(localized: "Another copy of Cicero or the Cicero CLI is using the same fonts and data. Cicero will open as soon as it’s done."))
        }
    }
}
