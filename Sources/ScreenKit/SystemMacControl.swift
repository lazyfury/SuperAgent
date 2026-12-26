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

/// Synchronous bridge for ScreenCaptureKit's async APIs. The app initializes
/// `NSApplication.shared`, and SCK work runs on a detached task while the main
/// actor waits briefly (captures take ~30–150 ms).
final class SyncResultBox<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var result: Result<T, Error>?

    func set(_ value: Result<T, Error>) {
        lock.lock()
        result = value
        lock.unlock()
    }

    func get() -> Result<T, Error> {
        lock.lock()
        defer { lock.unlock() }
        return result ?? .failure(MacControlDriverError("Operation did not complete"))
    }
}

struct MacControlDriverError: Error, LocalizedError {
    let message: String

    init(_ message: String) {
        self.message = message
    }

    var errorDescription: String? { message }
}

func runSyncCapture<T: Sendable>(_ operation: @escaping @Sendable () async throws -> T) throws -> T {
    let semaphore = DispatchSemaphore(value: 0)
    let box = SyncResultBox<T>()
    Task.detached(priority: .userInitiated) {
        do {
            box.set(.success(try await operation()))
        } catch {
            box.set(.failure(error))
        }
        semaphore.signal()
    }
    semaphore.wait()
    switch box.get() {
    case .success(let value):
        return value
    case .failure(let error):
        throw error
    }
}

/// ScreenCaptureKit + AppKit implementation of the Mac Control tool.
@MainActor
public final class SystemMacControl: MacControlling {
    let capturesDirectory: URL
    let fileManager: FileManager
    let contentCache = ShareableContentCache()

    public init(capturesDirectory: URL? = nil, fileManager: FileManager = .default) {
        self.fileManager = fileManager
        if let capturesDirectory {
            self.capturesDirectory = capturesDirectory
        } else {
            self.capturesDirectory = MacControlPaths.capturesDirectory(fileManager: fileManager)
        }
    }

    // MARK: - Permissions

    public func permissions() -> MacPermissionStatus {
        MacPermissionStatus(
            screenRecording: CGPreflightScreenCaptureAccess(),
            accessibility: AXIsProcessTrusted(),
            postEvents: CGPreflightPostEventAccess()
        )
    }

    public func requestPermission(_ kind: MacPermissionKind) {
        switch kind {
        case .screenRecording:
            _ = CGRequestScreenCaptureAccess()
        case .accessibility:
            _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        case .postEvents:
            _ = CGRequestPostEventAccess()
        }
    }

    public func openPermissionSettings(_ kind: MacPermissionKind) {
        let anchor: String
        switch kind {
        case .screenRecording:
            anchor = "Privacy_ScreenCapture"
        case .accessibility, .postEvents:
            anchor = "Privacy_Accessibility"
        }
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") else { return }
        NSWorkspace.shared.open(url)
    }

    // MARK: - Dispatch

    public func perform(_ request: MacControlRequest) -> MacControlResult {
        guard let action = MacControlAction(rawValue: request.action) else {
            return .failure("Unknown action '\(request.action)'.")
        }
        if action.requiresScreenCapture, !CGPreflightScreenCaptureAccess() {
            return .failure("Screen Recording permission is required. Grant it in Agent Helper → Settings → Mac Control (or System Settings → Privacy & Security → Screen Recording).")
        }
        if action.requiresAccessibility, !AXIsProcessTrusted() {
            return .failure("Accessibility permission is required. Grant it in Agent Helper → Settings → Mac Control (or System Settings → Privacy & Security → Accessibility).")
        }
        if [.click, .typeText, .pressKey].contains(action), !CGPreflightPostEventAccess() {
            return .failure("Input Monitoring / Accessibility permission is required to send mouse and keyboard events.")
        }

        switch action {
        case .permissions:
            return .success(permissions().json)
        case .listApps:
            return listApps(request)
        case .listProcesses:
            return listProcesses(request)
        case .listWindows:
            return listWindows(request)
        case .screenInfo:
            return screenInfo()
        case .uiElements:
            return uiElements(request)
        case .captureScreen:
            return captureScreen(request)
        case .captureWindow:
            return captureWindow(request)
        case .captureRegion:
            return captureRegion(request)
        case .ocrScreen:
            return ocrScreen(request)
        case .ocrWindow:
            return ocrWindow(request)
        case .ocrRegion:
            return ocrRegion(request)
        case .focusWindow:
            return focusWindow(request)
        case .moveResizeWindow:
            return moveResizeWindow(request)
        case .minimizeWindow:
            return minimizeWindow(request)
        case .axPress:
            return axPress(request)
        case .click:
            return click(request)
        case .typeText:
            return typeText(request)
        case .pressKey:
            return pressKey(request)
        }
    }
}
