import AgentHookKit
import AppCore
import SwiftUI
import ToolKit

/// "Screen Capture" tool: lists windows and saves display/window/region
/// screenshots at a bounded size for agents.
@MainActor
public final class CaptureTool: HelperTool, AgentHookHandling {
    public let id = CLIPaths.captureToolID

    private let controller: ScreenToolController

    public init(controller: ScreenToolController) {
        self.controller = controller
    }

    public var name: String { L10n.t("Screen Capture") }
    public var symbol: String { "camera.viewfinder" }

    public var summary: String {
        L10n.t("List windows and capture displays, windows or screen regions as tiered JPEG/PNG files for agents.")
    }

    public var status: ToolStatusSummary {
        let granted = controller.permissions.screenRecording
        return ToolStatusSummary(
            isActive: granted,
            text: granted ? L10n.t("Ready") : L10n.t("Screen Recording needed")
        )
    }

    public var popoverSize: CGSize { ScreenPopoverView.contentSize }

    public func makePopoverPanel() -> AnyView {
        AnyView(ScreenPopoverView(controller: controller))
    }

    public func makeMainView() -> AnyView {
        AnyView(ScreenMainView(controller: controller))
    }

    public func makeSettingsView() -> AnyView {
        AnyView(ScreenMainView(controller: controller))
    }

    public func start() {
        controller.refreshPermissions()
    }

    public func stop() {}

    public func handleHookRequest(_ request: IPCRequest) async -> IPCResponse {
        guard request.op == "capture" else {
            return IPCResponse(ok: false, error: "bad request")
        }
        guard let capture = request.screen else {
            return IPCResponse(ok: false, error: "missing screen request")
        }
        let result = await controller.handleAgentRequest(capture)
        return IPCResponse(
            ok: result.ok,
            version: AppInfo.version,
            error: result.ok ? nil : result.error,
            screen: result
        )
    }
}

/// "OCR" tool: reads screen/window/region text via Vision without saving images.
@MainActor
public final class OCRTool: HelperTool, AgentHookHandling {
    public let id = CLIPaths.ocrToolID

    private let controller: ScreenToolController

    public init(controller: ScreenToolController) {
        self.controller = controller
    }

    public var name: String { L10n.t("OCR") }
    public var symbol: String { "text.viewfinder" }

    public var summary: String {
        L10n.t("Read on-screen text with macOS Vision: plain text by default, optional line boxes, capped for agents.")
    }

    public var status: ToolStatusSummary {
        let granted = controller.permissions.screenRecording
        return ToolStatusSummary(
            isActive: granted,
            text: granted ? L10n.t("Ready") : L10n.t("Screen Recording needed")
        )
    }

    public var popoverSize: CGSize { ScreenPopoverView.contentSize }

    public func makePopoverPanel() -> AnyView {
        AnyView(ScreenPopoverView(controller: controller))
    }

    public func makeMainView() -> AnyView {
        AnyView(ScreenMainView(controller: controller))
    }

    public func makeSettingsView() -> AnyView {
        AnyView(ScreenMainView(controller: controller))
    }

    public func start() {
        controller.refreshPermissions()
    }

    public func stop() {}

    public func handleHookRequest(_ request: IPCRequest) async -> IPCResponse {
        guard request.op == "ocr" else {
            return IPCResponse(ok: false, error: "bad request")
        }
        guard let ocr = request.screen else {
            return IPCResponse(ok: false, error: "missing screen request")
        }
        let result = await controller.handleAgentRequest(ocr)
        return IPCResponse(
            ok: result.ok,
            version: AppInfo.version,
            error: result.ok ? nil : result.error,
            screen: result
        )
    }
}
