import AppCore
import Foundation
import Testing
@testable import AgentHookKit

private final class AskBox {
    var requests: [HumanHelpRequest] = []
    var result: HumanHelpClient.Result
    init(result: HumanHelpClient.Result) { self.result = result }
}

private func parse(_ data: Data?) -> [String: Any] {
    guard let data,
          let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
        return [:]
    }
    return object
}

private func send(_ handler: AgentHelperMCPHandler, _ object: [String: Any]) -> [String: Any] {
    let data = try! JSONSerialization.data(withJSONObject: object)
    return parse(handler.handle(line: data))
}

struct AgentHelperMCPHandlerTests {
    @Test func initializeAndToolsList() {
        let handler = AgentHelperMCPHandler { _ in
            HumanHelpClient.Result(status: HumanHelpStatus(id: "x", state: .completed))
        }
        let initResponse = send(handler, [
            "jsonrpc": "2.0", "id": 1, "method": "initialize",
            "params": [
                "protocolVersion": "2025-06-18",
                "clientInfo": ["name": "pi", "version": "1.0"],
            ],
        ])
        let initResult = initResponse["result"] as? [String: Any]
        #expect(initResponse["jsonrpc"] as? String == "2.0")
        #expect(initResult?["protocolVersion"] as? String == "2025-06-18")
        #expect((initResult?["serverInfo"] as? [String: Any])?["name"] as? String == CLIPaths.mcpServerName)

        let initializedData = try! JSONSerialization.data(withJSONObject: [
            "jsonrpc": "2.0", "method": "notifications/initialized",
        ])
        #expect(handler.handle(line: initializedData) == nil)

        let list = send(handler, ["jsonrpc": "2.0", "id": "a", "method": "tools/list"])
        let tools = (list["result"] as? [String: Any])?["tools"] as? [[String: Any]]
        let names = tools?.compactMap { $0["name"] as? String } ?? []
        let expectedControlTools = [
            "list_apps", "list_processes", "list_windows", "screen_info", "permissions",
            "ocr_screen", "ocr_window", "ocr_region",
            "capture_screen", "capture_window", "capture_region", "ui_elements",
            "focus_window", "move_resize_window", "minimize_window", "ax_press",
            "click", "type_text", "press_key",
        ]
        #expect(tools?.count == expectedControlTools.count + 1)
        #expect(tools?.first?["name"] as? String == "ask_human")
        for name in expectedControlTools {
            #expect(names.contains(name))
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

        let ping = send(handler, ["jsonrpc": "2.0", "id": 2, "method": "ping"])
        #expect(ping["result"] != nil)
    }

    @Test func toolsCallAskHumanBuildsRequestAndReturnsResult() {
        let box = AskBox(result: HumanHelpClient.Result(
            status: HumanHelpStatus(id: "req-1", state: .completed, note: "clicked it")
        ))
        let handler = AgentHelperMCPHandler { request in
            box.requests.append(request)
            return box.result
        }
        _ = send(handler, [
            "jsonrpc": "2.0", "id": 1, "method": "initialize",
            "params": ["protocolVersion": "2024-11-05", "clientInfo": ["name": "Claude Code"]],
        ])
        let response = send(handler, [
            "jsonrpc": "2.0", "id": 7, "method": "tools/call",
            "params": [
                "name": "ask_human",
                "arguments": [
                    "message": "  Click the blue button  ",
                    "title": "Click test",
                    "steps": ["Look at the toolbar", "Click the blue button"],
                    "x": 640,
                    "y": 360,
                    "width": 120,
                    "height": 44,
                    "timeout_seconds": 120,
                ],
            ],
        ])
        #expect(box.requests.count == 1)
        let request = box.requests[0]
        #expect(request.message == "Click the blue button")
        #expect(request.title == "Click test")
        #expect(request.steps == ["Look at the toolbar", "Click the blue button"])
        #expect(request.anchor == HumanHelpAnchor(x: 640, y: 360, width: 120, height: 44))
        #expect(request.timeout == 120)
        #expect(request.agent == "Claude Code")

        let id = response["id"] as? Int
        #expect(id == 7)
        let result = response["result"] as? [String: Any]
        #expect(result?["isError"] as? Bool == false)
        let content = result?["content"] as? [[String: Any]]
        let text = content?.first?["text"] as? String
        #expect(text?.contains("\"status\":\"completed\"") == true)
        #expect(text?.contains("\"human_note\":\"clicked it\"") == true)
        #expect(text?.contains("\"request_id\":\"req-1\"") == true)
        let structured = result?["structuredContent"] as? [String: Any]
        #expect(structured?["status"] as? String == "completed")
        #expect(structured?["human_note"] as? String == "clicked it")
    }

    @Test func toolsCallErrorsAndCancellation() {
        let box = AskBox(result: HumanHelpClient.Result(error: "Agent Helper app is not reachable"))
        let handler = AgentHelperMCPHandler { request in
            box.requests.append(request)
            return box.result
        }
        _ = send(handler, [
            "jsonrpc": "2.0", "id": 1, "method": "initialize",
            "params": ["protocolVersion": "2024-11-05"],
        ])

        let missing = send(handler, [
            "jsonrpc": "2.0", "id": 2, "method": "tools/call",
            "params": ["name": "ask_human", "arguments": ["message": "  "]],
        ])
        let missingResult = missing["result"] as? [String: Any]
        #expect(missingResult?["isError"] as? Bool == true)
        #expect(box.requests.isEmpty)

        let unknown = send(handler, [
            "jsonrpc": "2.0", "id": 3, "method": "tools/call",
            "params": ["name": "other", "arguments": [:]],
        ])
        let error = unknown["error"] as? [String: Any]
        #expect(error?["code"] as? Int == -32602)

        let unreachable = send(handler, [
            "jsonrpc": "2.0", "id": 4, "method": "tools/call",
            "params": ["name": "ask_human", "arguments": ["message": "Do it"]],
        ])
        let unreachableResult = unreachable["result"] as? [String: Any]
        #expect(unreachableResult?["isError"] as? Bool == true)
        #expect(box.requests.count == 1)
        #expect(box.requests[0].agent == "mcp")

        let parseError = handler.handle(line: Data("not json".utf8))
        let parsedError = parse(parseError)
        #expect((parsedError["error"] as? [String: Any])?["code"] as? Int == -32700)

        let unknownMethod = send(handler, ["jsonrpc": "2.0", "id": 9, "method": "resources/list"])
        #expect((unknownMethod["error"] as? [String: Any])?["code"] as? Int == -32601)
    }
}

struct MacControlMCPTests {
    private final class ControlBox {
        var requests: [MacControlRequest] = []
        var result: MacControlResult = .success(.object(["count": .number(2)]))
    }

    private func makeHandler(_ box: ControlBox) -> AgentHelperMCPHandler {
        AgentHelperMCPHandler(
            ask: { _ in HumanHelpClient.Result(error: "unused") },
            control: { request in
                box.requests.append(request)
                return box.result
            }
        )
    }

    @Test func mapsToolArgumentsToControlRequests() {
        let box = ControlBox()
        let handler = makeHandler(box)
        _ = send(handler, [
            "jsonrpc": "2.0", "id": 1, "method": "initialize",
            "params": ["protocolVersion": "2024-11-05"],
        ])

        let windows = send(handler, [
            "jsonrpc": "2.0", "id": 2, "method": "tools/call",
            "params": [
                "name": "list_windows",
                "arguments": ["app": "Safari", "pid": 42, "title": "Docs", "all": true, "limit": 5],
            ],
        ])
        let request = box.requests.last
        #expect(request?.action == "list_windows")
        #expect(request?.app == "Safari")
        #expect(request?.pid == 42)
        #expect(request?.title == "Docs")
        #expect(request?.all == true)
        #expect(request?.limit == 5)
        let windowResult = windows["result"] as? [String: Any]
        #expect(windowResult?["isError"] as? Bool == false)
        let windowText = (windowResult?["content"] as? [[String: Any]])?.first?["text"] as? String
        #expect(windowText?.contains("\"count\":2") == true)
        let structured = windowResult?["structuredContent"] as? [String: Any]
        #expect(structured?["count"] as? Int == 2)

        let region = send(handler, [
            "jsonrpc": "2.0", "id": 3, "method": "tools/call",
            "params": [
                "name": "capture_region",
                "arguments": ["x": 100.5, "y": 50, "width": 400, "height": 300],
            ],
        ])
        #expect(box.requests.last?.action == "capture_region")
        #expect(box.requests.last?.x == 100.5)
        #expect(box.requests.last?.y == 50)
        #expect(box.requests.last?.width == 400)
        #expect(box.requests.last?.height == 300)
        #expect((region["result"] as? [String: Any])?["isError"] as? Bool == false)

        _ = send(handler, [
            "jsonrpc": "2.0", "id": 4, "method": "tools/call",
            "params": [
                "name": "ax_press",
                "arguments": ["window_id": 7, "path": [0, 2], "role": "button", "title": "Save"],
            ],
        ])
        #expect(box.requests.last?.action == "ax_press")
        #expect(box.requests.last?.windowID == 7)
        #expect(box.requests.last?.path == [0, 2])
        #expect(box.requests.last?.role == "button")
        #expect(box.requests.last?.title == "Save")

        _ = send(handler, [
            "jsonrpc": "2.0", "id": 5, "method": "tools/call",
            "params": [
                "name": "press_key",
                "arguments": ["key": "cmd+shift+a", "modifiers": ["alt"]],
            ],
        ])
        #expect(box.requests.last?.action == "press_key")
        #expect(box.requests.last?.key == "cmd+shift+a")
        #expect(box.requests.last?.modifiers == ["alt"])

        _ = send(handler, [
            "jsonrpc": "2.0", "id": 6, "method": "tools/call",
            "params": ["name": "click", "arguments": ["x": 12, "y": 34, "button": "right", "count": 2]],
        ])
        #expect(box.requests.last?.action == "click")
        #expect(box.requests.last?.button == "right")
        #expect(box.requests.last?.count == 2)
    }

    @Test func mapsCaptureOptionsAndOCRTools() {
        let box = ControlBox()
        let handler = makeHandler(box)
        _ = send(handler, [
            "jsonrpc": "2.0", "id": 1, "method": "initialize",
            "params": ["protocolVersion": "2024-11-05"],
        ])

        _ = send(handler, [
            "jsonrpc": "2.0", "id": 2, "method": "tools/call",
            "params": [
                "name": "capture_screen",
                "arguments": ["display": 1, "tier": "s", "format": "png", "quality": 0.6, "max_edge": 900],
            ],
        ])
        #expect(box.requests.last?.action == "capture_screen")
        #expect(box.requests.last?.display == 1)
        #expect(box.requests.last?.tier == "s")
        #expect(box.requests.last?.format == "png")
        #expect(box.requests.last?.quality == 0.6)
        #expect(box.requests.last?.maxEdge == 900)

        _ = send(handler, [
            "jsonrpc": "2.0", "id": 3, "method": "tools/call",
            "params": [
                "name": "ocr_region",
                "arguments": ["x": 1, "y": 2, "width": 30, "height": 40, "level": "fast", "boxes": true, "max_chars": 1200],
            ],
        ])
        #expect(box.requests.last?.action == "ocr_region")
        #expect(box.requests.last?.x == 1)
        #expect(box.requests.last?.width == 30)
        #expect(box.requests.last?.level == "fast")
        #expect(box.requests.last?.boxes == true)
        #expect(box.requests.last?.maxChars == 1200)

        _ = send(handler, [
            "jsonrpc": "2.0", "id": 4, "method": "tools/call",
            "params": ["name": "ocr_window", "arguments": ["window_id": 11]],
        ])
        #expect(box.requests.last?.action == "ocr_window")
        #expect(box.requests.last?.windowID == 11)

        let before = box.requests.count
        let missingWindow = send(handler, [
            "jsonrpc": "2.0", "id": 5, "method": "tools/call",
            "params": ["name": "ocr_window", "arguments": [:]],
        ])
        #expect(((missingWindow["result"] as? [String: Any])?["isError"] as? Bool) == true)
        let missingCoords = send(handler, [
            "jsonrpc": "2.0", "id": 6, "method": "tools/call",
            "params": ["name": "ocr_region", "arguments": ["x": 1, "y": 2]],
        ])
        #expect(((missingCoords["result"] as? [String: Any])?["isError"] as? Bool) == true)
        #expect(box.requests.count == before)
    }

    @Test func invalidRequiredArgumentsAndUnknownTools() {
        let box = ControlBox()
        let handler = makeHandler(box)
        _ = send(handler, [
            "jsonrpc": "2.0", "id": 1, "method": "initialize",
            "params": ["protocolVersion": "2024-11-05"],
        ])

        let missingWindow = send(handler, [
            "jsonrpc": "2.0", "id": 2, "method": "tools/call",
            "params": ["name": "capture_window", "arguments": [:]],
        ])
        let missingResult = missingWindow["result"] as? [String: Any]
        #expect(missingResult?["isError"] as? Bool == true)
        let missingText = (missingResult?["content"] as? [[String: Any]])?.first?["text"] as? String
        #expect(missingText?.contains("window_id") == true)
        #expect(box.requests.isEmpty)

        let badType = send(handler, [
            "jsonrpc": "2.0", "id": 3, "method": "tools/call",
            "params": ["name": "click", "arguments": ["x": "left", "y": 10]],
        ])
        #expect(((badType["result"] as? [String: Any])?["isError"] as? Bool) == true)
        #expect(box.requests.isEmpty)

        let unknown = send(handler, [
            "jsonrpc": "2.0", "id": 4, "method": "tools/call",
            "params": ["name": "does_not_exist", "arguments": [:]],
        ])
        #expect((unknown["error"] as? [String: Any])?["code"] as? Int == -32602)

        let missingPath = send(handler, [
            "jsonrpc": "2.0", "id": 5, "method": "tools/call",
            "params": ["name": "ax_press", "arguments": ["window_id": 1]],
        ])
        #expect(((missingPath["result"] as? [String: Any])?["isError"] as? Bool) == true)
        #expect(box.requests.isEmpty)
    }

    @Test func controlFailureReturnsToolError() {
        let box = ControlBox()
        box.result = .failure("Input control is disabled.")
        let handler = makeHandler(box)
        _ = send(handler, [
            "jsonrpc": "2.0", "id": 1, "method": "initialize",
            "params": ["protocolVersion": "2024-11-05"],
        ])
        let response = send(handler, [
            "jsonrpc": "2.0", "id": 2, "method": "tools/call",
            "params": ["name": "click", "arguments": ["x": 1, "y": 2]],
        ])
        let result = response["result"] as? [String: Any]
        #expect(result?["isError"] as? Bool == true)
        let text = (result?["content"] as? [[String: Any]])?.first?["text"] as? String
        #expect(text?.contains("Input control is disabled") == true)
        #expect(box.requests.count == 1)
    }
}

struct HumanHelpIPCEncodingTests {
    @Test func macControlFieldsRoundTrip() throws {
        let request = IPCRequest(
            op: "control",
            tool: "mac-control",
            macControl: MacControlRequest(
                action: "click",
                x: 10.5,
                y: 20,
                button: "left",
                count: 2
            )
        )
        let line = try IPCCodec.encodeLine(request)
        #expect(IPCCodec.decode(IPCRequest.self, from: line) == request)

        let response = IPCResponse(
            ok: true,
            version: AppInfo.version,
            macControl: .success(.object(["clicked": .bool(true), "x": .number(10.5)]))
        )
        let responseLine = try IPCCodec.encodeLine(response)
        #expect(IPCCodec.decode(IPCResponse.self, from: responseLine) == response)
    }

    @Test func macControlResultDecodesFailure() throws {
        let json = Data("{\"ok\":false,\"error\":\"nope\"}".utf8)
        let result = try JSONDecoder().decode(MacControlResult.self, from: json)
        #expect(!result.ok)
        #expect(result.error == "nope")
        #expect(result.data == nil)
    }

    @Test func humanFieldsRoundTrip() throws {
        let request = IPCRequest(
            op: "human",
            tool: "human",
            action: "request",
            humanRequest: HumanHelpRequest(
                title: "Test",
                message: "Click here",
                steps: ["one"],
                anchor: HumanHelpAnchor(x: 10, y: 20, width: 30, height: 40),
                timeout: 30
            )
        )
        let line = try IPCCodec.encodeLine(request)
        let decoded = IPCCodec.decode(IPCRequest.self, from: line)
        #expect(decoded == request)

        let response = IPCResponse(
            ok: true,
            version: AppInfo.version,
            humanHelp: HumanHelpStatus(id: "abc", state: .pending, request: request.humanRequest, createdAt: 123)
        )
        let responseLine = try IPCCodec.encodeLine(response)
        #expect(IPCCodec.decode(IPCResponse.self, from: responseLine) == response)
    }

    @Test func humanStatusDecodesWithoutOptionalFields() throws {
        let json = Data("{\"id\":\"x\",\"state\":\"timedOut\"}".utf8)
        let status = try JSONDecoder().decode(HumanHelpStatus.self, from: json)
        #expect(status.id == "x")
        #expect(status.state == .timedOut)
        #expect(status.createdAt == 0)
        #expect(status.request == nil)
    }
}
