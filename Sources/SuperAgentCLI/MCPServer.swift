import AgentHookKit
import Darwin
import Foundation

/// Runs the MCP server over stdio (newline-delimited JSON-RPC 2.0). Only
/// protocol messages go to stdout; never print logs there.
///
/// Requests are dispatched through `MCPConcurrentDispatcher` so a long-running
/// `ask_human` wait never blocks other tool calls or cancellation notifications.
enum MCPServer {
    static func run() -> Int32 {
        signal(SIGPIPE, SIG_IGN)
        let handler = SuperAgentMCPHandler()
        let writeLock = NSLock()
        let dispatcher = MCPConcurrentDispatcher(handler: handler) { data in
            writeLock.lock()
            FileHandle.standardOutput.write(data)
            writeLock.unlock()
        }
        while let line = readLine(strippingNewline: true) {
            if line.isEmpty { continue }
            guard let data = line.data(using: .utf8) else { continue }
            dispatcher.receive(data)
        }
        // stdin closed: ask in-flight ask_human calls to withdraw their pending
        // cards, and give them a moment to report back before exiting.
        dispatcher.cancelAll()
        _ = dispatcher.waitForIdle(timeout: 1.5)
        return 0
    }
}
