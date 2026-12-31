import AgentHookKit
import AppCore
import Foundation
import Testing
@testable import ScreenFeature

// MARK: - Pause switch & audit

private final class RecordingAudit: AuditLogging, @unchecked Sendable {
    var events: [AuditEvent] = []
    func append(_ event: AuditEvent) {
        events.append(event)
    }
}

@MainActor
private final class FakeScreenDriver: ScreenControlling {
    var result = ScreenResult.success(.object(["count": .number(1)]))
    var queuedResults: [ScreenResult] = []
    var permissionStatus = ScreenPermissionStatus(screenRecording: false)
    var performed: [ScreenRequest] = []
    var requestedPermissions: [ScreenPermissionKind] = []
    var openedSettings: [ScreenPermissionKind] = []

    func perform(_ request: ScreenRequest) async -> ScreenResult {
        performed.append(request)
        if !queuedResults.isEmpty {
            return queuedResults.removeFirst()
        }
        return result
    }

    func permissions() -> ScreenPermissionStatus {
        permissionStatus
    }

    func requestPermission(_ kind: ScreenPermissionKind) {
        requestedPermissions.append(kind)
        if kind == .screenRecording { permissionStatus.screenRecording = true }
    }

    func openPermissionSettings(_ kind: ScreenPermissionKind) {
        openedSettings.append(kind)
    }
}

@MainActor
struct ScreenControllerTests {
    @Test func normalizesAndRecordsCalls() async {
        let driver = FakeScreenDriver()
        let controller = ScreenToolController(kind: .capture, driver: driver)

        let result = await controller.handle(ScreenRequest(action: "  List_Windows ", app: "Safari"))
        #expect(result.ok)
        #expect(driver.performed.count == 1)
        #expect(driver.performed.first?.action == "list_windows")
        #expect(driver.performed.first?.app == "Safari")
        #expect(controller.history.count == 1)
        #expect(controller.history.first?.action == "list_windows")
        #expect(controller.history.first?.ok == true)
        #expect(controller.history.first?.detail == "1 items")

        let bad = await controller.handle(ScreenRequest(action: "does_not_exist"))
        #expect(!bad.ok)
        #expect(bad.error?.contains("Unknown action") == true)
        #expect(driver.performed.count == 1, "invalid actions must not reach the driver")
        #expect(controller.history.count == 2)
        #expect(controller.history.first?.ok == false)
        #expect(controller.history.first?.error?.contains("Unknown action") == true)
    }

    @Test func historyIsCappedAndClearable() async {
        let driver = FakeScreenDriver()
        let controller = ScreenToolController(kind: .capture, driver: driver)
        controller.maxHistory = 3
        for _ in 0..<5 {
            _ = await controller.handle(ScreenRequest(action: "list_windows"))
        }
        #expect(controller.history.count == 3)
        controller.clearHistory()
        #expect(controller.history.isEmpty)
    }

    @Test func toolsOnlyHandleTheirOwnActions() async {
        let driver = FakeScreenDriver()
        let capture = ScreenToolController(kind: .capture, driver: driver)
        let ocr = ScreenToolController(kind: .ocr, driver: driver)

        let wrongForCapture = await capture.handle(ScreenRequest(action: "ocr_screen"))
        #expect(!wrongForCapture.ok)
        #expect(wrongForCapture.error?.contains("OCR tool") == true)
        #expect(driver.performed.isEmpty)

        let wrongForOCR = await ocr.handle(ScreenRequest(action: "capture_screen"))
        #expect(!wrongForOCR.ok)
        #expect(wrongForOCR.error?.contains("Screen Capture tool") == true)
        #expect(driver.performed.isEmpty)

        let captureResult = await capture.handle(ScreenRequest(action: "capture_screen"))
        #expect(captureResult.ok)
        let ocrResult = await ocr.handle(ScreenRequest(action: "ocr_screen"))
        #expect(ocrResult.ok)
        #expect(driver.performed.map(\.action) == ["capture_screen", "ocr_screen"])
    }

    @Test func captureDetailIncludesPathAndDimensions() async {
        let driver = FakeScreenDriver()
        driver.result = .success(.object([
            "path": .string("/tmp/shot.png"),
            "width": .number(800),
            "height": .number(600),
        ]))
        let controller = ScreenToolController(kind: .capture, driver: driver)
        let result = await controller.handle(ScreenRequest(action: "capture_screen"))
        #expect(result.ok)
        #expect(controller.history.first?.detail == "/tmp/shot.png (800×600 px)")

        driver.result = .failure("Screen Recording permission is required.")
        let failed = await controller.handle(ScreenRequest(action: "capture_window", windowID: 42))
        #expect(!failed.ok)
        #expect(controller.history.first?.ok == false)
        #expect(controller.history.first?.error == "Screen Recording permission is required.")
        #expect(controller.history.first?.detail == nil)
    }

    @Test func ocrDetailShowsCharacters() async {
        let driver = FakeScreenDriver()
        driver.result = .success(.object(["text": .string("hello world")]))
        let controller = ScreenToolController(kind: .ocr, driver: driver)
        let result = await controller.handle(ScreenRequest(action: "ocr_screen"))
        #expect(result.ok)
        #expect(controller.history.first?.detail == "11 chars")

        driver.result = .success(.object([
            "text": .string("hello"),
            "truncated": .bool(true),
            "lines": .array([]),
        ]))
        _ = await controller.handle(ScreenRequest(action: "ocr_screen"))
        #expect(controller.history.first?.detail == "5 chars (truncated)")
    }

    @Test func pausedAgentRequestsAreRejectedAuditedAndDoNotHitDriver() async {
        let driver = FakeScreenDriver()
        let audit = RecordingAudit()
        let controller = ScreenToolController(
            kind: .capture,
            driver: driver,
            audit: audit,
            agentToolsEnabled: { false }
        )
        let result = await controller.handleAgentRequest(ScreenRequest(action: "capture_screen"))
        #expect(!result.ok)
        #expect(result.error == ScreenToolController.agentPausedMessage)
        #expect(driver.performed.isEmpty)
        #expect(controller.history.count == 1)
        #expect(controller.history.first?.ok == false)
        #expect(audit.events.count == 1)
        #expect(audit.events.first?.tool == "screen-capture")
        #expect(audit.events.first?.ok == false)

        // Human-initiated UI actions still work while agent screen tools are paused.
        let uiResult = await controller.handle(ScreenRequest(action: "list_windows"))
        #expect(uiResult.ok)
        #expect(driver.performed.count == 1)
    }

    @Test func agentCallWritesAuditEvent() async {
        let driver = FakeScreenDriver()
        driver.result = .success(.object(["text": .string("hello")]))
        let audit = RecordingAudit()
        let controller = ScreenToolController(
            kind: .ocr,
            driver: driver,
            audit: audit,
            agentToolsEnabled: { true }
        )
        let result = await controller.handleAgentRequest(ScreenRequest(action: "ocr_screen"))
        #expect(result.ok)
        #expect(audit.events.count == 1)
        let event = audit.events[0]
        #expect(event.tool == "ocr")
        #expect(event.action == "ocr_screen")
        #expect(event.ok)
        #expect(event.durationMs != nil)
        #expect(event.detail == "5 chars")

        // Invalid requests are still audited.
        _ = await controller.handleAgentRequest(ScreenRequest(action: "nope"))
        #expect(audit.events.count == 2)
        #expect(audit.events[1].ok == false)
        #expect(audit.events[1].action == "nope")
    }

    @Test func captureRegionRemembersAndRepeatsLastRegion() async {
        let driver = FakeScreenDriver()
        let suite = "ScreenRegionTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        driver.queuedResults = [
            .success(.object([
                "path": .string("/tmp/one.jpg"),
                "region": .object([
                    "x": .number(10), "y": .number(20),
                    "width": .number(300), "height": .number(200),
                ]),
            ])),
            .success(.object([
                "path": .string("/tmp/two.jpg"),
                "region": .object([
                    "x": .number(10), "y": .number(20),
                    "width": .number(300), "height": .number(200),
                ]),
            ])),
        ]
        let controller = ScreenToolController(kind: .capture, driver: driver, defaults: defaults)
        #expect(controller.lastRegion == nil)

        let first = await controller.handle(ScreenRequest(
            action: "capture_region", x: 10, y: 20, width: 300, height: 200
        ))
        #expect(first.ok)
        #expect(controller.lastRegion == ScreenRegion(x: 10, y: 20, width: 300, height: 200))
        #expect(ScreenRegionStore.load(from: defaults) == controller.lastRegion)

        let repeated = await controller.repeatLastRegion()
        #expect(repeated?.ok == true)
        #expect(driver.performed.map(\.action) == ["capture_region", "capture_region"])
        #expect(driver.performed.last?.x == 10)
        #expect(driver.performed.last?.y == 20)
        #expect(driver.performed.last?.width == 300)
        #expect(driver.performed.last?.height == 200)

        // A new controller loads the remembered region from defaults.
        let restored = ScreenToolController(kind: .capture, driver: FakeScreenDriver(), defaults: defaults)
        #expect(restored.lastRegion == ScreenRegion(x: 10, y: 20, width: 300, height: 200))
    }

    @Test func pickRegionThenCaptureUsesSelectedRectangle() async {
        let driver = FakeScreenDriver()
        let suite = "ScreenPickTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        driver.queuedResults = [
            .success(.object([
                "x": .number(100), "y": .number(120),
                "width": .number(400), "height": .number(250),
                "display": .number(1),
            ])),
            .success(.object([
                "path": .string("/tmp/picked.jpg"),
                "region": .object([
                    "x": .number(100), "y": .number(120),
                    "width": .number(400), "height": .number(250),
                ]),
            ])),
        ]
        let controller = ScreenToolController(kind: .capture, driver: driver, defaults: defaults)
        let result = await controller.pickRegionAndRun()
        #expect(result?.ok == true)
        #expect(driver.performed.map(\.action) == ["pick_region", "capture_region"])
        #expect(driver.performed.last?.x == 100)
        #expect(driver.performed.last?.y == 120)
        #expect(driver.performed.last?.width == 400)
        #expect(driver.performed.last?.height == 250)
        #expect(controller.lastRegion == ScreenRegion(x: 100, y: 120, width: 400, height: 250))
    }

    @Test func ocrControllerCanPickRegionAndRepeatIt() async {
        let driver = FakeScreenDriver()
        driver.queuedResults = [
            .success(.object([
                "x": .number(5), "y": .number(6),
                "width": .number(120), "height": .number(80),
            ])),
            .success(.object([
                "text": .string("hello"),
                "frame": .object([
                    "x": .number(5), "y": .number(6),
                    "width": .number(120), "height": .number(80),
                ]),
            ])),
            .success(.object([
                "text": .string("hello again"),
                "frame": .object([
                    "x": .number(5), "y": .number(6),
                    "width": .number(120), "height": .number(80),
                ]),
            ])),
        ]
        let controller = ScreenToolController(kind: .ocr, driver: driver)
        let picked = await controller.pickRegionAndRun()
        #expect(picked?.ok == true)
        #expect(driver.performed.map(\.action) == ["pick_region", "ocr_region"])

        let repeated = await controller.repeatLastRegion()
        #expect(repeated?.ok == true)
        #expect(driver.performed.map(\.action) == ["pick_region", "ocr_region", "ocr_region"])
        #expect(driver.performed.last?.x == 5)
        #expect(driver.performed.last?.height == 80)
    }

    @Test func permissionHelpersRefreshStatus() {
        let driver = FakeScreenDriver()
        let controller = ScreenToolController(kind: .capture, driver: driver)
        #expect(!controller.permissions.screenRecording)

        controller.requestPermission(.screenRecording)
        #expect(driver.requestedPermissions == [.screenRecording])
        #expect(controller.permissions.screenRecording)

        controller.openPermissionSettings(.screenRecording)
        #expect(driver.openedSettings == [.screenRecording])

        driver.permissionStatus.screenRecording = false
        controller.refreshPermissions()
        #expect(!controller.permissions.screenRecording)
    }
}

@MainActor
struct ScreenToolTests {
    @Test func captureToolStatusTracksScreenRecording() {
        let driver = FakeScreenDriver()
        let controller = ScreenToolController(kind: .capture, driver: driver)
        let tool = CaptureTool(controller: controller)
        #expect(tool.id == "screen-capture")
        #expect(!tool.status.isActive)
        #expect(tool.status.text == L10n.t("Screen Recording needed"))

        driver.permissionStatus.screenRecording = true
        tool.start()
        #expect(tool.status.isActive)
        #expect(tool.status.text == L10n.t("Ready"))
    }

    @Test func ocrToolStatusTracksScreenRecording() {
        let driver = FakeScreenDriver()
        let controller = ScreenToolController(kind: .ocr, driver: driver)
        let tool = OCRTool(controller: controller)
        #expect(tool.id == "ocr")
        #expect(!tool.status.isActive)
        driver.permissionStatus.screenRecording = true
        controller.refreshPermissions()
        #expect(tool.status.isActive)
    }

    @Test func hookRequestRoutesThroughController() async {
        let driver = FakeScreenDriver()
        let controller = ScreenToolController(kind: .capture, driver: driver)
        let tool = CaptureTool(controller: controller)
        let request = IPCRequest(
            op: "capture",
            tool: "screen-capture",
            screen: ScreenRequest(action: "list_windows")
        )
        let response = await tool.handleHookRequest(request)
        #expect(response.ok)
        #expect(response.error == nil)
        #expect(response.screen?.ok == true)
        #expect(driver.performed.first?.action == "list_windows")

        let wrongOp = await tool.handleHookRequest(IPCRequest(op: "ocr", screen: ScreenRequest(action: "list_windows")))
        #expect(!wrongOp.ok)

        driver.result = .failure("permission denied")
        let failed = await tool.handleHookRequest(IPCRequest(op: "capture", screen: ScreenRequest(action: "capture_screen")))
        #expect(!failed.ok)
        #expect(failed.screen?.ok == false)
    }

    @Test func pausedToolRejectsAgentHookRequests() async {
        let driver = FakeScreenDriver()
        let controller = ScreenToolController(
            kind: .capture,
            driver: driver,
            agentToolsEnabled: { false }
        )
        let tool = CaptureTool(controller: controller)
        let response = await tool.handleHookRequest(IPCRequest(
            op: "capture",
            tool: "screen-capture",
            screen: ScreenRequest(action: "list_windows")
        ))
        #expect(!response.ok)
        #expect(response.screen?.ok == false)
        #expect(response.screen?.error == ScreenToolController.agentPausedMessage)
        #expect(driver.performed.isEmpty)
    }

    @Test func ocrHookRequestRoutesThroughController() async {
        let driver = FakeScreenDriver()
        driver.result = .success(.object(["text": .string("hello")]))
        let controller = ScreenToolController(kind: .ocr, driver: driver)
        let tool = OCRTool(controller: controller)
        let response = await tool.handleHookRequest(IPCRequest(
            op: "ocr",
            tool: "ocr",
            screen: ScreenRequest(action: "ocr_screen")
        ))
        #expect(response.ok)
        #expect(response.screen?.data?.objectValue?["text"]?.stringValue == "hello")
        #expect(driver.performed.first?.action == "ocr_screen")
    }
}
