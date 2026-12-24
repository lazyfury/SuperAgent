import AppCore
import Foundation
import Observation

/// One recent Mac Control call shown in the tool UI.
public struct MacControlCallRecord: Identifiable, Equatable, Sendable {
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

/// Validates requests, enforces the input-permission setting, calls the
/// system driver and keeps recent call history for the UI.
@MainActor
@Observable
public final class MacControlController {
    @ObservationIgnored private let driver: any MacControlling
    @ObservationIgnored private let settings: SettingsStore
    @ObservationIgnored private let now: () -> Date

    public private(set) var permissions: MacPermissionStatus
    public private(set) var history: [MacControlCallRecord] = []
    public var maxHistory: Int = 30

    public init(
        driver: any MacControlling,
        settings: SettingsStore,
        now: @escaping () -> Date = Date.init
    ) {
        self.driver = driver
        self.settings = settings
        self.now = now
        self.permissions = driver.permissions()
    }

    public var allowInput: Bool {
        get { settings.macControlAllowInput }
        set { settings.macControlAllowInput = newValue }
    }

    public var capturesDirectoryPath: String {
        MacControlPaths.capturesDirectory().path
    }

    public func refreshPermissions() {
        permissions = driver.permissions()
    }

    public func requestPermission(_ kind: MacPermissionKind) {
        driver.requestPermission(kind)
        refreshPermissions()
    }

    public func openPermissionSettings(_ kind: MacPermissionKind) {
        driver.openPermissionSettings(kind)
    }

    /// Normalizes, gates and executes one request. Always records the call.
    public func handle(_ rawRequest: MacControlRequest) -> MacControlResult {
        let started = now()
        let request: MacControlRequest
        switch MacControlValidator.normalize(rawRequest) {
        case .success(let normalized):
            request = normalized
        case .failure(let error):
            return recordAndReturn(rawRequest, result: .failure(error.message), started: started)
        }

        if let action = MacControlAction(rawValue: request.action),
           action.requiresInputPermission,
           !settings.macControlAllowInput {
            return recordAndReturn(
                request,
                result: .failure("Input control is disabled. Enable \"Allow agents to click, type and press keys\" in Agent Helper → Settings → Mac Control."),
                started: started
            )
        }

        let result = driver.perform(request)
        if actionNeedsFreshPermissions(request.action) {
            permissions = driver.permissions()
        }
        return recordAndReturn(request, result: result, started: started)
    }

    public func clearHistory() {
        history = []
    }

    private func actionNeedsFreshPermissions(_ action: String) -> Bool {
        action == MacControlAction.permissions.rawValue
    }

    private func recordAndReturn(
        _ request: MacControlRequest,
        result: MacControlResult,
        started: Date
    ) -> MacControlResult {
        let elapsed = max(0, now().timeIntervalSince(started) * 1000)
        let record = MacControlCallRecord(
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
        return result
    }

    private func detailText(for result: MacControlResult) -> String? {
        guard result.ok, let object = result.data?.objectValue else { return nil }
        if let path = object["path"]?.stringValue {
            let width = object["width"]?.numberValue.map { String(Int($0)) } ?? "?"
            let height = object["height"]?.numberValue.map { String(Int($0)) } ?? "?"
            return "\(path) (\(width)×\(height) px)"
        }
        if let count = object["count"]?.numberValue {
            return L10n.format("%d items", Int(count))
        }
        if let pressed = object["pressed"]?.boolValue, pressed {
            if let title = object["title"]?.stringValue, !title.isEmpty {
                return title
            }
            if let key = object["key"]?.stringValue {
                return key
            }
        }
        if let clicked = object["clicked"]?.boolValue, clicked {
            let x = object["x"]?.numberValue.map { String(Int($0)) } ?? "?"
            let y = object["y"]?.numberValue.map { String(Int($0)) } ?? "?"
            return "(\(x), \(y))"
        }
        if let typed = object["characters"]?.numberValue {
            return L10n.format("%d chars", Int(typed))
        }
        if let minimized = object["minimized"]?.boolValue {
            return minimized ? L10n.t("Minimized") : L10n.t("Restored")
        }
        if let focused = object["focused"]?.boolValue, focused {
            return object["title"]?.stringValue
        }
        return nil
    }
}
