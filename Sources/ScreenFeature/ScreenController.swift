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
    @ObservationIgnored private let defaults: UserDefaults
    public let kind: Kind

    public private(set) var permissions: ScreenPermissionStatus
    public private(set) var history: [ScreenCallRecord] = []
    /// Last region captured/OCR'd/picked by the human; used for one-click
    /// repeated captures of the same UI area.
    public private(set) var lastRegion: ScreenRegion?
    public var maxHistory: Int = 30

    public init(
        kind: Kind,
        driver: any ScreenControlling,
        now: @escaping () -> Date = Date.init,
        audit: any AuditLogging = NoopAuditLog.shared,
        agentToolsEnabled: @escaping @MainActor () -> Bool = { true },
        defaults: UserDefaults = .standard
    ) {
        self.kind = kind
        self.driver = driver
        self.now = now
        self.audit = audit
        self.agentToolsEnabled = agentToolsEnabled
        self.defaults = defaults
        self.permissions = driver.permissions()
        self.lastRegion = ScreenRegionStore.load(from: defaults)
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
            // Region picking is tool-agnostic: both Screen Capture and OCR use
            // the same overlay to obtain a rectangle from the human.
            let allowed = kind == .capture
                ? action.belongsToCaptureTool
                : (action.isOCR || action == .pickRegion)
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
        rememberRegionIfNeeded(request: request, result: result)
        return recordAndReturn(request, result: result, started: started)
    }

    /// UI convenience: ask the human to drag-select a region, then capture or
    /// OCR that region immediately. Returns nil when no selection was made.
    public func pickRegionAndRun() async -> ScreenResult? {
        let picked = await handle(ScreenRequest(action: .pickRegion))
        guard picked.ok, let object = picked.data?.objectValue,
              let x = object["x"]?.numberValue, let y = object["y"]?.numberValue,
              let width = object["width"]?.numberValue, let height = object["height"]?.numberValue,
              width > 0, height > 0 else {
            return picked.ok ? nil : picked
        }
        let action: ScreenAction = kind == .capture ? .captureRegion : .ocrRegion
        return await handle(ScreenRequest(
            action: action.rawValue, x: x, y: y, width: width, height: height
        ))
    }

    /// UI convenience: re-run the last captured/OCR'd region.
    public func repeatLastRegion() async -> ScreenResult? {
        guard let region = lastRegion else { return nil }
        let action: ScreenAction = kind == .capture ? .captureRegion : .ocrRegion
        return await handle(ScreenRequest(
            action: action.rawValue,
            x: region.x,
            y: region.y,
            width: region.width,
            height: region.height
        ))
    }

    private func rememberRegionIfNeeded(request: ScreenRequest, result: ScreenResult) {
        guard result.ok, let action = ScreenAction(rawValue: request.action) else { return }
        var region: ScreenRegion?
        switch action {
        case .pickRegion:
            if let object = result.data?.objectValue,
               let x = object["x"]?.numberValue, let y = object["y"]?.numberValue,
               let width = object["width"]?.numberValue, let height = object["height"]?.numberValue {
                region = ScreenRegion(x: x, y: y, width: width, height: height)
            }
        case .captureRegion, .ocrRegion:
            let key = action == .captureRegion ? "region" : "frame"
            if let object = result.data?.objectValue,
               let rect = object[key]?.objectValue,
               let x = rect["x"]?.numberValue, let y = rect["y"]?.numberValue,
               let width = rect["width"]?.numberValue, let height = rect["height"]?.numberValue {
                region = ScreenRegion(x: x, y: y, width: width, height: height)
            } else if let x = request.x, let y = request.y, let width = request.width, let height = request.height {
                region = ScreenRegion(x: x, y: y, width: width, height: height)
            }
        default:
            break
        }
        guard let region, region.width > 0, region.height > 0 else { return }
        lastRegion = region
        ScreenRegionStore.save(region, to: defaults)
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
