import AgentHookKit
import AppCore
import Darwin
import Foundation
import Testing
@testable import IntegrationKit

@MainActor
private final class RecordingHandler: AgentHookHandling {
    var requests: [IPCRequest] = []
    var response: IPCResponse

    init(response: IPCResponse = IPCResponse(ok: true, need: "acquire", version: "handler")) {
        self.response = response
    }

    func handleHookRequest(_ request: IPCRequest) async -> IPCResponse {
        requests.append(request)
        return response
    }
}

@MainActor
private final class TestStack {
    let handler = RecordingHandler()
    let service: AgentIntegrationService
    let socketURL: URL

    init(registerHandler: Bool = true) {
        self.socketURL = URL(fileURLWithPath: "/tmp/ah-it-\(UUID().uuidString.prefix(8)).sock")
        self.service = AgentIntegrationService(socketURL: socketURL)
        if registerHandler {
            service.registerHandler(toolID: "keep-awake", handler: handler)
        }
    }
}

@MainActor
struct AgentIntegrationServiceTests {
    @Test func pingReturnsVersion() async {
        let stack = TestStack()
        let response = await stack.service.handle(IPCRequest.ping())
        #expect(response.ok)
        #expect(response.version == AppInfo.version)
    }

    @Test func showRequestInvokesCallback() async {
        let stack = TestStack()
        var calls = 0
        stack.service.onShowRequested = { calls += 1 }
        let response = await stack.service.handle(IPCRequest(op: "show"))
        #expect(response.ok)
        #expect(calls == 1)
        #expect(response.version == AppInfo.version)
    }

    @Test func badRequestAndVersionAreRejected() async {
        let stack = TestStack()
        let missingAgent = await stack.service.handle(IPCRequest(op: "event"))
        #expect(!missingAgent.ok)
        let missingEvent = await stack.service.handle(IPCRequest(op: "event", tool: "keep-awake", agent: "codex"))
        #expect(!missingEvent.ok)
        let unknownOp = await stack.service.handle(IPCRequest(op: "dance"))
        #expect(!unknownOp.ok)
        let wrongVersion = await stack.service.handle(IPCRequest(v: 2, op: "ping"))
        #expect(!wrongVersion.ok)
    }

    @Test func eventRoutesToToolHandler() async {
        let stack = TestStack()
        let request = IPCRequest(
            op: "event", tool: "keep-awake", agent: "codex", event: "UserPromptSubmit", session: "s1", pid: 100
        )
        let response = await stack.service.handle(request)
        #expect(response.ok)
        #expect(response.need == "acquire")
        #expect(response.version == "handler")
        #expect(stack.handler.requests == [request])
    }

    @Test func missingToolFallsBackToKeepAwake() async {
        let stack = TestStack()
        let request = IPCRequest(op: "event", tool: nil, agent: "codex", event: "UserPromptSubmit", session: "s1")
        let response = await stack.service.handle(request)
        #expect(response.need == "acquire")
        #expect(stack.handler.requests.count == 1)
        #expect(stack.handler.requests.first?.tool == nil)
    }

    @Test func unknownToolIsIgnoredWithoutCallingHandler() async {
        let stack = TestStack()
        let request = IPCRequest(op: "event", tool: "future-tool", agent: "codex", event: "UserPromptSubmit", session: "s1")
        let response = await stack.service.handle(request)
        #expect(response.ok)
        #expect(response.need == "none")
        #expect(stack.handler.requests.isEmpty)
    }

    @Test func eventWithoutRegisteredHandlerIsIgnored() async {
        let stack = TestStack(registerHandler: false)
        let request = IPCRequest(op: "event", tool: "keep-awake", agent: "codex", event: "UserPromptSubmit")
        let response = await stack.service.handle(request)
        #expect(response.ok)
        #expect(response.need == "none")
    }

    @Test func humanRequestsRouteToHumanToolHandler() async {
        let stack = TestStack()
        let humanHandler = RecordingHandler(
            response: IPCResponse(
                ok: true,
                version: AppInfo.version,
                humanHelp: HumanHelpStatus(id: "h1", state: .pending)
            )
        )
        stack.service.registerHandler(toolID: "human", handler: humanHandler)
        let request = IPCRequest(
            op: "human", tool: "human", action: "request",
            humanRequest: HumanHelpRequest(message: "Please click Continue")
        )
        let response = await stack.service.handle(request)
        #expect(response.ok)
        #expect(response.humanHelp?.id == "h1")
        #expect(humanHandler.requests == [request])

        // Missing tool defaults to the human tool for `op == "human"`.
        let poll = IPCRequest(op: "human", action: "status", requestID: "h1")
        let polled = await stack.service.handle(poll)
        #expect(polled.ok)
        #expect(humanHandler.requests.count == 2)
        #expect(humanHandler.requests.last == poll)
    }

    @Test func humanRequestWithoutHandlerFails() async {
        let stack = TestStack(registerHandler: false)
        let response = await stack.service.handle(IPCRequest(
            op: "human", action: "request", humanRequest: HumanHelpRequest(message: "hi")
        ))
        #expect(!response.ok)
        #expect(response.error != nil)
    }

    @Test func captureRequestsRouteToCaptureHandler() async {
        let stack = TestStack()
        let captureHandler = RecordingHandler(
            response: IPCResponse(
                ok: true,
                version: AppInfo.version,
                screen: .success(.object(["count": .number(3)]))
            )
        )
        stack.service.registerHandler(toolID: "screen-capture", handler: captureHandler)
        let request = IPCRequest(
            op: "capture",
            tool: "screen-capture",
            screen: ScreenRequest(action: "list_windows")
        )
        let response = await stack.service.handle(request)
        #expect(response.ok)
        #expect(response.screen?.ok == true)
        #expect(response.screen?.data?.objectValue?["count"]?.numberValue == 3)
        #expect(captureHandler.requests == [request])

        // Missing tool id defaults to the Screen Capture tool for `op == "capture"`.
        let defaultTool = IPCRequest(
            op: "capture",
            screen: ScreenRequest(action: "permissions")
        )
        let routed = await stack.service.handle(defaultTool)
        #expect(routed.ok)
        #expect(captureHandler.requests.count == 2)
        #expect(captureHandler.requests.last == defaultTool)
    }

    @Test func ocrRequestsRouteToOCRHandler() async {
        let stack = TestStack()
        let ocrHandler = RecordingHandler(
            response: IPCResponse(
                ok: true,
                version: AppInfo.version,
                screen: .success(.object(["text": .string("hello")]))
            )
        )
        stack.service.registerHandler(toolID: "ocr", handler: ocrHandler)
        let request = IPCRequest(
            op: "ocr",
            screen: ScreenRequest(action: "ocr_screen")
        )
        let response = await stack.service.handle(request)
        #expect(response.ok)
        #expect(response.screen?.data?.objectValue?["text"]?.stringValue == "hello")
        #expect(ocrHandler.requests.count == 1)
        #expect(ocrHandler.requests.first?.tool == nil)
    }

    @Test func worldFeedRequestsRouteToWorldFeedHandler() async {
        let stack = TestStack()
        let feedHandler = RecordingHandler(
            response: IPCResponse(
                ok: true,
                version: AppInfo.version,
                worldFeedMessage: WorldFeedMessage(
                    id: "w1", agent: "pi", message: "hi", kind: .info, createdAt: 1, expiresAt: 2
                )
            )
        )
        stack.service.registerHandler(toolID: "world-feed", handler: feedHandler)
        let request = IPCRequest(
            op: "world-feed",
            action: "post",
            worldFeed: WorldFeedPostRequest(message: "hi", agent: "pi")
        )
        let response = await stack.service.handle(request)
        #expect(response.ok)
        #expect(response.worldFeedMessage?.id == "w1")
        #expect(feedHandler.requests == [request])

        // Missing tool id defaults to the World Feed tool for `op == "world-feed"`.
        let defaultTool = IPCRequest(
            op: "world-feed", action: "post", worldFeed: WorldFeedPostRequest(message: "again")
        )
        let routed = await stack.service.handle(defaultTool)
        #expect(routed.ok)
        #expect(feedHandler.requests.count == 2)
        #expect(feedHandler.requests.last == defaultTool)
    }

    @Test func worldFeedRequestWithoutHandlerFails() async {
        let stack = TestStack(registerHandler: false)
        let response = await stack.service.handle(IPCRequest(
            op: "world-feed", action: "post", worldFeed: WorldFeedPostRequest(message: "hi")
        ))
        #expect(!response.ok)
        #expect(response.error != nil)
    }

    @Test func screenRequestWithoutHandlerFails() async {
        let stack = TestStack(registerHandler: false)
        let capture = await stack.service.handle(IPCRequest(
            op: "capture", screen: ScreenRequest(action: "list_windows")
        ))
        #expect(!capture.ok)
        #expect(capture.error != nil)
        let ocr = await stack.service.handle(IPCRequest(
            op: "ocr", screen: ScreenRequest(action: "ocr_screen")
        ))
        #expect(!ocr.ok)
        #expect(ocr.error != nil)
        // Browser / input control ops were removed.
        let removedBrowser = await stack.service.handle(IPCRequest(op: "browser"))
        #expect(!removedBrowser.ok)
        let removedControl = await stack.service.handle(IPCRequest(op: "control"))
        #expect(!removedControl.ok)
    }

}

@MainActor
struct AgentLeaseServerTests {
    @Test func socketServerDeliversRequestsToHandler() async throws {
        let path = "/tmp/ah-srv-\(UUID().uuidString.prefix(8)).sock"
        let server = AgentLeaseServer(socketURL: URL(fileURLWithPath: path)) { request in
            IPCResponse(ok: true, need: request.event == "Stop" ? "release" : "acquire", version: request.agent)
        }
        try server.start()
        defer { server.stop() }
        #expect(server.isRunning)

        let request = IPCRequest(op: "event", tool: "keep-awake", agent: "codex", event: "UserPromptSubmit", session: "s1")
        let result = await Task.detached {
            HookClient.send(request, to: URL(fileURLWithPath: path), timeoutMs: 2000)
        }.value
        #expect(result.response?.ok == true)
        #expect(result.response?.need == "acquire")
        #expect(result.response?.version == "codex")
    }

    @Test func endToEndHookEventRoutesToHandler() async throws {
        let stack = TestStack()
        stack.handler.response = IPCResponse(ok: true, need: "acquire", version: AppInfo.version)
        stack.service.start()
        defer { stack.service.stop() }
        #expect(stack.service.isListening)

        let begin = IPCRequest(
            op: "event", tool: "keep-awake", agent: "codex", event: "UserPromptSubmit", session: "socket-s1", pid: 77
        )
        let beginResult = await Task.detached {
            HookClient.send(begin, to: URL(fileURLWithPath: stack.socketURL.path), timeoutMs: 2000)
        }.value
        #expect(beginResult.response?.ok == true)
        #expect(beginResult.response?.need == "acquire")
        #expect(stack.handler.requests.count == 1)
        #expect(stack.handler.requests.first?.session == "socket-s1")

        let end = IPCRequest(
            op: "event", tool: "keep-awake", agent: "codex", event: "Stop", session: "socket-s1", pid: 77
        )
        stack.handler.response = IPCResponse(ok: true, need: "release", version: AppInfo.version)
        let endResult = await Task.detached {
            HookClient.send(end, to: URL(fileURLWithPath: stack.socketURL.path), timeoutMs: 2000)
        }.value
        #expect(endResult.response?.need == "release")
        #expect(stack.handler.requests.count == 2)
    }

    @Test func secondServerOnSameSocketIsRejected() throws {
        let path = "/tmp/ah-srv-dup-\(UUID().uuidString.prefix(8)).sock"
        let url = URL(fileURLWithPath: path)
        let first = AgentLeaseServer(socketURL: url) { _ in IPCResponse(ok: true) }
        try first.start()
        defer { first.stop() }
        let second = AgentLeaseServer(socketURL: url) { _ in IPCResponse(ok: true) }
        #expect(throws: AgentLeaseServer.ServerError.alreadyRunning) {
            try second.start()
        }
    }

    @Test func slowHandlerDoesNotBlockOtherConnections() async throws {
        let path = "/tmp/ah-srv-slow-\(UUID().uuidString.prefix(8)).sock"
        let url = URL(fileURLWithPath: path)
        let server = AgentLeaseServer(socketURL: url) { request in
            if request.session == "slow" {
                try? await Task.sleep(for: .milliseconds(600))
            }
            return IPCResponse(ok: true, need: request.session ?? "")
        }
        try server.start()
        defer { server.stop() }

        let slow = Task.detached {
            HookClient.send(
                IPCRequest(op: "event", agent: "codex", event: "UserPromptSubmit", session: "slow"),
                to: url,
                timeoutMs: 3000
            )
        }
        try await Task.sleep(for: .milliseconds(80))

        let started = Date()
        let fast = await Task.detached {
            HookClient.send(
                IPCRequest(op: "event", agent: "codex", event: "PreToolUse", session: "fast"),
                to: url,
                timeoutMs: 3000
            )
        }.value
        let elapsed = Date().timeIntervalSince(started)
        #expect(fast.response?.need == "fast")
        #expect(elapsed < 0.4, "fast request must not wait for the slow handler")

        let slowResult = await slow.value
        #expect(slowResult.response?.need == "slow")
    }

    @Test func serverAttachesPeerPIDToRequest() async throws {
        let path = "/tmp/ah-srv-peer-\(UUID().uuidString.prefix(8)).sock"
        let url = URL(fileURLWithPath: path)
        let captured = CapturedRequestBox()
        let server = AgentLeaseServer(socketURL: url) { request in
            captured.set(request)
            return IPCResponse(ok: true)
        }
        try server.start()
        defer { server.stop() }

        let result = await Task.detached {
            HookClient.send(IPCRequest.ping(), to: url, timeoutMs: 2000)
        }.value
        #expect(result.response?.ok == true)
        #expect(captured.request?.peerPID == getpid())
    }

    @Test func invalidJSONReceivesBadRequestResponse() async throws {
        let path = "/tmp/ah-srv-bad-\(UUID().uuidString.prefix(8)).sock"
        let url = URL(fileURLWithPath: path)
        let server = AgentLeaseServer(socketURL: url) { _ in IPCResponse(ok: true) }
        try server.start()
        defer { server.stop() }

        let result = await Task.detached { () -> IPCResponse? in
            let fd = socket(AF_UNIX, SOCK_STREAM, 0)
            guard fd >= 0, let address = UnixSocketAddress(path: path) else { return nil }
            defer { close(fd) }
            guard address.withSockaddr({ connect(fd, $0, $1) }) == 0 else { return nil }
            _ = SocketIO.writeAll(fd: fd, data: Data("not json\n".utf8))
            guard let line = SocketIO.readLine(fd: fd, timeoutMs: 2000, maxBytes: 4096) else { return nil }
            return IPCCodec.decode(IPCResponse.self, from: line)
        }.value
        #expect(result?.ok == false)
        #expect(result?.error == "bad request")
    }
}

private final class CapturedRequestBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: IPCRequest?

    var request: IPCRequest? {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func set(_ request: IPCRequest) {
        lock.lock()
        value = request
        lock.unlock()
    }
}

private final class CancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false

    var value: Bool {
        lock.lock()
        defer { lock.unlock() }
        return flag
    }

    func set() {
        lock.lock()
        flag = true
        lock.unlock()
    }
}

private final class HumanCancelRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var cancels = 0

    var cancelCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return cancels
    }

    func recordCancel() {
        lock.lock()
        cancels += 1
        lock.unlock()
    }
}

struct WorldFeedClientTests {
    @Test func postsUpdateOverSocketAndReturnsPostedMessage() async throws {
        let path = "/tmp/ah-wf-\(UUID().uuidString.prefix(8)).sock"
        let url = URL(fileURLWithPath: path)
        let captured = CapturedRequestBox()
        let server = AgentLeaseServer(socketURL: url) { request in
            captured.set(request)
            guard let post = request.worldFeed else {
                return IPCResponse(ok: false, error: "missing world feed request")
            }
            return IPCResponse(
                ok: true,
                worldFeedMessage: WorldFeedMessage(
                    id: "posted-1",
                    agent: post.agent ?? "agent",
                    title: post.title,
                    message: post.message,
                    progress: post.progress,
                    kind: post.kind ?? .info,
                    createdAt: 100,
                    expiresAt: 120
                )
            )
        }
        try server.start()
        defer { server.stop() }

        let result = await Task.detached {
            WorldFeedClient.post(
                WorldFeedPostRequest(
                    message: "  Stage done  ",
                    title: "Stage",
                    progress: 50,
                    kind: .success,
                    ttlSeconds: 10
                ),
                agent: "pi",
                launchIfNeeded: false,
                candidateURLs: [url]
            )
        }.value
        #expect(result.error == nil)
        #expect(result.message?.id == "posted-1")
        #expect(result.message?.message == "Stage done")
        let request = captured.request
        #expect(request?.op == "world-feed")
        #expect(request?.tool == "world-feed")
        #expect(request?.action == "post")
        #expect(request?.worldFeed?.agent == "pi")
        #expect(request?.worldFeed?.message == "Stage done")
        #expect(request?.worldFeed?.title == "Stage")
        #expect(request?.worldFeed?.progress == 50)
        #expect(request?.worldFeed?.kind == .success)
        #expect(request?.worldFeed?.ttlSeconds == 10)
    }
}

struct HumanHelpClientCancellationTests {
    @Test func cancelledAskWithdrawsPendingRequest() async throws {
        let path = "/tmp/ah-human-cancel-\(UUID().uuidString.prefix(8)).sock"
        let url = URL(fileURLWithPath: path)
        let recorder = HumanCancelRecorder()
        let server = AgentLeaseServer(socketURL: url) { request in
            switch request.action {
            case "request":
                return IPCResponse(
                    ok: true,
                    humanHelp: HumanHelpStatus(
                        id: "req-1",
                        state: .pending,
                        request: request.humanRequest
                    )
                )
            case "status":
                return IPCResponse(
                    ok: true,
                    humanHelp: HumanHelpStatus(id: request.requestID ?? "", state: .pending)
                )
            case "cancel":
                recorder.recordCancel()
                return IPCResponse(
                    ok: true,
                    humanHelp: HumanHelpStatus(id: request.requestID ?? "", state: .cancelled)
                )
            default:
                return IPCResponse(ok: false, error: "bad action")
            }
        }
        try server.start()
        defer { server.stop() }

        let cancelled = CancelFlag()
        let cancelTask = Task.detached {
            try? await Task.sleep(for: .milliseconds(180))
            cancelled.set()
        }
        let result = await Task.detached {
            HumanHelpClient.ask(
                HumanHelpRequest(message: "Please click", timeout: 30),
                launchIfNeeded: false,
                pollIntervalMs: 20,
                candidateURLs: [url],
                isCancelled: { cancelled.value }
            )
        }.value
        _ = await cancelTask.value
        #expect(result.status?.state == .cancelled)
        #expect(result.error == nil)
        #expect(recorder.cancelCount == 1)
    }
}

@MainActor
struct InstanceDetectionTests {
    @Test func secondServiceDetectsRunningInstance() {
        let stack = TestStack()
        stack.service.start()
        defer { stack.service.stop() }
        #expect(stack.service.isListening)
        #expect(!stack.service.anotherInstanceRunning)

        let second = AgentIntegrationService(socketURL: stack.socketURL)
        second.start()
        #expect(second.anotherInstanceRunning)
        #expect(!second.isListening)
        #expect(second.serverError != nil)
        second.stop()
        #expect(stack.service.isListening, "the original instance must keep listening")
    }
}
