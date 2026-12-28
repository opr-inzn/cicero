import AppKit

public enum OfficeApps {
    public static var isInstalled: Bool {
        ["Word", "Excel", "Powerpoint", "Outlook", "onenote.mac"].contains {
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.microsoft." + $0) != nil
        }
    }
}
