import AppCore
import CoreGraphics
import Foundation
import Testing
@testable import AgentHookKit

private final class AskBox {
    var requests: [HumanHelpRequest] = []
    var result: HumanHelpClient.Result
    init(result: HumanHelpClient.Result) { self.result = result }
}

private final class ScreenBox {
    var captureRequests: [ScreenRequest] = []
    var ocrRequests: [ScreenRequest] = []
    var result = ScreenResult.success(.object(["count": .number(2)]))
}

private func parse(_ data: Data?) -> [String: Any] {
    guard let data,
          let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
        return [:]
    }
    return object
}

private func send(_ handler: SuperAgentMCPHandler, _ object: [String: Any]) -> [String: Any] {
    let data = try! JSONSerialization.data(withJSONObject: object)
    return parse(handler.handle(line: data))
}

private func initialize(_ handler: SuperAgentMCPHandler) {
    _ = send(handler, [
        "jsonrpc": "2.0", "id": 1, "method": "initialize",
        "params": ["protocolVersion": "2024-11-05", "clientInfo": ["name": "pi", "version": "1.0"]],
    ])
}

private func resultText(_ response: [String: Any]) -> String? {
    let result = response["result"] as? [String: Any]
    return (result?["content"] as? [[String: Any]])?.first?["text"] as? String
}

private func isError(_ response: [String: Any]) -> Bool? {
    (response["result"] as? [String: Any])?["isError"] as? Bool
}

struct SuperAgentMCPHandlerTests {
    @Test func initializeAndToolsList() {
        let handler = SuperAgentMCPHandler { _ in
            HumanHelpClient.Result(status: HumanHelpStatus(id: "x", state: .completed))
        }
        initialize(handler)
        let initResponse = send(handler, [
            "jsonrpc": "2.0", "id": 99, "method": "initialize",
            "params": ["protocolVersion": "2025-06-18"],
        ])
        let initResult = initResponse["result"] as? [String: Any]
        #expect(initResult?["protocolVersion"] as? String == "2025-06-18")
        #expect((initResult?["serverInfo"] as? [String: Any])?["name"] as? String == CLIPaths.mcpServerName)
        let instructions = initResult?["instructions"] as? String ?? ""
        #expect(instructions.contains("ocr_window"))
        #expect(instructions.contains("image_resize"))
        #expect(instructions.contains("permissions"))
        #expect(instructions.contains("screen_recording=false"))
        #expect(!instructions.contains("browser_"))
        #expect(!instructions.contains("Mac Control"))

        let initializedData = try! JSONSerialization.data(withJSONObject: [
            "jsonrpc": "2.0", "method": "notifications/initialized",
        ])
        #expect(handler.handle(line: initializedData) == nil)

        let list = send(handler, ["jsonrpc": "2.0", "id": "a", "method": "tools/list"])
        let tools = (list["result"] as? [String: Any])?["tools"] as? [[String: Any]]
        let names = tools?.compactMap { $0["name"] as? String } ?? []
        let expected = [
            "ask_human", "report_progress",
            "permissions", "list_windows", "screen_info",
            "capture_screen", "capture_window", "capture_region", "pick_region",
            "ocr_screen", "ocr_window", "ocr_region",
            "find_text", "capture_sequence",
            "image_resize", "compare_images",
        ]
        #expect(tools?.count == expected.count)
        #expect(Set(names) == Set(expected))
        #expect(tools?.first?["name"] as? String == "ask_human")
        for removed in ["click", "type_text", "press_key", "ui_elements", "list_apps",
                        "browser_open", "browser_read", "browser_eval"] {
            #expect(!names.contains(removed), "removed tool must be gone: \(removed)")
        }

        let askSchema = tools?.first?["inputSchema"] as? [String: Any]
        #expect((askSchema?["required"] as? [String]) == ["message"])
        let regionTool = tools?.first(where: { ($0["name"] as? String) == "capture_region" })
        let regionSchema = regionTool?["inputSchema"] as? [String: Any]
        #expect((regionSchema?["required"] as? [String]) == ["x", "y", "width", "height"])
        let regionProps = regionSchema?["properties"] as? [String: Any]
        for key in ["tier", "max_edge", "format", "quality"] {
            #expect(regionProps?[key] != nil, "capture options must be exposed: \(key)")
        }
        let ocrWindowTool = tools?.first(where: { ($0["name"] as? String) == "ocr_window" })
        let ocrSchema = ocrWindowTool?["inputSchema"] as? [String: Any]
        #expect((ocrSchema?["required"] as? [String]) == ["window_id"])
        let ocrProps = ocrSchema?["properties"] as? [String: Any]
        #expect(ocrProps?["level"] != nil)
        #expect(ocrProps?["boxes"] != nil)
        #expect(ocrProps?["max_chars"] != nil)
        let imageTool = tools?.first(where: { ($0["name"] as? String) == "image_resize" })
        let imageSchema = imageTool?["inputSchema"] as? [String: Any]
        #expect((imageSchema?["required"] as? [String]) == ["input"])
        let permissionsTool = tools?.first(where: { ($0["name"] as? String) == "permissions" })
        #expect((permissionsTool?["description"] as? String)?.contains("screen_recording=false") == true)

        let ping = send(handler, ["jsonrpc": "2.0", "id": 2, "method": "ping"])
        #expect(ping["result"] != nil)
    }

    @Test func toolsCallAskHumanBuildsRequestAndReturnsResult() {
        let box = AskBox(result: HumanHelpClient.Result(
            status: HumanHelpStatus(id: "req-1", state: .completed, note: "clicked it")
        ))
        let handler = SuperAgentMCPHandler { request in
            box.requests.append(request)
            return box.result
        }
        initialize(handler)
        let response = send(handler, [
            "jsonrpc": "2.0", "id": 7, "method": "tools/call",
            "params": [
                "name": "ask_human",
                "arguments": [
                    "message": "  Click the blue button  ",
                    "title": "Help",
                    "steps": ["Open the page", "Click Save"],
                    "x": 120, "y": 80, "width": 200, "height": 60,
                    "timeout_seconds": 30,
                ],
            ],
        ])
        #expect(box.requests.count == 1)
        let request = box.requests[0]
        #expect(request.message == "Click the blue button")
        #expect(request.title == "Help")
        #expect(request.steps == ["Open the page", "Click Save"])
        #expect(request.anchor?.x == 120)
        #expect(request.anchor?.width == 200)
        #expect(request.timeout == 30)
        #expect(request.agent == "pi")
        #expect(isError(response) == false)
        let text = resultText(response) ?? ""
        #expect(text.contains("\"status\":\"completed\""))
        #expect(text.contains("\"request_id\":\"req-1\""))
        #expect(text.contains("\"human_note\":\"clicked it\""))

        let missing = send(handler, [
            "jsonrpc": "2.0", "id": 8, "method": "tools/call",
            "params": ["name": "ask_human", "arguments": [:]],
        ])
        #expect(isError(missing) == true)
        #expect(resultText(missing)?.contains("'message' is required") == true)
    }

    @Test func toolsCallAskHumanReportsFailure() {
        let handler = SuperAgentMCPHandler { _ in
            HumanHelpClient.Result(error: "Super Agent not reachable")
        }
        initialize(handler)
        let response = send(handler, [
            "jsonrpc": "2.0", "id": 9, "method": "tools/call",
            "params": ["name": "ask_human", "arguments": ["message": "Verify the dialog"]],
        ])
        #expect(isError(response) == true)
        #expect(resultText(response)?.contains("not reachable") == true)
    }
}

struct ScreenMCPTests {
    private func makeHandler(_ box: ScreenBox) -> SuperAgentMCPHandler {
        SuperAgentMCPHandler(
            ask: { _ in HumanHelpClient.Result(error: "unused") },
            capture: { request in
                box.captureRequests.append(request)
                return box.result
            },
            ocr: { request in
                box.ocrRequests.append(request)
                return box.result
            }
        )
    }

    @Test func mapsCaptureArgumentsAndRoutesToCaptureHandler() {
        let box = ScreenBox()
        let handler = makeHandler(box)
        initialize(handler)

        let windows = send(handler, [
            "jsonrpc": "2.0", "id": 2, "method": "tools/call",
            "params": [
                "name": "list_windows",
                "arguments": ["app": "Safari", "pid": 42, "title": "Docs", "all": true, "limit": 5],
            ],
        ])
        let listRequest = box.captureRequests.last
        #expect(listRequest?.action == "list_windows")
        #expect(listRequest?.app == "Safari")
        #expect(listRequest?.pid == 42)
        #expect(listRequest?.title == "Docs")
        #expect(listRequest?.all == true)
        #expect(listRequest?.limit == 5)
        #expect(isError(windows) == false)
        #expect(resultText(windows)?.contains("\"count\":2") == true)
        let structured = (windows["result"] as? [String: Any])?["structuredContent"] as? [String: Any]
        #expect(structured?["count"] as? Int == 2)

        let region = send(handler, [
            "jsonrpc": "2.0", "id": 3, "method": "tools/call",
            "params": [
                "name": "capture_region",
                "arguments": ["x": 100.5, "y": 50, "width": 400, "height": 300],
            ],
        ])
        #expect(box.captureRequests.last?.action == "capture_region")
        #expect(box.captureRequests.last?.x == 100.5)
        #expect(box.captureRequests.last?.y == 50)
        #expect(box.captureRequests.last?.width == 400)
        #expect(box.captureRequests.last?.height == 300)
        #expect(isError(region) == false)
        #expect(box.ocrRequests.isEmpty)

        _ = send(handler, [
            "jsonrpc": "2.0", "id": 4, "method": "tools/call",
            "params": [
                "name": "capture_screen",
                "arguments": ["display": 1, "tier": "s", "format": "png", "quality": 0.6, "max_edge": 900],
            ],
        ])
        let capture = box.captureRequests.last
        #expect(capture?.action == "capture_screen")
        #expect(capture?.display == 1)
        #expect(capture?.tier == "s")
        #expect(capture?.format == "png")
        #expect(capture?.quality == 0.6)
        #expect(capture?.maxEdge == 900)
        #expect(box.ocrRequests.isEmpty)
    }

    @Test func mapsOCRToolsAndRoutesToOCRHandler() {
        let box = ScreenBox()
        box.result = .success(.object(["text": .string("hello"), "returned_lines": .number(1)]))
        let handler = makeHandler(box)
        initialize(handler)

        let region = send(handler, [
            "jsonrpc": "2.0", "id": 3, "method": "tools/call",
            "params": [
                "name": "ocr_region",
                "arguments": ["x": 1, "y": 2, "width": 30, "height": 40,
                              "level": "fast", "boxes": true, "max_chars": 1200],
            ],
        ])
        let request = box.ocrRequests.last
        #expect(request?.action == "ocr_region")
        #expect(request?.x == 1)
        #expect(request?.width == 30)
        #expect(request?.level == "fast")
        #expect(request?.boxes == true)
        #expect(request?.maxChars == 1200)
        #expect(isError(region) == false)
        #expect(resultText(region)?.contains("hello") == true)
        #expect(box.captureRequests.isEmpty)

        _ = send(handler, [
            "jsonrpc": "2.0", "id": 4, "method": "tools/call",
            "params": ["name": "ocr_window", "arguments": ["window_id": 11]],
        ])
        #expect(box.ocrRequests.last?.action == "ocr_window")
        #expect(box.ocrRequests.last?.windowID == 11)

        _ = send(handler, [
            "jsonrpc": "2.0", "id": 5, "method": "tools/call",
            "params": ["name": "ocr_screen", "arguments": ["display": 2]],
        ])
        #expect(box.ocrRequests.last?.action == "ocr_screen")
        #expect(box.ocrRequests.last?.display == 2)
        #expect(box.captureRequests.isEmpty)
    }

    @Test func invalidRequiredArgumentsAndUnknownTools() {
        let box = ScreenBox()
        let handler = makeHandler(box)
        initialize(handler)

        let missingWindow = send(handler, [
            "jsonrpc": "2.0", "id": 2, "method": "tools/call",
            "params": ["name": "capture_window", "arguments": [:]],
        ])
        #expect(isError(missingWindow) == true)
        #expect(resultText(missingWindow)?.contains("window_id") == true)

        let missingCoords = send(handler, [
            "jsonrpc": "2.0", "id": 3, "method": "tools/call",
            "params": ["name": "ocr_region", "arguments": ["x": 1, "y": 2]],
        ])
        #expect(isError(missingCoords) == true)
        #expect(resultText(missingCoords)?.contains("width") == true)

        let badWindow = send(handler, [
            "jsonrpc": "2.0", "id": 4, "method": "tools/call",
            "params": ["name": "ocr_window", "arguments": ["window_id": "abc"]],
        ])
        #expect(isError(badWindow) == true)
        #expect(resultText(badWindow)?.contains("window_id") == true)

        #expect(box.captureRequests.isEmpty)
        #expect(box.ocrRequests.isEmpty)

        let unknown = send(handler, [
            "jsonrpc": "2.0", "id": 5, "method": "tools/call",
            "params": ["name": "click", "arguments": ["x": 1, "y": 2]],
        ])
        #expect(((unknown["error"] as? [String: Any])?["code"] as? Int) == -32602)
    }

    @Test func handlerFailureReturnsToolError() {
        let box = ScreenBox()
        box.result = .failure("Screen Recording permission is required.")
        let handler = makeHandler(box)
        initialize(handler)
        let response = send(handler, [
            "jsonrpc": "2.0", "id": 2, "method": "tools/call",
            "params": ["name": "capture_screen", "arguments": [:]],
        ])
        #expect(isError(response) == true)
        #expect(resultText(response)?.contains("Screen Recording permission is required") == true)
        let structured = (response["result"] as? [String: Any])?["structuredContent"] as? [String: Any]
        #expect(structured?["error_code"] as? String == "permission_unavailable")
        #expect(structured?["permission"] as? String == "screen_recording")
        #expect(structured?["do_not_retry"] as? Bool == true)
        #expect((structured?["disabled_tools"] as? [String])?.contains("ocr_screen") == true)
    }

    @Test func permissionFalseTemporarilyDisablesCaptureAndOCR() {
        let box = ScreenBox()
        let handler = makeHandler(box)
        initialize(handler)

        box.result = .success(.object(["screen_recording": .bool(false)]))
        let permissions = send(handler, [
            "jsonrpc": "2.0", "id": 10, "method": "tools/call",
            "params": ["name": "permissions", "arguments": [:]],
        ])
        #expect(isError(permissions) == false)
        let permissionsStructured = (permissions["result"] as? [String: Any])?["structuredContent"] as? [String: Any]
        #expect(permissionsStructured?["screen_recording"] as? Bool == false)
        #expect(permissionsStructured?["unavailable_permissions"] as? [String] == ["screen_recording"])
        #expect((permissionsStructured?["disabled_tools"] as? [String])?.contains("capture_screen") == true)
        #expect(resultText(permissions)?.contains("Temporarily stop calling") == true)

        let captureCountAfterPermissions = box.captureRequests.count
        let blockedCapture = send(handler, [
            "jsonrpc": "2.0", "id": 11, "method": "tools/call",
            "params": ["name": "capture_screen", "arguments": [:]],
        ])
        #expect(isError(blockedCapture) == true)
        #expect(resultText(blockedCapture)?.contains("Temporarily stop calling") == true)
        #expect(box.captureRequests.count == captureCountAfterPermissions, "disabled tool must be short-circuited")

        let blockedOCR = send(handler, [
            "jsonrpc": "2.0", "id": 12, "method": "tools/call",
            "params": ["name": "ocr_screen", "arguments": [:]],
        ])
        #expect(isError(blockedOCR) == true)
        #expect(box.ocrRequests.isEmpty, "disabled OCR tool must be short-circuited")

        let list = send(handler, [
            "jsonrpc": "2.0", "id": 13, "method": "tools/call",
            "params": ["name": "list_windows", "arguments": [:]],
        ])
        #expect(isError(list) == false)
        #expect(box.captureRequests.last?.action == "list_windows")

        let toolList = send(handler, ["jsonrpc": "2.0", "id": 14, "method": "tools/list"])
        let tools = (toolList["result"] as? [String: Any])?["tools"] as? [[String: Any]]
        let captureDescription = tools?.first(where: { ($0["name"] as? String) == "capture_screen" })?["description"] as? String
        #expect(captureDescription?.contains("Currently UNAVAILABLE") == true)
        let listDescription = tools?.first(where: { ($0["name"] as? String) == "list_windows" })?["description"] as? String
        #expect(listDescription?.contains("Currently UNAVAILABLE") != true)

        // Re-checking after the user grants permission restores the tools.
        box.result = .success(.object(["screen_recording": .bool(true)]))
        let recheck = send(handler, [
            "jsonrpc": "2.0", "id": 15, "method": "tools/call",
            "params": ["name": "permissions", "arguments": [:]],
        ])
        let recheckStructured = (recheck["result"] as? [String: Any])?["structuredContent"] as? [String: Any]
        #expect(recheckStructured?["screen_recording"] as? Bool == true)
        #expect((recheckStructured?["unavailable_permissions"] as? [String])?.isEmpty == true)

        box.result = .success(.object(["path": .string("/tmp/shot.jpg")]))
        let restored = send(handler, [
            "jsonrpc": "2.0", "id": 16, "method": "tools/call",
            "params": ["name": "capture_screen", "arguments": [:]],
        ])
        #expect(isError(restored) == false)
        #expect(box.captureRequests.last?.action == "capture_screen")
    }

    @Test func findTextRoutesToOCRAndFiltersLines() {
        let box = ScreenBox()
        box.result = .success(.object([
            "text": .string("Save\nCancel\nSave as"),
            "line_count": .number(3),
            "truncated": .bool(false),
            "window_id": .number(42),
            "app": .string("Notes"),
            "lines": .array([
                .object([
                    "text": .string("Save"), "x": .number(10), "y": .number(20),
                    "width": .number(40), "height": .number(12),
                ]),
                .object([
                    "text": .string("Cancel"), "x": .number(60), "y": .number(20),
                    "width": .number(50), "height": .number(12),
                ]),
                .object([
                    "text": .string("Save as"), "x": .number(10), "y": .number(40),
                    "width": .number(50), "height": .number(12),
                ]),
            ]),
        ]))
        let handler = makeHandler(box)
        initialize(handler)

        let response = send(handler, [
            "jsonrpc": "2.0", "id": 30, "method": "tools/call",
            "params": [
                "name": "find_text",
                "arguments": ["query": "save", "window_id": 42, "max_matches": 1],
            ],
        ])
        let request = box.ocrRequests.last
        #expect(request?.action == "ocr_window")
        #expect(request?.windowID == 42)
        #expect(request?.boxes == true)
        #expect(request?.maxChars == 50000)
        #expect(isError(response) == false)
        let text = resultText(response) ?? ""
        #expect(text.contains("\"count\":1"))
        #expect(text.contains("\"total_matches\":2"))
        #expect(text.contains("\"truncated\":true"))
        #expect(text.contains("\"text\":\"Save\""))
        #expect(!text.contains("Cancel"))
        #expect(text.contains("\"app\":\"Notes\""))
        let structured = (response["result"] as? [String: Any])?["structuredContent"] as? [String: Any]
        #expect(structured?["count"] as? Int == 1)
        #expect(structured?["total_matches"] as? Int == 2)

        // Region search maps coordinates to ocr_region; case_sensitive is honored.
        box.result = .success(.object([
            "text": .string("Save\nsave"),
            "lines": .array([
                .object(["text": .string("Save"), "x": .number(1), "y": .number(2), "width": .number(3), "height": .number(4)]),
                .object(["text": .string("save"), "x": .number(5), "y": .number(6), "width": .number(7), "height": .number(8)]),
            ]),
        ]))
        let region = send(handler, [
            "jsonrpc": "2.0", "id": 31, "method": "tools/call",
            "params": [
                "name": "find_text",
                "arguments": [
                    "query": "Save", "case_sensitive": true,
                    "x": 1, "y": 2, "width": 30, "height": 40,
                ],
            ],
        ])
        #expect(box.ocrRequests.last?.action == "ocr_region")
        #expect(box.ocrRequests.last?.x == 1)
        #expect(box.ocrRequests.last?.width == 30)
        #expect(resultText(region)?.contains("\"count\":1") == true)
        #expect(resultText(region)?.contains("\"total_matches\":1") == true)

        // Validation failures.
        let missingQuery = send(handler, [
            "jsonrpc": "2.0", "id": 32, "method": "tools/call",
            "params": ["name": "find_text", "arguments": ["window_id": 42]],
        ])
        #expect(isError(missingQuery) == true)
        let partialRegion = send(handler, [
            "jsonrpc": "2.0", "id": 33, "method": "tools/call",
            "params": ["name": "find_text", "arguments": ["query": "Save", "x": 1, "y": 2]],
        ])
        #expect(isError(partialRegion) == true)
    }

    @Test func findTextIsGatedByScreenRecordingPermission() {
        let box = ScreenBox()
        let handler = makeHandler(box)
        initialize(handler)
        box.result = .success(.object(["screen_recording": .bool(false)]))
        _ = send(handler, [
            "jsonrpc": "2.0", "id": 40, "method": "tools/call",
            "params": ["name": "permissions", "arguments": [:]],
        ])
        let blocked = send(handler, [
            "jsonrpc": "2.0", "id": 41, "method": "tools/call",
            "params": ["name": "find_text", "arguments": ["query": "Save"]],
        ])
        #expect(isError(blocked) == true)
        #expect(box.ocrRequests.isEmpty)
        let structured = (blocked["result"] as? [String: Any])?["structuredContent"] as? [String: Any]
        #expect(structured?["error_code"] as? String == "permission_unavailable")
        #expect((structured?["disabled_tools"] as? [String])?.contains("find_text") == true)
    }

    @Test func captureInlineReturnsImageContentBlock() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("mcp-inline-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let imageURL = directory.appendingPathComponent("shot.png")
        let imageBytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x01, 0x02])
        try imageBytes.write(to: imageURL)

        let box = ScreenBox()
        box.result = .success(.object([
            "path": .string(imageURL.path),
            "width": .number(320),
            "height": .number(200),
            "format": .string("png"),
        ]))
        let handler = makeHandler(box)
        initialize(handler)

        let response = send(handler, [
            "jsonrpc": "2.0", "id": 50, "method": "tools/call",
            "params": ["name": "capture_screen", "arguments": ["format": "png", "inline": true]],
        ])
        #expect(box.captureRequests.last?.inlineImage == true)
        #expect(isError(response) == false)
        let result = response["result"] as? [String: Any]
        let content = result?["content"] as? [[String: Any]]
        #expect(content?.count == 2)
        #expect(content?[0]["type"] as? String == "text")
        #expect(content?[1]["type"] as? String == "image")
        #expect(content?[1]["mimeType"] as? String == "image/png")
        let encoded = content?[1]["data"] as? String
        #expect(encoded.flatMap { Data(base64Encoded: $0) } == imageBytes)

        // Without inline=true no image block is attached.
        let textOnly = send(handler, [
            "jsonrpc": "2.0", "id": 51, "method": "tools/call",
            "params": ["name": "capture_screen", "arguments": ["format": "png"]],
        ])
        let textContent = ((textOnly["result"] as? [String: Any])?["content"] as? [[String: Any]])
        #expect(textContent?.count == 1)
        #expect(textContent?.first?["type"] as? String == "text")
    }

    @Test func permissionFailureOnCaptureShortCircuitsNextOCRCall() {
        let box = ScreenBox()
        box.result = .failure("Screen Recording permission is required. Grant it in System Settings.")
        let handler = makeHandler(box)
        initialize(handler)

        let failed = send(handler, [
            "jsonrpc": "2.0", "id": 20, "method": "tools/call",
            "params": ["name": "capture_window", "arguments": ["window_id": 42]],
        ])
        #expect(isError(failed) == true)
        let structured = (failed["result"] as? [String: Any])?["structuredContent"] as? [String: Any]
        #expect(structured?["error_code"] as? String == "permission_unavailable")
        #expect(structured?["tool"] as? String == "capture_window")

        let next = send(handler, [
            "jsonrpc": "2.0", "id": 21, "method": "tools/call",
            "params": ["name": "ocr_window", "arguments": ["window_id": 42]],
        ])
        #expect(isError(next) == true)
        #expect(box.ocrRequests.isEmpty, "OCR must be short-circuited after a permission failure")
    }
}

struct ImageResizeMCPTests {
    private func makePNG(in directory: URL) throws -> URL {
        let context = CGContext(
            data: nil,
            width: 400,
            height: 200,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 400, height: 200))
        let image = context.makeImage()!
        let data = try #require(ImageTranscoder.encode(image, format: .png, quality: 1))
        let url = directory.appendingPathComponent("input.png")
        try data.write(to: url)
        return url
    }

    @Test func imageResizeToolRunsLocally() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("mcp-image-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let input = try makePNG(in: directory)
        let output = directory.appendingPathComponent("out.jpg")

        let handler = SuperAgentMCPHandler(
            ask: { _ in HumanHelpClient.Result(error: "unused") },
            capture: { _ in ScreenResult.failure("unused") },
            ocr: { _ in ScreenResult.failure("unused") }
        )
        initialize(handler)
        let response = send(handler, [
            "jsonrpc": "2.0", "id": 2, "method": "tools/call",
            "params": [
                "name": "image_resize",
                "arguments": ["input": input.path, "out": output.path, "max_edge": 200, "quality": 0.7],
            ],
        ])
        #expect(isError(response) == false)
        let structured = (response["result"] as? [String: Any])?["structuredContent"] as? [String: Any]
        #expect(structured?["width"] as? Int == 200)
        #expect(structured?["height"] as? Int == 100)
        #expect(structured?["format"] as? String == "jpeg")
        #expect(structured?["tier"] as? String == "custom")
        #expect(FileManager.default.fileExists(atPath: output.path))

        let missing = send(handler, [
            "jsonrpc": "2.0", "id": 3, "method": "tools/call",
            "params": ["name": "image_resize", "arguments": [:]],
        ])
        #expect(isError(missing) == true)
        #expect(resultText(missing)?.contains("'input' is required") == true)

        let badFile = send(handler, [
            "jsonrpc": "2.0", "id": 4, "method": "tools/call",
            "params": ["name": "image_resize", "arguments": ["input": directory.appendingPathComponent("nope.png").path]],
        ])
        #expect(isError(badFile) == true)
        #expect(resultText(badFile)?.contains("image_resize failed") == true)
    }
}

struct ScreenIPCEncodingTests {
    @Test func screenFieldsRoundTrip() throws {
        let request = IPCRequest(
            op: "ocr",
            tool: "ocr",
            screen: ScreenRequest(
                action: "ocr_region",
                x: 1, y: 2, width: 3, height: 4,
                level: "fast", boxes: true, maxChars: 500
            )
        )
        let encoded = try IPCCodec.encodeLine(request)
        let decoded = try #require(IPCCodec.decode(IPCRequest.self, from: encoded))
        #expect(decoded == request)
        #expect(decoded.screen?.action == "ocr_region")
        #expect(decoded.screen?.windowID == nil)

        let response = IPCResponse(
            ok: true,
            screen: .success(.object(["text": .string("hello")]))
        )
        let responseData = try IPCCodec.encodeLine(response)
        let decodedResponse = try #require(IPCCodec.decode(IPCResponse.self, from: responseData))
        #expect(decodedResponse == response)
        #expect(decodedResponse.screen?.data?.objectValue?["text"]?.stringValue == "hello")
    }

    @Test func screenResultDecodesFailure() throws {
        let response = IPCResponse(
            ok: false,
            error: "Screen Recording permission is required.",
            screen: .failure("Screen Recording permission is required.")
        )
        let data = try IPCCodec.encodeLine(response)
        let decoded = try #require(IPCCodec.decode(IPCResponse.self, from: data))
        #expect(decoded.ok == false)
        #expect(decoded.error == "Screen Recording permission is required.")
        #expect(decoded.screen?.ok == false)
        #expect(decoded.screen?.error == "Screen Recording permission is required.")
    }
}
