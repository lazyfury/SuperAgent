import AgentHookKit
import AgentsFeature
import AppCore
import Foundation
import HumanFeature
import IntegrationKit
import KeepAwakeFeature
import MacControlFeature
import PowerKit
import ScreenKit
import ToolKit

/// Composition root: builds the shared services, the tools and the shell state.
/// Add a new tool by constructing it here and appending it to `ToolRegistry`.
@MainActor
final class AppEnvironment {
    let settings: SettingsStore
    let coordinator: AwakeCoordinator
    let integration: AgentIntegrationService
    let awakeController: AwakeController
    let agentsController: AgentIntegrationsController
    let shellController: ShellController
    let keepAwakeTool: KeepAwakeTool
    let humanController: HumanHelpController
    let humanWindowController: HumanHelpWindowController
    let humanTool: HumanHelpTool
    let agentsTool: AgentsTool
    let macControlController: MacControlController
    let macControlTool: MacControlTool
    let registry: ToolRegistry
    let selection: ToolSelection
    let driver: IOPMAssertionDriver

    init(socketURL: URL = SocketPath.defaultSocketURL()) {
        // Migrate prefs from KeepAwake ≤ 1.x (old bundle id) once.
        let defaults = UserDefaults.standard
        SettingsStore.migrateLegacyDefaultsIfNeeded(to: defaults)
        let settings = SettingsStore(defaults: defaults)
        self.settings = settings

        let clock = SystemClock()
        let driver = IOPMAssertionDriver()
        self.driver = driver
        let power = PowerSourceMonitor()
        let notifier = NotificationService()

        let coordinator = AwakeCoordinator(
            driver: driver,
            power: power,
            clock: clock,
            notifier: notifier,
            settings: { settings.snapshot },
            isProcessAlive: { pid, start in ProcessProbe.isAlive(pid: pid, startTime: start) }
        )
        self.coordinator = coordinator

        let integration = AgentIntegrationService(socketURL: socketURL)
        self.integration = integration

        let awakeController = AwakeController(
            coordinator: coordinator,
            settings: settings,
            power: power,
            clock: clock
        )
        self.awakeController = awakeController
        let keepAwakeTool = KeepAwakeTool(controller: awakeController, settings: settings)
        self.keepAwakeTool = keepAwakeTool

        let agentsController = AgentIntegrationsController(integration: integration)
        self.agentsController = agentsController
        let agentsTool = AgentsTool(controller: agentsController)
        self.agentsTool = agentsTool

        // Human Help: floating guidance card for agent-requested manual steps.
        let humanWindowController = HumanHelpWindowController()
        self.humanWindowController = humanWindowController
        let humanController = HumanHelpController(presenter: humanWindowController)
        self.humanController = humanController
        let humanTool = HumanHelpTool(controller: humanController)
        self.humanTool = humanTool

        // Mac Control: window/process inspection, screenshots and input.
        let macControlDriver = SystemMacControl()
        let macControlController = MacControlController(driver: macControlDriver, settings: settings)
        self.macControlController = macControlController
        let macControlTool = MacControlTool(controller: macControlController)
        self.macControlTool = macControlTool

        self.registry = ToolRegistry(tools: [keepAwakeTool, humanTool, agentsTool, macControlTool])
        self.selection = ToolSelection(selectedToolID: keepAwakeTool.id)
        self.shellController = ShellController(launchAtLogin: LaunchAtLoginService())

        integration.registerHandler(toolID: keepAwakeTool.id, handler: keepAwakeTool)
        integration.registerHandler(toolID: humanTool.id, handler: humanTool)
        integration.registerHandler(toolID: macControlTool.id, handler: macControlTool)
    }

    func start() {
        integration.start()
        for tool in registry.tools {
            tool.start()
        }
        shellController.refresh()
    }

    func shutdown() {
        for tool in registry.tools {
            tool.stop()
        }
        integration.stop()
        driver.releaseActivityAssertion()
    }
}
