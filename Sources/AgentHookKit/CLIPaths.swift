import AppCore
import Foundation

public enum CLIPaths {
    public static let cliName = "superagent"
    public static let appName = "SuperAgent.app"
    public static let marker = "superagent hook"
    /// Tool id used by Keep Awake hooks (kept for legacy command detection).
    public static let keepAwakeToolID = "keep-awake"
    /// Tool id for the human-help overlay (`superagent human …` / MCP).
    public static let humanToolID = "human"
    /// Tool id for the standalone screen capture tool.
    public static let captureToolID = "screen-capture"
    /// Tool id for the standalone OCR tool.
    public static let ocrToolID = "ocr"
    /// Tool id for the World Feed progress overlay.
    public static let worldFeedToolID = "world-feed"
    public static let mcpServerName = "superagent-human"

    /// Absolute path of the `keepawake` CLI to embed in hook configuration.
    public static func currentCLIPath() -> String {
        if let exe = Bundle.main.executableURL?.resolvingSymlinksInPath() {
            if exe.lastPathComponent == cliName {
                return exe.path
            }
            let sibling = exe.deletingLastPathComponent().appendingPathComponent(cliName)
            if FileManager.default.isExecutableFile(atPath: sibling.path) {
                return sibling.path
            }
        }
        if let first = CommandLine.arguments.first, !first.isEmpty {
            let url = URL(fileURLWithPath: first)
            if url.lastPathComponent == cliName { return url.path }
        }
        return "/Applications/\(appName)/Contents/MacOS/\(cliName)"
    }

    /// `<app>/Contents/MacOS/keepawake` → `<app>`; nil when the CLI is not inside an .app.
    public static func appBundleURL(forCLIPath cliPath: String) -> URL? {
        let url = URL(fileURLWithPath: cliPath).resolvingSymlinksInPath()
        let app = url
            .deletingLastPathComponent() // MacOS
            .deletingLastPathComponent() // Contents
            .deletingLastPathComponent() // App.app
        return app.pathExtension == "app" ? app : nil
    }
}
