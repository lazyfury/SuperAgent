import Foundation

/// Pure launch-presentation rules shared by the app delegate and tests.
///
/// Launch sources and defaults:
/// - Explicit `--show` or a normal double-click / `open -a`: show main window.
/// - Login item launch: silent unless `silentLaunchAtLogin` is off.
/// - Background tool launch (`--background`, injected by CLI/MCP/hook): silent
///   unless `silentLaunchForToolRequests` is off.
/// - URL / service launches (`agenthelper://…`): stay silent; the URL handler
///   decides which window (if any) to open.
public enum LaunchPresentation {
    public static func shouldShowMainWindow(
        arguments: [String],
        launchedAsLoginItem: Bool,
        launchedViaURL: Bool,
        silentAtLogin: Bool = true,
        silentForToolRequests: Bool = true
    ) -> Bool {
        let args = Set(arguments)
        if args.contains("--show") { return true }
        if launchedAsLoginItem || args.contains("--login-item") {
            return !silentAtLogin
        }
        if args.contains("--background") {
            return !silentForToolRequests
        }
        if launchedViaURL { return false }
        return true
    }
}
