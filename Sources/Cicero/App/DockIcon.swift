import AppKit

@MainActor
enum DockIcon {
    static let showsKey = "dock.showsIcon"
    static let showsMenuBarKey = "dock.alsoShowsMenuBarIcon"

    private static var observers: [NSObjectProtocol] = []
    private static var statusItem: NSStatusItem?
    private static var openMainWindow: @MainActor () -> Void = {}
    private static let clickTarget = ClickTarget()

    static func start(openMainWindow open: @escaping @MainActor () -> Void) {
        guard observers.isEmpty else { return }
        openMainWindow = open
        UserDefaults.standard.register(defaults: [showsKey: true, showsMenuBarKey: false])
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: UserDefaults.didChangeNotification, object: UserDefaults.standard, queue: .main) { _ in
            MainActor.assumeIsolated { update() }
        })
        // A window that closes is still there as this comes. Menus are windows too, without a title bar: one closing as its item opens a window would count before that window shows.
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.willCloseNotification, NSApplication.didUnhideNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { note in
                let window = note.object as? NSWindow
                MainActor.assumeIsolated {
                    guard window?.styleMask.contains(.titled) ?? true else { return }
                    Task { @MainActor in update() }
                }
            })
        }
        update()
    }

    static func update() {
        guard !observers.isEmpty else { return }
        let hides = !UserDefaults.standard.bool(forKey: showsKey)
        updateStatusItem(shows: hides || UserDefaults.standard.bool(forKey: showsMenuBarKey))
        // Hidden with ⌘H, its windows aren't visible but still there.
        guard !NSApp.isHidden else { return }
        let hasWindow = NSApp.windows.contains { $0.styleMask.contains(.titled) && ($0.isVisible || $0.isMiniaturized) }
        let policy: NSApplication.ActivationPolicy = hides && !hasWindow ? .accessory : .regular
        guard NSApp.activationPolicy() != policy else { return }
        NSApp.setActivationPolicy(policy)
        if policy == .accessory, NSApp.isActive { NSApp.hide(nil) }
    }

    private static func updateStatusItem(shows: Bool) {
        if shows, statusItem == nil {
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            statusItem = item
            item.autosaveName = "Cicero"
            item.button?.image = MenuBarIcon.image()
            item.button?.target = clickTarget
            item.button?.action = #selector(ClickTarget.clicked)
        } else if !shows, let statusItem {
            self.statusItem = nil
            NSStatusBar.system.removeStatusItem(statusItem)
        }
    }

    @MainActor
    private final class ClickTarget: NSObject {
        @objc func clicked() {
            NSApp.bringForward { DockIcon.openMainWindow() }
        }
    }
}
