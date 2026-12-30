import CoreFoundation
import Foundation

/// Concurrent request dispatcher for the stdio MCP server.
///
/// Fast control methods (`initialize`, `tools/list`, `ping`, …) are answered
/// inline on the reader thread, while every `tools/call` runs in its own task.
/// That keeps a long `ask_human` wait from blocking other tool calls, and lets
/// `notifications/cancelled` cancel the matching in-flight request.
public final class MCPConcurrentDispatcher: @unchecked Sendable {
    public typealias Writer = @Sendable (Data) -> Void

    private struct RunningTask {
        let token: UUID
        let task: Task<Void, Never>
    }

    private let handler: SuperAgentMCPHandler
    private let write: Writer
    private let condition = NSCondition()
    private var tasks: [String: RunningTask] = [:]
    private var activeCount = 0

    public init(handler: SuperAgentMCPHandler, write: @escaping Writer) {
        self.handler = handler
        self.write = write
    }

    /// Feeds one newline-delimited JSON-RPC line. Never blocks on a tool call.
    public func receive(_ line: Data) {
        let trimmed = line.split(separator: 0x0A, maxSplits: 1, omittingEmptySubsequences: true)
            .first.map { Data($0) } ?? line
        guard !trimmed.isEmpty else { return }

        guard let object = try? JSONSerialization.jsonObject(with: trimmed) as? [String: Any],
              let method = object["method"] as? String else {
            // Let the handler produce parse / invalid-request responses.
            if let response = handler.handle(line: line) { write(response) }
            return
        }

        let id = object["id"]
        let hasID = !(id is NSNull) && id != nil

        if method == "notifications/cancelled" {
            if let params = object["params"] as? [String: Any],
               let requestID = params["requestId"] {
                cancel(requestID: requestID)
            }
            return
        }

        if method == "tools/call", hasID, let id {
            let key = Self.key(for: id)
            let token = UUID()
            let handler = self.handler
            condition.lock()
            // Holding the condition while creating/registering the task closes
            // the race where a fast tool finishes before it is added to `tasks`.
            let task = Task.detached(priority: .userInitiated) { [handler] in
                let response = handler.handle(line: line)
                self.finish(key: key, token: token, response: response)
            }
            let previous = tasks.updateValue(RunningTask(token: token, task: task), forKey: key)
            activeCount += 1
            condition.unlock()
            previous?.task.cancel()
            return
        }

        if let response = handler.handle(line: line) {
            write(response)
        }
    }

    /// Cancels the in-flight `tools/call` with the matching JSON-RPC id.
    public func cancel(requestID: Any) {
        let key = Self.key(for: requestID)
        condition.lock()
        let task = tasks[key]?.task
        condition.unlock()
        task?.cancel()
    }

    /// Cancels every in-flight tool call (used on stdin EOF / shutdown).
    public func cancelAll() {
        condition.lock()
        let all = tasks.values.map(\.task)
        condition.unlock()
        for task in all { task.cancel() }
    }

    /// Waits up to `timeout` seconds for in-flight tool calls to finish.
    @discardableResult
    public func waitForIdle(timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        condition.lock()
        defer { condition.unlock() }
        while activeCount > 0 {
            if !condition.wait(until: deadline) { break }
        }
        return activeCount == 0
    }

    private func finish(key: String, token: UUID, response: Data?) {
        condition.lock()
        if tasks[key]?.token == token {
            tasks.removeValue(forKey: key)
        }
        activeCount = max(0, activeCount - 1)
        if activeCount == 0 { condition.broadcast() }
        condition.unlock()
        if let response { write(response) }
    }

    static func key(for id: Any) -> String {
        if let string = id as? String { return "s:\(string)" }
        if let number = id as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                return "b:\(number.boolValue)"
            }
            let double = number.doubleValue
            if double.isFinite, double == double.rounded(), abs(double) <= 9_007_199_254_740_992 {
                return "n:\(Int64(double))"
            }
            return "d:\(double)"
        }
        return "o:\(id)"
    }
}
