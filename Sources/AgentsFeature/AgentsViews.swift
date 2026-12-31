import AgentHookKit
import AppCore
import SwiftUI

/// Popover body for the Agent Integrations tool (fixed size for NSPopover).
public struct AgentsPopoverView: View {
    public static let contentSize = CGSize(width: 320, height: 246)

    private let controller: AgentIntegrationsController

    public init(controller: AgentIntegrationsController) {
        self.controller = controller
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(spacing: 8) {
                ForEach(controller.statuses, id: \.agent) { status in
                    row(status)
                }
            }
            if controller.mcpDetectedCount > 0 {
                Divider()
                mcpSummaryRow
            }
            Spacer(minLength: 0)
            Divider()
            HStack(spacing: 6) {
                Image(systemName: controller.isListening ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(controller.isListening ? Color.green : Color.orange)
                Text(controller.isListening ? L10n.t("Hook channel ready") : L10n.t("Hook channel unavailable"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                if controller.detectedCount > 0 {
                    Text("\(controller.installedCount)/\(controller.detectedCount)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(14)
        .frame(width: Self.contentSize.width, height: Self.contentSize.height, alignment: .top)
        .onAppear { controller.refresh() }
    }

    private var mcpSummaryRow: some View {
        HStack(spacing: 6) {
            Image(systemName: "server.rack")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            Text(L10n.t("MCP servers"))
                .font(.caption)
            Text("\(controller.mcpInstalledCount)/\(controller.mcpDetectedCount)")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            Spacer(minLength: 4)
            if controller.mcpInstalledCount < controller.mcpDetectedCount || controller.hasStaleMCP {
                Button(L10n.t("Install")) { controller.installAllMCP() }
                    .controlSize(.small)
            }
        }
    }

    private func row(_ status: AgentHookStatus) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(status.displayName)
                    .font(.callout.weight(.medium))
                HStack(spacing: 4) {
                    Text(stateText(status))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    if let label = attentionLabel(status) {
                        Text("· " + label)
                            .font(.caption2)
                            .foregroundStyle(.orange)
                    }
                }
            }
            Spacer(minLength: 4)
            switch status.state {
            case .installed:
                Button(L10n.t("Reinstall")) { controller.install(agent: status.agent) }
                    .controlSize(.small)
            case .notInstalled:
                Button(status.needsRepair ? L10n.t("Repair") : L10n.t("Install")) {
                    controller.install(agent: status.agent)
                }
                .controlSize(.small)
            case .detectedAbsent, .unsupported:
                EmptyView()
            }
        }
        .frame(minHeight: 30)
    }

    private func stateText(_ status: AgentHookStatus) -> String {
        switch status.state {
        case .installed: return L10n.t("Installed")
        case .notInstalled: return L10n.t("Not installed")
        case .detectedAbsent: return L10n.t("Not detected on this Mac")
        case .unsupported: return L10n.t("Not available yet")
        }
    }

    private func attentionLabel(_ status: AgentHookStatus) -> String? {
        if status.needsRepair { return L10n.t("Needs repair") }
        if status.needsAttention {
            return status.state == .installed ? L10n.t("Needs trust") : L10n.t("Needs attention")
        }
        return nil
    }
}

/// Main-window / settings detail pane for the Agent Integrations tool.
public struct AgentsMainView: View {
    private let controller: AgentIntegrationsController

    public init(controller: AgentIntegrationsController) {
        self.controller = controller
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            agentsCard
            mcpCard
            if let message = controller.message {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            channelCard
            aboutCard
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onAppear { controller.refresh() }
    }

    private var agentsCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text(L10n.t("Agents"))
                    .font(.headline)
                Spacer()
                if controller.detectedCount > controller.installedCount {
                    Button(L10n.t("Install all")) { controller.installAllHooks() }
                        .controlSize(.small)
                }
                Button {
                    controller.refresh()
                } label: {
                    Label(L10n.t("Refresh"), systemImage: "arrow.clockwise")
                }
                .controlSize(.small)
            }
            ForEach(controller.statuses, id: \.agent) { status in
                agentRow(status)
            }
        }
        .padding(16)
        .background(AgentsStyle.card)
    }

    private func agentRow(_ status: AgentHookStatus) -> some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(status.displayName).font(.body.weight(.medium))
                    Text(stateText(status))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if let label = attentionLabel(status) {
                        Text(label)
                            .font(.caption2)
                            .foregroundStyle(.orange)
                    }
                }
                if let detail = status.detail {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(status.needsAttention ? Color.orange : Color.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            HStack(spacing: 6) {
                switch status.state {
                case .installed:
                    Button(L10n.t("Reinstall")) { controller.install(agent: status.agent) }
                    Button(L10n.t("Uninstall")) { controller.uninstall(agent: status.agent) }
                case .notInstalled:
                    Button(status.needsRepair ? L10n.t("Repair") : L10n.t("Install")) {
                        controller.install(agent: status.agent)
                    }
                case .detectedAbsent, .unsupported:
                    EmptyView()
                }
            }
            .controlSize(.small)
        }
    }

    // MARK: MCP

    private var mcpCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text(L10n.t("MCP servers"))
                    .font(.headline)
                Spacer()
                if controller.mcpDetectedCount > controller.mcpInstalledCount || controller.hasStaleMCP {
                    Button(L10n.t("Install all")) { controller.installAllMCP() }
                        .controlSize(.small)
                }
            }
            Text(L10n.t("Expose ask_human, screen capture, OCR, find_text and image_resize to agents through `superagent mcp`."))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            ForEach(controller.mcpStatuses, id: \.agent) { status in
                mcpRow(status)
            }
        }
        .padding(16)
        .background(AgentsStyle.card)
    }

    private func mcpRow(_ status: AgentHookStatus) -> some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(status.displayName).font(.body.weight(.medium))
                    Text(stateText(status))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if let label = attentionLabel(status) {
                        Text(label)
                            .font(.caption2)
                            .foregroundStyle(.orange)
                    }
                }
                if let detail = status.detail {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(status.needsAttention ? Color.orange : Color.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            HStack(spacing: 6) {
                switch status.state {
                case .installed:
                    Button(L10n.t("Reinstall")) { controller.installMCP(agent: status.agent) }
                    Button(L10n.t("Uninstall")) { controller.uninstallMCP(agent: status.agent) }
                case .notInstalled:
                    Button(status.needsRepair ? L10n.t("Repair") : L10n.t("Install")) {
                        controller.installMCP(agent: status.agent)
                    }
                case .detectedAbsent, .unsupported:
                    EmptyView()
                }
            }
            .controlSize(.small)
        }
    }

    // MARK: Channel / about

    private var channelCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L10n.t("Hook channel"))
                .font(.headline)

            HStack(spacing: 6) {
                Image(systemName: controller.isListening ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(controller.isListening ? Color.green : Color.orange)
                Text(controller.isListening ? L10n.t("Listening on the local hook socket") : L10n.t("Hook socket unavailable"))
                    .font(.callout)
            }
            if let error = controller.serverError {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(L10n.format("Hook socket: %@", controller.socketPath))
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .lineLimit(2)
            Text(L10n.format("Hook CLI: %@", controller.cliPath))
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .lineLimit(2)
        }
        .padding(16)
        .background(AgentsStyle.card)
    }

    private var aboutCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L10n.t("How it works"))
                .font(.headline)
            bullet(L10n.t("Hooks call the bundled superagent CLI, which sends lifecycle events over a local UNIX socket. No root access, network access, or agent plugins beyond the hooks are required."))
            bullet(L10n.t("Codex asks you to trust new hooks once; pi and OpenCode pick up their files on reload or restart."))
            bullet(L10n.t("MCP entries point to the bundled CLI. If the app is moved, stale integration paths are repaired automatically on launch."))
        }
        .padding(16)
        .background(AgentsStyle.card)
    }

    private func bullet(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text("•")
                .font(.callout)
                .foregroundStyle(.secondary)
            Text(text)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func stateText(_ status: AgentHookStatus) -> String {
        switch status.state {
        case .installed: return L10n.t("Installed")
        case .notInstalled: return L10n.t("Not installed")
        case .detectedAbsent: return L10n.t("Not detected on this Mac")
        case .unsupported: return L10n.t("Not available yet")
        }
    }

    private func attentionLabel(_ status: AgentHookStatus) -> String? {
        if status.needsRepair { return L10n.t("Needs repair") }
        if status.needsAttention {
            return status.state == .installed ? L10n.t("Needs trust") : L10n.t("Needs attention")
        }
        return nil
    }
}

enum AgentsStyle {
    static var card: some View {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(Color.primary.opacity(0.05))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(Color.primary.opacity(0.08), lineWidth: 1)
            )
    }
}
