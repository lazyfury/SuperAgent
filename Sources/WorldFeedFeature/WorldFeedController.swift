import AgentHookKit
import AppCore
import Foundation
import Observation

/// Presentation sink for the bottom-left overlay. The app uses
/// `WorldFeedOverlayController`; tests inject a fake.
@MainActor
public protocol WorldFeedPresenting: AnyObject {
    /// Receives currently visible messages, oldest first (newest last/bottom).
    func show(_ messages: [WorldFeedMessage])
}

/// Owns the world-feed history, visibility/expiry ticker, filtering state and
/// persistence. Agent posts arrive via `WorldFeedTool.handleHookRequest`.
@MainActor
@Observable
public final class WorldFeedController {
    @ObservationIgnored private let presenter: (any WorldFeedPresenting)?
    @ObservationIgnored private let settings: SettingsStore?
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let storeURL: URL?
    @ObservationIgnored private var timer: Timer?

    /// Full history, newest first.
    public private(set) var messages: [WorldFeedMessage] = []
    /// Messages currently shown in the overlay, oldest first (newest last).
    public private(set) var visible: [WorldFeedMessage] = []

    // Main-window filtering state.
    public var filterAgent: String?
    /// Filters by exact sender label (`agent·session` or `agent`).
    public var filterSessionKey: String?
    public var filterKind: WorldFeedKind?
    public var filterQuery: String = ""

    public var maxHistory: Int = WorldFeedDefaults.maxHistory

    public init(
        presenter: (any WorldFeedPresenting)? = nil,
        settings: SettingsStore? = nil,
        now: @escaping () -> Date = Date.init,
        storeURL: URL? = WorldFeedController.defaultStoreURL()
    ) {
        self.presenter = presenter
        self.settings = settings
        self.now = now
        self.storeURL = storeURL
        if let storeURL {
            self.messages = Self.loadMessages(from: storeURL)
        }
        refreshVisible()
    }

    public static func defaultStoreURL(
        fileManager: FileManager = .default,
        homeDirectory: URL? = nil
    ) -> URL {
        let home = homeDirectory ?? fileManager.homeDirectoryForCurrentUser
        return home
            .appendingPathComponent("Library/Application Support", isDirectory: true)
            .appendingPathComponent("SuperAgent", isDirectory: true)
            .appendingPathComponent("world-feed.json")
    }

    // MARK: Lifecycle

    public func start() {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.tick()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        refreshVisible()
    }

    public func stop() {
        timer?.invalidate()
        timer = nil
        if !visible.isEmpty {
            visible = []
            presenter?.show([])
        }
    }

    // MARK: Posting

    /// Normalizes and stores a new progress message, then refreshes the overlay.
    @discardableResult
    public func submit(_ rawRequest: WorldFeedPostRequest) -> WorldFeedMessage? {
        guard let request = rawRequest.normalized() else { return nil }
        let timestamp = now()
        let configuredTTL = settings?.worldFeedDefaultTTL ?? WorldFeedDefaults.defaultTTL
        let ttl = request.ttlSeconds ?? configuredTTL
        let clampedTTL = min(WorldFeedDefaults.maximumTTL, max(WorldFeedDefaults.minimumTTL, ttl))
        let message = WorldFeedMessage(
            id: UUID().uuidString.lowercased(),
            agent: request.agent ?? "agent",
            session: request.session,
            title: request.title,
            message: request.message,
            progress: request.progress,
            kind: request.kind ?? .info,
            createdAt: timestamp.timeIntervalSince1970,
            expiresAt: timestamp.addingTimeInterval(clampedTTL).timeIntervalSince1970
        )
        messages.insert(message, at: 0)
        trimHistory()
        persist()
        refreshVisible()
        return message
    }

    // MARK: Visibility / expiry

    public func tick() {
        refreshVisible()
    }

    /// Recomputes which messages should be visible in the overlay right now.
    public func refreshVisible() {
        let epoch = now().timeIntervalSince1970
        let overlayEnabled = settings?.worldFeedOverlayEnabled ?? true
        let maxVisible = max(
            WorldFeedDefaults.minimumMaxVisible,
            min(WorldFeedDefaults.maximumMaxVisible, settings?.worldFeedMaxVisible ?? WorldFeedDefaults.defaultMaxVisible)
        )
        let next: [WorldFeedMessage]
        if overlayEnabled {
            let active = messages.filter { $0.expiresAt > epoch }.prefix(maxVisible)
            next = Array(active.reversed())
        } else {
            next = []
        }
        if next != visible {
            visible = next
            presenter?.show(next)
        }
    }

    // MARK: History management

    public func clearHistory() {
        messages.removeAll()
        persist()
        refreshVisible()
    }

    public func remove(id: String) {
        messages.removeAll { $0.id == id }
        persist()
        refreshVisible()
    }

    public func clearFilters() {
        filterAgent = nil
        filterSessionKey = nil
        filterKind = nil
        filterQuery = ""
    }

    public var availableAgents: [String] {
        Array(Set(messages.map(\.agent))).sorted()
    }

    /// Distinct sender labels (`agent·session` / `agent`) for session filtering.
    public var availableSessionKeys: [String] {
        Array(Set(messages.map(\.displayLabel))).sorted()
    }

    public var filteredMessages: [WorldFeedMessage] {
        let query = filterQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        return messages.filter { message in
            if let filterAgent, message.agent != filterAgent { return false }
            if let filterSessionKey, message.displayLabel != filterSessionKey { return false }
            if let filterKind, message.kind != filterKind { return false }
            if !query.isEmpty {
                let haystack = [message.agent, message.session ?? "", message.title ?? "", message.message].joined(separator: "\n")
                if !haystack.localizedCaseInsensitiveContains(query) { return false }
            }
            return true
        }
    }

    public var hasActiveFilters: Bool {
        filterAgent != nil
            || filterSessionKey != nil
            || filterKind != nil
            || !filterQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func trimHistory() {
        let limit = max(1, maxHistory)
        if messages.count > limit {
            messages.removeLast(messages.count - limit)
        }
    }

    // MARK: Persistence

    private func persist() {
        guard let storeURL else { return }
        do {
            let fm = FileManager.default
            try fm.createDirectory(at: storeURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            let data = try encoder.encode(messages)
            try data.write(to: storeURL, options: .atomic)
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: storeURL.path)
        } catch {
            // History persistence is best effort.
        }
    }

    private static func loadMessages(from url: URL) -> [WorldFeedMessage] {
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode([WorldFeedMessage].self, from: data) else {
            return []
        }
        return Array(decoded.prefix(WorldFeedDefaults.maxHistory))
    }
}
