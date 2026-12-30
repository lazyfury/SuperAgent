import AppCore
import Foundation

/// CLI/MCP-side client for the `human` tool: submits a help request to the
/// running Super Agent app over the local socket and waits for the human's
/// answer (polls the ticket state every 250 ms; the app never blocks its own
/// event loop).
public enum HumanHelpClient {
    public struct Result: Sendable, Equatable {
        public var status: HumanHelpStatus?
        public var error: String?

        public init(status: HumanHelpStatus? = nil, error: String? = nil) {
            self.status = status
            self.error = error
        }
    }

    public static let pollIntervalMs = 250

    /// Sends a request and blocks until the human completes/cancels it, the
    /// request times out, or the app can no longer be reached.
    public static func ask(
        _ rawRequest: HumanHelpRequest,
        launchIfNeeded: Bool = true,
        pollIntervalMs: Int = HumanHelpClient.pollIntervalMs,
        candidateURLs: [URL]? = nil,
        isCancelled: @escaping @Sendable () -> Bool = { false }
    ) -> Result {
        guard let request = rawRequest.normalized() else {
            return Result(error: "instruction message is empty")
        }

        let submitRequest = IPCRequest(
            op: "human",
            tool: CLIPaths.humanToolID,
            action: "request",
            humanRequest: request
        )
        let baseCandidates = candidateURLs ?? SocketPath.candidateSocketURLs()
        guard let submission = submitWithRetry(
            submitRequest,
            candidateURLs: baseCandidates,
            launchIfNeeded: launchIfNeeded && candidateURLs == nil
        ) else {
            return Result(error: "Super Agent app is not reachable")
        }
        let submitted = submission.response
        guard submitted.ok, let initial = submitted.humanHelp else {
            return Result(error: submitted.error ?? "Super Agent rejected the request")
        }

        // Poll the socket that accepted the submission instead of re-enumerating
        // all candidates (and ~/Library/Containers) on every 250 ms tick.
        let targets = submission.connectedPath.map { [URL(fileURLWithPath: $0)] } ?? baseCandidates

        func withdrawPending() -> Result {
            let cancel = IPCRequest(
                op: "human",
                tool: CLIPaths.humanToolID,
                action: "cancel",
                requestID: initial.id
            )
            let cancelled = HookClient.send(cancel, to: targets, timeoutMs: 500)
            if let status = cancelled.response?.humanHelp {
                return Result(status: status)
            }
            return Result(error: "Cancelled while waiting for the human")
        }

        let timeout = request.effectiveTimeout
        let deadline = Date().addingTimeInterval(timeout + 15)
        var consecutiveFailures = 0
        while Date() < deadline {
            if initial.state != .pending {
                return Result(status: initial)
            }
            if isCancelled() { return withdrawPending() }
            Thread.sleep(forTimeInterval: Double(max(20, pollIntervalMs)) / 1000.0)
            if isCancelled() { return withdrawPending() }
            let statusRequest = IPCRequest(
                op: "human",
                tool: CLIPaths.humanToolID,
                action: "status",
                requestID: initial.id
            )
            let result = HookClient.send(statusRequest, to: targets, timeoutMs: 600)
            if let response = result.response, response.ok, let status = response.humanHelp {
                consecutiveFailures = 0
                if status.state != .pending {
                    return Result(status: status)
                }
            } else {
                consecutiveFailures += 1
                // ~2 seconds without a reply: the app probably quit.
                if consecutiveFailures >= 8 {
                    return Result(error: "Lost connection to Super Agent while waiting for the human")
                }
            }
        }

        // Best effort: withdraw the still-pending request from the UI.
        let timedOut = withdrawPending()
        if timedOut.status != nil { return timedOut }
        return Result(error: "Timed out waiting for the human")
    }

    public static func status(id: String) -> Result {
        let request = IPCRequest(
            op: "human",
            tool: CLIPaths.humanToolID,
            action: "status",
            requestID: id
        )
        let result = HookClient.send(request, to: SocketPath.candidateSocketURLs(), timeoutMs: 800)
        if let response = result.response {
            if response.ok, let status = response.humanHelp {
                return Result(status: status)
            }
            return Result(error: response.error ?? "request not found")
        }
        return Result(error: "Super Agent app is not reachable")
    }

    public static func cancel(id: String) -> Result {
        let request = IPCRequest(
            op: "human",
            tool: CLIPaths.humanToolID,
            action: "cancel",
            requestID: id
        )
        let result = HookClient.send(request, to: SocketPath.candidateSocketURLs(), timeoutMs: 800)
        if let response = result.response {
            if response.ok, let status = response.humanHelp {
                return Result(status: status)
            }
            return Result(error: response.error ?? "request not found")
        }
        return Result(error: "Super Agent app is not reachable")
    }

    private struct Submission {
        let response: IPCResponse
        let connectedPath: String?
    }

    /// Retries the initial submission for a few seconds while a freshly
    /// launched app starts listening on the socket.
    private static func submitWithRetry(
        _ request: IPCRequest,
        candidateURLs: [URL],
        launchIfNeeded: Bool
    ) -> Submission? {
        let deadline = Date().addingTimeInterval(6)
        let candidates = candidateURLs
        var launched = false
        while Date() < deadline {
            let result = HookClient.send(request, to: candidates, timeoutMs: 700)
            if let response = result.response {
                return Submission(response: response, connectedPath: result.connectedPath)
            }
            if launchIfNeeded, !launched {
                // Only launch after a failed attempt, so a running app is never
                // asked to reopen (which would pop its main window).
                launched = true
                _ = AppLauncher.launchIfPossible(rateLimitInterval: 0)
            }
            Thread.sleep(forTimeInterval: 0.2)
        }
        return nil
    }
}
