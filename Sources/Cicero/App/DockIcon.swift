import AppKit

@MainActor
enum DockIcon {
    static let showsKey = "dock.showsIcon"

    private static var observers: [NSObjectProtocol] = []

    static var canHide: Bool { LoginItem.status == .enabled || LoginItem.status == .requiresApproval }

    static func start() {
        guard observers.isEmpty else { return }
        UserDefaults.standard.register(defaults: [showsKey: true])
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: UserDefaults.didChangeNotification, object: UserDefaults.standard, queue: .main) { _ in
            MainActor.assumeIsolated { update() }
        })
        // A window that closes is still there as this comes. Menus are windows too, without a title bar: one closing as its item opens a window would count before that window shows.
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.willCloseNotification, NSApplication.didUnhideNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { note in
                guard (note.object as? NSWindow)?.styleMask.contains(.titled) ?? true else { return }
                Task { @MainActor in update() }
            })
        }
        update()
    }

    static func update() {
        guard !observers.isEmpty else { return }
        // Hidden with ⌘H, its windows aren't visible but still there.
        guard !NSApp.isHidden else { return }
        let hides = !UserDefaults.standard.bool(forKey: showsKey) && canHide
        let hasWindow = NSApp.windows.contains { $0.styleMask.contains(.titled) && ($0.isVisible || $0.isMiniaturized) }
        let policy: NSApplication.ActivationPolicy = hides && !hasWindow ? .accessory : .regular
        guard NSApp.activationPolicy() != policy else { return }
        NSApp.setActivationPolicy(policy)
        if policy == .accessory, NSApp.isActive { NSApp.hide(nil) }
    }
}
