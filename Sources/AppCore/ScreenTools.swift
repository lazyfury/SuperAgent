import CoreGraphics
import Foundation

/// Actions understood by the standalone Screen Capture and OCR tools
/// (shared by CLI, MCP server and app).
public enum ScreenAction: String, Codable, Equatable, Sendable, CaseIterable {
    case permissions
    case listWindows = "list_windows"
    case screenInfo = "screen_info"
    case captureScreen = "capture_screen"
    case captureWindow = "capture_window"
    case captureRegion = "capture_region"
    case ocrScreen = "ocr_screen"
    case ocrWindow = "ocr_window"
    case ocrRegion = "ocr_region"
    /// Show a full-screen overlay so the human can drag-select a screen region.
    case pickRegion = "pick_region"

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

    /// Actions served by the Screen Capture tool (`op: capture`).
    public var belongsToCaptureTool: Bool {
        switch self {
        case .permissions, .listWindows, .screenInfo, .captureScreen, .captureWindow, .captureRegion, .pickRegion:
            return true
        case .ocrScreen, .ocrWindow, .ocrRegion:
            return false
        }
    }

    public var requiresScreenRecording: Bool {
        switch self {
        case .permissions, .listWindows, .screenInfo, .pickRegion:
            return false
        case .captureScreen, .captureWindow, .captureRegion,
             .ocrScreen, .ocrWindow, .ocrRegion:
            return true
        }
    }
}

/// A screen-point rectangle (primary display top-left origin) remembered for
/// repeated captures/OCR of the same UI area.
public struct ScreenRegion: Codable, Equatable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }
}

public enum ScreenRegionStore {
    public static func load(from defaults: UserDefaults = .standard) -> ScreenRegion? {
        guard let string = defaults.string(forKey: SettingsStore.Keys.lastScreenRegion),
              let data = string.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(ScreenRegion.self, from: data)
    }

    public static func save(_ region: ScreenRegion, to defaults: UserDefaults = .standard) {
        guard let data = try? JSONEncoder().encode(region),
              let string = String(data: data, encoding: .utf8) else { return }
        defaults.set(string, forKey: SettingsStore.Keys.lastScreenRegion)
    }
}

/// One request for a Screen Capture / OCR action. Coordinates are screen
/// points with a top-left origin on the primary display.
public struct ScreenRequest: Codable, Equatable, Sendable {
    public var action: String
    public var windowID: UInt32?
    public var pid: Int32?
    public var app: String?
    public var title: String?
    public var x: Double?
    public var y: Double?
    public var width: Double?
    public var height: Double?
    public var all: Bool?
    public var display: UInt32?
    public var limit: Int?
    public var tier: String?
    public var maxEdge: Int?
    public var format: String?
    public var quality: Double?
    public var level: String?
    public var boxes: Bool?
    public var maxChars: Int?
    /// MCP-only hint: when true, capture_* results also include the image as
    /// an inline base64 content block. Ignored by the app-side driver.
    public var inlineImage: Bool?

    public init(
        action: String,
        windowID: UInt32? = nil,
        pid: Int32? = nil,
        app: String? = nil,
        title: String? = nil,
        x: Double? = nil,
        y: Double? = nil,
        width: Double? = nil,
        height: Double? = nil,
        all: Bool? = nil,
        display: UInt32? = nil,
        limit: Int? = nil,
        tier: String? = nil,
        maxEdge: Int? = nil,
        format: String? = nil,
        quality: Double? = nil,
        level: String? = nil,
        boxes: Bool? = nil,
        maxChars: Int? = nil,
        inlineImage: Bool? = nil
    ) {
        self.action = action
        self.windowID = windowID
        self.pid = pid
        self.app = app
        self.title = title
        self.x = x
        self.y = y
        self.width = width
        self.height = height
        self.all = all
        self.display = display
        self.limit = limit
        self.tier = tier
        self.maxEdge = maxEdge
        self.format = format
        self.quality = quality
        self.level = level
        self.boxes = boxes
        self.maxChars = maxChars
        self.inlineImage = inlineImage
    }

    public init(action: ScreenAction, windowID: UInt32? = nil, pid: Int32? = nil) {
        self.init(action: action.rawValue, windowID: windowID, pid: pid)
    }
}

/// Result of a Screen Capture / OCR action. `data` is always a JSON object on success.
public struct ScreenResult: Codable, Equatable, Sendable {
    public var ok: Bool
    public var error: String?
    public var data: JSONValue?

    public init(ok: Bool, error: String? = nil, data: JSONValue? = nil) {
        self.ok = ok
        self.error = error
        self.data = data
    }

    public static func success(_ data: JSONValue = .object([:])) -> ScreenResult {
        ScreenResult(ok: true, data: data)
    }

    public static func failure(_ error: String) -> ScreenResult {
        ScreenResult(ok: false, error: error)
    }
}

/// Default on-disk locations shared by the screen capture driver and UI.
public enum ScreenPaths {
    public static func capturesDirectory(
        fileManager: FileManager = .default,
        homeDirectory: URL? = nil
    ) -> URL {
        let home = homeDirectory ?? fileManager.homeDirectoryForCurrentUser
        return home
            .appendingPathComponent("Library/Application Support", isDirectory: true)
            .appendingPathComponent("SuperAgent", isDirectory: true)
            .appendingPathComponent("captures", isDirectory: true)
    }
}

public struct ScreenPermissionStatus: Codable, Equatable, Sendable {
    public var screenRecording: Bool

    public init(screenRecording: Bool = false) {
        self.screenRecording = screenRecording
    }

    public var json: JSONValue {
        .object([
            "screen_recording": .bool(screenRecording),
        ])
    }
}

public enum ScreenPermissionKind: String, Sendable, CaseIterable {
    case screenRecording = "screen_recording"
}

/// System-side implementation (ScreenKit); tests inject a fake.
@MainActor
public protocol ScreenControlling: AnyObject {
    /// Executes a normalized request. Async so ScreenCaptureKit / Vision work
    /// never blocks the main actor (and therefore the UI or other IPC clients).
    func perform(_ request: ScreenRequest) async -> ScreenResult
    func permissions() -> ScreenPermissionStatus
    func requestPermission(_ kind: ScreenPermissionKind)
    func openPermissionSettings(_ kind: ScreenPermissionKind)
}

public struct ScreenValidationError: Error, Equatable, Sendable, LocalizedError {
    public let message: String

    public init(_ message: String) {
        self.message = message
    }

    public var errorDescription: String? { message }
}

/// Normalizes and validates requests before they reach the system driver, so
/// malformed IPC/MCP calls produce a clear error instead of undefined behavior.
public enum ScreenValidator {
    public static let maxFilterLength = 200
    public static let maxListLimit = 500

    public static func normalize(_ raw: ScreenRequest) -> Result<ScreenRequest, ScreenValidationError> {
        var request = raw
        let actionRaw = raw.action.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let action = ScreenAction(rawValue: actionRaw) else {
            let known = ScreenAction.allCases.map(\.rawValue).joined(separator: ", ")
            return .failure(ScreenValidationError("Unknown action '\(raw.action)'. Available: \(known)"))
        }
        request.action = action.rawValue

        request.app = cleanedString(raw.app, maxLength: maxFilterLength)
        request.title = cleanedString(raw.title, maxLength: maxFilterLength)

        // Reject NaN/infinity in any coordinate before converting to CGFloat.
        for value in [raw.x, raw.y, raw.width, raw.height] {
            if let value, !value.isFinite {
                return .failure(ScreenValidationError("Coordinates must be finite numbers."))
            }
        }
        if let pid = raw.pid, pid <= 0 {
            return .failure(ScreenValidationError("'pid' must be a positive process id."))
        }
        if let quality = raw.quality, !quality.isFinite {
            return .failure(ScreenValidationError("'quality' must be a finite number."))
        }

        let windowActions: [ScreenAction] = [.captureWindow, .ocrWindow]
        if windowActions.contains(action), raw.windowID == nil {
            return .failure(ScreenValidationError("'window_id' is required for \(action.rawValue)."))
        }

        // Image output options (screenshots default to tier 'm' + JPEG q0.8).
        if action.isCapture {
            let tierRaw = raw.tier?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if let tierRaw, !tierRaw.isEmpty {
                guard ImageSizeTier(rawValue: tierRaw) != nil else {
                    let known = ImageSizeTier.allCases.map(\.rawValue).joined(separator: ", ")
                    return .failure(ScreenValidationError("Unknown tier '\(raw.tier ?? "")'. Available: \(known)."))
                }
                request.tier = tierRaw
            } else if raw.maxEdge == nil {
                request.tier = ImageTranscoder.defaultTier.rawValue
            }
            if let maxEdge = raw.maxEdge {
                guard (ImageTranscoder.minimumEdge...ImageTranscoder.maximumEdge).contains(maxEdge) else {
                    return .failure(ScreenValidationError("'max_edge' must be between \(ImageTranscoder.minimumEdge) and \(ImageTranscoder.maximumEdge)."))
                }
                request.maxEdge = maxEdge
            }
            let formatRaw = raw.format?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if let formatRaw, !formatRaw.isEmpty {
                switch formatRaw {
                case "jpeg", "jpg": request.format = ImageOutputFormat.jpeg.rawValue
                case "png": request.format = ImageOutputFormat.png.rawValue
                default:
                    return .failure(ScreenValidationError("'format' must be 'jpeg' or 'png'."))
                }
            } else {
                request.format = ImageOutputFormat.jpeg.rawValue
            }
            if let quality = raw.quality {
                guard (ImageTranscoder.minimumQuality...ImageTranscoder.maximumQuality).contains(quality) else {
                    return .failure(ScreenValidationError("'quality' must be between \(ImageTranscoder.minimumQuality) and \(ImageTranscoder.maximumQuality)."))
                }
                request.quality = quality
            } else {
                request.quality = ImageTranscoder.defaultQuality
            }
        }

        if action.isOCR {
            let levelRaw = raw.level?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if let levelRaw, !levelRaw.isEmpty {
                guard levelRaw == "accurate" || levelRaw == "fast" else {
                    return .failure(ScreenValidationError("'level' must be 'accurate' or 'fast'."))
                }
                request.level = levelRaw
            } else {
                request.level = "accurate"
            }
            request.boxes = raw.boxes ?? false
            if let maxChars = raw.maxChars {
                guard (OCRResultCapper.minimumMaxChars...OCRResultCapper.maximumMaxChars).contains(maxChars) else {
                    return .failure(ScreenValidationError("'max_chars' must be between \(OCRResultCapper.minimumMaxChars) and \(OCRResultCapper.maximumMaxChars)."))
                }
                request.maxChars = maxChars
            } else {
                request.maxChars = OCRResultCapper.defaultMaxChars
            }
        }

        switch action {
        case .captureRegion, .ocrRegion:
            guard let width = raw.width, let height = raw.height, width > 0, height > 0 else {
                return .failure(ScreenValidationError("'width' and 'height' must be positive for \(action.rawValue)."))
            }
            guard raw.x != nil, raw.y != nil else {
                return .failure(ScreenValidationError("'x' and 'y' are required for \(action.rawValue)."))
            }
        default:
            break
        }

        if let limit = raw.limit {
            request.limit = min(maxListLimit, max(1, limit))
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
public enum ScreenGeometry {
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
