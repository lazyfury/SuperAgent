import Foundation

/// One audit record for an agent-facing action (screen capture, OCR, human help).
/// Fields are bounded so a misbehaving caller can never write unbounded lines.
public struct AuditEvent: Codable, Equatable, Sendable {
    public var timestamp: String
    public var epoch: Double
    public var tool: String
    public var action: String
    public var ok: Bool
    public var durationMs: Int?
    public var error: String?
    public var detail: String?

    public init(
        tool: String,
        action: String,
        ok: Bool,
        durationMs: Int? = nil,
        error: String? = nil,
        detail: String? = nil,
        timestamp: Date = Date()
    ) {
        self.timestamp = AuditLog.iso8601(timestamp)
        self.epoch = timestamp.timeIntervalSince1970
        self.tool = String(tool.prefix(64))
        self.action = String(action.prefix(120))
        self.ok = ok
        self.durationMs = durationMs
        self.error = error.map { String($0.prefix(500)) }
        self.detail = detail.map { String($0.prefix(500)) }
    }

    private enum CodingKeys: String, CodingKey {
        case timestamp, epoch, tool, action, ok
        case durationMs = "duration_ms"
        case error, detail
    }
}

public protocol AuditLogging: AnyObject, Sendable {
    func append(_ event: AuditEvent)
}

/// Default sink used by tests and by tools that are not wired to an audit log.
public final class NoopAuditLog: AuditLogging, @unchecked Sendable {
    public static let shared = NoopAuditLog()
    public init() {}
    public func append(_ event: AuditEvent) {}
}

/// Append-only JSONL audit trail stored next to the app's IPC socket with
/// owner-only permissions. Rotates to `<file>.1` once the file would exceed
/// `maxBytes`; audit failures never propagate to the calling tool.
public final class AuditLog: AuditLogging, @unchecked Sendable {
    public static let shared = AuditLog()
    public static let directoryName = "SuperAgent"
    public static let fileName = "audit.jsonl"
    public static let defaultMaxBytes = 2 * 1024 * 1024

    public let fileURL: URL
    private let maxBytes: Int
    private let lock = NSLock()
    private let encoder: JSONEncoder

    public static func defaultFileURL(
        fileManager: FileManager = .default,
        homeDirectory: URL? = nil
    ) -> URL {
        let home = homeDirectory ?? fileManager.homeDirectoryForCurrentUser
        return home
            .appendingPathComponent("Library/Application Support", isDirectory: true)
            .appendingPathComponent(directoryName, isDirectory: true)
            .appendingPathComponent(fileName)
    }

    public init(fileURL: URL = AuditLog.defaultFileURL(), maxBytes: Int = AuditLog.defaultMaxBytes) {
        self.fileURL = fileURL
        self.maxBytes = max(1024, maxBytes)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        self.encoder = encoder
    }

    public func append(_ event: AuditEvent) {
        guard let payload = try? encoder.encode(event) else { return }
        var line = payload
        line.append(0x0A)

        lock.lock()
        defer { lock.unlock() }

        let fm = FileManager.default
        let directory = fileURL.deletingLastPathComponent()
        do {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
            rotateIfNeeded(incomingBytes: line.count)
            if !fm.fileExists(atPath: fileURL.path) {
                fm.createFile(
                    atPath: fileURL.path,
                    contents: nil,
                    attributes: [.posixPermissions: 0o600]
                )
            }
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
            let handle = try FileHandle(forWritingTo: fileURL)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: line)
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
        } catch {
            // Best effort: an unwritable audit log must never break a tool call.
        }
    }

    private func rotateIfNeeded(incomingBytes: Int) {
        let fm = FileManager.default
        guard let attributes = try? fm.attributesOfItem(atPath: fileURL.path),
              let size = (attributes[.size] as? NSNumber)?.intValue,
              size > 0,
              size + incomingBytes > maxBytes else { return }
        let rotated = URL(fileURLWithPath: fileURL.path + ".1")
        try? fm.removeItem(at: rotated)
        try? fm.moveItem(at: fileURL, to: rotated)
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: rotated.path)
    }

    /// Reads up to the last `limit` audit lines (newest last). Used by
    /// `superagent audit tail`.
    public static func recentLines(at fileURL: URL = defaultFileURL(), limit: Int = 20) -> [String] {
        guard limit > 0,
              let data = try? Data(contentsOf: fileURL),
              let text = String(data: data, encoding: .utf8) else { return [] }
        let lines = text.split(whereSeparator: \.isNewline).map(String.init).filter { !$0.isEmpty }
        return Array(lines.suffix(limit))
    }

    static func iso8601(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: date)
    }
}
