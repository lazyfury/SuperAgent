import AgentHookKit
import AppCore
import SwiftUI
import ToolKit

/// "Mac Control" tool: lets agents inspect apps/windows/screens, capture
/// screenshots and (when enabled) drive mouse/keyboard/accessibility.
@MainActor
public final class MacControlTool: HelperTool, AgentHookHandling {
    public let id = CLIPaths.macControlToolID

    private let controller: MacControlController

    public init(controller: MacControlController) {
        self.controller = controller
    }

    // MARK: HelperTool

    public var name: String { L10n.t("Mac Control") }
    public var symbol: String { "camera.viewfinder" }

    public var summary: String {
        L10n.t("Inspect apps, windows and screens, capture screenshots, and let agents click or type when enabled.")
    }

    public var status: ToolStatusSummary {
        let permissions = controller.permissions
        let text: String
        if permissions.screenRecording && permissions.accessibility && permissions.postEvents {
            text = L10n.t("Capture and control ready")
        } else if permissions.screenRecording {
            text = L10n.t("Screen capture ready")
        } else if permissions.accessibility {
            text = L10n.t("Accessibility ready")
        } else {
            text = L10n.t("Permissions needed")
        }
        return ToolStatusSummary(
            isActive: permissions.screenRecording || permissions.accessibility,
            text: text
        )
    }

    public var popoverSize: CGSize { MacControlPopoverView.contentSize }

    public func makePopoverPanel() -> AnyView {
        AnyView(MacControlPopoverView(controller: controller))
    }

    public func makeMainView() -> AnyView {
        AnyView(MacControlMainView(controller: controller))
    }

    public func makeSettingsView() -> AnyView {
        AnyView(MacControlMainView(controller: controller))
    }

    public func start() {
        controller.refreshPermissions()
    }

    public func stop() {}

    // MARK: AgentHookHandling

    public func handleHookRequest(_ request: IPCRequest) -> IPCResponse {
        guard request.op == "control" else {
            return IPCResponse(ok: false, error: "bad request")
        }
        guard let control = request.macControl else {
            return IPCResponse(ok: false, error: "missing control request")
        }
        let result = controller.handle(control)
        return IPCResponse(
            ok: result.ok,
            version: AppInfo.version,
            error: result.ok ? nil : result.error,
            macControl: result
        )
    }
}
