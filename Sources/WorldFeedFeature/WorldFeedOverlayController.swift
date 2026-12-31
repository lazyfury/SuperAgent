import AppCore
import AppKit
import SwiftUI

final class WorldFeedPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Borderless, click-through, non-activating overlay anchored at the
/// bottom-left corner of the primary display, in the blank strip beside the
/// Dock. Shows compact text-only progress lines (no border, square corners,
/// highly transparent background) stacked from the bottom up.
@MainActor
public final class WorldFeedOverlayController: NSObject, WorldFeedPresenting {
    static let panelSize = NSSize(width: 304, height: 220)
    private static let leftMargin: CGFloat = 2
    private static let bottomMargin: CGFloat = 8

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
            x: screen.frame.minX + Self.leftMargin,
            y: screen.frame.minY + Self.bottomMargin,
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

/// Transparent fixed-size container; compact text lines stack at the bottom and
/// new messages push older ones upward.
struct WorldFeedOverlayView: View {
    let messages: [WorldFeedMessage]

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Spacer(minLength: 0)
            ForEach(messages) { message in
                WorldFeedCompactRow(
                    message: message,
                    isLatest: message.id == messages.last?.id
                )
                .transition(.asymmetric(
                    insertion: .move(edge: .bottom).combined(with: .opacity),
                    removal: .move(edge: .top).combined(with: .opacity)
                ))
            }
        }
        .padding(.bottom, 2)
        .frame(width: 304, height: 220, alignment: .bottom)
        .animation(.easeOut(duration: 0.22), value: messages.map(\.id))
    }
}

/// Stable pastel name colors so concurrent sessions/agents are visually
/// distinguishable like player names in a game world chat.
enum WorldFeedPalette {
    private static let palette: [(Double, Double, Double)] = [
        (1.00, 0.84, 0.42),
        (0.52, 0.86, 1.00),
        (0.68, 0.96, 0.56),
        (1.00, 0.68, 0.48),
        (0.82, 0.70, 1.00),
        (0.48, 0.93, 0.82),
        (1.00, 0.72, 0.86),
        (0.64, 0.80, 1.00),
    ]

    static func color(for key: String) -> Color {
        var hash: UInt64 = 1_469_598_103_934_665_603
        for byte in key.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 1_099_511_628_211
        }
        let entry = palette[Int(hash % UInt64(palette.count))]
        return Color(red: entry.0, green: entry.1, blue: entry.2)
    }
}

/// One-line compact "world chat" text row.
struct WorldFeedCompactRow: View {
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

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(accent)
                .frame(width: 6, height: 6)
            Text(message.displayLabel)
                .font(.system(size: 11, weight: .bold, design: .rounded))
                .foregroundStyle(WorldFeedPalette.color(for: message.displayLabel))
                .lineLimit(1)
                .layoutPriority(1)
                .shadow(color: Color.black.opacity(0.75), radius: 1.5, x: 0, y: 1)
            Text(message.message)
                .font(.system(size: 11.5))
                .foregroundStyle(Color.white.opacity(isLatest ? 0.98 : 0.82))
                .lineLimit(1)
                .truncationMode(.tail)
                .shadow(color: Color.black.opacity(0.75), radius: 1.5, x: 0, y: 1)
            Spacer(minLength: 2)
            if let progress = message.progress {
                Text("\(Int(progress.rounded()))%")
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(accent)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(
            // No border, no rounded corners, highly transparent flat strip.
            Rectangle()
                .fill(Color.black.opacity(isLatest ? 0.40 : 0.26))
        )
        .opacity(isLatest ? 1 : 0.86)
    }
}
