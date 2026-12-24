import AppCore
import Foundation

/// CLI/MCP-side client for the `mac-control` tool. Sends one `op: control`
/// request to the running Agent Helper app (launching it in the background if
/// needed) so screenshots and UI actions run with the app's TCC permissions.
public enum MacControlClient {
    /// Executes a request and waits for the app's response.
    public static func perform(
        _ request: MacControlRequest,
        launchIfNeeded: Bool = true,
        timeoutMs: Int = 8_000
    ) -> MacControlResult {
        let payload = IPCRequest(
            op: "control",
            tool: CLIPaths.macControlToolID,
            macControl: request
        )
        let started = Date()
        var launched = false
        while Date().timeIntervalSince(started) < 6 {
            let sent = HookClient.send(payload, to: SocketPath.candidateSocketURLs(), timeoutMs: timeoutMs)
            if let response = sent.response {
                if let result = response.macControl {
                    return result
                }
                return MacControlResult.failure(response.error ?? "Mac Control returned no result")
            }
            if launchIfNeeded, !launched {
                launched = true
                _ = AppLauncher.launchIfPossible(rateLimitInterval: 0)
            }
            Thread.sleep(forTimeInterval: 0.2)
        }
        return MacControlResult.failure("Agent Helper app is not reachable")
    }
}
