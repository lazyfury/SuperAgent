import AppCore
import CoreFoundation
import Foundation

public enum MCPScreenRequestError: Error, Equatable, Sendable {
    case unknownTool(String)
    case invalidArguments(String)
    case operationFailed(String)

    public var message: String {
        switch self {
        case .unknownTool(let name): return "Unknown tool: \(name)"
        case .invalidArguments(let message): return message
        case .operationFailed(let message): return message
        }
    }
}

/// Shared coercion helpers for MCP tool arguments. Invalid values produce a
/// clear validation error instead of being silently dropped.
enum MCPArgumentParsing {
    static func isBooleanNumber(_ value: Any) -> Bool {
        guard let number = value as? NSNumber else { return false }
        return CFGetTypeID(number) == CFBooleanGetTypeID()
    }

    static func optionalString(_ args: [String: Any], _ key: String) throws -> String? {
        guard let value = args[key] else { return nil }
        if value is NSNull { return nil }
        guard let string = value as? String else {
            throw MCPScreenRequestError.invalidArguments("'\(key)' must be a string.")
        }
        return string
    }

    static func requiredString(_ args: [String: Any], _ key: String) throws -> String {
        guard let value = try optionalString(args, key), !value.isEmpty else {
            throw MCPScreenRequestError.invalidArguments("'\(key)' is required.")
        }
        return value
    }

    static func optionalDouble(_ args: [String: Any], _ key: String) throws -> Double? {
        guard let value = args[key] else { return nil }
        if value is NSNull { return nil }
        guard let number = value as? NSNumber, !isBooleanNumber(value) else {
            throw MCPScreenRequestError.invalidArguments("'\(key)' must be a number.")
        }
        let double = number.doubleValue
        guard double.isFinite else {
            throw MCPScreenRequestError.invalidArguments("'\(key)' must be a finite number.")
        }
        return double
    }

    static func optionalInt(_ args: [String: Any], _ key: String) throws -> Int? {
        guard let value = args[key] else { return nil }
        if value is NSNull { return nil }
        guard let number = value as? NSNumber, !isBooleanNumber(value) else {
            throw MCPScreenRequestError.invalidArguments("'\(key)' must be an integer.")
        }
        let double = number.doubleValue
        guard double.isFinite, double == double.rounded(), abs(double) <= 9_007_199_254_740_992 else {
            throw MCPScreenRequestError.invalidArguments("'\(key)' must be an integer.")
        }
        return Int(double)
    }

    static func optionalInt32(_ args: [String: Any], _ key: String) throws -> Int32? {
        guard let value = try optionalInt(args, key) else { return nil }
        guard value > 0, value <= Int(Int32.max) else {
            throw MCPScreenRequestError.invalidArguments("'\(key)' must be a positive 32-bit integer.")
        }
        return Int32(value)
    }

    static func optionalUInt32(_ args: [String: Any], _ key: String) throws -> UInt32? {
        guard let value = try optionalInt(args, key) else { return nil }
        guard value >= 0, value <= Int(UInt32.max) else {
            throw MCPScreenRequestError.invalidArguments("'\(key)' must be a non-negative 32-bit integer.")
        }
        return UInt32(value)
    }

    static func optionalBool(_ args: [String: Any], _ key: String) throws -> Bool? {
        guard let value = args[key] else { return nil }
        if value is NSNull { return nil }
        guard let number = value as? NSNumber, isBooleanNumber(value) else {
            throw MCPScreenRequestError.invalidArguments("'\(key)' must be a boolean.")
        }
        return number.boolValue
    }

    static func tool(
        _ name: String,
        _ description: String,
        _ properties: [String: Any],
        _ required: [String]
    ) -> [String: Any] {
        [
            "name": name,
            "description": description,
            "inputSchema": [
                "type": "object",
                "properties": properties,
                "required": required,
            ] as [String: Any],
        ]
    }

    static func captureOptionProperties(_ base: [String: Any]) -> [String: Any] {
        var properties = base
        properties["tier"] = str("'full'|'l'(1600)|'m'(1280,default)|'s'(1024)|'xs'(800) long edge.")
        properties["max_edge"] = integer("Custom max long-edge px (64-6000); overrides tier.")
        properties["format"] = str("'jpeg' (default) or 'png'.")
        properties["quality"] = number("JPEG quality 0.1-1.0 (default 0.8).")
        properties["inline"] = bool("When true, the MCP result also includes the captured image as an inline image content block (base64) for multimodal hosts. Only for capture_* tools; adds response tokens.")
        return properties
    }

    static func ocrProperties(_ base: [String: Any]) -> [String: Any] {
        var properties = base
        properties["level"] = str("'accurate' (default) or 'fast'.")
        properties["boxes"] = bool("Include line bounding boxes in screen points (adds tokens; default false).")
        properties["max_chars"] = integer("Max text chars returned (200-50000, default 6000).")
        return properties
    }

    static func str(_ description: String) -> [String: Any] {
        ["type": "string", "description": description]
    }

    static func number(_ description: String) -> [String: Any] {
        ["type": "number", "description": description]
    }

    static func integer(_ description: String) -> [String: Any] {
        ["type": "integer", "description": description]
    }

    static func bool(_ description: String) -> [String: Any] {
        ["type": "boolean", "description": description]
    }
}

/// Tool definitions and argument mapping for the Screen Capture MCP tools.
public enum MCPCaptureToolCatalog {
    public static let toolNames: [String] = [
        "permissions",
        "list_windows",
        "screen_info",
        "capture_screen",
        "capture_window",
        "capture_region",
        "pick_region",
    ]

    public static func isCaptureTool(_ name: String) -> Bool {
        toolNames.contains(name)
    }

    public static var tools: [[String: Any]] {
        [
            MCPArgumentParsing.tool(
                "permissions",
                "Check Screen Recording permission status. Call this first; when screen_recording=false, do not call capture_*/ocr_* tools until the user grants permission and a later permissions call reports true.",
                [:], []
            ),
            MCPArgumentParsing.tool(
                "list_windows",
                "List windows (window_id, pid, app, title, screen-point bounds, layer). Default: normal layer-0 on-screen windows; all=true includes panels/off-screen. Use window_id with capture/OCR tools.",
                [
                    "app": MCPArgumentParsing.str("Filter by app name or bundle id substring."),
                    "pid": MCPArgumentParsing.integer("Filter by owning pid."),
                    "title": MCPArgumentParsing.str("Filter by title substring."),
                    "all": MCPArgumentParsing.bool("Include all layers/off-screen (default false)."),
                    "limit": MCPArgumentParsing.integer("Max windows (1-500, default 100)."),
                ], []
            ),
            MCPArgumentParsing.tool(
                "screen_info",
                "Display frames, scales, pixel sizes, cursor position and frontmost app. Coordinates are top-left screen points.",
                [:], []
            ),
            MCPArgumentParsing.tool(
                "capture_screen",
                "Screenshot a display to file. Default JPEG q0.8, tier m (1280px long edge, ~150-250KB). Returns path, pixel size, frame and pixel_to_point (pixel * value = screen points). Use ocr_* first for text; full/png only when detail is critical. Needs Screen Recording; call permissions first and skip this tool while screen_recording=false.",
                MCPArgumentParsing.captureOptionProperties([
                    "display": MCPArgumentParsing.integer("Display id from screen_info (default main)."),
                ]), []
            ),
            MCPArgumentParsing.tool(
                "capture_window",
                "Screenshot a window to file (works when covered; minimized must be restored first). Default JPEG q0.8, tier m. Returns path, pixel size, frame and pixel_to_point. Prefer ocr_window for text. Needs Screen Recording; call permissions first and skip this tool while screen_recording=false.",
                MCPArgumentParsing.captureOptionProperties([
                    "window_id": MCPArgumentParsing.integer("Window id from list_windows."),
                ]), ["window_id"]
            ),
            MCPArgumentParsing.tool(
                "capture_region",
                "Screenshot a screen region to file. x/y/width/height are screen points (top-left origin), clamped to the display. Default JPEG q0.8, tier m. Returns path, pixel size, region and pixel_to_point. Needs Screen Recording; call permissions first and skip this tool while screen_recording=false.",
                MCPArgumentParsing.captureOptionProperties([
                    "x": MCPArgumentParsing.number("Left edge in screen points."),
                    "y": MCPArgumentParsing.number("Top edge in screen points."),
                    "width": MCPArgumentParsing.number("Width in points (> 0)."),
                    "height": MCPArgumentParsing.number("Height in points (> 0)."),
                ]), ["x", "y", "width", "height"]
            ),
            MCPArgumentParsing.tool(
                "pick_region",
                "Show a fullscreen overlay so the human can drag-select a screen region. Returns x/y/width/height in screen points (top-left origin) for reuse with capture_region/ocr_region. Blocks until the human selects or cancels (up to ~120s). Does not need Screen Recording to pick.",
                [:], []
            ),
        ]
    }

    public static func makeRequest(
        name: String,
        arguments args: [String: Any]
    ) -> Result<ScreenRequest, MCPScreenRequestError> {
        var request = ScreenRequest(action: name)
        do {
            request.windowID = try MCPArgumentParsing.optionalUInt32(args, "window_id")
            request.pid = try MCPArgumentParsing.optionalInt32(args, "pid")
            request.app = try MCPArgumentParsing.optionalString(args, "app")
            request.title = try MCPArgumentParsing.optionalString(args, "title")
            request.x = try MCPArgumentParsing.optionalDouble(args, "x")
            request.y = try MCPArgumentParsing.optionalDouble(args, "y")
            request.width = try MCPArgumentParsing.optionalDouble(args, "width")
            request.height = try MCPArgumentParsing.optionalDouble(args, "height")
            request.all = try MCPArgumentParsing.optionalBool(args, "all")
            request.display = try MCPArgumentParsing.optionalUInt32(args, "display")
            request.limit = try MCPArgumentParsing.optionalInt(args, "limit")
            request.tier = try MCPArgumentParsing.optionalString(args, "tier")
            request.maxEdge = try MCPArgumentParsing.optionalInt(args, "max_edge")
            request.format = try MCPArgumentParsing.optionalString(args, "format")
            request.quality = try MCPArgumentParsing.optionalDouble(args, "quality")
            request.inlineImage = try MCPArgumentParsing.optionalBool(args, "inline")
        } catch let error as MCPScreenRequestError {
            return .failure(error)
        } catch {
            return .failure(.invalidArguments(error.localizedDescription))
        }

        switch name {
        case "capture_window":
            guard request.windowID != nil else {
                return .failure(.invalidArguments("'window_id' is required for \(name)."))
            }
        case "capture_region":
            guard request.x != nil, request.y != nil, request.width != nil, request.height != nil else {
                return .failure(.invalidArguments("'x', 'y', 'width' and 'height' are required for \(name)."))
            }
        default:
            break
        }
        return .success(request)
    }
}

/// Tool definitions and argument mapping for the OCR MCP tools.
public enum MCPOCRToolCatalog {
    public static let toolNames: [String] = [
        "ocr_screen",
        "ocr_window",
        "ocr_region",
    ]

    public static func isOCRTool(_ name: String) -> Bool {
        toolNames.contains(name)
    }

    public static var tools: [[String: Any]] {
        [
            MCPArgumentParsing.tool(
                "ocr_screen",
                "OCR screen text via Vision (plain text, no image file; cheaper than screenshots). Default accurate, truncated to max_chars. Prefer ocr_window/ocr_region. boxes=true adds screen-point line boxes. Needs Screen Recording; call permissions first and skip this tool while screen_recording=false.",
                MCPArgumentParsing.ocrProperties([
                    "display": MCPArgumentParsing.integer("Display id from screen_info (default main)."),
                ]), []
            ),
            MCPArgumentParsing.tool(
                "ocr_window",
                "OCR a window's text via Vision (plain text, no image; works when covered; minimized must be restored first). Prefer this over capture_window. boxes=true adds screen-point boxes. Needs Screen Recording; call permissions first and skip this tool while screen_recording=false.",
                MCPArgumentParsing.ocrProperties([
                    "window_id": MCPArgumentParsing.integer("Window id from list_windows."),
                ]), ["window_id"]
            ),
            MCPArgumentParsing.tool(
                "ocr_region",
                "OCR a screen region via Vision. x/y/width/height are screen points (top-left origin), clamped to the display. Plain text by default; boxes=true adds line boxes. Needs Screen Recording; call permissions first and skip this tool while screen_recording=false.",
                MCPArgumentParsing.ocrProperties([
                    "x": MCPArgumentParsing.number("Left edge in screen points."),
                    "y": MCPArgumentParsing.number("Top edge in screen points."),
                    "width": MCPArgumentParsing.number("Width in points (> 0)."),
                    "height": MCPArgumentParsing.number("Height in points (> 0)."),
                ]), ["x", "y", "width", "height"]
            ),
        ]
    }

    public static func makeRequest(
        name: String,
        arguments args: [String: Any]
    ) -> Result<ScreenRequest, MCPScreenRequestError> {
        var request = ScreenRequest(action: name)
        do {
            request.windowID = try MCPArgumentParsing.optionalUInt32(args, "window_id")
            request.x = try MCPArgumentParsing.optionalDouble(args, "x")
            request.y = try MCPArgumentParsing.optionalDouble(args, "y")
            request.width = try MCPArgumentParsing.optionalDouble(args, "width")
            request.height = try MCPArgumentParsing.optionalDouble(args, "height")
            request.display = try MCPArgumentParsing.optionalUInt32(args, "display")
            request.level = try MCPArgumentParsing.optionalString(args, "level")
            request.boxes = try MCPArgumentParsing.optionalBool(args, "boxes")
            request.maxChars = try MCPArgumentParsing.optionalInt(args, "max_chars")
        } catch let error as MCPScreenRequestError {
            return .failure(error)
        } catch {
            return .failure(.invalidArguments(error.localizedDescription))
        }

        switch name {
        case "ocr_window":
            guard request.windowID != nil else {
                return .failure(.invalidArguments("'window_id' is required for \(name)."))
            }
        case "ocr_region":
            guard request.x != nil, request.y != nil, request.width != nil, request.height != nil else {
                return .failure(.invalidArguments("'x', 'y', 'width' and 'height' are required for \(name)."))
            }
        default:
            break
        }
        return .success(request)
    }
}

/// `find_text`: OCR a screen/window/region with boxes, then keep only lines
/// containing the query. Returns small structured matches instead of the full
/// OCR text, which saves agent tokens when locating a label or button.
public struct MCPFindTextRequest: Equatable, Sendable {
    public var query: String
    public var caseSensitive: Bool
    public var maxMatches: Int
    public var screen: ScreenRequest
}

public enum MCPFindTextCatalog {
    public static let toolName = "find_text"
    public static let defaultMaxMatches = 20
    public static let maximumMatches = 100

    public static var tools: [[String: Any]] {
        [
            MCPArgumentParsing.tool(
                toolName,
                "OCR a screen, window or region and return only OCR lines containing the query, with screen-point boxes. Cheaper than full OCR when locating a label/button. Pass window_id, or x/y/width/height, or neither (main display). Needs Screen Recording; call permissions first and skip this tool while screen_recording=false.",
                [
                    "query": MCPArgumentParsing.str("Text to find (case-insensitive substring by default)."),
                    "window_id": MCPArgumentParsing.integer("Window id from list_windows."),
                    "display": MCPArgumentParsing.integer("Display id from screen_info (screen search only; default main)."),
                    "x": MCPArgumentParsing.number("Left edge in screen points (region search)."),
                    "y": MCPArgumentParsing.number("Top edge in screen points (region search)."),
                    "width": MCPArgumentParsing.number("Width in points (> 0, region search)."),
                    "height": MCPArgumentParsing.number("Height in points (> 0, region search)."),
                    "level": MCPArgumentParsing.str("'accurate' (default) or 'fast'."),
                    "case_sensitive": MCPArgumentParsing.bool("Match case (default false)."),
                    "max_matches": MCPArgumentParsing.integer("Max returned matches (1-100, default 20)."),
                ], ["query"]
            ),
        ]
    }

    public static func makeRequest(arguments args: [String: Any]) -> Result<MCPFindTextRequest, MCPScreenRequestError> {
        do {
            let query = try MCPArgumentParsing.requiredString(args, "query")
            let windowID = try MCPArgumentParsing.optionalUInt32(args, "window_id")
            let display = try MCPArgumentParsing.optionalUInt32(args, "display")
            let x = try MCPArgumentParsing.optionalDouble(args, "x")
            let y = try MCPArgumentParsing.optionalDouble(args, "y")
            let width = try MCPArgumentParsing.optionalDouble(args, "width")
            let height = try MCPArgumentParsing.optionalDouble(args, "height")
            let caseSensitive = try MCPArgumentParsing.optionalBool(args, "case_sensitive") ?? false
            let maxMatches = try MCPArgumentParsing.optionalInt(args, "max_matches") ?? defaultMaxMatches
            guard (1...maximumMatches).contains(maxMatches) else {
                throw MCPScreenRequestError.invalidArguments("'max_matches' must be between 1 and \(maximumMatches).")
            }
            let levelRaw = (try MCPArgumentParsing.optionalString(args, "level") ?? "accurate")
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            guard levelRaw == "accurate" || levelRaw == "fast" else {
                throw MCPScreenRequestError.invalidArguments("'level' must be 'accurate' or 'fast'.")
            }

            let hasCoords = [x, y, width, height].contains { $0 != nil }
            if windowID != nil, hasCoords {
                throw MCPScreenRequestError.invalidArguments("'window_id' and x/y/width/height cannot be combined.")
            }
            if hasCoords {
                guard let x, let y, let width, let height, width > 0, height > 0 else {
                    throw MCPScreenRequestError.invalidArguments("'x', 'y', 'width' and 'height' (> 0) are required together for region search.")
                }
                var request = ScreenRequest(action: "ocr_region", x: x, y: y, width: width, height: height)
                request.level = levelRaw
                request.boxes = true
                request.maxChars = OCRResultCapper.maximumMaxChars
                return .success(MCPFindTextRequest(
                    query: query, caseSensitive: caseSensitive, maxMatches: maxMatches, screen: request
                ))
            }
            if let windowID {
                var request = ScreenRequest(action: "ocr_window", windowID: windowID)
                request.level = levelRaw
                request.boxes = true
                request.maxChars = OCRResultCapper.maximumMaxChars
                return .success(MCPFindTextRequest(
                    query: query, caseSensitive: caseSensitive, maxMatches: maxMatches, screen: request
                ))
            }
            var request = ScreenRequest(action: "ocr_screen")
            request.display = display
            request.level = levelRaw
            request.boxes = true
            request.maxChars = OCRResultCapper.maximumMaxChars
            return .success(MCPFindTextRequest(
                query: query, caseSensitive: caseSensitive, maxMatches: maxMatches, screen: request
            ))
        } catch let error as MCPScreenRequestError {
            return .failure(error)
        } catch {
            return .failure(.invalidArguments(error.localizedDescription))
        }
    }

    /// Filters an OCR result's `lines` array by query. Returns nil when the OCR
    /// result has no line boxes to search.
    public static func filter(
        data: JSONValue?,
        query: String,
        caseSensitive: Bool,
        maxMatches: Int
    ) -> JSONValue? {
        guard let object = data?.objectValue,
              let lines = object["lines"]?.arrayValue else { return nil }
        var matches: [JSONValue] = []
        var total = 0
        let options: String.CompareOptions = caseSensitive ? [] : [.caseInsensitive]
        for line in lines {
            guard let lineObject = line.objectValue,
                  let text = lineObject["text"]?.stringValue,
                  text.range(of: query, options: options, locale: .current) != nil else { continue }
            total += 1
            guard matches.count < maxMatches else { continue }
            matches.append(.object([
                "text": .string(text),
                "x": lineObject["x"] ?? .number(0),
                "y": lineObject["y"] ?? .number(0),
                "width": lineObject["width"] ?? .number(0),
                "height": lineObject["height"] ?? .number(0),
            ]))
        }
        var payload: [String: JSONValue] = [
            "query": .string(query),
            "count": .number(Double(matches.count)),
            "total_matches": .number(Double(total)),
            "truncated": .bool(total > matches.count),
            "matches": .array(matches),
            "line_count": .number(Double(lines.count)),
            "ocr_truncated": .bool(object["truncated"]?.boolValue ?? false),
        ]
        for key in ["window_id", "app", "title", "display", "frame", "scale", "level"] {
            if let value = object[key] { payload[key] = value }
        }
        return .object(payload)
    }
}

/// Local image scaling/transcoding MCP tool (no running app required).
public enum MCPImageToolCatalog {
    public static let toolName = "image_resize"

    public static var tools: [[String: Any]] {
        [
            MCPArgumentParsing.tool(
                toolName,
                "Resize/transcode a local image file (no app needed). Default JPEG q0.8, tier m (1280px long edge). Returns output path, width, height and bytes.",
                [
                    "input": MCPArgumentParsing.str("Input image path."),
                    "out": MCPArgumentParsing.str("Output path (default: <input>-<edge>.<ext> beside the input)."),
                    "tier": MCPArgumentParsing.str("'full'|'l'(1600)|'m'(1280,default)|'s'(1024)|'xs'(800) long edge."),
                    "max_edge": MCPArgumentParsing.integer("Custom max long-edge px (64-6000); overrides tier."),
                    "format": MCPArgumentParsing.str("'jpeg' (default) or 'png'."),
                    "quality": MCPArgumentParsing.number("JPEG quality 0.1-1.0 (default 0.8)."),
                ], ["input"]
            ),
        ]
    }

    public static func perform(
        arguments args: [String: Any]
    ) -> Result<JSONValue, MCPScreenRequestError> {
        do {
            let inputPath = try MCPArgumentParsing.requiredString(args, "input")
            let input = URL(fileURLWithPath: inputPath)

            let tierArg = try MCPArgumentParsing.optionalString(args, "tier")
            let tierRaw = (tierArg ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            let tier: ImageSizeTier
            if tierRaw.isEmpty {
                tier = ImageTranscoder.defaultTier
            } else if let parsed = ImageSizeTier(rawValue: tierRaw) {
                tier = parsed
            } else {
                throw MCPScreenRequestError.invalidArguments("Unknown tier '\(tierRaw)'. Available: full, l, m, s, xs.")
            }

            var maxEdge = tier.maxEdge
            var maxEdgeOverride: Int?
            if let edge = try MCPArgumentParsing.optionalInt(args, "max_edge") {
                guard (ImageTranscoder.minimumEdge...ImageTranscoder.maximumEdge).contains(edge) else {
                    throw MCPScreenRequestError.invalidArguments("'max_edge' must be between \(ImageTranscoder.minimumEdge) and \(ImageTranscoder.maximumEdge).")
                }
                maxEdge = edge
                maxEdgeOverride = edge
            }

            let outArg = try MCPArgumentParsing.optionalString(args, "out")
            var formatRaw = (try MCPArgumentParsing.optionalString(args, "format") ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            if formatRaw.isEmpty, let out = outArg?.lowercased(), out.hasSuffix(".png") {
                formatRaw = "png"
            }
            let format: ImageOutputFormat
            switch formatRaw {
            case "", "jpeg", "jpg": format = .jpeg
            case "png": format = .png
            default:
                throw MCPScreenRequestError.invalidArguments("'format' must be 'jpeg' or 'png'.")
            }

            var quality = ImageTranscoder.defaultQuality
            if let value = try MCPArgumentParsing.optionalDouble(args, "quality") {
                guard (ImageTranscoder.minimumQuality...ImageTranscoder.maximumQuality).contains(value) else {
                    throw MCPScreenRequestError.invalidArguments("'quality' must be between \(ImageTranscoder.minimumQuality) and \(ImageTranscoder.maximumQuality).")
                }
                quality = value
            }

            let tierLabel: String
            if let maxEdgeOverride {
                tierLabel = (tierArg != nil && maxEdgeOverride == tier.maxEdge) ? tier.rawValue : "custom"
            } else {
                tierLabel = tier.rawValue
            }

            let output: URL
            if let out = outArg, !out.isEmpty {
                output = URL(fileURLWithPath: out)
            } else {
                let suffix = maxEdge.map(String.init) ?? "full"
                let base = input.deletingPathExtension()
                output = base.deletingLastPathComponent()
                    .appendingPathComponent(base.lastPathComponent + "-" + suffix)
                    .appendingPathExtension(format.fileExtension)
            }

            let started = Date()
            let result: ImageResizeResult
            do {
                result = try ImageTranscoder.resizeFile(
                    input: input,
                    output: output,
                    maxEdge: maxEdge,
                    format: format,
                    quality: quality,
                    tierLabel: tierLabel
                )
            } catch {
                throw MCPScreenRequestError.operationFailed("image_resize failed: \(error.localizedDescription)")
            }
            var pairs: [(String, JSONValue)] = [
                ("path", .string(result.path)),
                ("width", .number(Double(result.width))),
                ("height", .number(Double(result.height))),
                ("bytes", .number(Double(result.bytes))),
                ("format", .string(result.format.rawValue)),
                ("quality", .number((result.quality * 100).rounded() / 100)),
                ("tier", .string(result.tier)),
                ("duration_ms", .number(Double(Int((Date().timeIntervalSince(started) * 1000).rounded())))),
            ]
            if let edge = result.maxEdge { pairs.append(("max_edge", .number(Double(edge)))) }
            return .success(.object(Dictionary(uniqueKeysWithValues: pairs)))
        } catch let error as MCPScreenRequestError {
            return .failure(error)
        } catch {
            return .failure(.operationFailed(error.localizedDescription))
        }
    }
}
