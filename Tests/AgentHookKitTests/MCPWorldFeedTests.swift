import AppCore
import Foundation
import Testing
@testable import AgentHookKit

private func mcpWorldObject(_ data: Data?) -> [String: Any] {
    guard let data,
          let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
    return object
}

private func sendWorldMCP(_ handler: SuperAgentMCPHandler, _ object: [String: Any]) -> [String: Any] {
    let data = try! JSONSerialization.data(withJSONObject: object)
    return mcpWorldObject(handler.handle(line: data))
}

private func initWorldMCP(_ handler: SuperAgentMCPHandler, clientName: String = "opencode") {
    _ = sendWorldMCP(handler, [
        "jsonrpc": "2.0", "id": 1, "method": "initialize",
        "params": ["protocolVersion": "2025-06-18", "clientInfo": ["name": clientName, "version": "1"]],
    ])
}

private func worldResultText(_ response: [String: Any]) -> String? {
    let result = response["result"] as? [String: Any]
    return (result?["content"] as? [[String: Any]])?.first?["text"] as? String
}

private func worldIsError(_ response: [String: Any]) -> Bool {
    (response["result"] as? [String: Any])?["isError"] as? Bool ?? false
}

private final class WorldReportBox: @unchecked Sendable {
    var requests: [WorldFeedPostRequest] = []
    var error: String?
    var postedID = "wf-1"
}

struct MCPWorldFeedTests {
    @Test func reportProgressBuildsRequestAndPosts() {
        let box = WorldReportBox()
        let handler = SuperAgentMCPHandler(
            ask: { _ in HumanHelpClient.Result(error: "unused") },
            capture: { _ in ScreenResult.success(.object([:])) },
            ocr: { _ in ScreenResult.success(.object([:])) },
            report: { request in
                box.requests.append(request)
                if let error = box.error { return WorldFeedClient.Result(error: error) }
                return WorldFeedClient.Result(message: WorldFeedMessage(
                    id: box.postedID,
                    agent: request.agent ?? "mcp",
                    session: request.session,
                    title: request.title,
                    message: request.message,
                    progress: request.progress,
                    kind: request.kind ?? .info,
                    createdAt: 100,
                    expiresAt: 120
                ))
            }
        )
        initWorldMCP(handler, clientName: "opencode")

        let response = sendWorldMCP(handler, [
            "jsonrpc": "2.0", "id": 2, "method": "tools/call",
            "params": [
                "name": "report_progress",
                "arguments": [
                    "message": "  Stage 2 complete: UI wired  ",
                    "title": "Implementation",
                    "session": "task-login",
                    "progress": 60,
                    "kind": "success",
                    "ttl_seconds": 25,
                ],
            ],
        ])
        #expect(box.requests.count == 1)
        let request = box.requests[0]
        #expect(request.message == "Stage 2 complete: UI wired")
        #expect(request.title == "Implementation")
        #expect(request.agent == "opencode")
        #expect(request.session == "task-login")
        #expect(request.progress == 60)
        #expect(request.kind == .success)
        #expect(request.ttlSeconds == 25)
        #expect(!worldIsError(response))
        let text = worldResultText(response) ?? ""
        #expect(text.contains("\"ok\":true"))
        #expect(text.contains("\"id\":\"wf-1\""))
        #expect(text.contains("\"session\":\"task-login\""))
        let structured = (response["result"] as? [String: Any])?["structuredContent"] as? [String: Any]
        #expect(structured?["ok"] as? Bool == true)
        #expect(structured?["agent"] as? String == "opencode")

        // Provider failure becomes a tool error.
        box.error = "Super Agent app is not reachable"
        let failed = sendWorldMCP(handler, [
            "jsonrpc": "2.0", "id": 3, "method": "tools/call",
            "params": ["name": "report_progress", "arguments": ["message": "Another stage"]],
        ])
        #expect(worldIsError(failed))
        #expect(worldResultText(failed)?.contains("not reachable") == true)
    }

    @Test func reportProgressValidatesArguments() {
        let box = WorldReportBox()
        let handler = SuperAgentMCPHandler(
            ask: { _ in HumanHelpClient.Result(error: "unused") },
            capture: { _ in ScreenResult.success(.object([:])) },
            ocr: { _ in ScreenResult.success(.object([:])) },
            report: { request in
                box.requests.append(request)
                return WorldFeedClient.Result(message: WorldFeedMessage(
                    id: "x", agent: "opencode", message: request.message, kind: .info,
                    createdAt: 1, expiresAt: 2
                ))
            }
        )
        initWorldMCP(handler)
        let invalidArguments: [[String: Any]] = [
            [:],
            ["message": "   "],
            ["message": "x", "progress": 101],
            ["message": "x", "progress": -1],
            ["message": "x", "kind": "rainbow"],
            ["message": "x", "ttl_seconds": 1],
            ["message": "x", "ttl_seconds": 999],
            ["message": "x", "progress": true],
        ]
        for (index, args) in invalidArguments.enumerated() {
            let response = sendWorldMCP(handler, [
                "jsonrpc": "2.0", "id": 10 + index, "method": "tools/call",
                "params": ["name": "report_progress", "arguments": args],
            ])
            #expect(worldIsError(response), "arguments should be rejected: \(args)")
        }
        #expect(box.requests.isEmpty)

        // Optional fields can be omitted; defaults apply.
        let minimal = sendWorldMCP(handler, [
            "jsonrpc": "2.0", "id": 30, "method": "tools/call",
            "params": ["name": "report_progress", "arguments": ["message": "Stage done"]],
        ])
        #expect(!worldIsError(minimal))
        #expect(box.requests.count == 1)
        #expect(box.requests[0].kind == .info)
        #expect(box.requests[0].progress == nil)
        #expect(box.requests[0].agent == "opencode")
        // Omitted session gets a stable per-process fallback tag so concurrent
        // MCP sessions/processes remain distinguishable.
        #expect(box.requests[0].session == WorldFeedSessionTag.tag(forPID: getpid()))
    }

    @Test func reportProgressToolIsListedAndNotScreenPermissionGated() {
        let box = WorldReportBox()
        let handler = SuperAgentMCPHandler(
            ask: { _ in HumanHelpClient.Result(error: "unused") },
            capture: { request in
                if request.action == ScreenAction.permissions.rawValue {
                    return .success(.object(["screen_recording": .bool(false)]))
                }
                return .success(.object([:]))
            },
            ocr: { _ in ScreenResult.success(.object([:])) },
            report: { request in
                box.requests.append(request)
                return WorldFeedClient.Result(message: WorldFeedMessage(
                    id: "x", agent: "mcp", message: request.message, kind: .info, createdAt: 1, expiresAt: 2
                ))
            }
        )
        initWorldMCP(handler)

        _ = sendWorldMCP(handler, [
            "jsonrpc": "2.0", "id": 40, "method": "tools/call",
            "params": ["name": "permissions", "arguments": [:]],
        ])
        let toolsResponse = sendWorldMCP(handler, ["jsonrpc": "2.0", "id": 41, "method": "tools/list"])
        let tools = (toolsResponse["result"] as? [String: Any])?["tools"] as? [[String: Any]] ?? []
        let names = tools.compactMap { $0["name"] as? String }
        #expect(names.contains("report_progress"))
        let reportTool = tools.first(where: { ($0["name"] as? String) == "report_progress" })
        let description = reportTool?["description"] as? String ?? ""
        #expect(description.contains("stage"))
        #expect(description.contains("display-only"))
        #expect(description.contains("Currently UNAVAILABLE") == false)

        // Even with Screen Recording unavailable, progress reporting still works.
        let posted = sendWorldMCP(handler, [
            "jsonrpc": "2.0", "id": 42, "method": "tools/call",
            "params": ["name": "report_progress", "arguments": ["message": "Still works"]],
        ])
        #expect(!worldIsError(posted))
        #expect(box.requests.count == 1)

        // Instructions nudge agents to report once per completed stage.
        let initResponse = sendWorldMCP(handler, [
            "jsonrpc": "2.0", "id": 43, "method": "initialize",
            "params": ["protocolVersion": "2025-06-18"],
        ])
        let instructions = (initResponse["result"] as? [String: Any])?["instructions"] as? String ?? ""
        #expect(instructions.contains("report_progress"))
        #expect(instructions.contains("complete stage"))
        #expect(instructions.contains("world-feed"))
        #expect(instructions.contains("session"))
    }
}
