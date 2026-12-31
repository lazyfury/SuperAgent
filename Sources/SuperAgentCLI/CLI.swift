import AgentHookKit
import AppCore
import Darwin
import Foundation

/// Turns termination signals into a cooperative cancellation flag checked by
/// long-running CLI loops (e.g. `human ask`).
final class SignalTrap: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var sources: [DispatchSourceSignal] = []

    init(signals: [Int32]) {
        for sig in signals {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .global(qos: .userInitiated))
            source.setEventHandler { [weak self] in
                self?.cancel()
            }
            source.resume()
            sources.append(source)
        }
    }

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }
}

enum CLI {
    static func run(_ rawArgs: [String]) -> Int32 {
        var args = rawArgs
        guard let command = args.first else {
            printUsage()
            return 0
        }
        args.removeFirst()
        switch command {
        case "hook":
            return runHook(args)
        case "hooks":
            return runHooks(args)
        case "ping":
            return runPing()
        case "main", "show":
            return openURL("superagent://main")
        case "settings":
            return openURL("superagent://settings")
        case "menubar":
            return runMenubar(args)
        case "screen-tools":
            return runScreenTools(args)
        case "audit":
            return runAudit(args)
        case "report":
            return runReport(args)
        case "human":
            return runHuman(args)
        case "capture":
            return runCapture(args)
        case "ocr":
            return runOCR(args)
        case "find":
            return runFind(args)
        case "image":
            return runImage(args)
        case "mcp":
            return runMCP(args)
        case "doctor":
            return runDoctor()
        case "version", "--version", "-v":
            print("superagent \(AppInfo.version) (Super Agent)")
            return 0
        case "help", "--help", "-h":
            printUsage()
            return 0
        default:
            FileHandle.standardError.write(Data("Unknown command: \(command)\n".utf8))
            printUsage()
            return 2
        }
    }

    // MARK: - hook

    private static func runHook(_ args: [String]) -> Int32 {
        let flags = parseFlags(args)
        guard let rawAgent = flags["agent"], let event = flags["event"], !rawAgent.isEmpty, !event.isEmpty else {
            debugLog("hook: missing --agent or --event")
            return 0
        }
        let agent = AgentEventRules.normalizeAgent(rawAgent)
        let tool = (flags["tool"].flatMap { $0.isEmpty ? nil : $0 }) ?? CLIPaths.keepAwakeToolID

        var session = flags["session"]
        if session == nil || session?.isEmpty == true {
            let json = readStdinJSON(timeoutMs: 50)
            session = extractSessionID(from: json)
        }
        if let value = session {
            session = String(value.trimmingCharacters(in: .whitespacesAndNewlines).prefix(128))
            if session?.isEmpty == true { session = nil }
        }

        var pid: Int32?
        if let pidString = flags["pid"], let value = Int32(pidString) {
            pid = value
        } else {
            let hints = AgentEventRules.processHints(for: agent)
            if !hints.isEmpty,
               let found = ProcessProbe.findAncestor(matching: hints, startingAt: getppid()) {
                pid = found
            }
        }
        var pidStart: UInt64?
        if let pidStartString = flags["pid-start"], let value = UInt64(pidStartString) {
            pidStart = value
        } else if let pid {
            pidStart = ProcessProbe.startTime(of: pid)
        }

        let request = IPCRequest(
            op: "event",
            tool: tool,
            agent: agent,
            event: event,
            session: session,
            pid: pid,
            pidStart: pidStart,
            ts: Date().timeIntervalSince1970
        )

        let candidates = SocketPath.candidateSocketURLs()
        var result = HookClient.send(request, to: candidates, timeoutMs: 250)

        // If the app is not running, try to launch it for begin-ish events only.
        // Other tools cannot be classified here yet, so any of their events may
        // trigger a (rate-limited) background launch.
        let isBeginish: Bool
        if tool == CLIPaths.keepAwakeToolID {
            let kind = AgentEventRules.kind(agent: agent, event: event)
            isBeginish = kind == .begin || event == "SessionStart"
        } else {
            isBeginish = true
        }
        if result.response == nil, result.connectedPath == nil, isBeginish, AppLauncher.launchIfPossible() {
            // A cold app launch can take noticeably longer than the single
            // 150 ms sleep inside AppLauncher. Retry briefly so the first
            // `begin` event of a session is not lost while the socket is coming up.
            let deadline = Date().addingTimeInterval(2.0)
            repeat {
                result = HookClient.send(request, to: candidates, timeoutMs: 250)
                if result.response != nil || result.connectedPath != nil { break }
                if Date() >= deadline { break }
                Thread.sleep(forTimeInterval: 0.08)
            } while true
        }

        if let response = result.response {
            debugLog("hook: tool=\(tool) \(agent) \(event) session=\(session ?? "-") pid=\(pid.map(String.init) ?? "-") need=\(response.need ?? "-")")
        } else {
            debugLog("hook: tool=\(tool) \(agent) \(event) not delivered (\(result.error ?? "unknown"))")
        }
        // Never fail the agent.
        return 0
    }

    // MARK: - hooks

    private static func runHooks(_ args: [String]) -> Int32 {
        guard let sub = args.first else {
            printHooksUsage()
            return 2
        }
        let flags = parseFlags(Array(args.dropFirst()))
        let registry = HookInstallerRegistry.standard()
        let home = FileManager.default.homeDirectoryForCurrentUser
        let cliPath = CLIPaths.currentCLIPath()

        switch sub {
        case "status":
            let statuses = registry.statuses(cliPath: cliPath, home: home)
            if flags["json"] != nil {
                let payload: [[String: Any]] = statuses.map { status in
                    var item: [String: Any] = [
                        "agent": status.agent,
                        "displayName": status.displayName,
                        "state": status.state.rawValue,
                        "needsAttention": status.needsAttention,
                    ]
                    if let detail = status.detail { item["detail"] = detail }
                    return item
                }
                if let data = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys]),
                   let text = String(data: data, encoding: .utf8) {
                    print(text)
                }
            } else {
                for status in statuses {
                    var line = "\(status.agent): \(status.state.rawValue)"
                    if let detail = status.detail { line += " — \(detail)" }
                    print(line)
                }
            }
            return 0

        case "install", "uninstall":
            let isInstall = sub == "install"
            let targets = resolveTargets(flags: flags, registry: registry)
            guard !targets.isEmpty else {
                FileHandle.standardError.write(Data("Specify --agent <name> or --all.\n".utf8))
                return 2
            }
            var failures = 0
            for installer in targets {
                let status = installer.status(cliPath: cliPath, home: home)
                if status.state == .detectedAbsent {
                    print("\(installer.agent): skipped (not detected)")
                    continue
                }
                if status.state == .unsupported {
                    print("\(installer.agent): skipped (not available yet)")
                    continue
                }
                do {
                    if isInstall {
                        try installer.install(cliPath: cliPath, home: home)
                        print("\(installer.agent): installed")
                        if installer is CodexHooksInstaller {
                            print("  Open Codex once and choose Trust if it asks to review hooks.")
                        }
                    } else {
                        try installer.uninstall(home: home)
                        print("\(installer.agent): uninstalled")
                    }
                } catch {
                    failures += 1
                    FileHandle.standardError.write(Data("\(installer.agent): failed — \(error.localizedDescription)\n".utf8))
                }
            }
            return failures == 0 ? 0 : 1

        default:
            printHooksUsage()
            return 2
        }
    }

    private static func resolveTargets(flags: [String: String], registry: HookInstallerRegistry) -> [any HookInstaller] {
        if flags["all"] != nil {
            return registry.installers
        }
        if let agent = flags["agent"], let installer = registry.installer(for: agent) {
            return [installer]
        }
        return []
    }

    // MARK: - ping / doctor

    private static func runPing() -> Int32 {
        let request = IPCRequest.ping()
        let result = HookClient.send(request, to: SocketPath.candidateSocketURLs(), timeoutMs: 500)
        if let response = result.response {
            if let data = try? JSONEncoder().encode(response), let text = String(data: data, encoding: .utf8) {
                print(text)
            }
            return response.ok ? 0 : 1
        }
        FileHandle.standardError.write(Data("Super Agent app is not reachable: \(result.error ?? "unknown")\n".utf8))
        return 1
    }

    private static func runDoctor() -> Int32 {
        let registry = HookInstallerRegistry.standard()
        let home = FileManager.default.homeDirectoryForCurrentUser
        let cliPath = CLIPaths.currentCLIPath()
        print("superagent \(AppInfo.version) (Super Agent)")
        print("cli: \(cliPath)")
        print("socket candidates:")
        for url in SocketPath.candidateSocketURLs() {
            print("  \(url.path)\(FileManager.default.fileExists(atPath: url.path) ? " (present)" : "")")
        }
        let ping = HookClient.send(IPCRequest.ping(), to: SocketPath.candidateSocketURLs(), timeoutMs: 500)
        if let response = ping.response, response.ok {
            print("app: reachable (version \(response.version ?? "unknown")) at \(ping.connectedPath ?? "?")")
        } else {
            print("app: not reachable (\(ping.error ?? "unknown"))")
        }
        print("integrations:")
        for status in registry.statuses(cliPath: cliPath, home: home) {
            var line = "  \(status.agent): \(status.state.rawValue)"
            if let detail = status.detail { line += " — \(detail)" }
            print(line)
        }
        print("mcp:")
        for status in AgentMCPInstallerRegistry.standard().statuses(cliPath: cliPath, home: home) {
            var line = "  \(status.agent): \(status.state.rawValue)"
            if let detail = status.detail { line += " — \(detail)" }
            print(line)
        }
        return 0
    }

    // MARK: - settings / menubar

    private static func openURL(_ string: String) -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        process.arguments = ["-g", string]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus == 0 ? 0 : 1
        } catch {
            return 1
        }
    }

    private static func runMenubar(_ args: [String]) -> Int32 {
        let action = (args.first ?? "status").lowercased()
        switch action {
        case "show", "on":
            return openURL("superagent://icon?show=1")
        case "hide", "off":
            return openURL("superagent://icon?show=0")
        case "status":
            let hidden = readBoolDefault(key: SettingsStore.Keys.hideMenuBarIcon) ?? false
            print(hidden ? "hidden" : "visible")
            return 0
        default:
            FileHandle.standardError.write(Data("Usage: superagent menubar show|hide|status\n".utf8))
            return 2
        }
    }

    /// Reads a preference from the app's defaults domain via `/usr/bin/defaults`.
    /// (Using `UserDefaults(suiteName: bundleID)` from inside the same app bundle
    /// is rejected by Foundation, and `.standard` would depend on how the CLI
    /// was launched.)
    private static func readBoolDefault(key: String) -> Bool? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/defaults")
        process.arguments = ["read", AppInfo.bundleIdentifier, key]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            process.waitUntilExit()
        } catch {
            return nil
        }
        guard process.terminationStatus == 0 else { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        let text = String(decoding: data, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        if ["1", "true", "yes"].contains(text) { return true }
        if ["0", "false", "no"].contains(text) { return false }
        return nil
    }

    // MARK: - screen-tools / audit

    private static func runScreenTools(_ args: [String]) -> Int32 {
        let action = (args.first ?? "status").lowercased()
        switch action {
        case "pause", "off", "disable":
            return openURL("superagent://screen-tools?enabled=0")
        case "resume", "on", "enable":
            return openURL("superagent://screen-tools?enabled=1")
        case "status":
            let enabled = readBoolDefault(key: SettingsStore.Keys.agentScreenToolsEnabled) ?? true
            print(enabled ? "enabled" : "paused")
            return 0
        default:
            FileHandle.standardError.write(Data("Usage: superagent screen-tools status|pause|resume\n".utf8))
            return 2
        }
    }

    private static func runAudit(_ args: [String]) -> Int32 {
        let sub = (args.first ?? "tail").lowercased()
        let fileURL = AuditLog.defaultFileURL()
        switch sub {
        case "path":
            print(fileURL.path)
            return 0
        case "tail", "show":
            let flags = parseFlags(Array(args.dropFirst()))
            var limit = 20
            if let raw = flags["limit"] ?? flags["n"], let value = Int(raw), value > 0 {
                limit = min(value, 500)
            }
            let lines = AuditLog.recentLines(at: fileURL, limit: limit)
            if lines.isEmpty {
                FileHandle.standardError.write(Data("No audit entries at \(fileURL.path)\n".utf8))
                return 0
            }
            for line in lines { print(line) }
            return 0
        default:
            FileHandle.standardError.write(Data("Usage: superagent audit path|tail [--limit N]\n".utf8))
            return 2
        }
    }

    private static func runReport(_ args: [String]) -> Int32 {
        let (positionals, flags) = splitPositionalAndFlags(args)
        let message = (flags["message"] ?? positionals.joined(separator: " "))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty else {
            FileHandle.standardError.write(Data("report: a message is required\n".utf8))
            printReportUsage()
            return 2
        }
        // When run from inside an agent's shell tool, inherit that agent's
        // identity and a short per-session tag derived from the agent process.
        let ancestorPID = ProcessProbe.findAncestor(
            matching: ["codex", "pi", "opencode", "claude"],
            startingAt: getppid()
        )
        let detectedAgent = ancestorPID
            .flatMap { ProcessProbe.name(of: $0) }
            .map { AgentEventRules.normalizeAgent($0) }
        let trimmedSession = flags["session"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        let session: String? = (trimmedSession?.isEmpty == false)
            ? trimmedSession
            : ancestorPID.map { WorldFeedSessionTag.tag(forPID: $0) }
        var request = WorldFeedPostRequest(
            message: message,
            title: flags["title"],
            agent: flags["agent"] ?? detectedAgent ?? "cli",
            session: session
        )
        if let raw = flags["progress"], !raw.isEmpty {
            guard let value = Double(raw), value.isFinite, (0...100).contains(value) else {
                FileHandle.standardError.write(Data("report: --progress must be between 0 and 100\n".utf8))
                return 2
            }
            request.progress = value
        }
        if let raw = flags["kind"], !raw.isEmpty {
            guard let kind = WorldFeedKind(rawValue: raw.lowercased()) else {
                FileHandle.standardError.write(Data("report: --kind must be info|progress|success|warning|error\n".utf8))
                return 2
            }
            request.kind = kind
        }
        if let raw = flags["ttl"], !raw.isEmpty {
            guard let value = Double(raw),
                  value.isFinite,
                  (WorldFeedDefaults.minimumTTL...WorldFeedDefaults.maximumTTL).contains(value) else {
                FileHandle.standardError.write(Data("report: --ttl must be between 3 and 120 seconds\n".utf8))
                return 2
            }
            request.ttlSeconds = value
        }
        let result = WorldFeedClient.post(request)
        if let message = result.message {
            let payload: [String: Any] = [
                "ok": true,
                "id": message.id,
                "agent": message.agent,
                "session": message.session ?? "",
                "kind": message.kind.rawValue,
                "expires_at": message.expiresAt,
            ]
            if let data = try? JSONSerialization.data(
                withJSONObject: payload,
                options: [.sortedKeys, .withoutEscapingSlashes]
            ), let text = String(data: data, encoding: .utf8) {
                print(text)
            }
            return 0
        }
        FileHandle.standardError.write(Data("report: \(result.error ?? "failed to post update")\n".utf8))
        return 1
    }

    private static func printReportUsage() {
        print("""
        USAGE
          superagent report <message> [--title <text>] [--progress 0-100]
                                     [--kind info|progress|success|warning|error]
                                     [--ttl <seconds 3-120>] [--agent <name>] [--session <label>]
          superagent report --message <text> [options]

        Posts a progress update to the Super Agent bottom-left World Feed
        overlay. Agents should call it once at the end of each complete stage
        or milestone (and once at completion), not for every small step.
        Prints JSON {"ok":true,"id":"…","agent":"…","kind":"…"}.
        """)
    }

    // MARK: - human

    private static func runHuman(_ args: [String]) -> Int32 {
        guard let sub = args.first else {
            printHumanUsage()
            return 2
        }
        let flags = parseFlags(Array(args.dropFirst()))
        switch sub {
        case "ask":
            guard let message = flags["message"]?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !message.isEmpty else {
                FileHandle.standardError.write(Data("human ask: --message is required\n".utf8))
                printHumanUsage()
                return 2
            }
            var steps: [String] = []
            if let rawSteps = flags["steps"] {
                steps = rawSteps
                    .split(whereSeparator: { $0 == ";" || $0 == "\n" })
                    .map { String($0) }
            }
            var anchor: HumanHelpAnchor?
            if flags["x"] != nil || flags["y"] != nil {
                guard let xString = flags["x"], let yString = flags["y"],
                      let x = Double(xString), let y = Double(yString) else {
                    FileHandle.standardError.write(Data("human ask: --x and --y must both be numbers\n".utf8))
                    return 2
                }
                let width = flags["width"].flatMap(Double.init)
                let height = flags["height"].flatMap(Double.init)
                anchor = HumanHelpAnchor(x: x, y: y, width: width, height: height)
            }
            let timeout = flags["timeout"].flatMap(Double.init)
            let request = HumanHelpRequest(
                title: flags["title"],
                message: message,
                steps: steps,
                anchor: anchor,
                timeout: timeout,
                agent: flags["agent"] ?? "cli"
            )
            // Ctrl-C / SIGTERM must withdraw the pending request from the app
            // instead of leaving a stale guidance card until its timeout.
            let trap = SignalTrap(signals: [SIGINT, SIGTERM])
            let result = HumanHelpClient.ask(
                request,
                launchIfNeeded: true,
                isCancelled: { trap.isCancelled }
            )
            withExtendedLifetime(trap) {}
            return printHumanResult(result)

        case "status":
            guard let id = flags["id"], !id.isEmpty else {
                FileHandle.standardError.write(Data("human status: --id is required\n".utf8))
                return 2
            }
            return printHumanResult(HumanHelpClient.status(id: id))

        case "cancel":
            guard let id = flags["id"], !id.isEmpty else {
                FileHandle.standardError.write(Data("human cancel: --id is required\n".utf8))
                return 2
            }
            return printHumanResult(HumanHelpClient.cancel(id: id))

        default:
            printHumanUsage()
            return 2
        }
    }

    private static func printHumanResult(_ result: HumanHelpClient.Result) -> Int32 {
        if let status = result.status {
            var payload: [String: Any] = [
                "id": status.id,
                "state": status.state.rawValue,
            ]
            if let note = status.note, !note.isEmpty {
                payload["note"] = note
            }
            if let data = try? JSONSerialization.data(
                withJSONObject: payload,
                options: [.sortedKeys, .withoutEscapingSlashes]
            ), let text = String(data: data, encoding: .utf8) {
                print(text)
            }
            return 0
        }
        let message = result.error ?? "unknown error"
        FileHandle.standardError.write(Data("human: \(message)\n".utf8))
        return 1
    }

    private static func printHumanUsage() {
        print("""
        USAGE
          superagent human ask --message <text> [--title <text>] [--steps "a;b"]
                                [--x <pt> --y <pt> [--width <pt> --height <pt>]]
                                [--timeout <seconds>] [--agent <name>]
          superagent human status --id <id>
          superagent human cancel --id <id>

        ask submits a request to the running Super Agent app (launching it in
        the background if needed), shows a floating guidance card at the target
        screen position (top-left origin, points on the primary display), and
        blocks until the human clicks Done or Cancel. Prints JSON:
          {"id":"…","state":"completed|cancelled|timedOut","note":"…"}
        """)
    }

    // MARK: - capture (Screen Capture)

    private static func runCapture(_ args: [String]) -> Int32 {
        guard let rawAction = args.first, !rawAction.isEmpty, !rawAction.hasPrefix("-") else {
            printCaptureUsage()
            return 2
        }
        let lowerAction = rawAction.lowercased()
        if lowerAction == "sequence" || lowerAction == "capture_sequence" {
            return runCaptureSequence(Array(args.dropFirst()))
        }
        let action: ScreenAction
        switch rawAction.lowercased() {
        case "permissions": action = .permissions
        case "list_windows": action = .listWindows
        case "screen_info": action = .screenInfo
        case "screen", "capture_screen": action = .captureScreen
        case "window", "capture_window": action = .captureWindow
        case "region", "capture_region": action = .captureRegion
        case "pick", "pick_region": action = .pickRegion
        default:
            FileHandle.standardError.write(Data("capture: unknown action '\(rawAction)'\n".utf8))
            printCaptureUsage()
            return 2
        }

        let flags = parseFlags(Array(args.dropFirst()))
        var request = ScreenRequest(action: action)
        request.app = flags["app"]
        request.title = flags["title"]

        func intFlag(_ key: String) -> Int? {
            guard let raw = flags[key], !raw.isEmpty else { return nil }
            return Int(raw)
        }
        func uint32Flag(_ key: String) -> UInt32? {
            guard let raw = flags[key], !raw.isEmpty else { return nil }
            return UInt32(raw)
        }
        func doubleFlag(_ key: String) -> Double? {
            guard let raw = flags[key], !raw.isEmpty else { return nil }
            return Double(raw)
        }
        func boolFlag(_ key: String) -> Bool?? {
            guard let raw = flags[key] else { return nil }
            if raw.isEmpty { return .some(true) }
            switch raw.lowercased() {
            case "1", "true", "yes", "on": return .some(true)
            case "0", "false", "no", "off": return .some(false)
            default: return .some(nil) // invalid marker
            }
        }

        request.windowID = uint32Flag("window-id")
        if let raw = flags["pid"], !raw.isEmpty { request.pid = Int32(raw) }
        request.x = doubleFlag("x")
        request.y = doubleFlag("y")
        request.width = doubleFlag("width")
        request.height = doubleFlag("height")
        request.display = uint32Flag("display")
        request.limit = intFlag("limit")
        request.tier = flags["tier"]
        request.maxEdge = intFlag("max-edge")
        request.format = flags["format"]
        request.quality = doubleFlag("quality")
        if let value = boolFlag("all") {
            guard let bool = value else {
                FileHandle.standardError.write(Data("capture: --all must be true or false\n".utf8))
                return 2
            }
            request.all = bool
        }

        return emitScreenResult(ScreenClient.perform(request), prefix: "capture")
    }

    private static func runCaptureSequence(_ args: [String]) -> Int32 {
        let flags = parseFlags(args)
        var requestArgs: [String: Any] = [:]
        for key in ["x", "y", "width", "height"] {
            guard let raw = flags[key], !raw.isEmpty, let value = Double(raw), value.isFinite else {
                FileHandle.standardError.write(Data("capture: --\(key) <number> is required for sequence\n".utf8))
                return 2
            }
            requestArgs[key] = value
        }
        if let raw = flags["quality"], !raw.isEmpty {
            guard let value = Double(raw), value.isFinite else {
                FileHandle.standardError.write(Data("capture: --quality must be a number\n".utf8))
                return 2
            }
            requestArgs["quality"] = value
        }
        if let raw = flags["count"], !raw.isEmpty {
            guard let value = Int(raw) else {
                FileHandle.standardError.write(Data("capture: --count must be an integer\n".utf8))
                return 2
            }
            requestArgs["count"] = value
        }
        if let raw = flags["interval-ms"], !raw.isEmpty {
            guard let value = Int(raw) else {
                FileHandle.standardError.write(Data("capture: --interval-ms must be an integer\n".utf8))
                return 2
            }
            requestArgs["interval_ms"] = value
        }
        if let raw = flags["columns"], !raw.isEmpty {
            guard let value = Int(raw) else {
                FileHandle.standardError.write(Data("capture: --columns must be an integer\n".utf8))
                return 2
            }
            requestArgs["columns"] = value
        }
        if let raw = flags["max-edge"], !raw.isEmpty {
            guard let value = Int(raw) else {
                FileHandle.standardError.write(Data("capture: --max-edge must be an integer\n".utf8))
                return 2
            }
            requestArgs["max_edge"] = value
        }
        for key in ["mode", "out", "tier", "format"] {
            if let raw = flags[key], !raw.isEmpty { requestArgs[key] = raw }
        }

        switch MCPCaptureSequenceTool.perform(arguments: requestArgs, capture: { ScreenClient.perform($0) }) {
        case .success(let value):
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            if let data = try? encoder.encode(value), let text = String(data: data, encoding: .utf8) {
                print(text)
            } else {
                print("{}")
            }
            return 0
        case .failure(let error):
            FileHandle.standardError.write(Data("capture: \(error.message)\n".utf8))
            return 1
        }
    }

    private static func printCaptureUsage() {
        print("""
        USAGE
          superagent capture <action> [options]

        ACTIONS
          permissions
          list_windows [--app <name>] [--pid <pid>] [--title <text>] [--all] [--limit <n>]
          screen_info
          screen [--display <id>] [capture options]
          window --window-id <id> [capture options]
          region --x <pt> --y <pt> --width <pt> --height <pt> [capture options]
          pick                                   drag-select a region in the app, returns x/y/width/height
          sequence --x <pt> --y <pt> --width <pt> --height <pt>
                   [--count 3] [--interval-ms 500] [--mode diff|grid] [--out <path>]
                   [--columns 1-6] [capture options]
                                                 repeat region captures and build one diff/grid sheet

        CAPTURE OPTIONS
          --tier full|l|m|s|xs   Long-edge tier (default m = 1280px; sequence default l).
          --max-edge <px>        Custom max long-edge px (64-6000); overrides tier.
          --format jpeg|png      Default jpeg.
          --quality <0.1-1.0>    JPEG quality (default 0.8; sequence default 0.85).

        Screenshots are saved under ~/Library/Application Support/SuperAgent/
        captures and return path, pixel size, frame/region and pixel_to_point.
        Full action names (capture_screen, capture_window, capture_region) also
        work. Needs Screen Recording permission. Prints a JSON object; exits 0
        on success, 1 on failure.
        """)
    }

    // MARK: - ocr

    private static func runOCR(_ args: [String]) -> Int32 {
        guard let rawAction = args.first, !rawAction.isEmpty, !rawAction.hasPrefix("-") else {
            printOCRUsage()
            return 2
        }
        let action: ScreenAction
        switch rawAction.lowercased() {
        case "screen", "ocr_screen": action = .ocrScreen
        case "window", "ocr_window": action = .ocrWindow
        case "region", "ocr_region": action = .ocrRegion
        default:
            FileHandle.standardError.write(Data("ocr: unknown action '\(rawAction)'\n".utf8))
            printOCRUsage()
            return 2
        }

        let flags = parseFlags(Array(args.dropFirst()))
        var request = ScreenRequest(action: action)

        func intFlag(_ key: String) -> Int? {
            guard let raw = flags[key], !raw.isEmpty else { return nil }
            return Int(raw)
        }
        func uint32Flag(_ key: String) -> UInt32? {
            guard let raw = flags[key], !raw.isEmpty else { return nil }
            return UInt32(raw)
        }
        func doubleFlag(_ key: String) -> Double? {
            guard let raw = flags[key], !raw.isEmpty else { return nil }
            return Double(raw)
        }

        request.windowID = uint32Flag("window-id")
        request.display = uint32Flag("display")
        request.x = doubleFlag("x")
        request.y = doubleFlag("y")
        request.width = doubleFlag("width")
        request.height = doubleFlag("height")
        request.level = flags["level"]
        request.maxChars = intFlag("max-chars")
        if let raw = flags["boxes"] {
            if raw.isEmpty {
                request.boxes = true
            } else {
                switch raw.lowercased() {
                case "1", "true", "yes", "on": request.boxes = true
                case "0", "false", "no", "off": request.boxes = false
                default:
                    FileHandle.standardError.write(Data("ocr: --boxes must be true or false\n".utf8))
                    return 2
                }
            }
        }

        return emitScreenResult(ScreenClient.perform(request), prefix: "ocr")
    }

    private static func printOCRUsage() {
        print("""
        USAGE
          superagent ocr <action> [options]

        ACTIONS
          screen [--display <id>] [ocr options]
          window --window-id <id> [ocr options]
          region --x <pt> --y <pt> --width <pt> --height <pt> [ocr options]

        OCR OPTIONS
          --level accurate|fast  Default accurate.
          --boxes [true|false]   Add line bounding boxes in screen points.
          --max-chars <n>        Max text chars returned (200-50000, default 6000).

        Reads text with macOS Vision without saving an image; plain text by
        default (cheaper than screenshots). Full action names (ocr_screen,
        ocr_window, ocr_region) also work. Needs Screen Recording permission.
        Prints a JSON object; exits 0 on success, 1 on failure.
        """)
    }

    private static func emitScreenResult(_ result: ScreenResult, prefix: String) -> Int32 {
        if result.ok {
            let data = result.data ?? .object([:])
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            if let encoded = try? encoder.encode(data), let text = String(data: encoded, encoding: .utf8) {
                print(text)
            } else {
                print("{}")
            }
            return 0
        }
        FileHandle.standardError.write(Data("\(prefix): \(result.error ?? "request failed")\n".utf8))
        return 1
    }

    // MARK: - find (OCR text search)

    private static func runFind(_ args: [String]) -> Int32 {
        let flags = parseFlags(args)
        guard let query = flags["text"] ?? flags["query"], !query.isEmpty else {
            FileHandle.standardError.write(Data("find: --text <query> is required\n".utf8))
            printFindUsage()
            return 2
        }
        var requestArgs: [String: Any] = ["query": query]
        if let raw = flags["window-id"], !raw.isEmpty {
            guard let value = UInt32(raw) else {
                FileHandle.standardError.write(Data("find: --window-id must be a non-negative integer\n".utf8))
                return 2
            }
            requestArgs["window_id"] = Int(value)
        }
        if let raw = flags["display"], !raw.isEmpty {
            guard let value = UInt32(raw) else {
                FileHandle.standardError.write(Data("find: --display must be a non-negative integer\n".utf8))
                return 2
            }
            requestArgs["display"] = Int(value)
        }
        for key in ["x", "y", "width", "height"] {
            if let raw = flags[key], !raw.isEmpty {
                guard let value = Double(raw), value.isFinite else {
                    FileHandle.standardError.write(Data("find: --\(key) must be a finite number\n".utf8))
                    return 2
                }
                requestArgs[key] = value
            }
        }
        if let raw = flags["level"], !raw.isEmpty { requestArgs["level"] = raw }
        if flags["case-sensitive"] != nil { requestArgs["case_sensitive"] = true }
        if let raw = flags["max-matches"], !raw.isEmpty {
            guard let value = Int(raw) else {
                FileHandle.standardError.write(Data("find: --max-matches must be an integer\n".utf8))
                return 2
            }
            requestArgs["max_matches"] = value
        }

        let parsed: MCPFindTextRequest
        switch MCPFindTextCatalog.makeRequest(arguments: requestArgs) {
        case .success(let request):
            parsed = request
        case .failure(let error):
            FileHandle.standardError.write(Data("find: \(error.message)\n".utf8))
            return 2
        }

        let result = ScreenClient.perform(parsed.screen)
        guard result.ok else {
            FileHandle.standardError.write(Data("find: \(result.error ?? "request failed")\n".utf8))
            return 1
        }
        guard let filtered = MCPFindTextCatalog.filter(
            data: result.data,
            query: parsed.query,
            caseSensitive: parsed.caseSensitive,
            maxMatches: parsed.maxMatches
        ) else {
            FileHandle.standardError.write(Data("find: OCR returned no line boxes to search\n".utf8))
            return 1
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        if let data = try? encoder.encode(filtered), let text = String(data: data, encoding: .utf8) {
            print(text)
        } else {
            print("{}")
        }
        return 0
    }

    private static func printFindUsage() {
        print("""
        USAGE
          superagent find --text <query> [--window-id <id> | --x <pt> --y <pt> --width <pt> --height <pt>]
                           [--display <id>] [--level accurate|fast] [--case-sensitive] [--max-matches <n>]

        OCRs a screen, window or region and returns only lines containing the
        query with screen-point boxes (JSON). Cheaper than full OCR for
        locating a label or button. Needs Screen Recording permission.
        """)
    }

    // MARK: - image (resize helper)

    private static func runImageCompare(_ args: [String]) -> Int32 {
        let (positionals, flags) = splitPositionalAndFlags(args)
        guard positionals.count >= ImageComparer.minimumImages else {
            FileHandle.standardError.write(Data("image compare: at least \(ImageComparer.minimumImages) image paths are required\n".utf8))
            printImageUsage()
            return 2
        }
        var requestArgs: [String: Any] = ["images": positionals]
        for key in ["mode", "out", "tier", "format"] {
            if let raw = flags[key], !raw.isEmpty { requestArgs[key] = raw }
        }
        if let raw = flags["columns"], !raw.isEmpty {
            guard let value = Int(raw) else {
                FileHandle.standardError.write(Data("image compare: --columns must be an integer\n".utf8))
                return 2
            }
            requestArgs["columns"] = value
        }
        if let raw = flags["max-edge"], !raw.isEmpty {
            guard let value = Int(raw) else {
                FileHandle.standardError.write(Data("image compare: --max-edge must be an integer\n".utf8))
                return 2
            }
            requestArgs["max_edge"] = value
        }
        if let raw = flags["quality"], !raw.isEmpty {
            guard let value = Double(raw), value.isFinite else {
                FileHandle.standardError.write(Data("image compare: --quality must be a number\n".utf8))
                return 2
            }
            requestArgs["quality"] = value
        }
        switch MCPCompareToolCatalog.perform(arguments: requestArgs) {
        case .success(let value):
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            if let data = try? encoder.encode(value), let text = String(data: data, encoding: .utf8) {
                print(text)
            } else {
                print("{}")
            }
            return 0
        case .failure(let error):
            FileHandle.standardError.write(Data("image compare: \(error.message)\n".utf8))
            return 1
        }
    }

    /// Standalone image resize/compare utility (no app/IPC needed).
    private static func runImage(_ args: [String]) -> Int32 {
        guard let sub = args.first else {
            printImageUsage()
            return 2
        }
        if sub == "compare" {
            return runImageCompare(Array(args.dropFirst()))
        }
        guard sub == "resize" else {
            printImageUsage()
            return 2
        }
        let (positionals, flags) = splitPositionalAndFlags(Array(args.dropFirst()))
        guard let inputPath = positionals.first, !inputPath.isEmpty else {
            printImageUsage()
            return 2
        }
        let input = URL(fileURLWithPath: inputPath)

        let tierRaw = (flags["tier"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let tier: ImageSizeTier
        if tierRaw.isEmpty {
            tier = ImageTranscoder.defaultTier
        } else if let parsed = ImageSizeTier(rawValue: tierRaw) {
            tier = parsed
        } else {
            FileHandle.standardError.write(Data("image: unknown --tier '\(tierRaw)' (full|l|m|s|xs)\n".utf8))
            return 2
        }

        var maxEdge = tier.maxEdge
        if let raw = flags["max-edge"], !raw.isEmpty {
            guard let value = Int(raw), (ImageTranscoder.minimumEdge...ImageTranscoder.maximumEdge).contains(value) else {
                FileHandle.standardError.write(Data("image: --max-edge must be between \(ImageTranscoder.minimumEdge) and \(ImageTranscoder.maximumEdge)\n".utf8))
                return 2
            }
            maxEdge = value
        }

        var formatRaw = (flags["format"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if formatRaw.isEmpty, let out = flags["out"]?.lowercased(), out.hasSuffix(".png") {
            formatRaw = "png"
        }
        let format: ImageOutputFormat
        switch formatRaw {
        case "", "jpeg", "jpg": format = .jpeg
        case "png": format = .png
        default:
            FileHandle.standardError.write(Data("image: unknown --format '\(formatRaw)' (jpeg|png)\n".utf8))
            return 2
        }

        var quality = ImageTranscoder.defaultQuality
        if let raw = flags["quality"], !raw.isEmpty {
            guard let value = Double(raw), value.isFinite,
                  (ImageTranscoder.minimumQuality...ImageTranscoder.maximumQuality).contains(value) else {
                FileHandle.standardError.write(Data("image: --quality must be between \(ImageTranscoder.minimumQuality) and \(ImageTranscoder.maximumQuality)\n".utf8))
                return 2
            }
            quality = value
        }

        let tierLabel: String
        if flags["max-edge"] != nil {
            tierLabel = flags["tier"] != nil ? tier.rawValue : "custom"
        } else {
            tierLabel = tier.rawValue
        }

        let output: URL
        if let out = flags["out"], !out.isEmpty {
            output = URL(fileURLWithPath: out)
        } else {
            let suffix = maxEdge.map(String.init) ?? "full"
            let base = input.deletingPathExtension()
            output = base.deletingLastPathComponent()
                .appendingPathComponent(base.lastPathComponent + "-" + suffix)
                .appendingPathExtension(format.fileExtension)
        }

        let started = Date()
        do {
            let result = try ImageTranscoder.resizeFile(
                input: input,
                output: output,
                maxEdge: maxEdge,
                format: format,
                quality: quality,
                tierLabel: tierLabel
            )
            var pairs: [(String, JSONValue)] = [
                ("path", .string(result.path)),
                ("width", .number(Double(result.width))),
                ("height", .number(Double(result.height))),
                ("bytes", .number(Double(result.bytes))),
                ("format", .string(result.format.rawValue)),
                ("quality", .number((result.quality * 100).rounded() / 100)),
                ("tier", .string(result.tier)),
                ("duration_ms", .number(Double(Int((Date().timeIntervalSince(started) * 1000).rounded())))),
            ]
            if let edge = result.maxEdge { pairs.append(("max_edge", .number(Double(edge)))) }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            if let data = try? encoder.encode(JSONValue.object(Dictionary(uniqueKeysWithValues: pairs))),
               let text = String(data: data, encoding: .utf8) {
                print(text)
            }
            return 0
        } catch {
            FileHandle.standardError.write(Data("image: \(error.localizedDescription)\n".utf8))
            return 1
        }
    }

    private static func printImageUsage() {
        print("""
        USAGE
          superagent image resize <input> [--tier full|l|m|s|xs | --max-edge <px>]
                                          [--format jpeg|png] [--quality <0.1-1.0>] [--out <path>]
          superagent image compare <img1> <img2> [<imgN>...] [--mode grid|diff]
                                          [--columns 1-6] [--tier l|...] [--max-edge <px>]
                                          [--format jpeg|png] [--quality <0.1-1.0>] [--out <path>]

        Standalone image helpers (no running app required).
        resize defaults: --tier m (1280px long edge), --format jpeg, --quality 0.8.
        compare defaults: --mode grid, --tier l (1600px long edge), --format jpeg,
        --quality 0.85; diff mode compares each image against the first (baseline)
        and writes [baseline, capture, diff heatmap] rows with changed ratios.
        Without --out, writes <input>-<edge>.<ext> (resize) or <first>-compare.<ext>
        (compare) and prints JSON with path, width, height, bytes and format.
        """)
    }

    private static func splitPositionalAndFlags(_ args: [String]) -> ([String], [String: String]) {
        var positionals: [String] = []
        var flags: [String: String] = [:]
        var index = 0
        while index < args.count {
            let arg = args[index]
            if arg.hasPrefix("--") {
                let key = String(arg.dropFirst(2))
                if index + 1 < args.count, !args[index + 1].hasPrefix("--") {
                    flags[key] = args[index + 1]
                    index += 2
                } else {
                    flags[key] = ""
                    index += 1
                }
            } else {
                positionals.append(arg)
                index += 1
            }
        }
        return (positionals, flags)
    }

    // MARK: - mcp

    private static func runMCP(_ args: [String]) -> Int32 {
        guard let sub = args.first else {
            return MCPServer.run()
        }
        switch sub {
        case "help", "--help", "-h":
            printMCPUsage()
            return 0
        case "status", "install", "uninstall":
            break
        default:
            printMCPUsage()
            return 2
        }

        let flags = parseFlags(Array(args.dropFirst()))
        let registry = AgentMCPInstallerRegistry.standard()
        let home = FileManager.default.homeDirectoryForCurrentUser
        let cliPath = CLIPaths.currentCLIPath()

        if sub == "status" {
            let statuses = registry.statuses(cliPath: cliPath, home: home)
            if flags["json"] != nil {
                let payload: [[String: Any]] = statuses.map { status in
                    var item: [String: Any] = [
                        "agent": status.agent,
                        "displayName": status.displayName,
                        "state": status.state.rawValue,
                        "needsAttention": status.needsAttention,
                    ]
                    if let detail = status.detail { item["detail"] = detail }
                    return item
                }
                if let data = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys]),
                   let text = String(data: data, encoding: .utf8) {
                    print(text)
                }
            } else {
                for status in statuses {
                    var line = "\(status.agent): \(status.state.rawValue)"
                    if let detail = status.detail { line += " — \(detail)" }
                    print(line)
                }
            }
            return 0
        }

        let targets: [any AgentMCPInstaller]
        if flags["all"] != nil {
            targets = registry.installers
        } else if let agent = flags["agent"], let installer = registry.installer(for: agent) {
            targets = [installer]
        } else {
            FileHandle.standardError.write(Data("Specify --agent <name> or --all.\n".utf8))
            return 2
        }
        var failures = 0
        for installer in targets {
            let status = installer.status(cliPath: cliPath, home: home)
            if status.state == .detectedAbsent {
                print("\(installer.agent): skipped (not detected)")
                continue
            }
            do {
                if sub == "install" {
                    try installer.install(cliPath: cliPath, home: home)
                    print("\(installer.agent): installed")
                    print("  Reload or restart \(installer.displayName) to load the Super Agent MCP tools.")
                } else {
                    try installer.uninstall(home: home)
                    print("\(installer.agent): uninstalled")
                }
            } catch {
                failures += 1
                FileHandle.standardError.write(Data("\(installer.agent): failed — \(error.localizedDescription)\n".utf8))
            }
        }
        return failures == 0 ? 0 : 1
    }

    private static func printMCPUsage() {
        print("""
        USAGE
          superagent mcp                          run the ask_human MCP server on stdio
          superagent mcp status [--json]          show registered MCP configs
          superagent mcp install   --agent <codex|pi|opencode|claude-code> | --all
          superagent mcp uninstall --agent <codex|pi|opencode|claude-code> | --all

        `install` writes the superagent stdio MCP server into each detected
        agent's user config (pi, OpenCode v2, Codex CLI config.toml, Claude Code).
        """)
    }

    // MARK: - Helpers

    private static func parseFlags(_ args: [String]) -> [String: String] {
        var result: [String: String] = [:]
        var index = 0
        while index < args.count {
            let arg = args[index]
            if arg.hasPrefix("--") {
                let key = String(arg.dropFirst(2))
                if index + 1 < args.count, !args[index + 1].hasPrefix("--") {
                    result[key] = args[index + 1]
                    index += 2
                } else {
                    result[key] = ""
                    index += 1
                }
            } else {
                index += 1
            }
        }
        return result
    }

    /// Reads up to 64KB of stdin JSON, waiting at most `timeoutMs` milliseconds
    /// in total so the hook never blocks on an open pipe.
    private static func readStdinJSON(timeoutMs: Int) -> [String: Any] {
        let fd = STDIN_FILENO
        if isatty(fd) != 0 { return [:] }
        let flags = fcntl(fd, F_GETFL, 0)
        guard flags >= 0 else { return [:] }
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)

        var data = Data()
        let deadline = Date().addingTimeInterval(Double(timeoutMs) / 1000.0)
        var buffer = [UInt8](repeating: 0, count: 4096)
        while data.count < 64 * 1024 {
            let remaining = Int(deadline.timeIntervalSinceNow * 1000.0)
            if remaining <= 0 { break }
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ready = poll(&pfd, 1, Int32(remaining))
            if ready <= 0 { break }
            let count = read(fd, &buffer, buffer.count)
            if count > 0 {
                data.append(buffer, count: count)
            } else {
                break
            }
        }
        guard !data.isEmpty,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return [:]
        }
        return object
    }

    private static func extractSessionID(from json: [String: Any]) -> String? {
        for key in ["session_id", "sessionId", "session"] {
            if let value = json[key] as? String, !value.isEmpty {
                return value
            }
            if let value = json[key] as? Int {
                return String(value)
            }
        }
        return nil
    }

    private static func debugLog(_ message: String) {
        guard ProcessInfo.processInfo.environment["KEEPAWAKE_DEBUG"] == "1" else { return }
        let fm = FileManager.default
        let dir = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("SuperAgent-hook.log")
        let formatter = ISO8601DateFormatter()
        let line = "\(formatter.string(from: Date())) \(message)\n"
        guard let data = line.data(using: .utf8) else { return }
        if fm.fileExists(atPath: url.path), let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        } else {
            try? data.write(to: url)
        }
    }

    private static func printUsage() {
        print("""
        superagent — CLI and hook helper for Super Agent

        USAGE
          superagent hook [--tool <id>] --agent <name> --event <Event> [--pid <pid>] [--session <id>]
          superagent hooks status [--json]
          superagent hooks install --agent <name> | --all
          superagent hooks uninstall --agent <name> | --all
          superagent ping
          superagent main                      open the main window
          superagent settings                  open the Settings window
          superagent menubar show|hide|status  show/hide the menu bar icon (or print its state)
          superagent screen-tools status|pause|resume  pause/resume agent capture & OCR
          superagent audit path|tail [--limit N]       audit log of capture/OCR/human-help actions
          superagent report <message> [--title <text>] [--progress 0-100] [--kind info|progress|success|warning|error] [--ttl <s>] [--session <label>]
                                                       post a progress update to the bottom-left World Feed overlay
          superagent human ask --message <text> [--title <text>] [--steps "a;b"]
                                [--x <pt> --y <pt> [--width <pt> --height <pt>]]
                                [--timeout <seconds>] [--agent <name>]
          superagent human status --id <id> | cancel --id <id>
          superagent capture <action> [options]  Screen Capture: windows, screen_info, screenshots
          superagent ocr <action> [options]      Vision OCR: screen, window, region text
          superagent find --text <q> [--window-id <id> | --x/--y/--width/--height ...]
                                              OCR and return only matching lines with boxes
          superagent image resize <input> [--tier ...] [--max-edge px] [--format jpeg|png] [--quality q] [--out path]
          superagent image compare <img1> <img2> ... [--mode grid|diff] [--out path]
          superagent capture sequence --x/--y/--width/--height ...  repeat region captures into one comparison sheet
          superagent mcp                       run the MCP server on stdio (ask_human + screen/OCR/image tools)
          superagent mcp status|install|uninstall [--agent <name>|--all] [--json]
          superagent doctor
          superagent version

        The hook command reads the agent's JSON payload from stdin (when present),
        sends a single line over the Super Agent socket and always exits 0 so it
        can never disturb the calling agent. --tool defaults to "keep-awake".
        """)
    }

    private static func printHooksUsage() {
        print("""
        USAGE
          superagent hooks status [--json]
          superagent hooks install --agent <name> | --all
          superagent hooks uninstall --agent <name> | --all

        Agents: codex, pi, claude-code, opencode
        """)
    }
}
