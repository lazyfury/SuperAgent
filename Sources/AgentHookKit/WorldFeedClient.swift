import AppCore
import Foundation

/// CLI/MCP-side client for posting progress updates to the app's bottom-right
/// World Feed overlay over the local UNIX socket.
public enum WorldFeedClient {
    public struct Result: Sendable, Equatable {
        public var message: WorldFeedMessage?
        public var error: String?

        public init(message: WorldFeedMessage? = nil, error: String? = nil) {
            self.message = message
            self.error = error
        }
    }

    /// Posts one progress update. Launching the app in the background is
    /// rate-limited by `AppLauncher`; if it just started, retries briefly so
    /// the first update is not lost.
    public static func post(
        _ rawRequest: WorldFeedPostRequest,
        agent: String? = nil,
        launchIfNeeded: Bool = true,
        candidateURLs: [URL]? = nil,
        timeout: TimeInterval = 2.5
    ) -> Result {
        var prepared = rawRequest
        if (prepared.agent ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let agent, !agent.isEmpty {
            prepared.agent = agent
        }
        guard let normalized = prepared.normalized() else {
            return Result(error: "message is empty")
        }
        let ipcRequest = IPCRequest(
            op: "world-feed",
            tool: CLIPaths.worldFeedToolID,
            action: "post",
            worldFeed: normalized
        )
        let candidates = candidateURLs ?? SocketPath.candidateSocketURLs()
        let allowLaunch = launchIfNeeded && candidateURLs == nil
        let deadline = Date().addingTimeInterval(timeout)
        var launched = false
        while true {
            let sent = HookClient.send(ipcRequest, to: candidates, timeoutMs: 700)
            if let response = sent.response {
                if response.ok {
                    return Result(message: response.worldFeedMessage, error: nil)
                }
                return Result(error: response.error ?? "Super Agent rejected the progress update")
            }
            guard Date() < deadline else { break }
            if allowLaunch, !launched {
                launched = true
                _ = AppLauncher.launchIfPossible(rateLimitInterval: 0)
            }
            Thread.sleep(forTimeInterval: 0.15)
        }
        return Result(error: "Super Agent app is not reachable")
    }
}
