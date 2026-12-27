import Foundation

/// Launches the Agent Helper app bundle in the background when the CLI needs
/// the app running (hook events, human-help requests). Launch attempts are
/// rate-limited through a stamp file so a missing/broken app can never turn a
/// burst of CLI calls into a burst of `open` invocations.
public enum AppLauncher {
    /// Launches the app bundle containing the current CLI with `--background`
    /// (which tells the app not to pop its main window).
    ///
    /// If the app is already reachable on the hook socket, this is a no-op:
    /// calling `open -g` on a running app triggers a reopen event, which would
    /// unexpectedly bring up the main window.
    @discardableResult
    public static func launchIfPossible(rateLimitInterval: TimeInterval = 10) -> Bool {
        let ping = HookClient.send(IPCRequest.ping(), to: SocketPath.candidateSocketURLs(), timeoutMs: 150)
        if ping.response?.ok == true {
            return true
        }
        let cliPath = CLIPaths.currentCLIPath()
        guard let appURL = CLIPaths.appBundleURL(forCLIPath: cliPath),
              FileManager.default.fileExists(atPath: appURL.path) else {
            return false
        }
        let fm = FileManager.default
        let supportDir = fm.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/\(SocketPath.appSupportSubdirectory)", isDirectory: true)
        let stampURL = supportDir.appendingPathComponent(".last-launch")
        let now = Date()
        if rateLimitInterval > 0,
           let attributes = try? fm.attributesOfItem(atPath: stampURL.path),
           let modified = attributes[.modificationDate] as? Date,
           now.timeIntervalSince(modified) < rateLimitInterval {
            return false
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        // `-n` always starts a fresh instance instead of sending a reopen event
        // to an already-running app. The app's `--background` launch path exits
        // quietly if another instance owns the socket, so a concurrent tool
        // request can never pop the main window.
        process.arguments = ["-n", "-g", appURL.path, "--args", "--background"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try fm.createDirectory(at: supportDir, withIntermediateDirectories: true,
                                   attributes: [.posixPermissions: 0o700])
            try? String(now.timeIntervalSince1970).write(to: stampURL, atomically: true, encoding: .utf8)
            try process.run()
            process.waitUntilExit()
            Thread.sleep(forTimeInterval: 0.15)
            return process.terminationStatus == 0
        } catch {
            return false
        }
    }
}
