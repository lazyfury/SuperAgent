import Foundation
import Testing
@testable import AppCore

struct AuditLogTests {
    private func makeTempDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("SuperAgentAuditTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func appendsJSONLinesWithOwnerOnlyPermissions() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("nested/audit.jsonl")
        let log = AuditLog(fileURL: file, maxBytes: 64 * 1024)

        log.append(AuditEvent(tool: "ocr", action: "ocr_screen", ok: true, durationMs: 42, detail: "12 chars"))
        log.append(AuditEvent(tool: "human", action: "request", ok: false, error: "denied"))

        let text = try String(contentsOf: file, encoding: .utf8)
        let lines = text.split(whereSeparator: \.isNewline)
        #expect(lines.count == 2)
        let decoder = JSONDecoder()
        let first = try decoder.decode(AuditEvent.self, from: Data(lines[0].utf8))
        #expect(first.tool == "ocr")
        #expect(first.action == "ocr_screen")
        #expect(first.ok)
        #expect(first.durationMs == 42)
        #expect(first.detail == "12 chars")
        #expect(!first.timestamp.isEmpty)
        let second = try decoder.decode(AuditEvent.self, from: Data(lines[1].utf8))
        #expect(second.tool == "human")
        #expect(!second.ok)
        #expect(second.error == "denied")

        let fileAttrs = try FileManager.default.attributesOfItem(atPath: file.path)
        #expect((fileAttrs[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        let dirAttrs = try FileManager.default.attributesOfItem(atPath: file.deletingLastPathComponent().path)
        #expect((dirAttrs[.posixPermissions] as? NSNumber)?.intValue == 0o700)
    }

    @Test func rotatesWhenExceedingMaxBytes() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("audit.jsonl")
        let log = AuditLog(fileURL: file, maxBytes: 1024)

        for index in 0..<20 {
            log.append(AuditEvent(
                tool: "screen-capture",
                action: "capture_screen",
                ok: true,
                detail: String(repeating: "x", count: 80) + "-\(index)"
            ))
        }
        #expect(FileManager.default.fileExists(atPath: file.path))
        #expect(FileManager.default.fileExists(atPath: file.path + ".1"))

        let recent = AuditLog.recentLines(at: file, limit: 100)
        #expect(!recent.isEmpty)
        for line in recent {
            #expect((try? JSONDecoder().decode(AuditEvent.self, from: Data(line.utf8))) != nil)
        }
        let attrs = try FileManager.default.attributesOfItem(atPath: file.path + ".1")
        #expect((attrs[.posixPermissions] as? NSNumber)?.intValue == 0o600)
    }

    @Test func boundsFieldsAndHonorsRecentLimit() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("audit.jsonl")
        let log = AuditLog(fileURL: file, maxBytes: 1024 * 1024)

        let event = AuditEvent(
            tool: String(repeating: "t", count: 100),
            action: String(repeating: "a", count: 300),
            ok: true,
            error: String(repeating: "e", count: 900),
            detail: String(repeating: "d", count: 900)
        )
        #expect(event.tool.count == 64)
        #expect(event.action.count == 120)
        #expect(event.error?.count == 500)
        #expect(event.detail?.count == 500)
        log.append(event)

        for index in 0..<5 {
            log.append(AuditEvent(tool: "ocr", action: "action-\(index)", ok: true))
        }
        let recent = AuditLog.recentLines(at: file, limit: 3)
        #expect(recent.count == 3)
        let actions = recent.compactMap {
            (try? JSONDecoder().decode(AuditEvent.self, from: Data($0.utf8)))?.action
        }
        #expect(actions == ["action-2", "action-3", "action-4"])
        #expect(AuditLog.recentLines(at: file, limit: 0).isEmpty)
    }

    @Test func noopLogIsSilent() {
        let log = NoopAuditLog()
        log.append(AuditEvent(tool: "ocr", action: "ocr_screen", ok: true))
    }
}
