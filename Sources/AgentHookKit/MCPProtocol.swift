import AppCore
import CoreFoundation
import Foundation

/// Minimal MCP (Model Context Protocol) stdio server handler exposing
/// `ask_human` plus the standalone Screen Capture, OCR and image-resize tools.
/// Newline-delimited JSON-RPC 2.0 on stdin/stdout.
///
/// The handler is transport-independent so it can be unit-tested: feed it one
/// line and inspect the response line.
public final class SuperAgentMCPHandler: @unchecked Sendable {
    public typealias AskHandler = (HumanHelpRequest) -> HumanHelpClient.Result
    public typealias CaptureHandler = (ScreenRequest) -> ScreenResult
    public typealias OCRHandler = (ScreenRequest) -> ScreenResult
    public typealias ReportHandler = (WorldFeedPostRequest) -> WorldFeedClient.Result

    /// Protocol versions this server accepts; if a client asks for an unknown
    /// version we negotiate down to the newest one we implement instead of
    /// echoing an unsupported string back.
    public static let supportedProtocolVersions = ["2024-11-05", "2025-03-26", "2025-06-18"]
    public static let latestProtocolVersion = "2025-06-18"

    private let ask: AskHandler
    private let capture: CaptureHandler
    private let ocr: OCRHandler
    private let report: ReportHandler
    /// Fallback session label for this MCP server process so parallel agent
    /// sessions/processes remain distinguishable even without an explicit
    /// `session` argument.
    private let fallbackSessionTag: String
    /// `tools/call` may run concurrently on separate tasks, so session state is
    /// guarded by a lock.
    private let stateLock = NSLock()
    private var clientName: String?
    private var protocolVersion = "2024-11-05"
    /// Cached Screen Recording availability for this MCP session. `nil` means
    /// unknown; once false, capture/OCR tools are short-circuited locally so
    /// the agent stops retrying them until a later `permissions` check passes.
    private var screenRecordingAvailable: Bool?

    private static let screenRecordingTools: [String] = [
        "capture_screen", "capture_window", "capture_region", "capture_sequence",
        "ocr_screen", "ocr_window", "ocr_region", "find_text",
    ]

    private static let maxInlineImageBytes = 6 * 1024 * 1024

    private static let screenRecordingGuidance = """
    Screen Recording is unavailable. Temporarily stop calling capture_screen/capture_window/capture_region/capture_sequence/ocr_screen/ocr_window/ocr_region/find_text and do not retry them. list_windows, screen_info, pick_region, permissions, ask_human, image_resize and compare_images remain available. Only use the capture/OCR tools again after the user grants Screen Recording and permissions reports screen_recording=true.
    """

    public init(
        ask: @escaping AskHandler = { HumanHelpClient.ask($0, isCancelled: { Task.isCancelled }) },
        capture: @escaping CaptureHandler = { ScreenClient.perform($0) },
        ocr: @escaping OCRHandler = { ScreenClient.perform($0) },
        report: @escaping ReportHandler = { WorldFeedClient.post($0) }
    ) {
        self.ask = ask
        self.capture = capture
        self.ocr = ocr
        self.report = report
        self.fallbackSessionTag = WorldFeedSessionTag.tag(forPID: ProcessInfo.processInfo.processIdentifier)
    }

    public static let toolName = "ask_human"
    public static let reportProgressToolName = "report_progress"

    public static let reportProgressDescription = """
    Post a short progress update to the Super Agent bottom-left "world feed" overlay next to the Dock (display-only compact text; the human cannot reply here). \
    Use it once at the end of each complete stage or milestone of a multi-step task, plus a final summary when the task is done. \
    Keep each message concise (what was done / what is next) and do not call it for every small tool step or while merely thinking. \
    If several sessions/tasks may run concurrently, pass a short stable `session` label (e.g. the task or branch name) so the human can tell them apart.
    """

    public static var reportProgressInputSchema: [String: Any] {
        [
            "type": "object",
            "properties": [
                "message": [
                    "type": "string",
                    "description": "Progress update shown to the human (one per completed stage; keep it short).",
                ],
                "title": [
                    "type": "string",
                    "description": "Optional short stage/task title.",
                ],
                "progress": [
                    "type": "number",
                    "description": "Optional completion percentage 0-100.",
                ],
                "kind": [
                    "type": "string",
                    "enum": WorldFeedKind.allCases.map(\.rawValue),
                    "description": "Message style: info (default), progress, success, warning, error.",
                ],
                "ttl_seconds": [
                    "type": "number",
                    "description": "How long the bubble stays on screen (3-120s; default 20s or the app setting).",
                ],
                "agent": [
                    "type": "string",
                    "description": "Optional displayed agent name override.",
                ],
                "session": [
                    "type": "string",
                    "description": "Optional short, stable session/task label (≤32 chars) to distinguish concurrent sessions of the same agent.",
                ],
            ],
            "required": ["message"],
        ]
    }

    public static var reportProgressTool: [String: Any] {
        [
            "name": reportProgressToolName,
            "description": reportProgressDescription,
            "inputSchema": reportProgressInputSchema,
        ]
    }

    public static let toolDescription = """
    Ask the human for hands-on help (click, verify, inspect UI) via a floating guidance card at a screen-point target (x/y, optional width/height top-left origin; use pixel_to_point from captures for image pixels). \
    Give concrete instructions in the human's language. Waits for Done/Cancel. Returns JSON: {"status":"completed"|"cancelled"|"timedOut","request_id":"…","human_note":"…"}.
    """

    public static var toolInputSchema: [String: Any] {
        [
            "type": "object",
            "properties": [
                "message": [
                    "type": "string",
                    "description": "What the human should do, written clearly in their language.",
                ],
                "title": [
                    "type": "string",
                    "description": "Optional short card title (defaults to a localized 'Help needed').",
                ],
                "steps": [
                    "type": "array",
                    "description": "Optional ordered steps shown as a numbered list on the card.",
                    "items": ["type": "string"],
                ],
                "x": [
                    "type": "number",
                    "description": "Target X in screen points, top-left origin of the primary display.",
                ],
                "y": [
                    "type": "number",
                    "description": "Target Y in screen points, top-left origin of the primary display.",
                ],
                "width": [
                    "type": "number",
                    "description": "Optional target region width in screen points (with x, y).",
                ],
                "height": [
                    "type": "number",
                    "description": "Optional target region height in screen points (with x, y).",
                ],
                "timeout_seconds": [
                    "type": "number",
                    "description": "How long to wait for the human (default 900, min 3, max 7200).",
                ],
            ],
            "required": ["message"],
        ]
    }

    /// Handles one JSON-RPC line. Returns the response line (with trailing
    /// newline), or `nil` for notifications / empty input.
    public func handle(line: Data) -> Data? {
        let trimmed = line.split(separator: 0x0A, maxSplits: 1, omittingEmptySubsequences: true).first ?? line
        guard !trimmed.isEmpty else { return nil }
        guard let object = try? JSONSerialization.jsonObject(with: Data(trimmed)) as? [String: Any] else {
            return encodeError(id: NSNull(), code: -32700, message: "Parse error")
        }
        let hasID = !(object["id"] is NSNull) && object["id"] != nil
        let id = object["id"] ?? NSNull()
        guard let method = object["method"] as? String else {
            return hasID ? encodeError(id: id, code: -32600, message: "Invalid Request") : nil
        }
        let params = object["params"] as? [String: Any] ?? [:]

        switch method {
        case "initialize":
            let requested = params["protocolVersion"] as? String ?? "2024-11-05"
            let negotiated = Self.supportedProtocolVersions.contains(requested)
                ? requested
                : Self.latestProtocolVersion
            stateLock.withLock {
                protocolVersion = negotiated
                if let clientInfo = params["clientInfo"] as? [String: Any],
                   let name = clientInfo["name"] as? String, !name.isEmpty {
                    clientName = String(name.prefix(64))
                }
            }
            let result: [String: Any] = [
                "protocolVersion": negotiated,
                "capabilities": ["tools": ["listChanged": false]],
                "serverInfo": [
                    "name": CLIPaths.mcpServerName,
                    "version": AppInfo.version,
                ],
                "instructions": "Use ask_human when you need the human to click, verify, or test something on screen. For multi-step tasks, call report_progress once at the end of each complete stage or milestone (and a final summary when done) so the human can follow your progress in the bottom-left world-feed overlay; keep updates concise and do not report every tiny step. If several sessions/tasks may run concurrently, pass a short stable `session` label (e.g. task or branch name) to report_progress so the human can tell them apart. Screen tools: call permissions before using capture_*/ocr_* tools and check screen_recording. If screen_recording=false (or any capture/OCR call reports permission_unavailable), the capture/OCR tools are temporarily unavailable: do not call or retry them until the user grants Screen Recording and a later permissions call returns screen_recording=true; list_windows, screen_info, ask_human and image_resize still work. Otherwise start with list_windows / screen_info; read screen text with ocr_window / ocr_screen / ocr_region first (plain text, capped at max_chars; boxes=true only when coordinates are needed); use capture_* (default tier m JPEG, pixel_to_point for coordinates) only for visual layout/icons or verification; pass inline=true to also receive the captured image as an inline content block. find_text searches OCR lines for a label and returns only matching lines with boxes. pick_region lets the human drag-select a reusable region. capture_sequence captures the same region repeatedly and returns one comparison sheet; compare_images locally combines existing images into a grid or diff heatmap sheet (first image is the baseline). image_resize scales/transcodes local images (default tier m JPEG). This server does not control mouse/keyboard or browsers; for those use external open-source tools (see docs/open-source-tools.md).",
            ]
            return encodeResult(id: id, result: result)

        case "notifications/initialized", "notifications/cancelled", "notifications/progress",
             "notifications/roots/list_changed":
            return nil

        case "ping":
            return hasID ? encodeResult(id: id, result: [:]) : nil

        case "tools/list":
            let askHuman: [String: Any] = [
                "name": Self.toolName,
                "description": Self.toolDescription,
                "inputSchema": Self.toolInputSchema,
            ]
            let screenTools = (
                MCPCaptureToolCatalog.tools
                    + MCPOCRToolCatalog.tools
                    + MCPFindTextCatalog.tools
                    + MCPCaptureSequenceTool.tools
            ).map(annotatingAvailability)
            return encodeResult(id: id, result: [
                "tools": [askHuman, Self.reportProgressTool]
                    + screenTools
                    + MCPImageToolCatalog.tools
                    + MCPCompareToolCatalog.tools,
            ])

        case "tools/call":
            guard hasID else { return nil }
            return handleToolCall(id: id, params: params)

        default:
            guard hasID else { return nil }
            return encodeError(id: id, code: -32601, message: "Method not found: \(method)")
        }
    }

    private func handleToolCall(id: Any, params: [String: Any]) -> Data? {
        guard let name = params["name"] as? String else {
            return encodeError(id: id, code: -32602, message: "Missing tool name")
        }
        let args = params["arguments"] as? [String: Any] ?? [:]
        if name == Self.reportProgressToolName {
            return handleReportProgressCall(id: id, args: args)
        }
        if MCPCaptureToolCatalog.isCaptureTool(name) {
            return handleScreenToolCall(id: id, name: name, args: args, isCapture: true)
        }
        if MCPOCRToolCatalog.isOCRTool(name) {
            return handleScreenToolCall(id: id, name: name, args: args, isCapture: false)
        }
        if name == MCPFindTextCatalog.toolName {
            return handleFindTextCall(id: id, args: args)
        }
        if name == MCPCaptureSequenceTool.toolName {
            return handleCaptureSequenceCall(id: id, args: args)
        }
        if name == MCPCompareToolCatalog.toolName {
            switch MCPCompareToolCatalog.perform(arguments: args) {
            case .success(let data):
                let structured = data.objectValue?.mapValues { $0.toAny() }
                return encodeToolResult(id: id, text: data.jsonText(), isError: false, structured: structured)
            case .failure(let error):
                return encodeToolResult(id: id, text: "Error: \(error.message)", isError: true)
            }
        }
        if name == MCPImageToolCatalog.toolName {
            switch MCPImageToolCatalog.perform(arguments: args) {
            case .success(let data):
                let structured = data.objectValue?.mapValues { $0.toAny() }
                return encodeToolResult(id: id, text: data.jsonText(), isError: false, structured: structured)
            case .failure(let error):
                return encodeToolResult(id: id, text: "Error: \(error.message)", isError: true)
            }
        }
        guard name == Self.toolName else {
            return encodeError(id: id, code: -32602, message: "Unknown tool: \(name)")
        }
        guard let rawMessage = args["message"] as? String,
              !rawMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return encodeToolResult(id: id, text: "Error: 'message' is required.", isError: true)
        }

        var steps: [String] = []
        if let array = args["steps"] as? [Any] {
            steps = array.compactMap { $0 as? String }
        } else if let string = args["steps"] as? String {
            steps = string.split(whereSeparator: \.isNewline).map(String.init)
        }

        var anchor: HumanHelpAnchor?
        if let x = number(args["x"]), let y = number(args["y"]) {
            anchor = HumanHelpAnchor(
                x: x,
                y: y,
                width: number(args["width"]),
                height: number(args["height"])
            )
        }
        let request = HumanHelpRequest(
            title: args["title"] as? String,
            message: rawMessage,
            steps: steps,
            anchor: anchor,
            timeout: number(args["timeout_seconds"]),
            agent: currentClientName() ?? (args["agent"] as? String) ?? "mcp"
        )
        guard let normalized = request.normalized() else {
            return encodeToolResult(id: id, text: "Error: 'message' is required.", isError: true)
        }

        let result = ask(normalized)
        if let status = result.status {
            var payload: [String: Any] = [
                "status": status.state.rawValue,
                "request_id": status.id,
            ]
            if let note = status.note, !note.isEmpty {
                payload["human_note"] = note
            }
            let text = jsonString(payload) ?? "{\"status\":\"\(status.state.rawValue)\"}"
            return encodeToolResult(id: id, text: text, isError: false, structured: payload)
        }
        return encodeToolResult(
            id: id,
            text: "Error: \(result.error ?? "Could not reach Super Agent")",
            isError: true
        )
    }

    private func handleScreenToolCall(
        id: Any,
        name: String,
        args: [String: Any],
        isCapture: Bool
    ) -> Data? {
        let requiresPermission = Self.screenRecordingTools.contains(name)
        if requiresPermission, cachedScreenRecordingAvailable() == false {
            return encodePermissionUnavailable(id: id, tool: name, underlyingError: nil)
        }

        let request: ScreenRequest
        let result: ScreenResult
        if isCapture {
            switch MCPCaptureToolCatalog.makeRequest(name: name, arguments: args) {
            case .success(let value): request = value
            case .failure(let error):
                return encodeToolResult(id: id, text: "Error: \(error.message)", isError: true)
            }
            result = capture(request)
        } else {
            switch MCPOCRToolCatalog.makeRequest(name: name, arguments: args) {
            case .success(let value): request = value
            case .failure(let error):
                return encodeToolResult(id: id, text: "Error: \(error.message)", isError: true)
            }
            result = ocr(request)
        }
        if result.ok {
            if name == "permissions",
               let granted = result.data?.objectValue?["screen_recording"]?.boolValue {
                setScreenRecordingAvailable(granted)
                let data = annotatedPermissionData(result.data ?? .object([:]), granted: granted)
                let structured = data.objectValue?.mapValues { $0.toAny() }
                return encodeToolResult(
                    id: id,
                    text: data.jsonText(),
                    isError: false,
                    structured: structured
                )
            }
            if requiresPermission {
                setScreenRecordingAvailable(true)
            }
            let data = result.data ?? .object([:])
            let structured = data.objectValue?.mapValues { $0.toAny() }
            return encodeToolResult(
                id: id,
                text: data.jsonText(),
                isError: false,
                structured: structured,
                inlineImage: Self.inlineImage(for: request, data: data)
            )
        }
        if requiresPermission || name == "permissions",
           Self.isScreenRecordingPermissionError(result.error) {
            setScreenRecordingAvailable(false)
            return encodePermissionUnavailable(id: id, tool: name, underlyingError: result.error)
        }
        return encodeToolResult(
            id: id,
            text: "Error: \(result.error ?? "Screen request failed")",
            isError: true
        )
    }

    private func handleFindTextCall(id: Any, args: [String: Any]) -> Data? {
        if cachedScreenRecordingAvailable() == false {
            return encodePermissionUnavailable(id: id, tool: MCPFindTextCatalog.toolName, underlyingError: nil)
        }
        let request: MCPFindTextRequest
        switch MCPFindTextCatalog.makeRequest(arguments: args) {
        case .failure(let error):
            return encodeToolResult(id: id, text: "Error: \(error.message)", isError: true)
        case .success(let value):
            request = value
        }
        let result = ocr(request.screen)
        if result.ok, let filtered = MCPFindTextCatalog.filter(
            data: result.data,
            query: request.query,
            caseSensitive: request.caseSensitive,
            maxMatches: request.maxMatches
        ) {
            setScreenRecordingAvailable(true)
            let structured = filtered.objectValue?.mapValues { $0.toAny() }
            return encodeToolResult(id: id, text: filtered.jsonText(), isError: false, structured: structured)
        }
        if Self.isScreenRecordingPermissionError(result.error) {
            setScreenRecordingAvailable(false)
            return encodePermissionUnavailable(id: id, tool: MCPFindTextCatalog.toolName, underlyingError: result.error)
        }
        return encodeToolResult(
            id: id,
            text: "Error: \(result.error ?? "OCR returned no line boxes to search")",
            isError: true
        )
    }

    private func handleReportProgressCall(id: Any, args: [String: Any]) -> Data? {
        guard let rawMessage = args["message"] as? String,
              !rawMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return encodeToolResult(id: id, text: "Error: 'message' is required.", isError: true)
        }
        do {
            let title = try MCPArgumentParsing.optionalString(args, "title")
            let agentArg = try MCPArgumentParsing.optionalString(args, "agent")
            let sessionArg = try MCPArgumentParsing.optionalString(args, "session")
            let progress = try MCPArgumentParsing.optionalDouble(args, "progress")
            let ttl = try MCPArgumentParsing.optionalDouble(args, "ttl_seconds")
            let kindArg = try MCPArgumentParsing.optionalString(args, "kind")
            var kind: WorldFeedKind = .info
            if let kindArg, !kindArg.isEmpty {
                let normalized = kindArg.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                guard let parsed = WorldFeedKind(rawValue: normalized) else {
                    return encodeToolResult(
                        id: id,
                        text: "Error: 'kind' must be one of info, progress, success, warning, error.",
                        isError: true
                    )
                }
                kind = parsed
            }
            if let progress, !(0...100).contains(progress) {
                return encodeToolResult(id: id, text: "Error: 'progress' must be between 0 and 100.", isError: true)
            }
            if let ttl,
               !(WorldFeedDefaults.minimumTTL...WorldFeedDefaults.maximumTTL).contains(ttl) {
                return encodeToolResult(id: id, text: "Error: 'ttl_seconds' must be between 3 and 120.", isError: true)
            }
            let trimmedSession = sessionArg?.trimmingCharacters(in: .whitespacesAndNewlines)
            let session = (trimmedSession?.isEmpty == false) ? trimmedSession : fallbackSessionTag
            guard let request = WorldFeedPostRequest(
                message: rawMessage,
                title: title,
                agent: currentClientName() ?? agentArg ?? "mcp",
                session: session,
                progress: progress,
                kind: kind,
                ttlSeconds: ttl
            ).normalized() else {
                return encodeToolResult(id: id, text: "Error: 'message' is required.", isError: true)
            }
            let result = report(request)
            if let posted = result.message {
                let payload: [String: Any] = [
                    "ok": true,
                    "id": posted.id,
                    "agent": posted.agent,
                    "session": posted.session ?? "",
                    "kind": posted.kind.rawValue,
                    "expires_at": posted.expiresAt,
                ]
                let text = jsonString(payload) ?? "{\"ok\":true}"
                return encodeToolResult(id: id, text: text, isError: false, structured: payload)
            }
            return encodeToolResult(
                id: id,
                text: "Error: \(result.error ?? "Could not post progress update")",
                isError: true
            )
        } catch let error as MCPScreenRequestError {
            return encodeToolResult(id: id, text: "Error: \(error.message)", isError: true)
        } catch {
            return encodeToolResult(id: id, text: "Error: \(error.localizedDescription)", isError: true)
        }
    }

    private func handleCaptureSequenceCall(id: Any, args: [String: Any]) -> Data? {
        if cachedScreenRecordingAvailable() == false {
            return encodePermissionUnavailable(id: id, tool: MCPCaptureSequenceTool.toolName, underlyingError: nil)
        }
        switch MCPCaptureSequenceTool.perform(arguments: args, capture: capture) {
        case .success(let data):
            setScreenRecordingAvailable(true)
            let structured = data.objectValue?.mapValues { $0.toAny() }
            return encodeToolResult(id: id, text: data.jsonText(), isError: false, structured: structured)
        case .failure(let error):
            if Self.isScreenRecordingPermissionError(error.message) {
                setScreenRecordingAvailable(false)
                return encodePermissionUnavailable(
                    id: id,
                    tool: MCPCaptureSequenceTool.toolName,
                    underlyingError: error.message
                )
            }
            return encodeToolResult(id: id, text: "Error: \(error.message)", isError: true)
        }
    }

    private static func inlineImage(for request: ScreenRequest, data: JSONValue) -> (mimeType: String, data: Data)? {
        guard request.inlineImage == true,
              let path = data.objectValue?["path"]?.stringValue,
              let imageData = try? Data(contentsOf: URL(fileURLWithPath: path)),
              imageData.count <= maxInlineImageBytes else { return nil }
        let format = (data.objectValue?["format"]?.stringValue ?? request.format ?? "jpeg").lowercased()
        let mimeType = (format == "png" || path.lowercased().hasSuffix(".png")) ? "image/png" : "image/jpeg"
        return (mimeType, imageData)
    }

    // MARK: Screen Recording permission gate

    private static func isScreenRecordingPermissionError(_ message: String?) -> Bool {
        guard let message else { return false }
        let lower = message.lowercased()
        return lower.contains("screen recording")
            && (lower.contains("permission") || lower.contains("not granted") || lower.contains("unavailable"))
    }

    private func annotatedPermissionData(_ data: JSONValue, granted: Bool) -> JSONValue {
        var object = data.objectValue ?? [:]
        object["unavailable_permissions"] = granted
            ? .array([])
            : .array([.string("screen_recording")])
        object["disabled_tools"] = granted
            ? .array([])
            : .array(Self.screenRecordingTools.map { .string($0) })
        if !granted {
            object["guidance"] = .string(Self.screenRecordingGuidance)
        }
        return .object(object)
    }

    private func annotatingAvailability(_ tool: [String: Any]) -> [String: Any] {
        guard cachedScreenRecordingAvailable() == false,
              let name = tool["name"] as? String,
              Self.screenRecordingTools.contains(name) else {
            return tool
        }
        var copy = tool
        let description = copy["description"] as? String ?? ""
        copy["description"] = description + " Currently UNAVAILABLE: Screen Recording permission is not granted; do not call this tool until permissions reports screen_recording=true."
        return copy
    }

    private func encodePermissionUnavailable(
        id: Any,
        tool: String,
        underlyingError: String?
    ) -> Data? {
        let text: String
        if let underlyingError, !underlyingError.isEmpty {
            text = "Error: \(Self.screenRecordingGuidance) (\(underlyingError))"
        } else {
            text = "Error: \(Self.screenRecordingGuidance)"
        }
        let structured: [String: Any] = [
            "error_code": "permission_unavailable",
            "permission": "screen_recording",
            "permission_status": "unavailable",
            "tool": tool,
            "do_not_retry": true,
            "unavailable_permissions": ["screen_recording"],
            "disabled_tools": Self.screenRecordingTools,
            "guidance": Self.screenRecordingGuidance,
        ]
        return encodeToolResult(id: id, text: text, isError: true, structured: structured)
    }

    // MARK: State

    private func currentClientName() -> String? {
        stateLock.withLock { clientName }
    }

    private func cachedScreenRecordingAvailable() -> Bool? {
        stateLock.withLock { screenRecordingAvailable }
    }

    private func setScreenRecordingAvailable(_ value: Bool?) {
        stateLock.withLock { screenRecordingAvailable = value }
    }

    // MARK: Encoding

    private func encodeToolResult(
        id: Any,
        text: String,
        isError: Bool,
        structured: [String: Any]? = nil,
        inlineImage: (mimeType: String, data: Data)? = nil
    ) -> Data? {
        var content: [[String: Any]] = [["type": "text", "text": text]]
        if let inlineImage, !isError {
            content.append([
                "type": "image",
                "data": inlineImage.data.base64EncodedString(),
                "mimeType": inlineImage.mimeType,
            ])
        }
        var result: [String: Any] = [
            "content": content,
            "isError": isError,
        ]
        if let structured {
            result["structuredContent"] = structured
        }
        return encodeResult(id: id, result: result)
    }

    private func encodeResult(id: Any, result: [String: Any]) -> Data? {
        encode(["jsonrpc": "2.0", "id": id, "result": result])
    }

    private func encodeError(id: Any, code: Int, message: String) -> Data? {
        encode([
            "jsonrpc": "2.0",
            "id": id,
            "error": ["code": code, "message": message],
        ])
    }

    private func encode(_ object: [String: Any]) -> Data? {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]) else {
            return nil
        }
        var line = data
        line.append(0x0A)
        return line
    }

    private func jsonString(_ object: [String: Any]) -> String? {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]) else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    private func number(_ value: Any?) -> Double? {
        guard let value else { return nil }
        guard let number = value as? NSNumber else { return nil }
        if CFGetTypeID(number) == CFBooleanGetTypeID() { return nil }
        let double = number.doubleValue
        return double.isFinite ? double : nil
    }
}
