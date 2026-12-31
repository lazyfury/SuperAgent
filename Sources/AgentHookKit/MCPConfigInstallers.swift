import AppCore
import Foundation

/// Installs the `superagent mcp` server entry into an agent's user-level MCP
/// configuration so the agent can call `ask_human`, `screen_*`, `ocr_*`,
/// `find_text` and `image_resize`.
public protocol AgentMCPInstaller: Sendable {
    var agent: String { get }
    var displayName: String { get }

    func isDetected(home: URL) -> Bool
    func status(cliPath: String, home: URL) -> AgentHookStatus
    func install(cliPath: String, home: URL) throws
    func uninstall(home: URL) throws
}

public extension AgentMCPInstaller {
    func status(cliPath: String) -> AgentHookStatus {
        status(cliPath: cliPath, home: FileManager.default.homeDirectoryForCurrentUser)
    }
    func install(cliPath: String) throws {
        try install(cliPath: cliPath, home: FileManager.default.homeDirectoryForCurrentUser)
    }
    func uninstall() throws {
        try uninstall(home: FileManager.default.homeDirectoryForCurrentUser)
    }
}

// MARK: - Shared helpers

enum MCPInstallerSupport {
    static let serverName = "superagent"
    static let legacyServerName = "agenthelper"
    static let staleDetailKey = "MCP config points to another Super Agent location. Reinstall to update the command path."

    static func staleStatus(
        agent: String,
        displayName: String,
        detail: String? = nil
    ) -> AgentHookStatus {
        AgentHookStatus(
            agent: agent,
            displayName: displayName,
            state: .notInstalled,
            detail: detail ?? L10n.t(staleDetailKey),
            needsAttention: true,
            needsRepair: true
        )
    }

    static func invalidStatus(agent: String, displayName: String, url: URL) -> AgentHookStatus {
        AgentHookStatus(
            agent: agent,
            displayName: displayName,
            state: .notInstalled,
            detail: L10n.format("Cannot parse %@. The file was left untouched.", url.path),
            needsAttention: true
        )
    }
}

enum MCPUFileIO {
    static func fileMode(_ url: URL) -> Int? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let number = attributes[.posixPermissions] as? NSNumber else { return nil }
        return number.intValue
    }

    static func writeData(_ data: Data, to url: URL, defaultMode: Int? = nil) throws {
        let fm = FileManager.default
        let existingMode = fileMode(url)
        do {
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
            if let mode = existingMode ?? defaultMode {
                try? fm.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path)
            }
        } catch {
            throw HookInstallError.io(error.localizedDescription)
        }
    }

    static func loadJSON(_ url: URL) throws -> [String: Any] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return [:] }
        let data: Data
        do { data = try Data(contentsOf: url) } catch {
            throw HookInstallError.io(error.localizedDescription)
        }
        if data.isEmpty { return [:] }
        guard let object = try? JSONSerialization.jsonObject(with: data),
              let root = object as? [String: Any] else {
            throw HookInstallError.invalidJSON(url.path)
        }
        return root
    }

    static func writeJSON(_ root: [String: Any], to url: URL, defaultMode: Int? = nil) throws {
        let data: Data
        do {
            var encoded = try JSONSerialization.data(
                withJSONObject: root,
                options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            )
            encoded.append(0x0A)
            data = encoded
        } catch {
            throw HookInstallError.io(error.localizedDescription)
        }
        try writeData(data, to: url, defaultMode: defaultMode)
    }
}

/// Minimal JSONC normalization: strips `//` and `/* */` comments outside
/// strings and removes trailing commas before `}` / `]`.
enum JSONCText {
    static func normalized(_ text: String) -> String {
        stripTrailingCommas(stripComments(text))
    }

    private static func stripComments(_ text: String) -> String {
        let chars = Array(text)
        var out: [Character] = []
        out.reserveCapacity(chars.count)
        var index = 0
        var inString = false
        var escaped = false
        while index < chars.count {
            let char = chars[index]
            if inString {
                out.append(char)
                if escaped {
                    escaped = false
                } else if char == "\\" {
                    escaped = true
                } else if char == "\"" {
                    inString = false
                }
                index += 1
                continue
            }
            if char == "\"" {
                inString = true
                out.append(char)
                index += 1
                continue
            }
            if char == "/", index + 1 < chars.count, chars[index + 1] == "/" {
                index += 2
                while index < chars.count, chars[index] != "\n" { index += 1 }
                continue
            }
            if char == "/", index + 1 < chars.count, chars[index + 1] == "*" {
                index += 2
                while index + 1 < chars.count, !(chars[index] == "*" && chars[index + 1] == "/") {
                    index += 1
                }
                index = min(chars.count, index + 2)
                out.append(" ")
                continue
            }
            out.append(char)
            index += 1
        }
        return String(out)
    }

    private static func stripTrailingCommas(_ text: String) -> String {
        let chars = Array(text)
        var out: [Character] = []
        out.reserveCapacity(chars.count)
        var index = 0
        var inString = false
        var escaped = false
        while index < chars.count {
            let char = chars[index]
            if inString {
                out.append(char)
                if escaped {
                    escaped = false
                } else if char == "\\" {
                    escaped = true
                } else if char == "\"" {
                    inString = false
                }
                index += 1
                continue
            }
            if char == "\"" {
                inString = true
                out.append(char)
                index += 1
                continue
            }
            if char == "," {
                var next = index + 1
                while next < chars.count, chars[next].isWhitespace { next += 1 }
                if next < chars.count, chars[next] == "}" || chars[next] == "]" {
                    index += 1
                    continue
                }
            }
            out.append(char)
            index += 1
        }
        return String(out)
    }
}

// MARK: - pi

/// pi reads user-level MCP servers from `~/.pi/agent/mcp.json`. `exposure:
/// "direct"` declares the tool to the model without needing codemode or a
/// tool search, and `timeout: 1800` allows the human time to respond.
public struct PiMCPInstaller: AgentMCPInstaller {
    public static let serverName = "superagent"
    public let agent = "pi"
    public let displayName = "pi"

    public init() {}

    public func configURL(home: URL) -> URL {
        home.appendingPathComponent(".pi/agent/mcp.json")
    }

    public func isDetected(home: URL) -> Bool {
        FileManager.default.fileExists(atPath: home.appendingPathComponent(".pi/agent").path)
    }

    public func status(cliPath: String, home: URL) -> AgentHookStatus {
        guard isDetected(home: home) else {
            return AgentHookStatus(agent: agent, displayName: displayName, state: .detectedAbsent)
        }
        let url = configURL(home: home)
        guard FileManager.default.fileExists(atPath: url.path) else {
            return AgentHookStatus(agent: agent, displayName: displayName, state: .notInstalled)
        }
        do {
            let root = try MCPUFileIO.loadJSON(url)
            if let servers = root["mcpServers"], !(servers is [String: Any]) {
                throw HookInstallError.invalidJSON(url.path)
            }
            guard let servers = root["mcpServers"] as? [String: Any],
                  servers[Self.serverName] != nil || servers[MCPInstallerSupport.legacyServerName] != nil else {
                return AgentHookStatus(agent: agent, displayName: displayName, state: .notInstalled)
            }
            if let entry = servers[Self.serverName] as? [String: Any] {
                let command = entry["command"] as? String
                let args = entry["args"] as? [String]
                if command == cliPath, args == ["mcp"] {
                    return AgentHookStatus(
                        agent: agent,
                        displayName: displayName,
                        state: .installed,
                        detail: L10n.t("Reload pi (/reload) or restart it to activate.")
                    )
                }
            }
            return MCPInstallerSupport.staleStatus(agent: agent, displayName: displayName)
        } catch {
            return MCPInstallerSupport.invalidStatus(agent: agent, displayName: displayName, url: url)
        }
    }

    public func install(cliPath: String, home: URL) throws {
        let url = configURL(home: home)
        var root = try MCPUFileIO.loadJSON(url)
        if let servers = root["mcpServers"], !(servers is [String: Any]) {
            throw HookInstallError.invalidJSON(url.path)
        }
        var servers = root["mcpServers"] as? [String: Any] ?? [:]
        if let existing = servers[Self.serverName], !(existing is [String: Any]) {
            throw HookInstallError.invalidJSON(url.path)
        }
        // Drop the entry written by Agent Helper v2.x before the rename.
        servers.removeValue(forKey: MCPInstallerSupport.legacyServerName)
        servers[Self.serverName] = [
            "command": cliPath,
            "args": ["mcp"],
            "description": "Super Agent: ask_human guidance + Screen Capture, Vision OCR, find_text and local image resize tools. Prefer OCR text over screenshots.",
            "exposure": "direct",
            "timeout": 1800,
        ]
        root["mcpServers"] = servers
        try MCPUFileIO.writeJSON(root, to: url)
    }

    public func uninstall(home: URL) throws {
        let url = configURL(home: home)
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        let original = try MCPUFileIO.loadJSON(url)
        var root = original
        guard var servers = root["mcpServers"] as? [String: Any] else { return }
        servers.removeValue(forKey: Self.serverName)
        servers.removeValue(forKey: MCPInstallerSupport.legacyServerName)
        if servers.isEmpty {
            root.removeValue(forKey: "mcpServers")
        } else {
            root["mcpServers"] = servers
        }
        if root.isEmpty, original.isEmpty { return }
        try MCPUFileIO.writeJSON(root, to: url)
    }
}

// MARK: - OpenCode (v2: mcp.servers.<name>, type: local, command: [...])

public struct OpenCodeMCPInstaller: AgentMCPInstaller {
    public let agent = "opencode"
    public let displayName = "OpenCode"

    public init() {}

    private func configDirectory(home: URL) -> URL {
        home.appendingPathComponent(".config/opencode")
    }

    public func configURL(home: URL) -> URL {
        let dir = configDirectory(home: home)
        let fm = FileManager.default
        let json = dir.appendingPathComponent("opencode.json")
        if fm.fileExists(atPath: json.path) { return json }
        let jsonc = dir.appendingPathComponent("opencode.jsonc")
        if fm.fileExists(atPath: jsonc.path) { return jsonc }
        return json
    }

    public func isDetected(home: URL) -> Bool {
        FileManager.default.fileExists(atPath: configDirectory(home: home).path)
    }

    private func loadConfig(_ url: URL) throws -> [String: Any] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return [:] }
        let data: Data
        do { data = try Data(contentsOf: url) } catch {
            throw HookInstallError.io(error.localizedDescription)
        }
        if data.isEmpty { return [:] }
        let text = String(decoding: data, as: UTF8.self)
        let normalized = JSONCText.normalized(text)
        guard let object = try? JSONSerialization.jsonObject(with: Data(normalized.utf8)),
              let root = object as? [String: Any] else {
            throw HookInstallError.invalidJSON(url.path)
        }
        return root
    }

    private func entryMatches(_ entry: [String: Any], cliPath: String) -> Bool {
        let type = entry["type"] as? String
        let command = entry["command"] as? [String]
        let disabled = entry["disabled"] as? Bool ?? false
        return type == "local" && command == [cliPath, "mcp"] && !disabled
    }

    private func staleDetail() -> String {
        L10n.t(MCPInstallerSupport.staleDetailKey)
    }

    public func status(cliPath: String, home: URL) -> AgentHookStatus {
        guard isDetected(home: home) else {
            return AgentHookStatus(agent: agent, displayName: displayName, state: .detectedAbsent)
        }
        let url = configURL(home: home)
        guard FileManager.default.fileExists(atPath: url.path) else {
            return AgentHookStatus(agent: agent, displayName: displayName, state: .notInstalled)
        }
        do {
            let root = try loadConfig(url)
            guard let mcpAny = root["mcp"] else {
                return AgentHookStatus(agent: agent, displayName: displayName, state: .notInstalled)
            }
            guard let mcp = mcpAny as? [String: Any] else {
                throw HookInstallError.invalidJSON(url.path)
            }
            if let serversAny = mcp["servers"] {
                guard let servers = serversAny as? [String: Any] else {
                    throw HookInstallError.invalidJSON(url.path)
                }
                if let entryAny = servers[MCPInstallerSupport.serverName] {
                    guard let entry = entryAny as? [String: Any] else {
                        throw HookInstallError.invalidJSON(url.path)
                    }
                    if entryMatches(entry, cliPath: cliPath) {
                        return AgentHookStatus(
                            agent: agent,
                            displayName: displayName,
                            state: .installed,
                            detail: L10n.t("Reload OpenCode (opencode reload) or restart it to activate.")
                        )
                    }
                    return MCPInstallerSupport.staleStatus(agent: agent, displayName: displayName)
                }
                if servers[MCPInstallerSupport.legacyServerName] != nil {
                    return MCPInstallerSupport.staleStatus(agent: agent, displayName: displayName)
                }
            }
            // Legacy OpenCode v1 layout puts server names directly under `mcp`.
            if mcp[MCPInstallerSupport.serverName] != nil || mcp[MCPInstallerSupport.legacyServerName] != nil {
                return MCPInstallerSupport.staleStatus(agent: agent, displayName: displayName)
            }
            return AgentHookStatus(agent: agent, displayName: displayName, state: .notInstalled)
        } catch {
            return MCPInstallerSupport.invalidStatus(agent: agent, displayName: displayName, url: url)
        }
    }

    public func install(cliPath: String, home: URL) throws {
        let url = configURL(home: home)
        var root = try loadConfig(url)
        if let mcpAny = root["mcp"], !(mcpAny is [String: Any]) {
            throw HookInstallError.invalidJSON(url.path)
        }
        var mcp = root["mcp"] as? [String: Any] ?? [:]
        if let serversAny = mcp["servers"], !(serversAny is [String: Any]) {
            throw HookInstallError.invalidJSON(url.path)
        }
        var servers = mcp["servers"] as? [String: Any] ?? [:]
        // Migrate/remove v1 entries directly under mcp and the old agenthelper name.
        mcp.removeValue(forKey: MCPInstallerSupport.serverName)
        mcp.removeValue(forKey: MCPInstallerSupport.legacyServerName)
        servers.removeValue(forKey: MCPInstallerSupport.legacyServerName)
        if let existing = servers[MCPInstallerSupport.serverName], !(existing is [String: Any]) {
            throw HookInstallError.invalidJSON(url.path)
        }
        servers[MCPInstallerSupport.serverName] = [
            "type": "local",
            "command": [cliPath, "mcp"],
            "timeout": [
                "startup": 30_000,
                "catalog": 30_000,
                "execution": 1_800_000,
            ],
        ]
        mcp["servers"] = servers
        root["mcp"] = mcp
        // Note: opencode.jsonc comments are normalized away when rewriting; the
        // resulting file is still valid JSONC and preserves all configuration.
        try MCPUFileIO.writeJSON(root, to: url)
    }

    public func uninstall(home: URL) throws {
        let url = configURL(home: home)
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        var root = try loadConfig(url)
        guard var mcp = root["mcp"] as? [String: Any] else { return }
        mcp.removeValue(forKey: MCPInstallerSupport.serverName)
        mcp.removeValue(forKey: MCPInstallerSupport.legacyServerName)
        if var servers = mcp["servers"] as? [String: Any] {
            servers.removeValue(forKey: MCPInstallerSupport.serverName)
            servers.removeValue(forKey: MCPInstallerSupport.legacyServerName)
            if servers.isEmpty {
                mcp.removeValue(forKey: "servers")
            } else {
                mcp["servers"] = servers
            }
        }
        if mcp.isEmpty {
            root.removeValue(forKey: "mcp")
        } else {
            root["mcp"] = mcp
        }
        try MCPUFileIO.writeJSON(root, to: url)
    }
}

// MARK: - Claude Code (~/.claude.json mcpServers)

public struct ClaudeMCPInstaller: AgentMCPInstaller {
    public let agent = "claude-code"
    public let displayName = "Claude Code"

    public init() {}

    public func configURL(home: URL) -> URL {
        home.appendingPathComponent(".claude.json")
    }

    public func isDetected(home: URL) -> Bool {
        let fm = FileManager.default
        return fm.fileExists(atPath: home.appendingPathComponent(".claude").path)
            || fm.fileExists(atPath: configURL(home: home).path)
    }

    public func status(cliPath: String, home: URL) -> AgentHookStatus {
        guard isDetected(home: home) else {
            return AgentHookStatus(agent: agent, displayName: displayName, state: .detectedAbsent)
        }
        let url = configURL(home: home)
        guard FileManager.default.fileExists(atPath: url.path) else {
            return AgentHookStatus(agent: agent, displayName: displayName, state: .notInstalled)
        }
        do {
            let root = try MCPUFileIO.loadJSON(url)
            if let servers = root["mcpServers"], !(servers is [String: Any]) {
                throw HookInstallError.invalidJSON(url.path)
            }
            guard let servers = root["mcpServers"] as? [String: Any],
                  servers[MCPInstallerSupport.serverName] != nil
                    || servers[MCPInstallerSupport.legacyServerName] != nil else {
                return AgentHookStatus(agent: agent, displayName: displayName, state: .notInstalled)
            }
            if let entry = servers[MCPInstallerSupport.serverName] as? [String: Any],
               entry["command"] as? String == cliPath,
               entry["args"] as? [String] == ["mcp"] {
                return AgentHookStatus(
                    agent: agent,
                    displayName: displayName,
                    state: .installed,
                    detail: L10n.t("Restart Claude Code to load the MCP server.")
                )
            }
            return MCPInstallerSupport.staleStatus(agent: agent, displayName: displayName)
        } catch {
            return MCPInstallerSupport.invalidStatus(agent: agent, displayName: displayName, url: url)
        }
    }

    public func install(cliPath: String, home: URL) throws {
        let url = configURL(home: home)
        var root = try MCPUFileIO.loadJSON(url)
        if let servers = root["mcpServers"], !(servers is [String: Any]) {
            throw HookInstallError.invalidJSON(url.path)
        }
        var servers = root["mcpServers"] as? [String: Any] ?? [:]
        if let existing = servers[MCPInstallerSupport.serverName], !(existing is [String: Any]) {
            throw HookInstallError.invalidJSON(url.path)
        }
        servers.removeValue(forKey: MCPInstallerSupport.legacyServerName)
        servers[MCPInstallerSupport.serverName] = [
            "type": "stdio",
            "command": cliPath,
            "args": ["mcp"],
        ]
        root["mcpServers"] = servers
        try MCPUFileIO.writeJSON(root, to: url, defaultMode: 0o600)
    }

    public func uninstall(home: URL) throws {
        let url = configURL(home: home)
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        let original = try MCPUFileIO.loadJSON(url)
        var root = original
        guard var servers = root["mcpServers"] as? [String: Any] else { return }
        servers.removeValue(forKey: MCPInstallerSupport.serverName)
        servers.removeValue(forKey: MCPInstallerSupport.legacyServerName)
        if servers.isEmpty {
            root.removeValue(forKey: "mcpServers")
        } else {
            root["mcpServers"] = servers
        }
        if root.isEmpty, original.isEmpty { return }
        try MCPUFileIO.writeJSON(root, to: url)
    }
}

// MARK: - Codex CLI (~/.codex/config.toml)

enum CodexTOML {
    static let superagentHeader = "[mcp_servers.superagent]"
    static let legacyHeader = "[mcp_servers.agenthelper]"

    static func splitLines(_ text: String) -> [String] {
        guard !text.isEmpty else { return [] }
        var lines = text.components(separatedBy: "\n")
        if lines.last == "" { lines.removeLast() }
        return lines
    }

    static func joinLines(_ lines: [String]) -> String {
        lines.isEmpty ? "" : lines.joined(separator: "\n") + "\n"
    }

    static func isTableHeader(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        return trimmed.hasPrefix("[") && trimmed.hasSuffix("]")
    }

    static func sectionLines(in lines: [String], header: String) -> [String]? {
        var collecting = false
        var found = false
        var result: [String] = []
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if collecting {
                if isTableHeader(line) { break }
                result.append(line)
            } else if trimmed == header {
                collecting = true
                found = true
            }
        }
        return found ? result : nil
    }

    static func removingSections(from lines: [String], headers: Set<String>) -> [String] {
        var result: [String] = []
        var skipping = false
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if skipping {
                if isTableHeader(line) { skipping = false } else { continue }
            }
            if headers.contains(trimmed) {
                skipping = true
                continue
            }
            result.append(line)
        }
        return result
    }

    static func escape(_ value: String) -> String {
        var result = ""
        for char in value {
            switch char {
            case "\\": result += "\\\\"
            case "\"": result += "\\\""
            case "\n": result += "\\n"
            case "\r": result += "\\r"
            case "\t": result += "\\t"
            default: result.append(char)
            }
        }
        return result
    }

    static func unescape(_ raw: String) -> String {
        var result = ""
        var escaped = false
        for char in raw {
            if escaped {
                switch char {
                case "n": result.append("\n")
                case "r": result.append("\r")
                case "t": result.append("\t")
                case "\"": result.append("\"")
                case "\\": result.append("\\")
                default: result.append(char)
                }
                escaped = false
            } else if char == "\\" {
                escaped = true
            } else {
                result.append(char)
            }
        }
        return result
    }

    private static func keyValue(_ line: String) -> (key: String, value: String)? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard let eq = trimmed.firstIndex(of: "=") else { return nil }
        let key = trimmed[..<eq].trimmingCharacters(in: .whitespaces)
        let value = trimmed[trimmed.index(after: eq)...].trimmingCharacters(in: .whitespaces)
        return (key, value)
    }

    static func commandValue(in section: [String]) -> String? {
        for line in section {
            guard let (key, value) = keyValue(line), key == "command" else { continue }
            if value.hasPrefix("\"") {
                var raw = ""
                var escaped = false
                var closed = false
                for char in value.dropFirst() {
                    if escaped {
                        raw.append("\\")
                        raw.append(char)
                        escaped = false
                        continue
                    }
                    if char == "\\" {
                        escaped = true
                        continue
                    }
                    if char == "\"" {
                        closed = true
                        break
                    }
                    raw.append(char)
                }
                return closed ? unescape(raw) : nil
            }
            if value.hasPrefix("'"), let end = value.dropFirst().firstIndex(of: "'") {
                return String(value[value.index(after: value.startIndex)..<end])
            }
            return nil
        }
        return nil
    }

    static func argsValue(in section: [String]) -> [String]? {
        for line in section {
            guard let (key, value) = keyValue(line), key == "args" else { continue }
            guard value.hasPrefix("["), let close = value.firstIndex(of: "]") else { return nil }
            let inner = value[value.index(after: value.startIndex)..<close]
            return quotedStrings(in: String(inner))
        }
        return nil
    }

    static func quotedStrings(in text: String) -> [String] {
        var results: [String] = []
        var current: String?
        var escaped = false
        for char in text {
            if current != nil {
                if escaped {
                    current!.append("\\")
                    current!.append(char)
                    escaped = false
                } else if char == "\\" {
                    escaped = true
                } else if char == "\"" {
                    results.append(unescape(current!))
                    current = nil
                } else {
                    current!.append(char)
                }
            } else if char == "\"" {
                current = ""
            }
        }
        return results
    }

    static func installing(text: String, cliPath: String) -> String {
        var lines = splitLines(text)
        lines = removingSections(from: lines, headers: [superagentHeader, legacyHeader])
        while let last = lines.last, last.trimmingCharacters(in: .whitespaces).isEmpty {
            lines.removeLast()
        }
        if !lines.isEmpty { lines.append("") }
        lines.append(superagentHeader)
        lines.append("command = \"\(escape(cliPath))\"")
        lines.append("args = [\"mcp\"]")
        lines.append("startup_timeout_sec = 30")
        lines.append("tool_timeout_sec = 1800")
        return joinLines(lines)
    }

    static func uninstalling(text: String) -> String {
        var lines = splitLines(text)
        lines = removingSections(from: lines, headers: [superagentHeader, legacyHeader])
        while let last = lines.last, last.trimmingCharacters(in: .whitespaces).isEmpty {
            lines.removeLast()
        }
        return joinLines(lines)
    }
}

public struct CodexMCPInstaller: AgentMCPInstaller {
    public let agent = "codex"
    public let displayName = "Codex"

    public init() {}

    public func configURL(home: URL) -> URL {
        home.appendingPathComponent(".codex/config.toml")
    }

    public func isDetected(home: URL) -> Bool {
        FileManager.default.fileExists(atPath: home.appendingPathComponent(".codex").path)
    }

    public func status(cliPath: String, home: URL) -> AgentHookStatus {
        guard isDetected(home: home) else {
            return AgentHookStatus(agent: agent, displayName: displayName, state: .detectedAbsent)
        }
        let url = configURL(home: home)
        guard FileManager.default.fileExists(atPath: url.path),
              let text = try? String(contentsOf: url, encoding: .utf8) else {
            return AgentHookStatus(agent: agent, displayName: displayName, state: .notInstalled)
        }
        let lines = CodexTOML.splitLines(text)
        if let section = CodexTOML.sectionLines(in: lines, header: CodexTOML.superagentHeader) {
            let command = CodexTOML.commandValue(in: section)
            let args = CodexTOML.argsValue(in: section)
            if command == cliPath, args == ["mcp"] {
                return AgentHookStatus(
                    agent: agent,
                    displayName: displayName,
                    state: .installed,
                    detail: L10n.t("Restart Codex to load the MCP server.")
                )
            }
            return MCPInstallerSupport.staleStatus(agent: agent, displayName: displayName)
        }
        if CodexTOML.sectionLines(in: lines, header: CodexTOML.legacyHeader) != nil {
            return MCPInstallerSupport.staleStatus(agent: agent, displayName: displayName)
        }
        return AgentHookStatus(agent: agent, displayName: displayName, state: .notInstalled)
    }

    public func install(cliPath: String, home: URL) throws {
        let url = configURL(home: home)
        let fm = FileManager.default
        let existingText = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        if fm.fileExists(atPath: url.path) { HooksJSONMerger.backupIfNeeded(fileURL: url) }
        let updated = CodexTOML.installing(text: existingText, cliPath: cliPath)
        do {
            try MCPUFileIO.writeData(Data(updated.utf8), to: url)
        } catch {
            throw HookInstallError.io(error.localizedDescription)
        }
    }

    public func uninstall(home: URL) throws {
        let url = configURL(home: home)
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return }
        let existingText = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        let updated = CodexTOML.uninstalling(text: existingText)
        if updated.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            try? fm.removeItem(at: url)
            try? fm.removeItem(atPath: url.path + ".keepawake-backup")
        } else {
            try MCPUFileIO.writeData(Data(updated.utf8), to: url)
        }
    }
}

// MARK: - Registry / auto repair

public struct AgentMCPInstallerRegistry: Sendable {
    public let installers: [any AgentMCPInstaller]

    public init(installers: [any AgentMCPInstaller]) {
        self.installers = installers
    }

    public static func standard() -> AgentMCPInstallerRegistry {
        AgentMCPInstallerRegistry(installers: [
            CodexMCPInstaller(),
            PiMCPInstaller(),
            OpenCodeMCPInstaller(),
            ClaudeMCPInstaller(),
        ])
    }

    public func installer(for agent: String) -> (any AgentMCPInstaller)? {
        let normalized = AgentEventRules.normalizeAgent(agent)
        return installers.first { AgentEventRules.normalizeAgent($0.agent) == normalized }
    }

    public func statuses(
        cliPath: String,
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> [AgentHookStatus] {
        installers.map { $0.status(cliPath: cliPath, home: home) }
    }
}

public struct AgentIntegrationRepairResult: Equatable, Sendable {
    public var repairedHooks: [String] = []
    public var repairedMCP: [String] = []

    public init() {}

    public var isEmpty: Bool { repairedHooks.isEmpty && repairedMCP.isEmpty }
}

/// Repairs managed integrations whose recorded CLI path is stale (for example
/// after moving `SuperAgent.app` to another folder). Only entries that carry
/// our marker and explicitly report `needsRepair` are rewritten.
public enum AgentIntegrationRepair {
    @discardableResult
    public static func repairStale(
        cliPath: String,
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        hookRegistry: HookInstallerRegistry = .standard(),
        mcpRegistry: AgentMCPInstallerRegistry = .standard()
    ) -> AgentIntegrationRepairResult {
        var result = AgentIntegrationRepairResult()
        for installer in hookRegistry.installers {
            let status = installer.status(cliPath: cliPath, home: home)
            guard status.needsRepair else { continue }
            do {
                try installer.install(cliPath: cliPath, home: home)
                result.repairedHooks.append(installer.agent)
            } catch {
                // Best effort; the integration UI still offers manual reinstall.
            }
        }
        for installer in mcpRegistry.installers {
            let status = installer.status(cliPath: cliPath, home: home)
            guard status.needsRepair else { continue }
            do {
                try installer.install(cliPath: cliPath, home: home)
                result.repairedMCP.append(installer.agent)
            } catch {
                // Best effort; the integration UI still offers manual reinstall.
            }
        }
        return result
    }
}
