import AppCore
import Foundation
import Observation

/// One recent Screen Capture / OCR call shown in the tool UI.
public struct ScreenCallRecord: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let date: Date
    public let action: String
    public let ok: Bool
    public let error: String?
    public let durationMs: Int
    public let detail: String?

    public init(
        id: UUID = UUID(),
        date: Date,
        action: String,
        ok: Bool,
        error: String? = nil,
        durationMs: Int = 0,
        detail: String? = nil
    ) {
        self.id = id
        self.date = date
        self.action = action
        self.ok = ok
        self.error = error
        self.durationMs = durationMs
        self.detail = detail
    }
}

/// Validates requests, calls the system screen driver and keeps recent call
/// history for one standalone tool (Screen Capture or OCR).
@MainActor
@Observable
public final class ScreenToolController {
    public enum Kind: String, Sendable {
        case capture
        case ocr
    }

    public static let agentPausedMessage = "Agent screen tools are paused by the user. Ask the human to resume them in Super Agent (Settings → General or the menu bar)."

    @ObservationIgnored private let driver: any ScreenControlling
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let audit: any AuditLogging
    @ObservationIgnored private let agentToolsEnabled: @MainActor () -> Bool
    public let kind: Kind

    public private(set) var permissions: ScreenPermissionStatus
    public private(set) var history: [ScreenCallRecord] = []
    public var maxHistory: Int = 30

    public init(
        kind: Kind,
        driver: any ScreenControlling,
        now: @escaping () -> Date = Date.init,
        audit: any AuditLogging = NoopAuditLog.shared,
        agentToolsEnabled: @escaping @MainActor () -> Bool = { true }
    ) {
        self.kind = kind
        self.driver = driver
        self.now = now
        self.audit = audit
        self.agentToolsEnabled = agentToolsEnabled
        self.permissions = driver.permissions()
    }

    public var capturesDirectoryPath: String {
        ScreenPaths.capturesDirectory().path
    }

    public func refreshPermissions() {
        permissions = driver.permissions()
    }

    public func requestPermission(_ kind: ScreenPermissionKind) {
        driver.requestPermission(kind)
        refreshPermissions()
    }

    public func openPermissionSettings(_ kind: ScreenPermissionKind) {
        driver.openPermissionSettings(kind)
    }

    /// Entry point for agent-originated requests (IPC/CLI/MCP). Enforces the
    /// user's "Allow agent screen tools" pause switch and records rejected
    /// attempts too. Human-initiated UI actions call `handle` directly.
    public func handleAgentRequest(_ rawRequest: ScreenRequest) async -> ScreenResult {
        guard agentToolsEnabled() else {
            let started = now()
            return recordAndReturn(
                rawRequest,
                result: .failure(Self.agentPausedMessage),
                started: started
            )
        }
        return await handle(rawRequest)
    }

    /// Normalizes, validates tool ownership and executes one request. Always
    /// records the call.
    public func handle(_ rawRequest: ScreenRequest) async -> ScreenResult {
        let started = now()
        let request: ScreenRequest
        switch ScreenValidator.normalize(rawRequest) {
        case .success(let normalized):
            request = normalized
        case .failure(let error):
            return recordAndReturn(rawRequest, result: .failure(error.message), started: started)
        }

        if let action = ScreenAction(rawValue: request.action) {
            let allowed = kind == .capture ? action.belongsToCaptureTool : action.isOCR
            if !allowed {
                let owner = kind == .capture ? "OCR" : "Screen Capture"
                return recordAndReturn(
                    request,
                    result: .failure("\(request.action) is handled by the \(owner) tool."),
                    started: started
                )
            }
        }

        let result = await driver.perform(request)
        if request.action == ScreenAction.permissions.rawValue || request.action == ScreenAction.listWindows.rawValue {
            permissions = driver.permissions()
        }
        return recordAndReturn(request, result: result, started: started)
    }

    public func clearHistory() {
        history = []
    }

    private func recordAndReturn(
        _ request: ScreenRequest,
        result: ScreenResult,
        started: Date
    ) -> ScreenResult {
        let elapsed = max(0, now().timeIntervalSince(started) * 1000)
        let record = ScreenCallRecord(
            date: started,
            action: request.action,
            ok: result.ok,
            error: result.ok ? nil : result.error,
            durationMs: Int(elapsed.rounded()),
            detail: detailText(for: result)
        )
        history.insert(record, at: 0)
        if history.count > maxHistory {
            history.removeLast(history.count - maxHistory)
        }
        audit.append(AuditEvent(
            tool: kind == .capture ? "screen-capture" : "ocr",
            action: record.action,
            ok: record.ok,
            durationMs: record.durationMs,
            error: record.error,
            detail: record.detail
        ))
        return result
    }

    private func detailText(for result: ScreenResult) -> String? {
        guard result.ok, let object = result.data?.objectValue else { return nil }
        if let path = object["path"]?.stringValue {
            let width = object["width"]?.numberValue.map { String(Int($0)) } ?? "?"
            let height = object["height"]?.numberValue.map { String(Int($0)) } ?? "?"
            return "\(path) (\(width)×\(height) px)"
        }
        if let count = object["count"]?.numberValue {
            return L10n.format("%d items", Int(count))
        }
        if let text = object["text"]?.stringValue {
            let chars = text.count
            let truncated = object["truncated"]?.boolValue ?? false
            return truncated
                ? L10n.format("%d chars (truncated)", chars)
                : L10n.format("%d chars", chars)
        }
        return nil
    }
}
