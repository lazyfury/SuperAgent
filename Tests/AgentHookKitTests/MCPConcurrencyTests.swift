import AppCore
import Foundation
import Testing
@testable import AgentHookKit

private final class MCPOutputBox: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [Data] = []

    func append(_ data: Data) {
        lock.lock()
        lines.append(data)
        lock.unlock()
    }

    func responses() -> [[String: Any]] {
        lock.lock()
        defer { lock.unlock() }
        return lines.compactMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    }

    func responseIDs() -> [String] {
        responses().compactMap { response in
            guard let id = response["id"] else { return nil }
            return String(describing: id)
        }
    }
}

private final class BlockingAsk: @unchecked Sendable {
    let started = DispatchSemaphore(value: 0)
    let release = DispatchSemaphore(value: 0)
}

private final class CancelObservation: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    func markCancelled() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }

    var wasCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }
}

private func jsonLine(_ object: [String: Any]) -> Data {
    try! JSONSerialization.data(withJSONObject: object)
}

private func waitForResponse(id: String, in box: MCPOutputBox, timeout: TimeInterval = 2) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if box.responseIDs().contains(id) { return true }
        Thread.sleep(forTimeInterval: 0.01)
    }
    return box.responseIDs().contains(id)
}

struct MCPConcurrencyTests {
    @Test func toolCallsRunConcurrentlyAndControlMethodsStayResponsive() {
        let blocking = BlockingAsk()
        let handler = SuperAgentMCPHandler(
            ask: { _ in
                blocking.started.signal()
                _ = blocking.release.wait(timeout: .now() + 5)
                return HumanHelpClient.Result(status: HumanHelpStatus(id: "h1", state: .completed))
            },
            capture: { _ in ScreenResult.success(.object(["screen_recording": .bool(true)])) },
            ocr: { _ in ScreenResult.success(.object([:])) }
        )
        let output = MCPOutputBox()
        let dispatcher = MCPConcurrentDispatcher(handler: handler) { output.append($0) }

        dispatcher.receive(jsonLine([
            "jsonrpc": "2.0", "id": 1, "method": "tools/call",
            "params": ["name": "ask_human", "arguments": ["message": "Please click"]],
        ]))
        #expect(blocking.started.wait(timeout: .now() + 2) == .success)

        // A long-running ask_human must not block other requests.
        dispatcher.receive(jsonLine(["jsonrpc": "2.0", "id": 2, "method": "tools/list"]))
        #expect(waitForResponse(id: "2", in: output))

        dispatcher.receive(jsonLine([
            "jsonrpc": "2.0", "id": 3, "method": "tools/call",
            "params": ["name": "permissions", "arguments": [:]],
        ]))
        #expect(waitForResponse(id: "3", in: output))
        #expect(!output.responseIDs().contains("1"))

        blocking.release.signal()
        #expect(dispatcher.waitForIdle(timeout: 3))
        #expect(output.responseIDs().contains("1"))
        let ids = output.responseIDs()
        #expect(ids.firstIndex(of: "2")! < ids.firstIndex(of: "1")!)
    }

    @Test func cancellationNotificationCancelsRunningToolCall() {
        let observation = CancelObservation()
        let started = DispatchSemaphore(value: 0)
        let handler = SuperAgentMCPHandler(
            ask: { _ in
                started.signal()
                while !Task.isCancelled {
                    Thread.sleep(forTimeInterval: 0.01)
                }
                observation.markCancelled()
                return HumanHelpClient.Result(error: "Cancelled while waiting for the human")
            },
            capture: { _ in ScreenResult.success(.object([:])) },
            ocr: { _ in ScreenResult.success(.object([:])) }
        )
        let output = MCPOutputBox()
        let dispatcher = MCPConcurrentDispatcher(handler: handler) { output.append($0) }

        dispatcher.receive(jsonLine([
            "jsonrpc": "2.0", "id": 7, "method": "tools/call",
            "params": ["name": "ask_human", "arguments": ["message": "Please click"]],
        ]))
        #expect(started.wait(timeout: .now() + 2) == .success)
        dispatcher.receive(jsonLine([
            "jsonrpc": "2.0", "method": "notifications/cancelled",
            "params": ["requestId": 7, "reason": "user cancelled"],
        ]))
        #expect(dispatcher.waitForIdle(timeout: 3))
        #expect(observation.wasCancelled)
        // The cancelled request still produces a tool result rather than hanging.
        #expect(output.responseIDs().contains("7"))
    }

    @Test func cancelAllUnblocksInFlightCalls() {
        let observation = CancelObservation()
        let started = DispatchSemaphore(value: 0)
        let handler = SuperAgentMCPHandler(
            ask: { _ in
                started.signal()
                while !Task.isCancelled {
                    Thread.sleep(forTimeInterval: 0.01)
                }
                observation.markCancelled()
                return HumanHelpClient.Result(error: "cancelled")
            },
            capture: { _ in ScreenResult.success(.object([:])) },
            ocr: { _ in ScreenResult.success(.object([:])) }
        )
        let dispatcher = MCPConcurrentDispatcher(handler: handler) { _ in }
        dispatcher.receive(jsonLine([
            "jsonrpc": "2.0", "id": "abc", "method": "tools/call",
            "params": ["name": "ask_human", "arguments": ["message": "hi"]],
        ]))
        #expect(started.wait(timeout: .now() + 2) == .success)
        dispatcher.cancelAll()
        #expect(dispatcher.waitForIdle(timeout: 3))
        #expect(observation.wasCancelled)
    }

    @Test func protocolVersionNegotiation() {
        let handler = SuperAgentMCPHandler(
            ask: { _ in HumanHelpClient.Result(error: "unused") },
            capture: { _ in ScreenResult.success(.object([:])) },
            ocr: { _ in ScreenResult.success(.object([:])) }
        )
        func initialize(version: String) -> String? {
            let data = jsonLine([
                "jsonrpc": "2.0", "id": 1, "method": "initialize",
                "params": ["protocolVersion": version],
            ])
            guard let line = handler.handle(line: data),
                  let response = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  let result = response["result"] as? [String: Any] else { return nil }
            return result["protocolVersion"] as? String
        }
        #expect(initialize(version: "2024-11-05") == "2024-11-05")
        #expect(initialize(version: "2025-06-18") == "2025-06-18")
        // Unknown/future versions negotiate down to the newest supported one.
        #expect(initialize(version: "2099-01-01") == SuperAgentMCPHandler.latestProtocolVersion)
    }
}
