import AppCore
import AppKit
import SwiftUI

final class WorldFeedPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Borderless, click-through, non-activating overlay anchored at the bottom-left
/// of the primary display. Shows the visible world-feed messages stacked from
/// the bottom up (newest at the bottom, older messages pushed upward).
@MainActor
public final class WorldFeedOverlayController: NSObject, WorldFeedPresenting {
    static let panelSize = NSSize(width: 396, height: 704)
    private static let screenMargin: CGFloat = 16

    private var panel: WorldFeedPanel?
    private var hosting: NSHostingController<WorldFeedOverlayView>?

    public override init() {
        super.init()
    }

    public func show(_ messages: [WorldFeedMessage]) {
        guard !messages.isEmpty else {
            panel?.orderOut(nil)
            return
        }
        let panel = ensurePanel()
        let view = WorldFeedOverlayView(messages: messages)
        if let hosting {
            hosting.rootView = view
        } else {
            let controller = NSHostingController(rootView: view)
            panel.contentViewController = controller
            hosting = controller
        }
        position(panel)
        panel.orderFrontRegardless()
    }

    private func ensurePanel() -> WorldFeedPanel {
        if let panel { return panel }
        let panel = WorldFeedPanel(
            contentRect: NSRect(origin: .zero, size: Self.panelSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.isMovableByWindowBackground = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.isReleasedWhenClosed = false
        panel.title = "Super Agent World Feed"
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(screenParametersChanged),
            name: NSApplication.didChangeScreenParametersNotification,
            object: nil
        )
        self.panel = panel
        return panel
    }

    private func position(_ panel: NSPanel) {
        let screen = NSScreen.screens.first(where: { $0.frame.origin == .zero })
            ?? NSScreen.main
            ?? NSScreen.screens.first
        guard let screen else { return }
        let frame = NSRect(
            x: screen.visibleFrame.minX + Self.screenMargin,
            y: screen.visibleFrame.minY + Self.screenMargin,
            width: Self.panelSize.width,
            height: Self.panelSize.height
        )
        panel.setFrame(frame, display: true)
    }

    @objc private func screenParametersChanged() {
        if let panel, panel.isVisible {
            position(panel)
        }
    }
}

/// Transparent fixed-size container; messages stack at the bottom and new ones
/// push older ones upward.
struct WorldFeedOverlayView: View {
    let messages: [WorldFeedMessage]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Spacer(minLength: 0)
            ForEach(messages) { message in
                WorldFeedBubbleView(
                    message: message,
                    isLatest: message.id == messages.last?.id
                )
                .transition(.asymmetric(
                    insertion: .move(edge: .bottom).combined(with: .opacity),
                    removal: .move(edge: .top).combined(with: .opacity)
                ))
            }
        }
        .padding(8)
        .frame(width: 396, height: 704, alignment: .bottomLeading)
        .animation(.spring(response: 0.35, dampingFraction: 0.86), value: messages.map(\.id))
    }
}

/// Game-style translucent "world chat" bubble.
struct WorldFeedBubbleView: View {
    let message: WorldFeedMessage
    let isLatest: Bool

    private var accent: Color {
        switch message.kind {
        case .info: return Color(red: 0.45, green: 0.72, blue: 1.0)
        case .progress: return Color(red: 0.30, green: 0.80, blue: 0.98)
        case .success: return Color(red: 0.32, green: 0.86, blue: 0.55)
        case .warning: return Color(red: 1.0, green: 0.74, blue: 0.28)
        case .error: return Color(red: 1.0, green: 0.38, blue: 0.40)
        }
    }

    private var icon: String {
        switch message.kind {
        case .info: return "bubble.left.fill"
        case .progress: return "chart.bar.fill"
        case .success: return "checkmark.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .error: return "xmark.octagon.fill"
        }
    }

    private var timeText: String {
        let date = Date(timeIntervalSince1970: message.createdAt)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm"
        return formatter.string(from: date)
    }

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            Rectangle()
                .fill(accent)
                .frame(width: 3)
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Image(systemName: icon)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(accent)
                    Text(message.agent)
                        .font(.system(size: 11, weight: .bold, design: .rounded))
                        .foregroundStyle(Color.white.opacity(0.94))
                        .lineLimit(1)
                    if let title = message.title, !title.isEmpty {
                        Text("· " + title)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Color.white.opacity(0.62))
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    if let progress = message.progress {
                        Text("\(Int(progress.rounded()))%")
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .foregroundStyle(accent)
                    }
                    Text(timeText)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(Color.white.opacity(0.45))
                }
                Text(message.message)
                    .font(.system(size: 12.5))
                    .foregroundStyle(Color.white.opacity(0.95))
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading)
                if let progress = message.progress {
                    GeometryReader { geometry in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.white.opacity(0.14))
                            Capsule()
                                .fill(accent)
                                .frame(width: max(3, geometry.size.width * CGFloat(min(100, max(0, progress)) / 100)))
                        }
                    }
                    .frame(height: 4)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
        }
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [
                            Color.black.opacity(isLatest ? 0.84 : 0.68),
                            Color(red: 0.04, green: 0.06, blue: 0.11).opacity(isLatest ? 0.80 : 0.62),
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(
                    isLatest ? accent.opacity(0.42) : Color.white.opacity(0.12),
                    lineWidth: 1
                )
        )
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .shadow(color: Color.black.opacity(0.35), radius: 8, x: 0, y: 4)
        .opacity(isLatest ? 1 : 0.92)
    }
}
