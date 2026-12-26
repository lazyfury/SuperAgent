import AppCore
import Foundation

/// CLI/MCP-side client for the `mac-control` tool. Sends one `op: control`
/// request to the running Agent Helper app (launching it in the background if
/// needed) so screenshots and UI actions run with the app's TCC permissions.
public enum MacControlClient {
    /// Executes a request and waits for the app's response. OCR can take
    /// several seconds (especially the first `accurate` call while Vision loads
    /// its model), so it gets a longer timeout than ordinary control calls.
    public static func perform(
        _ request: MacControlRequest,
        launchIfNeeded: Bool = true,
        timeoutMs: Int? = nil
    ) -> MacControlResult {
        let isOCR = request.action.hasPrefix("ocr_")
        let socketTimeout = timeoutMs ?? (isOCR ? 30_000 : 10_000)
        let overallDeadline: TimeInterval = isOCR ? 35 : 12
        let payload = IPCRequest(
            op: "control",
            tool: CLIPaths.macControlToolID,
            macControl: request
        )
        let started = Date()
        var launched = false
        while Date().timeIntervalSince(started) < overallDeadline {
            let remaining = max(1, Int((overallDeadline - Date().timeIntervalSince(started)) * 1000))
            let sent = HookClient.send(
                payload,
                to: SocketPath.candidateSocketURLs(),
                timeoutMs: min(socketTimeout, remaining)
            )
            if let response = sent.response {
                if let result = response.macControl {
                    if result.ok, request.action.hasPrefix("ocr_"), let data = result.data {
                        let cap = request.maxChars
                            ?? OCRResultCapper.defaultMaxChars
                        let capped = OCRResultCapper.capped(data, maxChars: cap)
                        return MacControlResult(ok: true, data: capped)
                    }
                    return result
                }
                return MacControlResult.failure(response.error ?? "Mac Control returned no result")
            }
            if sent.connectedPath != nil {
                // The request reached the app; never resend it (OCR/capture may
                // still be running) — just report the timeout clearly.
                let seconds = Double(min(socketTimeout, remaining)) / 1000.0
                return MacControlResult.failure(String(format: "Timed out waiting for Agent Helper after %.1fs.", seconds))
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
