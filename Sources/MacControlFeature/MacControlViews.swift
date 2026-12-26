import AppCore
import SwiftUI

/// Fixed-size popover body for the Mac Control tool.
public struct MacControlPopoverView: View {
    public static let contentSize = CGSize(width: 320, height: 204)

    private let controller: MacControlController

    public init(controller: MacControlController) {
        self.controller = controller
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "camera.viewfinder")
                    .foregroundStyle(Color.accentColor)
                Text(L10n.t("Mac Control"))
                    .font(.callout.weight(.semibold))
                Spacer(minLength: 0)
                Text(controller.allowInput ? L10n.t("Input on") : L10n.t("Input off"))
                    .font(.caption2)
                    .foregroundStyle(controller.allowInput ? Color.green : Color.secondary)
            }
            VStack(alignment: .leading, spacing: 6) {
                permissionRow(L10n.t("Screen Recording"), granted: controller.permissions.screenRecording)
                permissionRow(L10n.t("Accessibility"), granted: controller.permissions.accessibility)
                permissionRow(L10n.t("Post Events"), granted: controller.permissions.postEvents)
            }
            Divider()
            if let last = controller.history.first {
                HStack(spacing: 6) {
                    Circle()
                        .fill(last.ok ? Color.green : Color.red)
                        .frame(width: 6, height: 6)
                    Text(last.action)
                        .font(.caption.monospaced())
                    Text(last.ok ? (last.detail ?? L10n.t("OK")) : (last.error ?? L10n.t("Failed")))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
            } else {
                Text(L10n.t("Agents can list windows, capture screenshots and control UI via MCP tools or `agenthelper control`."))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(width: Self.contentSize.width, height: Self.contentSize.height, alignment: .topLeading)
        .onAppear { controller.refreshPermissions() }
    }

    private func permissionRow(_ title: String, granted: Bool) -> some View {
        HStack(spacing: 6) {
            Image(systemName: granted ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .font(.system(size: 11))
                .foregroundStyle(granted ? Color.green : Color.orange)
            Text(title)
                .font(.caption)
            Spacer(minLength: 0)
            Text(granted ? L10n.t("Granted") : L10n.t("Not granted"))
                .font(.caption2)
                .foregroundStyle(granted ? Color.secondary : Color.orange)
        }
    }
}

// MARK: - Main window / settings pane

public struct MacControlMainView: View {
    private let controller: MacControlController

    public init(controller: MacControlController) {
        self.controller = controller
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            permissionsCard
            accessCard
            recentCard
            usageCard
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onAppear { controller.refreshPermissions() }
    }

    private var permissionsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(L10n.t("Permissions"))
                    .font(.headline)
                Spacer()
                Button {
                    controller.refreshPermissions()
                } label: {
                    Label(L10n.t("Refresh"), systemImage: "arrow.clockwise")
                }
                .controlSize(.small)
            }
            permissionRow(
                kind: .screenRecording,
                title: L10n.t("Screen Recording"),
                detail: L10n.t("Required to capture windows, regions and displays."),
                granted: controller.permissions.screenRecording
            )
            permissionRow(
                kind: .accessibility,
                title: L10n.t("Accessibility"),
                detail: L10n.t("Required to read UI elements, focus/move windows and press controls."),
                granted: controller.permissions.accessibility
            )
            permissionRow(
                kind: .postEvents,
                title: L10n.t("Post Events"),
                detail: L10n.t("Required to synthesize mouse clicks and keyboard input."),
                granted: controller.permissions.postEvents
            )
            Text(L10n.t("If macOS does not list Agent Helper in System Settings, click Grant… once to register it, then enable the switch."))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .background(MacControlStyle.card)
    }

    private func permissionRow(
        kind: MacPermissionKind,
        title: String,
        detail: String,
        granted: Bool
    ) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: granted ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(granted ? Color.green : Color.orange)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(title)
                        .font(.callout.weight(.medium))
                    Text(granted ? L10n.t("Granted") : L10n.t("Not granted"))
                        .font(.caption)
                        .foregroundStyle(granted ? Color.secondary : Color.orange)
                }
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if !granted {
                HStack(spacing: 6) {
                    Button(L10n.t("Grant…")) {
                        controller.requestPermission(kind)
                    }
                    Button(L10n.t("Settings…")) {
                        controller.openPermissionSettings(kind)
                    }
                }
                .controlSize(.small)
            }
        }
    }

    private var accessCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L10n.t("Agent access"))
                .font(.headline)
            Toggle(L10n.t("Allow agents to click, type and press keys"), isOn: Binding(
                get: { controller.allowInput },
                set: { controller.allowInput = $0 }
            ))
            Text(L10n.t("When off, click, type_text, press_key and ax_press are rejected. Listing windows, reading UI elements, screenshots and window management still work. Agents can always use Human Help to ask you to act instead."))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .background(MacControlStyle.card)
    }

    private var recentCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(L10n.t("Recent calls"))
                    .font(.headline)
                Spacer()
                Button(L10n.t("List windows")) {
                    _ = controller.handle(MacControlRequest(action: MacControlAction.listWindows.rawValue))
                }
                .controlSize(.small)
                Button(L10n.t("Capture screen")) {
                    _ = controller.handle(MacControlRequest(action: MacControlAction.captureScreen.rawValue))
                }
                .controlSize(.small)
                Button(L10n.t("Clear")) {
                    controller.clearHistory()
                }
                .controlSize(.small)
            }
            if controller.history.isEmpty {
                Text(L10n.t("No calls yet."))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(Array(controller.history.prefix(12))) { record in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(record.ok ? Color.green : Color.red)
                                .frame(width: 6, height: 6)
                            Text(record.action)
                                .font(.caption.monospaced())
                            Spacer(minLength: 0)
                            Text(record.date, style: .time)
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.tertiary)
                            Text("\(record.durationMs) ms")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.tertiary)
                        }
                        if record.ok, let detail = record.detail, !detail.isEmpty {
                            Text(detail)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        } else if let error = record.error {
                            Text(error)
                                .font(.caption)
                                .foregroundStyle(.red)
                                .lineLimit(2)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    if record.id != controller.history.prefix(12).last?.id {
                        Divider()
                    }
                }
            }
        }
        .padding(16)
        .background(MacControlStyle.card)
    }

    private var usageCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L10n.t("How agents use it"))
                .font(.headline)
            Text(L10n.t("The `agenthelper mcp` server exposes listing, UI inspection, OCR, screenshot and input tools: list_apps, list_processes, list_windows, screen_info, ui_elements, ocr_screen, ocr_window, ocr_region, capture_screen, capture_window, capture_region, focus_window, move_resize_window, minimize_window, ax_press, click, type_text, press_key."))
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text("agenthelper control list_windows\nagenthelper control ocr_window --window-id 123\nagenthelper control capture_window --window-id 123 --tier m\nagenthelper control click --x 420 --y 300")
                .font(.caption.monospaced())
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color.primary.opacity(0.06))
                )
                .textSelection(.enabled)
            Text(L10n.format("Coordinates are screen points with a top-left origin on the primary display. OCR returns screen-point boxes directly. Screenshots default to JPEG at tier m (1280px long edge); multiply saved-image pixel coordinates by pixel_to_point to get screen points. Captures are saved in %@ and older files are pruned automatically.", controller.capturesDirectoryPath))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .background(MacControlStyle.card)
    }
}

enum MacControlStyle {
    static var card: some View {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(Color.primary.opacity(0.05))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(Color.primary.opacity(0.08), lineWidth: 1)
            )
    }
}
