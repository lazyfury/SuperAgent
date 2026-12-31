import Foundation
import Observation

/// Immutable snapshot of all user settings, read by the coordinator.
public struct Settings: Equatable, Sendable {
    public var defaultMode: AwakeMode = .screenOn
    public var defaultDuration: DurationOption = .indefinite
    public var batteryGuardEnabled = false
    public var batteryGuardThreshold = 20
    public var notifyOnAutoStop = true
    public var showCountdownInMenuBar = true
    public var hideMenuBarIcon = false
    // Silent startup behavior
    public var silentLaunchAtLogin = true
    public var silentLaunchForToolRequests = true
    // Agents
    public var agentsEnabled = true
    public var agentMode: AwakeMode = .screenOn
    public var agentIdleTTL: TimeInterval = 30 * 60
    public var agentMaxLease: TimeInterval = 12 * 3600
    public var showAgentBadge = true
    public var keepAwakeOnSessionStart = false
    /// Privacy switch: when false, agent-originated screen capture / OCR
    /// requests are rejected while human-initiated UI actions keep working.
    public var agentScreenToolsEnabled = true
    // World Feed (agent progress overlay)
    public var worldFeedOverlayEnabled = true
    public var worldFeedDefaultTTL: TimeInterval = WorldFeedDefaults.defaultTTL
    public var worldFeedMaxVisible: Int = WorldFeedDefaults.defaultMaxVisible

    public init() {}
}

/// Observable, UserDefaults-backed settings store. One key per setting keeps
/// values inspectable with `defaults read` and tolerant to schema changes.
@MainActor
@Observable
public final class SettingsStore {
    public enum Keys {
        public static let prefix = "ka."
        public static let defaultMode = prefix + "defaultMode"
        public static let defaultDuration = prefix + "defaultDurationSeconds"
        public static let batteryGuardEnabled = prefix + "batteryGuardEnabled"
        public static let batteryGuardThreshold = prefix + "batteryGuardThreshold"
        public static let notifyOnAutoStop = prefix + "notifyOnAutoStop"
        public static let showCountdownInMenuBar = prefix + "showCountdownInMenuBar"
        public static let hideMenuBarIcon = prefix + "hideMenuBarIcon"
        public static let silentLaunchAtLogin = prefix + "silentLaunchAtLogin"
        public static let silentLaunchForToolRequests = prefix + "silentLaunchForToolRequests"
        public static let agentsEnabled = prefix + "agentsEnabled"
        public static let agentMode = prefix + "agentMode"
        public static let agentIdleTTL = prefix + "agentIdleTTL"
        public static let agentMaxLease = prefix + "agentMaxLease"
        public static let showAgentBadge = prefix + "showAgentBadge"
        public static let keepAwakeOnSessionStart = prefix + "keepAwakeOnSessionStart"
        public static let agentScreenToolsEnabled = prefix + "agentScreenToolsEnabled"
        public static let lastScreenRegion = prefix + "lastScreenRegion"
        public static let worldFeedOverlayEnabled = prefix + "worldFeedOverlayEnabled"
        public static let worldFeedDefaultTTL = prefix + "worldFeedDefaultTTL"
        public static let worldFeedMaxVisible = prefix + "worldFeedMaxVisible"
    }

    @ObservationIgnored private let defaults: UserDefaults

    public var defaultMode: AwakeMode {
        didSet { defaults.set(defaultMode.rawValue, forKey: Keys.defaultMode) }
    }

    public var defaultDuration: DurationOption {
        didSet {
            defaults.set(Int(defaultDuration.seconds ?? 0), forKey: Keys.defaultDuration)
        }
    }

    public var batteryGuardEnabled: Bool {
        didSet { defaults.set(batteryGuardEnabled, forKey: Keys.batteryGuardEnabled) }
    }

    public var batteryGuardThreshold: Int {
        didSet {
            let clamped = min(90, max(5, batteryGuardThreshold))
            if clamped != batteryGuardThreshold {
                batteryGuardThreshold = clamped
            }
            defaults.set(batteryGuardThreshold, forKey: Keys.batteryGuardThreshold)
        }
    }

    public var notifyOnAutoStop: Bool {
        didSet { defaults.set(notifyOnAutoStop, forKey: Keys.notifyOnAutoStop) }
    }

    public var showCountdownInMenuBar: Bool {
        didSet { defaults.set(showCountdownInMenuBar, forKey: Keys.showCountdownInMenuBar) }
    }

    /// Hides the status bar item while the app keeps running in the background.
    /// Recovery: Settings via `superagent://settings` or `superagent settings`.
    public var hideMenuBarIcon: Bool {
        didSet { defaults.set(hideMenuBarIcon, forKey: Keys.hideMenuBarIcon) }
    }

    public var agentsEnabled: Bool {
        didSet { defaults.set(agentsEnabled, forKey: Keys.agentsEnabled) }
    }

    public var agentMode: AwakeMode {
        didSet { defaults.set(agentMode.rawValue, forKey: Keys.agentMode) }
    }

    public var agentIdleTTL: TimeInterval {
        didSet {
            let clamped = min(120 * 60, max(5 * 60, agentIdleTTL))
            if clamped != agentIdleTTL {
                agentIdleTTL = clamped
            }
            defaults.set(Int(agentIdleTTL), forKey: Keys.agentIdleTTL)
        }
    }

    public var agentMaxLease: TimeInterval {
        didSet { defaults.set(Int(agentMaxLease), forKey: Keys.agentMaxLease) }
    }

    public var showAgentBadge: Bool {
        didSet { defaults.set(showAgentBadge, forKey: Keys.showAgentBadge) }
    }

    public var keepAwakeOnSessionStart: Bool {
        didSet { defaults.set(keepAwakeOnSessionStart, forKey: Keys.keepAwakeOnSessionStart) }
    }

    public var agentScreenToolsEnabled: Bool {
        didSet { defaults.set(agentScreenToolsEnabled, forKey: Keys.agentScreenToolsEnabled) }
    }

    public var worldFeedOverlayEnabled: Bool {
        didSet { defaults.set(worldFeedOverlayEnabled, forKey: Keys.worldFeedOverlayEnabled) }
    }

    public var worldFeedDefaultTTL: TimeInterval {
        didSet {
            let clamped = min(
                WorldFeedDefaults.maximumTTL,
                max(WorldFeedDefaults.minimumTTL, worldFeedDefaultTTL)
            )
            if clamped != worldFeedDefaultTTL {
                worldFeedDefaultTTL = clamped
            }
            defaults.set(Int(worldFeedDefaultTTL), forKey: Keys.worldFeedDefaultTTL)
        }
    }

    public var worldFeedMaxVisible: Int {
        didSet {
            let clamped = min(
                WorldFeedDefaults.maximumMaxVisible,
                max(WorldFeedDefaults.minimumMaxVisible, worldFeedMaxVisible)
            )
            if clamped != worldFeedMaxVisible {
                worldFeedMaxVisible = clamped
            }
            defaults.set(worldFeedMaxVisible, forKey: Keys.worldFeedMaxVisible)
        }
    }

    /// When launching at login, stay in the menu bar without showing the main window.
    public var silentLaunchAtLogin: Bool {
        didSet { defaults.set(silentLaunchAtLogin, forKey: Keys.silentLaunchAtLogin) }
    }

    /// When CLI/MCP/hook requests launch the app in the background, don't show the main window.
    public var silentLaunchForToolRequests: Bool {
        didSet { defaults.set(silentLaunchForToolRequests, forKey: Keys.silentLaunchForToolRequests) }
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults

        self.defaultMode = (defaults.string(forKey: Keys.defaultMode))
            .flatMap(AwakeMode.init(rawValue:)) ?? .screenOn

        let durationSeconds = defaults.object(forKey: Keys.defaultDuration) as? Int ?? 0
        self.defaultDuration = durationSeconds > 0
            ? .minutes(max(1, durationSeconds / 60))
            : .indefinite

        self.batteryGuardEnabled = defaults.object(forKey: Keys.batteryGuardEnabled) as? Bool ?? false
        self.batteryGuardThreshold = defaults.object(forKey: Keys.batteryGuardThreshold) as? Int ?? 20
        self.notifyOnAutoStop = defaults.object(forKey: Keys.notifyOnAutoStop) as? Bool ?? true
        self.showCountdownInMenuBar = defaults.object(forKey: Keys.showCountdownInMenuBar) as? Bool ?? true
        self.hideMenuBarIcon = defaults.object(forKey: Keys.hideMenuBarIcon) as? Bool ?? false
        self.silentLaunchAtLogin = defaults.object(forKey: Keys.silentLaunchAtLogin) as? Bool ?? true
        self.silentLaunchForToolRequests = defaults.object(forKey: Keys.silentLaunchForToolRequests) as? Bool ?? true
        self.agentsEnabled = defaults.object(forKey: Keys.agentsEnabled) as? Bool ?? true
        self.agentMode = (defaults.string(forKey: Keys.agentMode))
            .flatMap(AwakeMode.init(rawValue:)) ?? .screenOn
        self.agentIdleTTL = defaults.object(forKey: Keys.agentIdleTTL) as? TimeInterval ?? 30 * 60
        self.agentMaxLease = defaults.object(forKey: Keys.agentMaxLease) as? TimeInterval ?? 12 * 3600
        self.showAgentBadge = defaults.object(forKey: Keys.showAgentBadge) as? Bool ?? true
        self.keepAwakeOnSessionStart = defaults.object(forKey: Keys.keepAwakeOnSessionStart) as? Bool ?? false
        self.agentScreenToolsEnabled = defaults.object(forKey: Keys.agentScreenToolsEnabled) as? Bool ?? true
        self.worldFeedOverlayEnabled = defaults.object(forKey: Keys.worldFeedOverlayEnabled) as? Bool ?? true
        let worldFeedTTL = defaults.object(forKey: Keys.worldFeedDefaultTTL) as? TimeInterval
            ?? WorldFeedDefaults.defaultTTL
        self.worldFeedDefaultTTL = min(
            WorldFeedDefaults.maximumTTL,
            max(WorldFeedDefaults.minimumTTL, worldFeedTTL)
        )
        let maxVisible = defaults.object(forKey: Keys.worldFeedMaxVisible) as? Int
            ?? WorldFeedDefaults.defaultMaxVisible
        self.worldFeedMaxVisible = min(
            WorldFeedDefaults.maximumMaxVisible,
            max(WorldFeedDefaults.minimumMaxVisible, maxVisible)
        )
    }

    /// Copies preferences from earlier names (Agent Helper v2.x and KeepAwake
    /// ≤ 1.x) into the new domain on first launch. No-op when the new domain
    /// already has settings. Entries earlier in the list have higher priority.
    public static func migrateLegacyDefaultsIfNeeded(
        to defaults: UserDefaults,
        from legacySuiteNames: [String] = AppInfo.legacyBundleIdentifiers
    ) {
        let allKeys = [
            Keys.defaultMode, Keys.defaultDuration, Keys.batteryGuardEnabled,
            Keys.batteryGuardThreshold, Keys.notifyOnAutoStop, Keys.showCountdownInMenuBar,
            Keys.hideMenuBarIcon, Keys.silentLaunchAtLogin, Keys.silentLaunchForToolRequests,
            Keys.agentsEnabled, Keys.agentMode,
            Keys.agentIdleTTL, Keys.agentMaxLease, Keys.showAgentBadge, Keys.keepAwakeOnSessionStart,
            Keys.agentScreenToolsEnabled, Keys.worldFeedOverlayEnabled,
            Keys.worldFeedDefaultTTL, Keys.worldFeedMaxVisible,
        ]
        // Only migrate into an empty new domain; checking a single key (e.g.
        // defaultMode, which is rarely written) would re-run the migration and
        // overwrite newer values.
        let alreadyHasSettings = allKeys.contains { defaults.object(forKey: $0) != nil }
        guard !alreadyHasSettings else { return }
        // Earlier entries have higher priority: Agent Helper v2.x before KeepAwake ≤ 1.x.
        for suiteName in legacySuiteNames {
            guard let legacy = UserDefaults(suiteName: suiteName) else { continue }
            for key in allKeys where defaults.object(forKey: key) == nil {
                if let value = legacy.object(forKey: key) {
                    defaults.set(value, forKey: key)
                }
            }
        }
    }

    public static func migrateLegacyDefaultsIfNeeded(
        to defaults: UserDefaults,
        from legacySuiteName: String
    ) {
        migrateLegacyDefaultsIfNeeded(to: defaults, from: [legacySuiteName])
    }

    public var snapshot: Settings {
        var s = Settings()
        s.defaultMode = defaultMode
        s.defaultDuration = defaultDuration
        s.batteryGuardEnabled = batteryGuardEnabled
        s.batteryGuardThreshold = batteryGuardThreshold
        s.notifyOnAutoStop = notifyOnAutoStop
        s.showCountdownInMenuBar = showCountdownInMenuBar
        s.hideMenuBarIcon = hideMenuBarIcon
        s.silentLaunchAtLogin = silentLaunchAtLogin
        s.silentLaunchForToolRequests = silentLaunchForToolRequests
        s.agentsEnabled = agentsEnabled
        s.agentMode = agentMode
        s.agentIdleTTL = agentIdleTTL
        s.agentMaxLease = agentMaxLease
        s.showAgentBadge = showAgentBadge
        s.keepAwakeOnSessionStart = keepAwakeOnSessionStart
        s.agentScreenToolsEnabled = agentScreenToolsEnabled
        s.worldFeedOverlayEnabled = worldFeedOverlayEnabled
        s.worldFeedDefaultTTL = worldFeedDefaultTTL
        s.worldFeedMaxVisible = worldFeedMaxVisible
        return s
    }
}
