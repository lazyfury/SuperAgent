import Foundation
import Testing
@testable import AgentHookKit

private func makeTempHome(_ prefix: String = "ah-mcp-inst") -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func readJSONObject(_ url: URL) throws -> [String: Any] {
    let data = try Data(contentsOf: url)
    return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
}

struct CodexMCPInstallerTests {
    @Test func detectedAbsentWithoutCodexDirectory() {
        let home = makeTempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let installer = CodexMCPInstaller()
        #expect(!installer.isDetected(home: home))
        #expect(installer.status(cliPath: "/tmp/superagent", home: home).state == .detectedAbsent)
    }

    @Test func installPreservesExistingConfigAndIsIdempotent() throws {
        let home = makeTempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let codexDir = home.appendingPathComponent(".codex")
        try FileManager.default.createDirectory(at: codexDir, withIntermediateDirectories: true)
        let configURL = codexDir.appendingPathComponent("config.toml")
        let existing = """
        # user config
        model = "gpt-5"

        [mcp_servers.other]
        command = "npx"
        args = ["other-server"]

        [mcp_servers.agenthelper]
        command = "/old/agenthelper"
        args = ["mcp"]
        """
        try existing.write(to: configURL, atomically: true, encoding: .utf8)

        let installer = CodexMCPInstaller()
        #expect(installer.status(cliPath: "/tmp/superagent", home: home).needsRepair)

        try installer.install(cliPath: "/Applications/Super Agent.app/Contents/MacOS/superagent", home: home)
        let status = installer.status(cliPath: "/Applications/Super Agent.app/Contents/MacOS/superagent", home: home)
        #expect(status.state == .installed)

        let text = try String(contentsOf: configURL, encoding: .utf8)
        #expect(text.contains("# user config"))
        #expect(text.contains("model = \"gpt-5\""))
        #expect(text.contains("[mcp_servers.other]"))
        #expect(text.contains("command = \"npx\""))
        #expect(!text.contains("[mcp_servers.agenthelper]"))
        #expect(text.contains("[mcp_servers.superagent]"))
        #expect(text.contains("command = \"/Applications/Super Agent.app/Contents/MacOS/superagent\""))
        #expect(text.contains("args = [\"mcp\"]"))
        #expect(text.contains("tool_timeout_sec = 1800"))

        // Idempotent reinstall: exactly one superagent section.
        try installer.install(cliPath: "/Applications/Super Agent.app/Contents/MacOS/superagent", home: home)
        let reinstalled = try String(contentsOf: configURL, encoding: .utf8)
        #expect(reinstalled.components(separatedBy: "[mcp_servers.superagent]").count == 2)
        #expect(reinstalled.components(separatedBy: "[mcp_servers.other]").count == 2)

        // Different path is flagged for repair.
        let stale = installer.status(cliPath: "/tmp/other/superagent", home: home)
        #expect(stale.state == .notInstalled)
        #expect(stale.needsAttention)
        #expect(stale.needsRepair)

        try installer.install(cliPath: "/tmp/other/superagent", home: home)
        #expect(installer.status(cliPath: "/tmp/other/superagent", home: home).state == .installed)

        try installer.uninstall(home: home)
        let after = try String(contentsOf: configURL, encoding: .utf8)
        #expect(!after.contains("[mcp_servers.superagent]"))
        #expect(after.contains("[mcp_servers.other]"))
        #expect(after.contains("model = \"gpt-5\""))
        #expect(installer.status(cliPath: "/tmp/other/superagent", home: home).state == .notInstalled)
    }

    @Test func installCreatesFileAndUninstallDeletesItWhenOwned() throws {
        let home = makeTempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let codexDir = home.appendingPathComponent(".codex")
        try FileManager.default.createDirectory(at: codexDir, withIntermediateDirectories: true)
        let installer = CodexMCPInstaller()
        try installer.install(cliPath: "/tmp/superagent", home: home)
        let configURL = codexDir.appendingPathComponent("config.toml")
        #expect(FileManager.default.fileExists(atPath: configURL.path))
        #expect(installer.status(cliPath: "/tmp/superagent", home: home).state == .installed)
        try installer.uninstall(home: home)
        #expect(!FileManager.default.fileExists(atPath: configURL.path))
    }
}

struct OpenCodeMCPInstallerTests {
    @Test func installsV2ConfigAndPreservesOtherServers() throws {
        let home = makeTempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let dir = home.appendingPathComponent(".config/opencode")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let configURL = dir.appendingPathComponent("opencode.json")
        let existing = """
        {
          "theme": "dark",
          "mcp": {
            "servers": {
              "other": { "type": "local", "command": ["other-mcp"] }
            }
          }
        }
        """
        try existing.write(to: configURL, atomically: true, encoding: .utf8)

        let installer = OpenCodeMCPInstaller()
        #expect(installer.isDetected(home: home))
        #expect(installer.status(cliPath: "/tmp/superagent", home: home).state == .notInstalled)

        try installer.install(cliPath: "/Applications/SuperAgent.app/Contents/MacOS/superagent", home: home)
        let status = installer.status(cliPath: "/Applications/SuperAgent.app/Contents/MacOS/superagent", home: home)
        #expect(status.state == .installed)

        let root = try readJSONObject(configURL)
        #expect(root["theme"] as? String == "dark")
        let mcp = try #require(root["mcp"] as? [String: Any])
        let servers = try #require(mcp["servers"] as? [String: Any])
        #expect(servers["other"] != nil)
        let entry = try #require(servers["superagent"] as? [String: Any])
        #expect(entry["type"] as? String == "local")
        #expect(entry["command"] as? [String] == ["/Applications/SuperAgent.app/Contents/MacOS/superagent", "mcp"])
        #expect(entry["disabled"] == nil)
        let timeout = try #require(entry["timeout"] as? [String: Any])
        #expect(timeout["execution"] as? Int == 1_800_000)

        let stale = installer.status(cliPath: "/tmp/other/superagent", home: home)
        #expect(stale.state == .notInstalled)
        #expect(stale.needsAttention)
        #expect(stale.needsRepair)

        try installer.uninstall(home: home)
        let after = try readJSONObject(configURL)
        let afterMcp = try #require(after["mcp"] as? [String: Any])
        let afterServers = try #require(afterMcp["servers"] as? [String: Any])
        #expect(afterServers["superagent"] == nil)
        #expect(afterServers["other"] != nil)
        #expect(installer.status(cliPath: "/tmp/other/superagent", home: home).state == .notInstalled)
    }

    @Test func readsJSONCAndMigratesLegacyV1Entries() throws {
        let home = makeTempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let dir = home.appendingPathComponent(".config/opencode")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let configURL = dir.appendingPathComponent("opencode.jsonc")
        let jsonc = """
        {
          // user comment
          "mcp": {
            "superagent": {
              "type": "local",
              "command": ["/old/superagent", "mcp"],
              "enabled": true,
            },
            "servers": {
              "other": { "type": "remote", "url": "https://example.com/mcp", },
            },
          },
        }
        """
        try jsonc.write(to: configURL, atomically: true, encoding: .utf8)

        let installer = OpenCodeMCPInstaller()
        // Uses existing opencode.jsonc when opencode.json does not exist.
        #expect(installer.configURL(home: home).lastPathComponent == "opencode.jsonc")
        let legacy = installer.status(cliPath: "/old/superagent", home: home)
        #expect(legacy.state == .notInstalled)
        #expect(legacy.needsRepair)

        try installer.install(cliPath: "/new/superagent", home: home)
        #expect(installer.status(cliPath: "/new/superagent", home: home).state == .installed)
        let root = try readJSONObject(configURL)
        let mcp = try #require(root["mcp"] as? [String: Any])
        #expect(mcp["superagent"] == nil, "legacy v1 entry must be removed")
        let servers = try #require(mcp["servers"] as? [String: Any])
        #expect(servers["other"] != nil)
        #expect((servers["superagent"] as? [String: Any])?["command"] as? [String] == ["/new/superagent", "mcp"])

        try installer.uninstall(home: home)
        let after = try readJSONObject(configURL)
        let afterMcp = try #require(after["mcp"] as? [String: Any])
        let afterServers = try #require(afterMcp["servers"] as? [String: Any])
        #expect(afterServers["superagent"] == nil)
        #expect(afterServers["other"] != nil)
    }

    @Test func installCreatesConfigAndRemovesEmptyContainers() throws {
        let home = makeTempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let dir = home.appendingPathComponent(".config/opencode")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let installer = OpenCodeMCPInstaller()
        let configURL = installer.configURL(home: home)
        #expect(configURL.lastPathComponent == "opencode.json")
        try installer.install(cliPath: "/tmp/superagent", home: home)
        #expect(installer.status(cliPath: "/tmp/superagent", home: home).state == .installed)
        try installer.uninstall(home: home)
        let root = try readJSONObject(configURL)
        #expect(root["mcp"] == nil)
        #expect(root.isEmpty)
    }

    @Test func invalidJSONIsLeftUntouched() throws {
        let home = makeTempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let dir = home.appendingPathComponent(".config/opencode")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let configURL = dir.appendingPathComponent("opencode.json")
        let invalid = "{ not json"
        try invalid.write(to: configURL, atomically: true, encoding: .utf8)
        let installer = OpenCodeMCPInstaller()

        let status = installer.status(cliPath: "/tmp/superagent", home: home)
        #expect(status.state == .notInstalled)
        #expect(status.needsAttention)
        #expect(throws: HookInstallError.invalidJSON(configURL.path)) {
            try installer.install(cliPath: "/tmp/superagent", home: home)
        }
        #expect(try String(contentsOf: configURL, encoding: .utf8) == invalid)
    }
}

struct ClaudeMCPInstallerTests {
    @Test func installsIntoClaudeJSONPreservingOtherKeys() throws {
        let home = makeTempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let installer = ClaudeMCPInstaller()
        #expect(!installer.isDetected(home: home))
        #expect(installer.status(cliPath: "/tmp/superagent", home: home).state == .detectedAbsent)

        try FileManager.default.createDirectory(at: home.appendingPathComponent(".claude"), withIntermediateDirectories: true)
        let configURL = home.appendingPathComponent(".claude.json")
        let existing = """
        {
          "numStartups": 5,
          "mcpServers": {
            "other": { "type": "stdio", "command": "other", "args": [] }
          }
        }
        """
        try existing.write(to: configURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: configURL.path)

        try installer.install(cliPath: "/Applications/SuperAgent.app/Contents/MacOS/superagent", home: home)
        #expect(installer.status(cliPath: "/Applications/SuperAgent.app/Contents/MacOS/superagent", home: home).state == .installed)
        let root = try readJSONObject(configURL)
        #expect(root["numStartups"] as? Int == 5)
        let servers = try #require(root["mcpServers"] as? [String: Any])
        #expect(servers["other"] != nil)
        let entry = try #require(servers["superagent"] as? [String: Any])
        #expect(entry["type"] as? String == "stdio")
        #expect(entry["command"] as? String == "/Applications/SuperAgent.app/Contents/MacOS/superagent")
        #expect(entry["args"] as? [String] == ["mcp"])
        let attributes = try FileManager.default.attributesOfItem(atPath: configURL.path)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)

        let stale = installer.status(cliPath: "/tmp/other/superagent", home: home)
        #expect(stale.state == .notInstalled)
        #expect(stale.needsRepair)

        try installer.uninstall(home: home)
        let after = try readJSONObject(configURL)
        #expect(after["numStartups"] as? Int == 5)
        let afterServers = try #require(after["mcpServers"] as? [String: Any])
        #expect(afterServers["superagent"] == nil)
        #expect(afterServers["other"] != nil)
    }

    @Test func installCreatesFileAndUninstallRemovesOnlyOurs() throws {
        let home = makeTempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        try FileManager.default.createDirectory(at: home.appendingPathComponent(".claude"), withIntermediateDirectories: true)
        let installer = ClaudeMCPInstaller()
        try installer.install(cliPath: "/tmp/superagent", home: home)
        let configURL = home.appendingPathComponent(".claude.json")
        #expect(FileManager.default.fileExists(atPath: configURL.path))
        try installer.uninstall(home: home)
        let root = try readJSONObject(configURL)
        #expect(root["mcpServers"] == nil)
        #expect(root.isEmpty)
    }

    @Test func invalidJSONIsLeftUntouched() throws {
        let home = makeTempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let configURL = home.appendingPathComponent(".claude.json")
        let invalid = "{ nope"
        try invalid.write(to: configURL, atomically: true, encoding: .utf8)
        let installer = ClaudeMCPInstaller()
        #expect(installer.isDetected(home: home), "existing ~/.claude.json counts as detected")
        let status = installer.status(cliPath: "/tmp/superagent", home: home)
        #expect(status.state == .notInstalled)
        #expect(status.needsAttention)
        #expect(throws: HookInstallError.invalidJSON(configURL.path)) {
            try installer.install(cliPath: "/tmp/superagent", home: home)
        }
        #expect(try String(contentsOf: configURL, encoding: .utf8) == invalid)
    }
}

struct AgentIntegrationRepairTests {
    @Test func repairsStaleHooksAndMCPConfigsOnly() throws {
        let home = makeTempHome("ah-repair")
        defer { try? FileManager.default.removeItem(at: home) }
        try FileManager.default.createDirectory(at: home.appendingPathComponent(".pi/agent"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: home.appendingPathComponent(".config/opencode"), withIntermediateDirectories: true)

        let oldCLI = "/old/SuperAgent.app/Contents/MacOS/superagent"
        let newCLI = "/Applications/SuperAgent.app/Contents/MacOS/superagent"
        let piHooks = PiExtensionInstaller()
        let opencodeHooks = OpenCodePluginInstaller()
        let piMCP = PiMCPInstaller()
        let opencodeMCP = OpenCodeMCPInstaller()
        try piHooks.install(cliPath: oldCLI, home: home)
        try piMCP.install(cliPath: oldCLI, home: home)
        // opencode hooks/MCP are intentionally left uninstalled: repair must not create them.

        #expect(piHooks.status(cliPath: newCLI, home: home).needsRepair)
        #expect(piMCP.status(cliPath: newCLI, home: home).needsRepair)
        #expect(!opencodeHooks.status(cliPath: newCLI, home: home).needsRepair)
        #expect(!opencodeMCP.status(cliPath: newCLI, home: home).needsRepair)

        let result = AgentIntegrationRepair.repairStale(
            cliPath: newCLI,
            home: home,
            hookRegistry: HookInstallerRegistry(installers: [piHooks, opencodeHooks]),
            mcpRegistry: AgentMCPInstallerRegistry(installers: [piMCP, opencodeMCP])
        )
        #expect(result.repairedHooks == ["pi"])
        #expect(result.repairedMCP == ["pi"])
        #expect(piHooks.status(cliPath: newCLI, home: home).state == .installed)
        #expect(piMCP.status(cliPath: newCLI, home: home).state == .installed)
        #expect(opencodeHooks.status(cliPath: newCLI, home: home).state == .notInstalled)
        #expect(opencodeMCP.status(cliPath: newCLI, home: home).state == .notInstalled)
        #expect(!FileManager.default.fileExists(atPath: opencodeMCP.configURL(home: home).path))

        // Second run is a no-op.
        let second = AgentIntegrationRepair.repairStale(
            cliPath: newCLI,
            home: home,
            hookRegistry: HookInstallerRegistry(installers: [piHooks, opencodeHooks]),
            mcpRegistry: AgentMCPInstallerRegistry(installers: [piMCP, opencodeMCP])
        )
        #expect(second.isEmpty)
    }

    @Test func standardMCPRegistryCoversAllAgents() {
        let registry = AgentMCPInstallerRegistry.standard()
        #expect(registry.installers.map(\.agent) == ["codex", "pi", "opencode", "claude-code"])
        #expect(registry.installer(for: "claude")?.agent == "claude-code")
        #expect(registry.installer(for: "codex-cli")?.agent == "codex")
        #expect(registry.installer(for: "unknown") == nil)
    }
}
