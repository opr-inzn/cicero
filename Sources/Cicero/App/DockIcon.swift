import AppKit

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
            item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        } else if !shows, let statusItem {
            self.statusItem = nil
            NSStatusBar.system.removeStatusItem(statusItem)
        }
    }

    private static func showMenu() {
        guard let statusItem, let updates = AppDelegate.launchUpdates else { return }
        let menu = NSMenu()
        menu.autoenablesItems = false
        let update = NSMenuItem(title: updates.restartsToUpdate ? String(localized: "Restart to Update") : String(localized: "Check for Updates"), action: #selector(ClickTarget.update), keyEquivalent: "")
        update.target = clickTarget
        update.isEnabled = updates.switching == nil && (updates.restartsToUpdate ? AppDelegate.launchModel?.job == nil : updates.isAvailable && updates.canCheckForUpdates)
        menu.addItem(update)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: String(localized: "Quit \("Cicero")"), action: #selector(NSApplication.terminate), keyEquivalent: ""))
        // With a menu set, a left click opens it too, so it is set only while it shows.
        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }

    private final class ClickTarget: NSObject {
        @objc func clicked() {
            let event = NSApp.currentEvent
            if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true {
                DockIcon.showMenu()
            } else {
                NSApp.bringForward { DockIcon.openMainWindow() }
            }
        }

        @objc func update() {
            guard let updates = AppDelegate.launchUpdates else { return }
            // Sparkle saves a date before its window shows, and with the Dock icon hidden that hides Cicero while no window is open.
            NSApp.bringForward { DockIcon.openMainWindow() }
            if updates.restartsToUpdate {
                updates.restartToUpdate()
            } else {
                updates.checkForUpdates()
            }
        }
    }
}
