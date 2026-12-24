import AgentHookKit
import AppCore
import Foundation
import Testing
@testable import MacControlFeature

@MainActor
private final class FakeMacControlDriver: MacControlling {
    var result = MacControlResult.success(.object(["count": .number(1)]))
    var permissionStatus = MacPermissionStatus(screenRecording: false, accessibility: false, postEvents: false)
    var performed: [MacControlRequest] = []
    var requestedPermissions: [MacPermissionKind] = []
    var openedSettings: [MacPermissionKind] = []

    func perform(_ request: MacControlRequest) -> MacControlResult {
        performed.append(request)
        return result
    }

    func permissions() -> MacPermissionStatus {
        permissionStatus
    }

    func requestPermission(_ kind: MacPermissionKind) {
        requestedPermissions.append(kind)
    }

    func openPermissionSettings(_ kind: MacPermissionKind) {
        openedSettings.append(kind)
    }
}

@MainActor
private func makeSettings() -> SettingsStore {
    let suite = "mac-control-feature-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defaults.removePersistentDomain(forName: suite)
    return SettingsStore(defaults: defaults)
}

@MainActor
struct MacControlControllerTests {
    @Test func normalizesAndRecordsCalls() {
        let driver = FakeMacControlDriver()
        let settings = makeSettings()
        let controller = MacControlController(driver: driver, settings: settings)

        let result = controller.handle(MacControlRequest(action: "  List_Windows ", app: "Safari"))
        #expect(result.ok)
        #expect(driver.performed.count == 1)
        #expect(driver.performed.first?.action == "list_windows")
        #expect(driver.performed.first?.app == "Safari")
        #expect(controller.history.count == 1)
        #expect(controller.history.first?.action == "list_windows")
        #expect(controller.history.first?.ok == true)
        #expect(controller.history.first?.detail == "1 items")

        let bad = controller.handle(MacControlRequest(action: "does_not_exist"))
        #expect(!bad.ok)
        #expect(bad.error?.contains("Unknown action") == true)
        #expect(driver.performed.count == 1, "invalid actions must not reach the driver")
        #expect(controller.history.count == 2)
        #expect(controller.history.first?.ok == false)
        #expect(controller.history.first?.error?.contains("Unknown action") == true)
    }

    @Test func historyIsCappedAndClearable() {
        let driver = FakeMacControlDriver()
        let controller = MacControlController(driver: driver, settings: makeSettings())
        controller.maxHistory = 3
        for _ in 0..<5 {
            _ = controller.handle(MacControlRequest(action: "list_windows"))
        }
        #expect(controller.history.count == 3)
        controller.clearHistory()
        #expect(controller.history.isEmpty)
    }

    @Test func inputActionsRequireSettingButReadActionsDoNot() {
        let driver = FakeMacControlDriver()
        let settings = makeSettings()
        let controller = MacControlController(driver: driver, settings: settings)

        let read = controller.handle(MacControlRequest(action: "list_windows"))
        #expect(read.ok)
        #expect(driver.performed.count == 1)

        let blockedClick = controller.handle(MacControlRequest(action: "click", x: 10, y: 20))
        #expect(!blockedClick.ok)
        #expect(blockedClick.error?.contains("Input control is disabled") == true)
        #expect(driver.performed.count == 1)
        let blockedType = controller.handle(MacControlRequest(action: "type_text", text: "hi"))
        #expect(!blockedType.ok)
        let blockedKey = controller.handle(MacControlRequest(action: "press_key", key: "return"))
        #expect(!blockedKey.ok)
        let blockedPress = controller.handle(MacControlRequest(action: "ax_press", windowID: 5, title: "OK"))
        #expect(!blockedPress.ok)
        #expect(driver.performed.count == 1)

        settings.macControlAllowInput = true
        let allowed = controller.handle(MacControlRequest(action: "click", x: 10, y: 20))
        #expect(allowed.ok)
        #expect(driver.performed.count == 2)
        #expect(driver.performed.last?.button == "left")
        #expect(driver.performed.last?.count == 1)
        let allowedType = controller.handle(MacControlRequest(action: "type_text", text: "hi"))
        #expect(allowedType.ok)
        #expect(driver.performed.count == 3)
    }

    @Test func captureDetailIncludesPathAndDimensions() {
        let driver = FakeMacControlDriver()
        driver.result = .success(.object([
            "path": .string("/tmp/shot.png"),
            "width": .number(800),
            "height": .number(600),
        ]))
        let controller = MacControlController(driver: driver, settings: makeSettings())
        let result = controller.handle(MacControlRequest(action: "capture_screen"))
        #expect(result.ok)
        #expect(controller.history.first?.detail == "/tmp/shot.png (800×600 px)")

        driver.result = .failure("Screen Recording permission is required.")
        let failed = controller.handle(MacControlRequest(action: "capture_window", windowID: 42))
        #expect(!failed.ok)
        #expect(controller.history.first?.ok == false)
        #expect(controller.history.first?.error == "Screen Recording permission is required.")
        #expect(controller.history.first?.detail == nil)
    }

    @Test func permissionHelpersDelegateAndRefresh() {
        let driver = FakeMacControlDriver()
        let controller = MacControlController(driver: driver, settings: makeSettings())
        #expect(controller.permissions == MacPermissionStatus())

        driver.permissionStatus = MacPermissionStatus(screenRecording: true, accessibility: true, postEvents: false)
        controller.refreshPermissions()
        #expect(controller.permissions.screenRecording)
        #expect(controller.permissions.accessibility)
        #expect(!controller.permissions.postEvents)

        controller.requestPermission(.screenRecording)
        #expect(driver.requestedPermissions == [.screenRecording])
        controller.openPermissionSettings(.accessibility)
        #expect(driver.openedSettings == [.accessibility])

        // A permissions query refreshes the published status from the driver.
        driver.result = .success(driver.permissionStatus.json)
        _ = controller.handle(MacControlRequest(action: "permissions"))
        #expect(controller.permissions == driver.permissionStatus)
    }
}

@MainActor
struct MacControlToolTests {
    @Test func toolMetadataAndStatus() {
        let driver = FakeMacControlDriver()
        let controller = MacControlController(driver: driver, settings: makeSettings())
        let tool = MacControlTool(controller: controller)
        #expect(tool.id == "mac-control")
        #expect(tool.popoverSize == MacControlPopoverView.contentSize)

        driver.permissionStatus = MacPermissionStatus()
        controller.refreshPermissions()
        #expect(tool.status.isActive == false)
        #expect(tool.status.text == L10n.t("Permissions needed"))

        driver.permissionStatus = MacPermissionStatus(screenRecording: true, accessibility: false, postEvents: false)
        controller.refreshPermissions()
        #expect(tool.status.isActive == true)
        #expect(tool.status.text == L10n.t("Screen capture ready"))

        driver.permissionStatus = MacPermissionStatus(screenRecording: true, accessibility: true, postEvents: true)
        tool.start()
        #expect(tool.status.text == L10n.t("Capture and control ready"))
    }

    @Test func hookRequestRoutesThroughController() {
        let driver = FakeMacControlDriver()
        let settings = makeSettings()
        let controller = MacControlController(driver: driver, settings: settings)
        let tool = MacControlTool(controller: controller)

        let request = IPCRequest(
            op: "control",
            tool: "mac-control",
            macControl: MacControlRequest(action: "list_windows")
        )
        let response = tool.handleHookRequest(request)
        #expect(response.ok)
        #expect(response.error == nil)
        #expect(response.macControl?.ok == true)
        #expect(response.macControl?.data?.objectValue?["count"]?.numberValue == 1)
        #expect(response.macControl?.data?.objectValue?["marker"] == nil)
        #expect(driver.performed.first?.action == "list_windows")

        // Input is gated: transport reports the failure too.
        let click = IPCRequest(
            op: "control",
            macControl: MacControlRequest(action: "click", x: 5, y: 6)
        )
        let blocked = tool.handleHookRequest(click)
        #expect(!blocked.ok)
        #expect(blocked.macControl?.ok == false)
        #expect(blocked.error?.contains("Input control is disabled") == true)

        // Failure from the driver is surfaced on both layers.
        driver.result = .failure("Window 7 was not found")
        let failed = tool.handleHookRequest(IPCRequest(
            op: "control",
            macControl: MacControlRequest(action: "focus_window", windowID: 7)
        ))
        #expect(!failed.ok)
        #expect(failed.error == "Window 7 was not found")
        #expect(failed.macControl?.error == "Window 7 was not found")

        #expect(tool.handleHookRequest(IPCRequest(op: "human")).error == "bad request")
        #expect(tool.handleHookRequest(IPCRequest(op: "control")).error == "missing control request")
    }
}
