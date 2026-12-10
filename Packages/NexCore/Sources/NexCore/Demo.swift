import Foundation

/// The UI tour launches the app with `-NexDemoData YES`. Tools may preload sample input when this is on,
/// so their screenshots show real content. Never write demo files outside the app's own folders.
public enum DemoMode {
    public static var isActive: Bool { UserDefaults.standard.bool(forKey: "NexDemoData") }
}
