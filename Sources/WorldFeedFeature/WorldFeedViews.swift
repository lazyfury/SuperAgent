import AppCore
import SwiftUI

func worldFeedColor(for kind: WorldFeedKind) -> Color {
    switch kind {
    case .info: return Color(red: 0.30, green: 0.56, blue: 0.98)
    case .progress: return Color(red: 0.10, green: 0.62, blue: 0.88)
    case .success: return Color(red: 0.18, green: 0.70, blue: 0.38)
    case .warning: return Color(red: 0.92, green: 0.58, blue: 0.10)
    case .error: return Color(red: 0.90, green: 0.25, blue: 0.28)
    }
}

func worldFeedIcon(for kind: WorldFeedKind) -> String {
    switch kind {
    case .info: return "bubble.left.fill"
    case .progress: return "chart.bar.fill"
    case .success: return "checkmark.circle.fill"
    case .warning: return "exclamationmark.triangle.fill"
    case .error: return "xmark.octagon.fill"
    }
}

// MARK: - Popover

public struct WorldFeedPopoverView: View {
    public static let contentSize = CGSize(width: 320, height: 176)

    private let controller: WorldFeedController

    public init(controller: WorldFeedController) {
        self.controller = controller
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "text.bubble.fill")
                    .foregroundStyle(Color.accentColor)
                Text(L10n.t("World Feed"))
                    .font(.callout.weight(.semibold))
                Spacer(minLength: 0)
                if controller.visible.isEmpty {
                    Text(L10n.t("Idle"))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                } else {
                    Text(L10n.format("%d live", controller.visible.count))
                        .font(.caption2)
                        .foregroundStyle(.green)
                }
            }
            Divider()
            if let latest = controller.visible.last {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        Image(systemName: worldFeedIcon(for: latest.kind))
                            .font(.system(size: 11))
                            .foregroundStyle(worldFeedColor(for: latest.kind))
                        Text(latest.displayLabel)
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                        if let title = latest.title, !title.isEmpty {
                            Text("· " + title)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 0)
                        if let progress = latest.progress {
                            Text("\(Int(progress.rounded()))%")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                    Text(latest.message)
                        .font(.callout)
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                Text(L10n.t("Agents post progress updates here via MCP report_progress or `superagent report`."))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(width: Self.contentSize.width, height: Self.contentSize.height, alignment: .topLeading)
        .onAppear { controller.refreshVisible() }
    }
}

// MARK: - Main window (history + filters)

public struct WorldFeedMainView: View {
    private let controller: WorldFeedController
    private let settings: SettingsStore

    public init(controller: WorldFeedController, settings: SettingsStore) {
        self.controller = controller
        self.settings = settings
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            settingsCard
            historyCard
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onAppear { controller.refreshVisible() }
    }

    private var ttlChoices: [Int] {
        let current = Int(settings.worldFeedDefaultTTL.rounded())
        let presets = [8, 15, 20, 30, 60]
        return presets.contains(current) ? presets : (presets + [current]).sorted()
    }

    private var maxVisibleChoices: [Int] {
        let current = settings.worldFeedMaxVisible
        let presets = Array(WorldFeedDefaults.minimumMaxVisible...WorldFeedDefaults.maximumMaxVisible)
        return presets.contains(current) ? presets : (presets + [current]).sorted()
    }

    private var settingsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L10n.t("World Feed"))
                .font(.headline)
            Toggle(L10n.t("Show world feed overlay"), isOn: Binding(
                get: { settings.worldFeedOverlayEnabled },
                set: { newValue in
                    settings.worldFeedOverlayEnabled = newValue
                    controller.refreshVisible()
                }
            ))
            HStack(spacing: 16) {
                Picker(L10n.t("Default display duration"), selection: Binding(
                    get: { Int(settings.worldFeedDefaultTTL.rounded()) },
                    set: { newValue in
                        settings.worldFeedDefaultTTL = TimeInterval(newValue)
                        controller.refreshVisible()
                    }
                )) {
                    ForEach(ttlChoices, id: \.self) { value in
                        Text(L10n.format("%d s", value)).tag(value)
                    }
                }
                .frame(maxWidth: 260)
                Picker(L10n.t("Max messages on screen"), selection: Binding(
                    get: { settings.worldFeedMaxVisible },
                    set: { newValue in
                        settings.worldFeedMaxVisible = newValue
                        controller.refreshVisible()
                    }
                )) {
                    ForEach(maxVisibleChoices, id: \.self) { value in
                        Text("\(value)").tag(value)
                    }
                }
                .frame(maxWidth: 200)
            }
            Text(L10n.t("Agents send progress updates with the MCP report_progress tool or `superagent report`. The overlay is display-only and sits at the bottom-left corner, in the blank area next to the Dock."))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .background(WorldFeedStyle.card)
    }

    private var historyCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text(L10n.t("Messages"))
                    .font(.headline)
                Text("\(controller.messages.count)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                Spacer()
                if !controller.messages.isEmpty {
                    Button(L10n.t("Clear history")) {
                        controller.clearHistory()
                    }
                    .controlSize(.small)
                }
            }

            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    Picker(L10n.t("Agent"), selection: Binding(
                        get: { controller.filterAgent },
                        set: { controller.filterAgent = $0 }
                    )) {
                        Text(L10n.t("All agents")).tag(String?.none)
                        ForEach(controller.availableAgents, id: \.self) { agent in
                            Text(agent).tag(String?.some(agent))
                        }
                    }
                    .labelsHidden()
                    .frame(width: 120)

                    Picker(L10n.t("Session"), selection: Binding(
                        get: { controller.filterSessionKey },
                        set: { controller.filterSessionKey = $0 }
                    )) {
                        Text(L10n.t("All sessions")).tag(String?.none)
                        ForEach(controller.availableSessionKeys, id: \.self) { key in
                            Text(key).tag(String?.some(key))
                        }
                    }
                    .labelsHidden()
                    .frame(width: 150)

                    Picker(L10n.t("Kind"), selection: Binding(
                        get: { controller.filterKind },
                        set: { controller.filterKind = $0 }
                    )) {
                        Text(L10n.t("All kinds")).tag(WorldFeedKind?.none)
                        ForEach(WorldFeedKind.allCases, id: \.self) { kind in
                            Text(kind.rawValue).tag(WorldFeedKind?.some(kind))
                        }
                    }
                    .labelsHidden()
                    .frame(width: 105)
                    Spacer(minLength: 0)
                }

                HStack(spacing: 8) {
                    TextField(L10n.t("Search"), text: Binding(
                        get: { controller.filterQuery },
                        set: { controller.filterQuery = $0 }
                    ))
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.small)

                    if controller.hasActiveFilters {
                        Button(L10n.t("Clear filters")) {
                            controller.clearFilters()
                        }
                        .controlSize(.small)
                    }
                }
            }

            let rows = controller.filteredMessages
            if rows.isEmpty {
                Text(controller.messages.isEmpty
                    ? L10n.t("No progress updates yet.")
                    : L10n.t("No messages match the current filters."))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 12)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(rows) { message in
                            historyRow(message)
                        }
                    }
                    .padding(.vertical, 2)
                }
                .frame(maxHeight: 320)
            }
        }
        .padding(16)
        .background(WorldFeedStyle.card)
    }

    private func historyRow(_ message: WorldFeedMessage) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: worldFeedIcon(for: message.kind))
                    .font(.caption)
                    .foregroundStyle(worldFeedColor(for: message.kind))
                Text(message.displayLabel)
                    .font(.caption.weight(.semibold))
                if let title = message.title, !title.isEmpty {
                    Text("· " + title)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                if let progress = message.progress {
                    Text("\(Int(progress.rounded()))%")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Text(message.kind.rawValue)
                    .font(.caption2)
                    .foregroundStyle(worldFeedColor(for: message.kind))
                Text(Date(timeIntervalSince1970: message.createdAt).formatted(date: .abbreviated, time: .shortened))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.tertiary)
            }
            Text(message.message)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            if let progress = message.progress {
                ProgressView(value: progress, total: 100)
                    .controlSize(.small)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.primary.opacity(0.04))
        )
    }
}

// MARK: - Settings pane

public struct WorldFeedSettingsView: View {
    private let controller: WorldFeedController
    private let settings: SettingsStore

    public init(controller: WorldFeedController, settings: SettingsStore) {
        self.controller = controller
        self.settings = settings
    }

    private var ttlChoices: [Int] {
        let current = Int(settings.worldFeedDefaultTTL.rounded())
        let presets = [8, 15, 20, 30, 60]
        return presets.contains(current) ? presets : (presets + [current]).sorted()
    }

    private var maxVisibleChoices: [Int] {
        let current = settings.worldFeedMaxVisible
        let presets = Array(WorldFeedDefaults.minimumMaxVisible...WorldFeedDefaults.maximumMaxVisible)
        return presets.contains(current) ? presets : (presets + [current]).sorted()
    }

    public var body: some View {
        Form {
            Section {
                Toggle(L10n.t("Show world feed overlay"), isOn: Binding(
                    get: { settings.worldFeedOverlayEnabled },
                    set: { newValue in
                        settings.worldFeedOverlayEnabled = newValue
                        controller.refreshVisible()
                    }
                ))
                Picker(L10n.t("Default display duration"), selection: Binding(
                    get: { Int(settings.worldFeedDefaultTTL.rounded()) },
                    set: { newValue in
                        settings.worldFeedDefaultTTL = TimeInterval(newValue)
                        controller.refreshVisible()
                    }
                )) {
                    ForEach(ttlChoices, id: \.self) { value in
                        Text(L10n.format("%d s", value)).tag(value)
                    }
                }
                Picker(L10n.t("Max messages on screen"), selection: Binding(
                    get: { settings.worldFeedMaxVisible },
                    set: { newValue in
                        settings.worldFeedMaxVisible = newValue
                        controller.refreshVisible()
                    }
                )) {
                    ForEach(maxVisibleChoices, id: \.self) { value in
                        Text("\(value)").tag(value)
                    }
                }
                Button(L10n.t("Clear history")) {
                    controller.clearHistory()
                }
                .disabled(controller.messages.isEmpty)
            } header: {
                Text(L10n.t("World Feed"))
            } footer: {
                Text(L10n.t("Agents send progress updates with the MCP report_progress tool or `superagent report`. The overlay is display-only and sits at the bottom-left corner, in the blank area next to the Dock; filtering is available on the World Feed page."))
            }
        }
        .formStyle(.grouped)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

enum WorldFeedStyle {
    static var card: some View {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(Color.primary.opacity(0.05))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(Color.primary.opacity(0.08), lineWidth: 1)
            )
    }
}
