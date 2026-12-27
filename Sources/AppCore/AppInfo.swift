import Foundation

public enum AppInfo {
    public static let version = "2.0.0"
    public static let bundleIdentifier = "com.suke.superagent"
    public static let appName = "Super Agent"
    /// Preferences domains used by earlier names (Agent Helper v2.x and
    /// KeepAwake ≤ 1.x); migrated once on first launch.
    public static let legacyBundleIdentifiers = ["com.suke.agenthelper", "com.suke.keepawake"]
}
