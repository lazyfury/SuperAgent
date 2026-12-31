import AppCore
import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import ScreenCaptureKit

/// Small JSON-building helpers shared by the ScreenKit implementation.
func jsonObject(_ pairs: [(String, JSONValue?)]) -> JSONValue {
    var result: [String: JSONValue] = [:]
    for (key, value) in pairs {
        if let value { result[key] = value }
    }
    return .object(result)
}

func jsonPointRect(_ rect: CGRect) -> JSONValue {
    .object([
        "x": .number(Double(rect.minX)),
        "y": .number(Double(rect.minY)),
        "width": .number(Double(rect.width)),
        "height": .number(Double(rect.height)),
    ])
}

struct ScreenDriverError: Error, LocalizedError {
    let message: String

    init(_ message: String) {
        self.message = message
    }

    var errorDescription: String? { message }
}

/// `CGImage` is immutable and thread-safe, but not marked `Sendable`. Wrapping
/// it lets heavy Vision/ImageIO work run in a detached task without sending
/// non-Sendable state across isolation boundaries.
struct SendableImage: @unchecked Sendable {
    let image: CGImage
}

/// ScreenCaptureKit + AppKit implementation of the Screen Capture / OCR tools.
@MainActor
public final class SystemScreenDriver: ScreenControlling {
    let capturesDirectory: URL
    let fileManager: FileManager
    let contentCache = ShareableContentCache()
    let regionPicker = RegionSelectionPicker()

    public init(capturesDirectory: URL? = nil, fileManager: FileManager = .default) {
        self.fileManager = fileManager
        if let capturesDirectory {
            self.capturesDirectory = capturesDirectory
        } else {
            self.capturesDirectory = ScreenPaths.capturesDirectory(fileManager: fileManager)
        }
    }

    // MARK: - Permissions

    public func permissions() -> ScreenPermissionStatus {
        ScreenPermissionStatus(screenRecording: CGPreflightScreenCaptureAccess())
    }

    public func requestPermission(_ kind: ScreenPermissionKind) {
        switch kind {
        case .screenRecording:
            _ = CGRequestScreenCaptureAccess()
        }
    }

    public func openPermissionSettings(_ kind: ScreenPermissionKind) {
        switch kind {
        case .screenRecording:
            guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") else { return }
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - Dispatch

    public func perform(_ request: ScreenRequest) async -> ScreenResult {
        guard let action = ScreenAction(rawValue: request.action) else {
            return .failure("Unknown action '\(request.action)'.")
        }
        if action.requiresScreenRecording, !CGPreflightScreenCaptureAccess() {
            return .failure("Screen Recording permission is required. Grant it in Super Agent → Settings → Screen Capture/OCR (or System Settings → Privacy & Security → Screen Recording).")
        }

        switch action {
        case .permissions:
            return .success(permissions().json)
        case .listWindows:
            return listWindows(request)
        case .screenInfo:
            return screenInfo()
        case .captureScreen:
            return await captureScreen(request)
        case .captureWindow:
            return await captureWindow(request)
        case .captureRegion:
            return await captureRegion(request)
        case .ocrScreen:
            return await ocrScreen(request)
        case .ocrWindow:
            return await ocrWindow(request)
        case .ocrRegion:
            return await ocrRegion(request)
        case .pickRegion:
            return await pickRegion()
        }
    }

    /// Shows a fullscreen overlay and waits for the human to drag-select a
    /// region. Returns top-left primary-display screen points.
    private func pickRegion() async -> ScreenResult {
        _ = NSApplication.shared
        guard let region = await regionPicker.pick() else {
            return .failure("Region selection was cancelled.")
        }
        var pairs: [(String, JSONValue?)] = [
            ("x", .number(region.x)),
            ("y", .number(region.y)),
            ("width", .number(region.width)),
            ("height", .number(region.height)),
        ]
        let descriptors = screenDescriptors()
        let center = CGPoint(x: region.x + region.width / 2, y: region.y + region.height / 2)
        if let descriptor = descriptors.first(where: { $0.topLeftFrame.contains(center) }) {
            pairs.append(("display", .number(Double(descriptor.displayID))))
        }
        return .success(jsonObject(pairs))
    }
}
