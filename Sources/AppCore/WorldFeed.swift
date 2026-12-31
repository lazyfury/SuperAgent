import Foundation

/// Visual category of a world-feed progress message.
public enum WorldFeedKind: String, Codable, Equatable, Sendable, CaseIterable {
    case info
    case progress
    case success
    case warning
    case error
}

public enum WorldFeedDefaults {
    public static let defaultTTL: TimeInterval = 20
    public static let minimumTTL: TimeInterval = 3
    public static let maximumTTL: TimeInterval = 120
    public static let maxMessageLength = 500
    public static let maxTitleLength = 80
    public static let maxAgentLength = 64
    public static let maxSessionLength = 32
    public static let maxHistory = 100
    public static let defaultMaxVisible = 3
    public static let minimumMaxVisible = 1
    public static let maximumMaxVisible = 6
}

/// Incoming progress post from an agent (MCP / CLI / IPC).
public struct WorldFeedPostRequest: Codable, Equatable, Sendable {
    public var message: String
    public var title: String?
    public var agent: String?
    /// Short label distinguishing concurrent sessions/tasks of the same agent.
    public var session: String?
    /// Optional completion percentage (0–100).
    public var progress: Double?
    public var kind: WorldFeedKind?
    /// How long the bubble stays on screen; nil uses the app setting.
    public var ttlSeconds: Double?

    public init(
        message: String,
        title: String? = nil,
        agent: String? = nil,
        session: String? = nil,
        progress: Double? = nil,
        kind: WorldFeedKind? = nil,
        ttlSeconds: Double? = nil
    ) {
        self.message = message
        self.title = title
        self.agent = agent
        self.session = session
        self.progress = progress
        self.kind = kind
        self.ttlSeconds = ttlSeconds
    }

    /// Trims and caps all fields. Returns nil when the message is empty.
    public func normalized() -> WorldFeedPostRequest? {
        let trimmedMessage = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedMessage.isEmpty else { return nil }

        let trimmedTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanedTitle: String? = (trimmedTitle?.isEmpty ?? true)
            ? nil
            : String(trimmedTitle!.prefix(WorldFeedDefaults.maxTitleLength))

        let trimmedAgent = agent?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanedAgent: String? = (trimmedAgent?.isEmpty ?? true)
            ? nil
            : String(trimmedAgent!.prefix(WorldFeedDefaults.maxAgentLength))

        let trimmedSession = session?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanedSession: String? = (trimmedSession?.isEmpty ?? true)
            ? nil
            : String(trimmedSession!.prefix(WorldFeedDefaults.maxSessionLength))

        let cleanedProgress: Double?
        if let progress, progress.isFinite {
            cleanedProgress = min(100, max(0, progress))
        } else {
            cleanedProgress = nil
        }

        let cleanedTTL: Double?
        if let ttlSeconds, ttlSeconds.isFinite {
            cleanedTTL = min(WorldFeedDefaults.maximumTTL, max(WorldFeedDefaults.minimumTTL, ttlSeconds))
        } else {
            cleanedTTL = nil
        }

        return WorldFeedPostRequest(
            message: String(trimmedMessage.prefix(WorldFeedDefaults.maxMessageLength)),
            title: cleanedTitle,
            agent: cleanedAgent,
            session: cleanedSession,
            progress: cleanedProgress,
            kind: kind ?? .info,
            ttlSeconds: cleanedTTL
        )
    }

    /// TTL after normalization, falling back to the default display duration.
    public var effectiveTTL: TimeInterval {
        let value = ttlSeconds ?? WorldFeedDefaults.defaultTTL
        return min(WorldFeedDefaults.maximumTTL, max(WorldFeedDefaults.minimumTTL, value))
    }
}

/// One stored world-feed message (history keeps it after it leaves the overlay).
public struct WorldFeedMessage: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var agent: String
    public var session: String?
    public var title: String?
    public var message: String
    public var progress: Double?
    public var kind: WorldFeedKind
    public var createdAt: Double
    public var expiresAt: Double

    public init(
        id: String,
        agent: String,
        session: String? = nil,
        title: String? = nil,
        message: String,
        progress: Double? = nil,
        kind: WorldFeedKind = .info,
        createdAt: Double,
        expiresAt: Double
    ) {
        self.id = id
        self.agent = agent
        self.session = session
        self.title = title
        self.message = message
        self.progress = progress
        self.kind = kind
        self.createdAt = createdAt
        self.expiresAt = expiresAt
    }

    /// Human-readable sender label, e.g. `opencode·a1b`.
    public var displayLabel: String {
        if let session, !session.isEmpty {
            return "\(agent)·\(session)"
        }
        return agent
    }
}

/// Short deterministic session tag derived from a process id, used as a
/// fallback so concurrent agent sessions/processes can be told apart even
/// when the caller does not pass an explicit session label.
public enum WorldFeedSessionTag {
    private static let alphabet = Array("0123456789abcdefghijklmnopqrstuvwxyz")

    public static func tag(forPID pid: Int32) -> String {
        guard pid > 0 else { return "000" }
        var value = Int(UInt32(bitPattern: pid))
        var chars: [Character] = []
        repeat {
            chars.insert(alphabet[value % alphabet.count], at: 0)
            value /= alphabet.count
        } while value > 0 && chars.count < 3
        while chars.count < 3 {
            chars.insert("0", at: 0)
        }
        return String(chars)
    }
}
