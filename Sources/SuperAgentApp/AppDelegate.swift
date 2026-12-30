import AgentHookKit
import AppCore
import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var environment: AppEnvironment?
    private var statusItemController: StatusItemController?
    private var settingsWindowController: SettingsWindowController?
    private var mainWindowController: MainWindowController?
    /// AppKit delivers `application(_:open:)` *before* `applicationDidFinishLaunching`
    /// when a URL scheme launches the app. URLs are buffered until the
    /// environment exists, and their presence suppresses the default main-window
    /// presentation (the URL handler decides which window to show, if any).
    private var didFinishLaunching = false
    private var receivedOpenURL = false
    private var pendingOpenURLs: [URL] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        let environment = AppEnvironment()
        self.environment = environment

        let settingsWindowController = SettingsWindowController(environment: environment)
        self.settingsWindowController = settingsWindowController

        let mainWindowController = MainWindowController(
            environment: environment,
            onOpenSettings: { [weak settingsWindowController] in settingsWindowController?.show() },
            onQuit: { NSApp.terminate(nil) }
        )
        self.mainWindowController = mainWindowController

        environment.integration.onShowRequested = { [weak self] in
            self?.showMainWindow()
        }

        environment.start()
        // Another instance already owns the hook socket: ask it to show its main
        // window only when this launch is supposed to be visible (e.g. the user
        // double-clicked the app), then step aside instead of adding a second
        // menu bar icon. Login-item/background tool launches must stay silent.
        if environment.integration.anotherInstanceRunning {
            if shouldShowMainWindowOnLaunch() {
                _ = HookClient.send(IPCRequest(op: "show"), to: SocketPath.candidateSocketURLs(), timeoutMs: 300)
            }
            NSApp.terminate(nil)
            return
        }

        self.statusItemController = StatusItemController(
            environment: environment,
            onOpenSettings: { [weak self] in self?.settingsWindowController?.show() },
            onQuit: { NSApp.terminate(nil) }
        )

        didFinishLaunching = true
        let urlsToOpen = pendingOpenURLs
        pendingOpenURLs.removeAll()
        if !urlsToOpen.isEmpty {
            handleOpenURLs(urlsToOpen)
        }
        if !receivedOpenURL, shouldShowMainWindowOnLaunch() {
            showMainWindow()
        }
    }

    /// Double-clicking the app (Finder / Launchpad / Dock / `open -a`) should
    /// bring up the main window, even when the menu bar icon is hidden. Login
    /// item launches and background tool launches (`--background`) stay silent
    /// when their silent-startup settings are enabled (both default on); URL
    /// launches (`superagent://…`) stay silent and are handled by the URL
    /// handler after the environment is ready.
    private func shouldShowMainWindowOnLaunch() -> Bool {
        let event = NSAppleEventManager.shared().currentAppleEvent
        let isOpenApplication = event?.eventClass == AEEventClass(kCoreEventClass)
            && event?.eventID == AEEventID(kAEOpenApplication)
        let propData = isOpenApplication
            ? event?.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue
            : nil
        let launchedAsLoginItem = LaunchPresentation.launchedAsLoginItem(
            arguments: CommandLine.arguments,
            propData: propData,
            loginItemValue: UInt32(keyAELaunchedAsLogInItem),
            serviceItemValue: UInt32(keyAELaunchedAsServiceItem)
        )
        let launchedViaURL = receivedOpenURL || (event != nil && !isOpenApplication)
        return LaunchPresentation.shouldShowMainWindow(
            arguments: CommandLine.arguments,
            launchedAsLoginItem: launchedAsLoginItem,
            launchedViaURL: launchedViaURL,
            silentAtLogin: environment?.settings.silentLaunchAtLogin ?? true,
            silentForToolRequests: environment?.settings.silentLaunchForToolRequests ?? true
        )
    }

    func showMainWindow() {
        mainWindowController?.show()
    }

    @objc func showMainWindowFromMenu(_ sender: Any?) {
        statusItemController?.closePopover()
        showMainWindow()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        // Clicking the app icon in Dock/Finder again while running: show the main window.
        showMainWindow()
        return false
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        receivedOpenURL = true
        guard didFinishLaunching else {
            // URL launches arrive before applicationDidFinishLaunching; buffer
            // them so the environment and window controllers exist when handled.
            pendingOpenURLs.append(contentsOf: urls)
            return
        }
        handleOpenURLs(urls)
    }

    private func handleOpenURLs(_ urls: [URL]) {
        for url in urls {
            let scheme = url.scheme?.lowercased() ?? ""
            guard scheme == "superagent" || scheme == "agenthelper" || scheme == "keepawake" else { continue }
            switch url.host?.lowercased() ?? "" {
            case "main":
                showMainWindow()
            case "settings":
                showSettingsFromMenu(nil)
            case "hook":
                handleHookURL(url)
            case "icon":
                handleIconURL(url)
            case "tool":
                handleToolURL(url)
            case "screen-tools":
                handleScreenToolsURL(url)
            default:
                break
            }
        }
    }

    /// Fallback hook transport via URL scheme:
    /// superagent://hook?tool=keep-awake&agent=codex&event=…&session=…
    private func handleHookURL(_ url: URL) {
        guard let environment, let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return
        }
        let items = components.queryItems ?? []
        func value(_ name: String) -> String? {
            items.first(where: { $0.name == name })?.value
        }
        let request = IPCRequest(
            op: "event",
            tool: value("tool"),
            agent: value("agent"),
            event: value("event"),
            session: value("session"),
            pid: value("pid").flatMap(Int32.init),
            pidStart: value("pidStart").flatMap(UInt64.init),
            ts: Date().timeIntervalSince1970
        )
        Task { @MainActor in
            _ = await environment.integration.handle(request)
        }
    }

    /// superagent://icon?show=0 hides the status item; show=1 brings it back.
    private func handleIconURL(_ url: URL) {
        guard let environment,
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let value = components.queryItems?.first(where: { $0.name == "show" })?.value else {
            return
        }
        let visible = ["1", "true", "yes", "show"].contains(value.lowercased())
        environment.settings.hideMenuBarIcon = !visible
        statusItemController?.refreshStatusItem()
    }

    /// superagent://tool?id=agents selects a tool (shared selection) and shows the main window.
    private func handleToolURL(_ url: URL) {
        guard let environment,
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let id = components.queryItems?.first(where: { $0.name == "id" })?.value,
              environment.registry.tool(id: id) != nil else {
            return
        }
        environment.selection.select(id)
        showMainWindow()
    }

    /// superagent://screen-tools?enabled=0|1 toggles the agent screen tools pause switch.
    private func handleScreenToolsURL(_ url: URL) {
        guard let environment,
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let value = components.queryItems?.first(where: { $0.name == "enabled" })?.value else {
            return
        }
        let enabled = ["1", "true", "yes", "on", "enable"].contains(value.lowercased())
        environment.settings.agentScreenToolsEnabled = enabled
    }

    @objc func showSettingsFromMenu(_ sender: Any?) {
        statusItemController?.closePopover()
        settingsWindowController?.show()
    }

    func applicationWillTerminate(_ notification: Notification) {
        environment?.shutdown()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
        true
    }
}
