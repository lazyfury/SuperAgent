import AgentHookKit
import AppCore
import SwiftUI
import ToolKit

/// "World Feed" tool: hosts the agent progress overlay, history and filters.
/// Also consumes IPC `op: "world-feed"` posts from agents (MCP / CLI).
@MainActor
public final class WorldFeedTool: HelperTool, AgentHookHandling {
    public let id = CLIPaths.worldFeedToolID

    private let controller: WorldFeedController
    private let settings: SettingsStore

    public init(controller: WorldFeedController, settings: SettingsStore) {
        self.controller = controller
        self.settings = settings
    }

    public var name: String { L10n.t("World Feed") }
    public var symbol: String { "text.bubble.fill" }

    public var summary: String {
        L10n.t("Agent progress updates as compact text lines at the bottom-right corner, next to the Dock.")
    }

    public var status: ToolStatusSummary {
        if let latest = controller.visible.last {
            let text = latest.title?.isEmpty == false ? latest.title! : latest.message
            return ToolStatusSummary(isActive: true, text: String(text.prefix(40)))
        }
        return ToolStatusSummary(isActive: false, text: L10n.t("No progress updates"))
    }

    public var popoverSize: CGSize { WorldFeedPopoverView.contentSize }

    public func makePopoverPanel() -> AnyView {
        AnyView(WorldFeedPopoverView(controller: controller))
    }

    public func makeMainView() -> AnyView {
        AnyView(WorldFeedMainView(controller: controller, settings: settings))
    }

    public func makeSettingsView() -> AnyView {
        AnyView(WorldFeedSettingsView(controller: controller, settings: settings))
    }

    public func start() {
        controller.start()
    }

    public func stop() {
        controller.stop()
    }

    // MARK: AgentHookHandling

    public func handleHookRequest(_ request: IPCRequest) async -> IPCResponse {
        guard request.op == "world-feed" else {
            return IPCResponse(ok: false, error: "bad request")
        }
        switch request.action ?? "post" {
        case "post":
            guard let post = request.worldFeed else {
                return IPCResponse(ok: false, error: "missing world feed request")
            }
            guard let message = controller.submit(post) else {
                return IPCResponse(ok: false, error: "message is empty")
            }
            return IPCResponse(ok: true, version: AppInfo.version, worldFeedMessage: message)
        case "clear":
            controller.clearHistory()
            return IPCResponse(ok: true, version: AppInfo.version)
        default:
            return IPCResponse(ok: false, error: "unknown action")
        }
    }
}
