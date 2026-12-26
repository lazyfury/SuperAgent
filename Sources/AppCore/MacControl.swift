import CoreGraphics
import Foundation

/// Actions understood by the Mac Control tool (shared by CLI, MCP server and app).
public enum MacControlAction: String, Codable, Equatable, Sendable, CaseIterable {
    case permissions
    case listApps = "list_apps"
    case listProcesses = "list_processes"
    case listWindows = "list_windows"
    case screenInfo = "screen_info"
    case uiElements = "ui_elements"
    case captureScreen = "capture_screen"
    case captureWindow = "capture_window"
    case captureRegion = "capture_region"
    case ocrScreen = "ocr_screen"
    case ocrWindow = "ocr_window"
    case ocrRegion = "ocr_region"
    case focusWindow = "focus_window"
    case moveResizeWindow = "move_resize_window"
    case minimizeWindow = "minimize_window"
    case click
    case typeText = "type_text"
    case pressKey = "press_key"
    case axPress = "ax_press"

    /// Synthetic input / UI activation is gated behind the user setting.
    public var requiresInputPermission: Bool {
        switch self {
        case .click, .typeText, .pressKey, .axPress:
            return true
        default:
            return false
        }
    }

    public var isCapture: Bool {
        switch self {
        case .captureScreen, .captureWindow, .captureRegion:
            return true
        default:
            return false
        }
    }

    public var isOCR: Bool {
        switch self {
        case .ocrScreen, .ocrWindow, .ocrRegion:
            return true
        default:
            return false
        }
    }

    public var requiresScreenCapture: Bool { isCapture || isOCR }

    public var requiresAccessibility: Bool {
        switch self {
        case .focusWindow, .moveResizeWindow, .minimizeWindow, .uiElements, .axPress:
            return true
        default:
            return false
        }
    }
}

/// One request for the Mac Control tool. Coordinates are screen points with a
/// top-left origin on the primary display (same space as CGWindowBounds / AX).
public struct MacControlRequest: Codable, Equatable, Sendable {
    public var action: String
    public var windowID: UInt32?
    public var pid: Int32?
    public var app: String?
    public var title: String?
    public var role: String?
    public var index: Int?
    public var path: [Int]?
    public var query: String?
    public var x: Double?
    public var y: Double?
    public var width: Double?
    public var height: Double?
    public var text: String?
    public var key: String?
    public var modifiers: [String]?
    public var button: String?
    public var count: Int?
    public var minimized: Bool?
    public var all: Bool?
    public var display: UInt32?
    public var maxDepth: Int?
    public var limit: Int?
    public var tier: String?
    public var maxEdge: Int?
    public var format: String?
    public var quality: Double?
    public var level: String?
    public var boxes: Bool?
    public var maxChars: Int?

    public init(
        action: String,
        windowID: UInt32? = nil,
        pid: Int32? = nil,
        app: String? = nil,
        title: String? = nil,
        role: String? = nil,
        index: Int? = nil,
        path: [Int]? = nil,
        query: String? = nil,
        x: Double? = nil,
        y: Double? = nil,
        width: Double? = nil,
        height: Double? = nil,
        text: String? = nil,
        key: String? = nil,
        modifiers: [String]? = nil,
        button: String? = nil,
        count: Int? = nil,
        minimized: Bool? = nil,
        all: Bool? = nil,
        display: UInt32? = nil,
        maxDepth: Int? = nil,
        limit: Int? = nil,
        tier: String? = nil,
        maxEdge: Int? = nil,
        format: String? = nil,
        quality: Double? = nil,
        level: String? = nil,
        boxes: Bool? = nil,
        maxChars: Int? = nil
    ) {
        self.action = action
        self.windowID = windowID
        self.pid = pid
        self.app = app
        self.title = title
        self.role = role
        self.index = index
        self.path = path
        self.query = query
        self.x = x
        self.y = y
        self.width = width
        self.height = height
        self.text = text
        self.key = key
        self.modifiers = modifiers
        self.button = button
        self.count = count
        self.minimized = minimized
        self.all = all
        self.display = display
        self.maxDepth = maxDepth
        self.limit = limit
        self.tier = tier
        self.maxEdge = maxEdge
        self.format = format
        self.quality = quality
        self.level = level
        self.boxes = boxes
        self.maxChars = maxChars
    }

    public init(action: MacControlAction, windowID: UInt32? = nil, pid: Int32? = nil) {
        self.init(action: action.rawValue, windowID: windowID, pid: pid)
    }
}

/// Result of a Mac Control action. `data` is always a JSON object on success.
public struct MacControlResult: Codable, Equatable, Sendable {
    public var ok: Bool
    public var error: String?
    public var data: JSONValue?

    public init(ok: Bool, error: String? = nil, data: JSONValue? = nil) {
        self.ok = ok
        self.error = error
        self.data = data
    }

    public static func success(_ data: JSONValue = .object([:])) -> MacControlResult {
        MacControlResult(ok: true, data: data)
    }

    public static func failure(_ error: String) -> MacControlResult {
        MacControlResult(ok: false, error: error)
    }
}

/// Default on-disk locations shared by the screen capture driver and UI.
public enum MacControlPaths {
    public static func capturesDirectory(
        fileManager: FileManager = .default,
        homeDirectory: URL? = nil
    ) -> URL {
        let home = homeDirectory ?? fileManager.homeDirectoryForCurrentUser
        return home
            .appendingPathComponent("Library/Application Support", isDirectory: true)
            .appendingPathComponent("AgentHelper", isDirectory: true)
            .appendingPathComponent("captures", isDirectory: true)
    }
}

public struct MacPermissionStatus: Codable, Equatable, Sendable {
    public var screenRecording: Bool
    public var accessibility: Bool
    public var postEvents: Bool

    public init(screenRecording: Bool = false, accessibility: Bool = false, postEvents: Bool = false) {
        self.screenRecording = screenRecording
        self.accessibility = accessibility
        self.postEvents = postEvents
    }

    public var allGranted: Bool { screenRecording && accessibility && postEvents }

    public var json: JSONValue {
        .object([
            "screen_recording": .bool(screenRecording),
            "accessibility": .bool(accessibility),
            "post_events": .bool(postEvents),
        ])
    }
}

public enum MacPermissionKind: String, Sendable, CaseIterable {
    case screenRecording = "screen_recording"
    case accessibility
    case postEvents = "post_events"
}

/// System-side implementation (ScreenKit); tests inject a fake.
@MainActor
public protocol MacControlling: AnyObject {
    func perform(_ request: MacControlRequest) -> MacControlResult
    func permissions() -> MacPermissionStatus
    func requestPermission(_ kind: MacPermissionKind)
    func openPermissionSettings(_ kind: MacPermissionKind)
}

public struct MacControlValidationError: Error, Equatable, Sendable, LocalizedError {
    public let message: String

    public init(_ message: String) {
        self.message = message
    }

    public var errorDescription: String? { message }
}

/// Normalizes and validates requests before they reach the system driver, so
/// malformed IPC/MCP calls produce a clear error instead of undefined behavior.
public enum MacControlValidator {
    public static let maxTextLength = 4000
    public static let maxFilterLength = 200
    public static let maxDepthLimit = 8
    public static let maxElementLimit = 500
    public static let maxListLimit = 500

    public static func normalize(_ raw: MacControlRequest) -> Result<MacControlRequest, MacControlValidationError> {
        var request = raw
        let actionRaw = raw.action.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let action = MacControlAction(rawValue: actionRaw) else {
            let known = MacControlAction.allCases.map(\.rawValue).joined(separator: ", ")
            return .failure(MacControlValidationError("Unknown action '\(raw.action)'. Available: \(known)"))
        }
        request.action = action.rawValue

        request.app = cleanedString(raw.app, maxLength: maxFilterLength)
        request.title = cleanedString(raw.title, maxLength: maxFilterLength)
        request.role = cleanedString(raw.role, maxLength: 64)
        request.query = cleanedString(raw.query, maxLength: maxFilterLength)
        request.button = cleanedString(raw.button, maxLength: 16)?.lowercased()
        request.key = cleanedString(raw.key, maxLength: 64)
        request.modifiers = raw.modifiers?
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        // Reject NaN/infinity in any coordinate before converting to CGFloat/CGEvent.
        for value in [raw.x, raw.y, raw.width, raw.height] {
            if let value, !value.isFinite {
                return .failure(MacControlValidationError("Coordinates must be finite numbers."))
            }
        }
        if let pid = raw.pid, pid <= 0 {
            return .failure(MacControlValidationError("'pid' must be a positive process id."))
        }
        if let index = raw.index, index < 0 {
            return .failure(MacControlValidationError("'index' must be a non-negative element index."))
        }
        if let path = raw.path {
            guard !path.isEmpty, path.count <= 16, path.allSatisfy({ $0 >= 0 }) else {
                return .failure(MacControlValidationError("'path' must be a non-empty list of non-negative child indexes."))
            }
        }
        if let quality = raw.quality, !quality.isFinite {
            return .failure(MacControlValidationError("'quality' must be a finite number."))
        }

        let windowActions: [MacControlAction] = [
            .captureWindow, .ocrWindow, .focusWindow, .moveResizeWindow, .minimizeWindow, .uiElements, .axPress,
        ]
        if windowActions.contains(action), raw.windowID == nil {
            return .failure(MacControlValidationError("'window_id' is required for \(action.rawValue)."))
        }

        // Image output options (screenshots default to tier 'm' + JPEG q0.8).
        let captureActions: [MacControlAction] = [.captureScreen, .captureWindow, .captureRegion]
        if captureActions.contains(action) {
            let tierRaw = raw.tier?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if let tierRaw, !tierRaw.isEmpty {
                guard ImageSizeTier(rawValue: tierRaw) != nil else {
                    let known = ImageSizeTier.allCases.map(\.rawValue).joined(separator: ", ")
                    return .failure(MacControlValidationError("Unknown tier '\(raw.tier ?? "")'. Available: \(known)."))
                }
                request.tier = tierRaw
            } else if raw.maxEdge == nil {
                request.tier = ImageTranscoder.defaultTier.rawValue
            }
            if let maxEdge = raw.maxEdge {
                guard (ImageTranscoder.minimumEdge...ImageTranscoder.maximumEdge).contains(maxEdge) else {
                    return .failure(MacControlValidationError("'max_edge' must be between \(ImageTranscoder.minimumEdge) and \(ImageTranscoder.maximumEdge)."))
                }
                request.maxEdge = maxEdge
            }
            let formatRaw = raw.format?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if let formatRaw, !formatRaw.isEmpty {
                switch formatRaw {
                case "jpeg", "jpg": request.format = ImageOutputFormat.jpeg.rawValue
                case "png": request.format = ImageOutputFormat.png.rawValue
                default:
                    return .failure(MacControlValidationError("'format' must be 'jpeg' or 'png'."))
                }
            } else {
                request.format = ImageOutputFormat.jpeg.rawValue
            }
            if let quality = raw.quality {
                guard (ImageTranscoder.minimumQuality...ImageTranscoder.maximumQuality).contains(quality) else {
                    return .failure(MacControlValidationError("'quality' must be between \(ImageTranscoder.minimumQuality) and \(ImageTranscoder.maximumQuality)."))
                }
                request.quality = quality
            } else {
                request.quality = ImageTranscoder.defaultQuality
            }
        }

        let ocrActions: [MacControlAction] = [.ocrScreen, .ocrWindow, .ocrRegion]
        if ocrActions.contains(action) {
            let levelRaw = raw.level?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if let levelRaw, !levelRaw.isEmpty {
                guard levelRaw == "accurate" || levelRaw == "fast" else {
                    return .failure(MacControlValidationError("'level' must be 'accurate' or 'fast'."))
                }
                request.level = levelRaw
            } else {
                request.level = "accurate"
            }
            request.boxes = raw.boxes ?? false
            if let maxChars = raw.maxChars {
                guard (OCRResultCapper.minimumMaxChars...OCRResultCapper.maximumMaxChars).contains(maxChars) else {
                    return .failure(MacControlValidationError("'max_chars' must be between \(OCRResultCapper.minimumMaxChars) and \(OCRResultCapper.maximumMaxChars)."))
                }
                request.maxChars = maxChars
            } else {
                request.maxChars = OCRResultCapper.defaultMaxChars
            }
        }

        switch action {
        case .captureRegion, .ocrRegion:
            guard let width = raw.width, let height = raw.height, width > 0, height > 0 else {
                return .failure(MacControlValidationError("'width' and 'height' must be positive for \(action.rawValue)."))
            }
            guard raw.x != nil, raw.y != nil else {
                return .failure(MacControlValidationError("'x' and 'y' are required for \(action.rawValue)."))
            }
        case .click:
            guard raw.x != nil, raw.y != nil else {
                return .failure(MacControlValidationError("'x' and 'y' are required for click."))
            }
        case .typeText:
            guard let text = raw.text,
                  !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return .failure(MacControlValidationError("'text' is required for type_text."))
            }
            guard text.count <= maxTextLength else {
                return .failure(MacControlValidationError("'text' is too long (max \(maxTextLength) characters)."))
            }
        case .pressKey:
            guard let key = request.key, !key.isEmpty else {
                return .failure(MacControlValidationError("'key' is required for press_key."))
            }
            do {
                _ = try MacKeyMapping.parse(key: key, modifiers: request.modifiers)
            } catch {
                return .failure(MacControlValidationError(error.localizedDescription))
            }
        case .moveResizeWindow:
            guard raw.x != nil || raw.y != nil || raw.width != nil || raw.height != nil else {
                return .failure(MacControlValidationError("Provide at least one of 'x', 'y', 'width' or 'height' for move_resize_window."))
            }
            if let width = raw.width, width <= 0 {
                return .failure(MacControlValidationError("'width' must be positive."))
            }
            if let height = raw.height, height <= 0 {
                return .failure(MacControlValidationError("'height' must be positive."))
            }
        case .axPress:
            if raw.index == nil, raw.path == nil, request.title == nil, request.role == nil {
                return .failure(MacControlValidationError("Provide 'path', 'index', or 'role' and/or 'title' for ax_press."))
            }
            if let role = request.role, !role.hasPrefix("AX") {
                request.role = "AX" + role.prefix(1).uppercased() + String(role.dropFirst())
            }
        case .captureScreen, .permissions, .listApps, .listProcesses, .listWindows,
             .screenInfo, .captureWindow, .ocrScreen, .ocrWindow,
             .focusWindow, .minimizeWindow, .uiElements:
            break
        }

        if let button = request.button {
            guard ["left", "right"].contains(button) else {
                return .failure(MacControlValidationError("'button' must be 'left' or 'right'."))
            }
        } else if action == .click {
            request.button = "left"
        }

        if let count = raw.count {
            guard (1...3).contains(count) else {
                return .failure(MacControlValidationError("'count' must be between 1 and 3."))
            }
        } else if action == .click {
            request.count = 1
        }

        if let maxDepth = raw.maxDepth {
            request.maxDepth = min(maxDepthLimit, max(1, maxDepth))
        }
        if let limit = raw.limit {
            let upper = action == .uiElements ? maxElementLimit : maxListLimit
            request.limit = min(upper, max(1, limit))
        }
        return .success(request)
    }

    private static func cleanedString(_ value: String?, maxLength: Int) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return String(trimmed.prefix(maxLength))
    }
}

/// Pure Cocoa (bottom-left) → top-left global screen point conversions.
public enum MacScreenGeometry {
    public static func topLeftRect(fromCocoa rect: CGRect, mainHeight: CGFloat) -> CGRect {
        CGRect(
            x: rect.minX,
            y: mainHeight - rect.maxY,
            width: rect.width,
            height: rect.height
        )
    }

    public static func topLeftPoint(fromCocoa point: CGPoint, mainHeight: CGFloat) -> CGPoint {
        CGPoint(x: point.x, y: mainHeight - point.y)
    }

    public static func cocoaRect(fromTopLeft rect: CGRect, mainHeight: CGFloat) -> CGRect {
        CGRect(
            x: rect.minX,
            y: mainHeight - rect.maxY,
            width: rect.width,
            height: rect.height
        )
    }

    public static func cocoaPoint(fromTopLeft point: CGPoint, mainHeight: CGFloat) -> CGPoint {
        CGPoint(x: point.x, y: mainHeight - point.y)
    }

    public static func intersectionArea(_ a: CGRect, _ b: CGRect) -> CGFloat {
        let intersection = a.intersection(b)
        guard !intersection.isNull, !intersection.isEmpty else { return 0 }
        return intersection.width * intersection.height
    }
}


/// Caps OCR result text to keep observation tokens bounded. Applied by the
/// CLI/MCP client so it also works against an already-running app build.
public enum OCRResultCapper {
    public static let defaultMaxChars = 6000
    public static let minimumMaxChars = 200
    public static let maximumMaxChars = 50000

    public static func capped(_ data: JSONValue, maxChars: Int) -> JSONValue {
        guard let object = data.objectValue, let originalText = object["text"]?.stringValue else { return data }
        let budget = min(max(maxChars, 1), maximumMaxChars)
        if originalText.count <= budget { return data }
        let originalLines = object["lines"]?.arrayValue
        var keptTexts: [String] = []
        var keptLines: [JSONValue] = []
        var used = 0
        var stopped = false

        func append(_ text: String, line: JSONValue?) {
            guard !stopped else { return }
            let separator = keptTexts.isEmpty ? 0 : 1
            if used + separator + text.count <= budget {
                keptTexts.append(text)
                if let line { keptLines.append(line) }
                used += separator + text.count
                return
            }
            if keptTexts.isEmpty {
                let prefix = String(text.prefix(budget))
                keptTexts.append(prefix)
                if var lineObject = line?.objectValue {
                    lineObject["text"] = .string(prefix)
                    keptLines.append(.object(lineObject))
                }
            }
            stopped = true
        }

        if let originalLines {
            for line in originalLines {
                let text = line.objectValue?["text"]?.stringValue ?? ""
                append(text, line: line)
                if stopped { break }
            }
        } else {
            for part in originalText.split(separator: "\n", omittingEmptySubsequences: false) {
                append(String(part), line: nil)
                if stopped { break }
            }
        }
        let newText = keptTexts.joined(separator: "\n")
        if newText == originalText { return data }
        var result = object
        result["text"] = .string(newText)
        result["truncated"] = .bool(true)
        if originalLines != nil {
            result["lines"] = .array(keptLines)
            result["returned_lines"] = .number(Double(keptLines.count))
        } else {
            result["returned_lines"] = .number(Double(keptTexts.count))
        }
        return .object(result)
    }
}
