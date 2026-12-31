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
    public static let maxHistory = 100
    public static let defaultMaxVisible = 4
    public static let minimumMaxVisible = 1
    public static let maximumMaxVisible = 6
}

/// Incoming progress post from an agent (MCP / CLI / IPC).
public struct WorldFeedPostRequest: Codable, Equatable, Sendable {
    public var message: String
    public var title: String?
    public var agent: String?
    /// Optional completion percentage (0–100).
    public var progress: Double?
    public var kind: WorldFeedKind?
    /// How long the bubble stays on screen; nil uses the app setting.
    public var ttlSeconds: Double?

    public init(
        message: String,
        title: String? = nil,
        agent: String? = nil,
        progress: Double? = nil,
        kind: WorldFeedKind? = nil,
        ttlSeconds: Double? = nil
    ) {
        self.message = message
        self.title = title
        self.agent = agent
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
    public var title: String?
    public var message: String
    public var progress: Double?
    public var kind: WorldFeedKind
    public var createdAt: Double
    public var expiresAt: Double

    public init(
        id: String,
        agent: String,
        title: String? = nil,
        message: String,
        progress: Double? = nil,
        kind: WorldFeedKind = .info,
        createdAt: Double,
        expiresAt: Double
    ) {
        self.id = id
        self.agent = agent
        self.title = title
        self.message = message
        self.progress = progress
        self.kind = kind
        self.createdAt = createdAt
        self.expiresAt = expiresAt
    }
}
