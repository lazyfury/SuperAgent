import AppCore
import SwiftUI

/// Fixed-size popover body shared by the Screen Capture and OCR tools.
public struct ScreenPopoverView: View {
    public static let contentSize = CGSize(width: 320, height: 176)

    private let controller: ScreenToolController

    public init(controller: ScreenToolController) {
        self.controller = controller
    }

    private var isOCR: Bool { controller.kind == .ocr }
    private var title: String { isOCR ? L10n.t("OCR") : L10n.t("Screen Capture") }
    private var symbol: String { isOCR ? "text.viewfinder" : "camera.viewfinder" }
    private var hint: String {
        isOCR
            ? L10n.t("Agents can read screen, window or region text via MCP ocr_* tools or `superagent ocr`.")
            : L10n.t("Agents can list windows and capture screenshots via MCP capture_* tools or `superagent capture`.")
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .foregroundStyle(Color.accentColor)
                Text(title)
                    .font(.callout.weight(.semibold))
                Spacer(minLength: 0)
                Text(controller.permissions.screenRecording ? L10n.t("Ready") : L10n.t("Screen Recording needed"))
                    .font(.caption2)
                    .foregroundStyle(controller.permissions.screenRecording ? Color.green : Color.orange)
            }
            HStack(spacing: 6) {
                Image(systemName: controller.permissions.screenRecording ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(controller.permissions.screenRecording ? Color.green : Color.orange)
                Text(L10n.t("Screen Recording"))
                    .font(.caption)
                Spacer(minLength: 0)
                Text(controller.permissions.screenRecording ? L10n.t("Granted") : L10n.t("Not granted"))
                    .font(.caption2)
                    .foregroundStyle(controller.permissions.screenRecording ? Color.secondary : Color.orange)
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
                Text(hint)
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
}

// MARK: - Main window / settings pane

public struct ScreenMainView: View {
    private let controller: ScreenToolController

    public init(controller: ScreenToolController) {
        self.controller = controller
    }

    private var isOCR: Bool { controller.kind == .ocr }
    private var title: String { isOCR ? L10n.t("OCR") : L10n.t("Screen Capture") }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                permissionsCard
                recentCard
                usageCard
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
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
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: controller.permissions.screenRecording ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(controller.permissions.screenRecording ? Color.green : Color.orange)
                    .padding(.top, 1)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(L10n.t("Screen Recording"))
                            .font(.callout.weight(.medium))
                        Text(controller.permissions.screenRecording ? L10n.t("Granted") : L10n.t("Not granted"))
                            .font(.caption)
                            .foregroundStyle(controller.permissions.screenRecording ? Color.secondary : Color.orange)
                    }
                    Text(isOCR
                        ? L10n.t("Required to read on-screen text via macOS Vision.")
                        : L10n.t("Required to capture displays, windows and screen regions."))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                if !controller.permissions.screenRecording {
                    HStack(spacing: 6) {
                        Button(L10n.t("Grant…")) {
                            controller.requestPermission(.screenRecording)
                        }
                        Button(L10n.t("Settings…")) {
                            controller.openPermissionSettings(.screenRecording)
                        }
                    }
                    .controlSize(.small)
                }
            }
            Text(L10n.t("If macOS does not list Super Agent in System Settings, click Grant… once to register it, then enable the switch."))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .screenCard()
    }

    private var recentCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(L10n.t("Recent calls"))
                    .font(.headline)
                Spacer()
                if !isOCR {
                    Button(L10n.t("List windows")) {
                        Task { _ = await controller.handle(ScreenRequest(action: .listWindows)) }
                    }
                    Button(L10n.t("Capture screen")) {
                        Task { _ = await controller.handle(ScreenRequest(action: .captureScreen)) }
                    }
                } else {
                    Button(L10n.t("OCR screen")) {
                        Task { _ = await controller.handle(ScreenRequest(action: .ocrScreen)) }
                    }
                }
                Button(L10n.t("Select region…")) {
                    Task { _ = await controller.pickRegionAndRun() }
                }
                if controller.lastRegion != nil {
                    Button(L10n.t("Last region")) {
                        Task { _ = await controller.repeatLastRegion() }
                    }
                }
                if !controller.history.isEmpty {
                    Button(L10n.t("Clear")) {
                        controller.clearHistory()
                    }
                }
            }
            .controlSize(.small)
            if controller.history.isEmpty {
                Text(L10n.t("No calls yet."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                let records = Array(controller.history.prefix(12))
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(records) { record in
                        VStack(alignment: .leading, spacing: 3) {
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
                        if record.id != records.last?.id {
                            Divider()
                        }
                    }
                }
            }
        }
        .padding(16)
        .screenCard()
    }

    private var usageCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L10n.t("How agents use it"))
                .font(.headline)
            Text(isOCR
                ? L10n.t("MCP tools: ocr_screen, ocr_window, ocr_region. Plain text by default (capped at max_chars, default 6000); boxes=true adds screen-point line boxes. CLI: `superagent ocr screen|window|region`.")
                : L10n.t("MCP tools: permissions, list_windows, screen_info, capture_screen, capture_window, capture_region, pick_region, capture_sequence. Captures default to tier m (1280px long edge) JPEG q0.8 and return pixel_to_point; capture_sequence repeats one region and builds a diff/grid comparison sheet. CLI: `superagent capture screen|window|region|pick|sequence|list_windows|screen_info`."))
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if !isOCR {
                Text(L10n.t("Image tools are local: `image_resize` / `compare_images` MCP tools or `superagent image resize|compare` (no app required)."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(L10n.t("Captures folder: ") + controller.capturesDirectoryPath)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .padding(16)
        .screenCard()
    }
}

private extension View {
    func screenCard() -> some View {
        self
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color(nsColor: .controlBackgroundColor).opacity(0.55))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08))
            )
    }
}
