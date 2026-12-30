import Foundation

/// Implemented by tools that consume agent lifecycle events (Keep Awake being
/// the first). `AgentIntegrationService` routes IPC `request` operations to the
/// handler registered under `request.tool` (default `keep-awake`).
///
/// Handlers run on the main actor; long-running handlers (screen capture, OCR)
/// suspend instead of blocking so the app UI and other connections stay live.
@MainActor
public protocol AgentHookHandling: AnyObject {
    func handleHookRequest(_ request: IPCRequest) async -> IPCResponse
}
