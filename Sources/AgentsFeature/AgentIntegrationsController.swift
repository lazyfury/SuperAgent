import AgentHookKit
import AppCore
import IntegrationKit
import Observation

/// Manages the agent integrations (lifecycle hooks and MCP server entries),
/// installation status, and hook-channel health.
@MainActor
@Observable
public final class AgentIntegrationsController {
    public let installers: HookInstallerRegistry
    public let mcpInstallers: AgentMCPInstallerRegistry
    @ObservationIgnored private let integration: AgentIntegrationService

    public private(set) var cliPath: String
    public private(set) var statuses: [AgentHookStatus]
    public private(set) var mcpStatuses: [AgentHookStatus]
    public var message: String?

    public init(
        integration: AgentIntegrationService,
        installers: HookInstallerRegistry = .standard(),
        mcpInstallers: AgentMCPInstallerRegistry = .standard()
    ) {
        self.integration = integration
        self.installers = installers
        self.mcpInstallers = mcpInstallers
        let path = CLIPaths.currentCLIPath()
        self.cliPath = path
        self.statuses = installers.statuses(cliPath: path)
        self.mcpStatuses = mcpInstallers.statuses(cliPath: path)
    }

    public var socketPath: String { integration.socketPath }
    public var isListening: Bool { integration.isListening }
    public var serverError: String? { integration.serverError }

    public var installedCount: Int {
        statuses.filter { $0.state == .installed }.count
    }

    public var detectedCount: Int {
        statuses.filter { $0.state != .detectedAbsent }.count
    }

    public var mcpInstalledCount: Int {
        mcpStatuses.filter { $0.state == .installed }.count
    }

    public var mcpDetectedCount: Int {
        mcpStatuses.filter { $0.state != .detectedAbsent }.count
    }

    public var hasStaleMCP: Bool {
        mcpStatuses.contains { $0.needsRepair }
    }

    public func refresh() {
        cliPath = CLIPaths.currentCLIPath()
        statuses = installers.statuses(cliPath: cliPath)
        mcpStatuses = mcpInstallers.statuses(cliPath: cliPath)
    }

    /// Rewrites managed hook/MCP entries that still point at an old app
    /// location. Called once at app launch so moving SuperAgent.app does not
    /// silently break integrations.
    @discardableResult
    public func repairStaleIntegrations() -> AgentIntegrationRepairResult {
        cliPath = CLIPaths.currentCLIPath()
        let result = AgentIntegrationRepair.repairStale(
            cliPath: cliPath,
            hookRegistry: installers,
            mcpRegistry: mcpInstallers
        )
        if !result.isEmpty {
            let names = (result.repairedHooks + result.repairedMCP).joined(separator: ", ")
            message = L10n.format("Updated stale integration paths: %@", names)
            refresh()
        }
        return result
    }

    // MARK: Hooks

    public func install(agent: String) {
        guard let installer = installers.installer(for: agent) else { return }
        cliPath = CLIPaths.currentCLIPath()
        do {
            try installer.install(cliPath: cliPath)
            message = L10n.format("%@ hooks installed.", installer.displayName)
        } catch {
            message = error.localizedDescription
        }
        refresh()
    }

    public func uninstall(agent: String) {
        guard let installer = installers.installer(for: agent) else { return }
        do {
            try installer.uninstall()
            message = L10n.format("%@ hooks removed.", installer.displayName)
        } catch {
            message = error.localizedDescription
        }
        refresh()
    }

    public func installAllHooks() {
        cliPath = CLIPaths.currentCLIPath()
        var installed = 0
        for installer in installers.installers {
            let status = installer.status(cliPath: cliPath)
            guard status.state != .detectedAbsent, status.state != .unsupported, status.state != .installed else { continue }
            do {
                try installer.install(cliPath: cliPath)
                installed += 1
            } catch {
                message = error.localizedDescription
            }
        }
        if installed > 0 {
            message = L10n.format("%d hook integrations installed.", installed)
        }
        refresh()
    }

    // MARK: MCP

    public func installMCP(agent: String) {
        guard let installer = mcpInstallers.installer(for: agent) else { return }
        cliPath = CLIPaths.currentCLIPath()
        do {
            try installer.install(cliPath: cliPath)
            message = L10n.format("%@ MCP config installed.", installer.displayName)
        } catch {
            message = error.localizedDescription
        }
        refresh()
    }

    public func uninstallMCP(agent: String) {
        guard let installer = mcpInstallers.installer(for: agent) else { return }
        do {
            try installer.uninstall()
            message = L10n.format("%@ MCP config removed.", installer.displayName)
        } catch {
            message = error.localizedDescription
        }
        refresh()
    }

    public func installAllMCP() {
        cliPath = CLIPaths.currentCLIPath()
        var installed = 0
        for installer in mcpInstallers.installers {
            let status = installer.status(cliPath: cliPath)
            guard status.state != .detectedAbsent, status.state != .installed else { continue }
            do {
                try installer.install(cliPath: cliPath)
                installed += 1
            } catch {
                message = error.localizedDescription
            }
        }
        if installed > 0 {
            message = L10n.format("MCP installed for %d agents.", installed)
        }
        refresh()
    }
}
