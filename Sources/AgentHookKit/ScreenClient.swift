import AppCore
import Foundation

/// CLI/MCP-side client for the standalone Screen Capture and OCR tools. Sends
/// one `op: capture` or `op: ocr` request to the running Super Agent app
/// (launching it in the background if needed) so captures and Vision OCR run
/// with the app's Screen Recording permission.
public enum ScreenClient {
    /// Executes a request and waits for the app's response. OCR can take
    /// several seconds (especially the first `accurate` call while Vision loads
    /// its model), so it gets a longer timeout than ordinary calls.
    public static func perform(
        _ request: ScreenRequest,
        launchIfNeeded: Bool = true,
        timeoutMs: Int? = nil
    ) -> ScreenResult {
        let normalizedAction = request.action.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let action = ScreenAction(rawValue: normalizedAction)
        let isOCR = action?.isOCR ?? normalizedAction.hasPrefix("ocr_")
        let isPickRegion = action == .pickRegion
        let isCaptureTool = action?.belongsToCaptureTool ?? !isOCR
        let toolID = isOCR ? CLIPaths.ocrToolID : CLIPaths.captureToolID
        let op = isCaptureTool ? "capture" : "ocr"
        // pick_region waits for a human to drag a rectangle, so it gets a much
        // longer timeout than ordinary captures.
        let socketTimeout = timeoutMs ?? (isOCR ? 30_000 : (isPickRegion ? 120_000 : 10_000))
        let overallDeadline: TimeInterval = isOCR ? 35 : (isPickRegion ? 125 : 12)
        let payload = IPCRequest(
            op: op,
            tool: toolID,
            screen: request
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
                if let result = response.screen {
                    if result.ok, isOCR, let data = result.data {
                        let cap = request.maxChars
                            ?? OCRResultCapper.defaultMaxChars
                        let capped = OCRResultCapper.capped(data, maxChars: cap)
                        return ScreenResult(ok: true, data: capped)
                    }
                    return result
                }
                return ScreenResult.failure(response.error ?? "Super Agent returned no screen result")
            }
            if sent.connectedPath != nil {
                // The request reached the app; never resend it (capture/OCR may
                // still be running) — report the actual failure clearly.
                if sent.error == "timed out waiting for response" {
                    let seconds = Double(min(socketTimeout, remaining)) / 1000.0
                    return ScreenResult.failure(String(format: "Timed out waiting for Super Agent after %.1fs.", seconds))
                }
                return ScreenResult.failure(sent.error ?? "Super Agent returned an invalid response")
            }
            if launchIfNeeded, !launched {
                launched = true
                _ = AppLauncher.launchIfPossible(rateLimitInterval: 0)
            }
            Thread.sleep(forTimeInterval: 0.2)
        }
        return ScreenResult.failure("Super Agent app is not reachable")
    }
}
