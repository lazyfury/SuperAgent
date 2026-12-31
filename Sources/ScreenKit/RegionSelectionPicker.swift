import AppCore
import AppKit
import CoreGraphics
import Foundation

final class RegionPickerPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// Fullscreen dimmed overlay that lets the human drag-select one screen region.
/// Used by the Screen Capture / OCR UIs and by the `pick_region` IPC action.
@MainActor
final class RegionSelectionPicker {
    private var panels: [RegionPickerPanel] = []
    private var continuation: CheckedContinuation<ScreenRegion?, Never>?
    private var finished = false

    func pick() async -> ScreenRegion? {
        if continuation != nil {
            finish(nil)
        }
        return await withCheckedContinuation { (continuation: CheckedContinuation<ScreenRegion?, Never>) in
            self.continuation = continuation
            self.finished = false
            self.present()
        }
    }

    private func present() {
        _ = NSApplication.shared
        NSApp.activate(ignoringOtherApps: true)
        let screens = NSScreen.screens
        guard !screens.isEmpty else {
            finish(nil)
            return
        }
        let primaryHeight = screens.first(where: { $0.frame.origin == .zero })?.frame.height
            ?? NSScreen.main?.frame.height ?? 0

        for screen in screens {
            let panel = RegionPickerPanel(
                contentRect: screen.frame,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            panel.level = .screenSaver
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.isReleasedWhenClosed = false
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            panel.hidesOnDeactivate = false
            panel.isMovableByWindowBackground = false
            panel.ignoresMouseEvents = false
            panel.title = "Super Agent Region Picker"

            let view = RegionPickerView(
                frame: NSRect(origin: .zero, size: screen.frame.size),
                primaryHeight: primaryHeight
            )
            view.onComplete = { [weak self] region in
                self?.finish(region)
            }
            view.onCancel = { [weak self] in
                self?.finish(nil)
            }
            panel.contentView = view
            panel.orderFrontRegardless()
            panel.makeKey()
            panel.makeFirstResponder(view)
            panels.append(panel)
        }
    }

    private func finish(_ region: ScreenRegion?) {
        guard !finished, let continuation = continuation else { return }
        finished = true
        self.continuation = nil
        for panel in panels {
            panel.orderOut(nil)
        }
        panels.removeAll()
        continuation.resume(returning: region)
    }
}

private final class RegionPickerView: NSView {
    var onComplete: ((ScreenRegion) -> Void)?
    var onCancel: (() -> Void)?

    private let primaryHeight: CGFloat
    private var startPoint: CGPoint?
    private var currentPoint: CGPoint?

    init(frame: NSRect, primaryHeight: CGFloat) {
        self.primaryHeight = primaryHeight
        super.init(frame: frame)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var acceptsFirstResponder: Bool { true }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .crosshair)
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        startPoint = point
        currentPoint = point
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard startPoint != nil else { return }
        currentPoint = convert(event.locationInWindow, from: nil)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard let start = startPoint else { return }
        let end = convert(event.locationInWindow, from: nil)
        startPoint = nil
        currentPoint = nil
        needsDisplay = true
        let rect = CGRect(
            x: min(start.x, end.x),
            y: min(start.y, end.y),
            width: abs(end.x - start.x),
            height: abs(end.y - start.y)
        )
        // Ignore accidental tiny drags/clicks and keep the overlay open.
        guard rect.width >= 4, rect.height >= 4, let window else { return }
        let rectInWindow = convert(rect, to: nil)
        let cocoaRect = window.convertToScreen(rectInWindow)
        let topLeft = ScreenGeometry.topLeftRect(fromCocoa: cocoaRect, mainHeight: primaryHeight)
        onComplete?(ScreenRegion(
            x: Double(topLeft.minX),
            y: Double(topLeft.minY),
            width: Double(topLeft.width),
            height: Double(topLeft.height)
        ))
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 {
            onCancel?()
        } else {
            super.keyDown(with: event)
        }
    }

    override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }

    private func selectionRect() -> CGRect? {
        guard let start = startPoint, let current = currentPoint else { return nil }
        return CGRect(
            x: min(start.x, current.x),
            y: min(start.y, current.y),
            width: abs(current.x - start.x),
            height: abs(current.y - start.y)
        )
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.clear(bounds)
        context.setFillColor(NSColor.black.withAlphaComponent(0.34).cgColor)
        context.fill(bounds)

        guard let selection = selectionRect() else { return }
        context.saveGState()
        context.setBlendMode(.clear)
        context.fill(selection)
        context.restoreGState()

        context.setStrokeColor(NSColor.controlAccentColor.cgColor)
        context.setLineWidth(2.5)
        context.stroke(selection.insetBy(dx: 0.75, dy: 0.75))
        context.setStrokeColor(NSColor.white.withAlphaComponent(0.85).cgColor)
        context.setLineWidth(1)
        context.stroke(selection.insetBy(dx: 2, dy: 2))
    }
}
