import AppCore
import CoreFoundation
import Foundation

public enum MCPControlRequestError: Error, Equatable, Sendable {
    case unknownTool(String)
    case invalidArguments(String)

    public var message: String {
        switch self {
        case .unknownTool(let name): return "Unknown tool: \(name)"
        case .invalidArguments(let message): return message
        }
    }
}

/// Tool definitions and argument mapping for the Mac Control MCP tools. Kept
/// separate from the JSON-RPC transport so both are easy to unit-test.
public enum MCPControlToolCatalog {
    public static let toolNames: [String] = [
        "permissions",
        "list_apps",
        "list_processes",
        "list_windows",
        "screen_info",
        "ui_elements",
        "ocr_screen",
        "ocr_window",
        "ocr_region",
        "capture_screen",
        "capture_window",
        "capture_region",
        "focus_window",
        "move_resize_window",
        "minimize_window",
        "ax_press",
        "click",
        "type_text",
        "press_key",
    ]

    public static func isControlTool(_ name: String) -> Bool {
        toolNames.contains(name)
    }

    public static var tools: [[String: Any]] {
        [
            tool(
                "permissions",
                "Check Screen Recording, Accessibility and Post Events permission status.",
                [:], []
            ),
            tool(
                "list_apps",
                "List running apps (pid, name, bundle id, path, activation policy, active/hidden).",
                [
                    "query": str("Case-insensitive filter on app name/bundle id/path."),
                    "limit": integer("Max apps (1-500, default 150)."),
                ], []
            ),
            tool(
                "list_processes",
                "List processes (pid, ppid, name, executable path).",
                [
                    "query": str("Case-insensitive filter on process name/path."),
                    "limit": integer("Max processes (1-500, default 150)."),
                ], []
            ),
            tool(
                "list_windows",
                "List windows (window_id, pid, app, title, screen-point bounds, layer). Default: normal layer-0 on-screen windows; all=true includes panels/off-screen. Use window_id with capture/OCR/window actions.",
                [
                    "app": str("Filter by app name or bundle id substring."),
                    "pid": integer("Filter by owning pid."),
                    "title": str("Filter by title substring."),
                    "all": bool("Include all layers/off-screen (default false)."),
                    "limit": integer("Max windows (1-500, default 100)."),
                ], []
            ),
            tool(
                "screen_info",
                "Display frames, scales, pixel sizes, cursor position and frontmost app. Coordinates are top-left screen points.",
                [:], []
            ),
            tool(
                "ui_elements",
                "Read a window's AX tree: role, title, description, value, bounds, enabled, actions, path. Use path with ax_press; prefer over coordinate clicks. Needs Accessibility permission.",
                [
                    "window_id": integer("Window id from list_windows."),
                    "max_depth": integer("Tree depth 1-8 (default 4)."),
                    "limit": integer("Max elements 1-500 (default 120)."),
                ], ["window_id"]
            ),
            tool(
                "ocr_screen",
                "OCR screen text via Vision (plain text, no image file; cheaper than screenshots). Default accurate, truncated to max_chars. Prefer ocr_window/ocr_region. boxes=true adds screen-point line boxes. Needs Screen Recording.",
                ocrProperties([
                    "display": integer("Display id from screen_info (default main)."),
                ]), []
            ),
            tool(
                "ocr_window",
                "OCR a window's text via Vision (plain text, no image; works when covered; minimized must be restored first). Prefer this over capture_window. boxes=true adds screen-point boxes. Needs Screen Recording.",
                ocrProperties([
                    "window_id": integer("Window id from list_windows."),
                ]), ["window_id"]
            ),
            tool(
                "ocr_region",
                "OCR a screen region via Vision. x/y/width/height are screen points (top-left origin), clamped to the display. Plain text by default; boxes=true adds line boxes. Needs Screen Recording.",
                ocrProperties([
                    "x": number("Left edge in screen points."),
                    "y": number("Top edge in screen points."),
                    "width": number("Width in points (> 0)."),
                    "height": number("Height in points (> 0)."),
                ]), ["x", "y", "width", "height"]
            ),
            tool(
                "capture_screen",
                "Screenshot a display to file. Default JPEG q0.8, tier m (1280px long edge, ~150-250KB). Returns path, pixel size, frame and pixel_to_point (pixel * value = screen points). Use ocr_* first for text; full/png only when detail is critical. Needs Screen Recording.",
                captureOptionProperties([
                    "display": integer("Display id from screen_info (default main)."),
                ]), []
            ),
            tool(
                "capture_window",
                "Screenshot a window to file (works when covered; minimized must be restored first). Default JPEG q0.8, tier m. Returns path, pixel size, frame and pixel_to_point. Prefer ocr_window for text. Needs Screen Recording.",
                captureOptionProperties([
                    "window_id": integer("Window id from list_windows."),
                ]), ["window_id"]
            ),
            tool(
                "capture_region",
                "Screenshot a screen region to file. x/y/width/height are screen points (top-left origin), clamped to the display. Default JPEG q0.8, tier m. Returns path, pixel size, region and pixel_to_point. Needs Screen Recording.",
                captureOptionProperties([
                    "x": number("Left edge in screen points."),
                    "y": number("Top edge in screen points."),
                    "width": number("Width in points (> 0)."),
                    "height": number("Height in points (> 0)."),
                ]), ["x", "y", "width", "height"]
            ),
            tool(
                "focus_window",
                "Activate the owning app and raise/focus the window. Needs Accessibility.",
                ["window_id": integer("Window id from list_windows.")], ["window_id"]
            ),
            tool(
                "move_resize_window",
                "Move and/or resize a window (any subset of x/y/width/height; top-left screen points). Needs Accessibility.",
                [
                    "window_id": integer("Window id from list_windows."),
                    "x": number("New left edge in points."),
                    "y": number("New top edge in points."),
                    "width": number("New width (> 0)."),
                    "height": number("New height (> 0)."),
                ], ["window_id"]
            ),
            tool(
                "minimize_window",
                "Minimize or restore a window (minimized default true). Needs Accessibility.",
                [
                    "window_id": integer("Window id from list_windows."),
                    "minimized": bool("true to minimize, false to restore."),
                ], ["window_id"]
            ),
            tool(
                "ax_press",
                "Press an AX element without moving the mouse via path (preferred), index, or role/title. Needs Accessibility and agent input setting.",
                [
                    "window_id": integer("Window id from list_windows."),
                    "path": [
                        "type": "array",
                        "description": "Child-index path from ui_elements.",
                        "items": ["type": "integer"],
                    ],
                    "index": integer("Element index from ui_elements."),
                    "role": str("AX role, e.g. AXButton (default when using title)."),
                    "title": str("Element title to match."),
                ], ["window_id"]
            ),
            tool(
                "click",
                "Click at screen-point x,y (button left/right, count 1-3). Prefer ax_press; verify with screenshot after acting. Needs input setting.",
                [
                    "x": number("Click X in screen points."),
                    "y": number("Click Y in screen points."),
                    "button": str("'left' (default) or 'right'."),
                    "count": integer("Clicks 1-3 (default 1)."),
                ], ["x", "y"]
            ),
            tool(
                "type_text",
                "Type Unicode text into the focused control (<=4000 chars). Click the field first if needed. Needs input setting.",
                ["text": str("Text to type (non-empty).")], ["text"]
            ),
            tool(
                "press_key",
                "Press a key/combo: e.g. 'return', 'tab', 'a', 'cmd+shift+a', 'escape', 'f1'..'f12', 'keycode:36'. Needs input setting.",
                [
                    "key": str("Key name, single char or combo like 'cmd+shift+a'."),
                    "modifiers": [
                        "type": "array",
                        "description": "Optional modifiers: cmd/command, shift, alt/option, ctrl/control.",
                        "items": ["type": "string"],
                    ],
                ], ["key"]
            ),
        ]
    }

    public static func makeRequest(
        name: String,
        arguments args: [String: Any]
    ) -> Result<MacControlRequest, MCPControlRequestError> {
        // Validate typed fields as they are read so bad input produces a clear
        // error instead of silently dropping a value.
        var request = MacControlRequest(action: name)
        do {
            request.windowID = try optionalUInt32(args, "window_id")
            request.pid = try optionalInt32(args, "pid")
            request.app = try optionalString(args, "app")
            request.title = try optionalString(args, "title")
            request.role = try optionalString(args, "role")
            request.index = try optionalInt(args, "index")
            request.path = try optionalIntArray(args, "path")
            request.query = try optionalString(args, "query")
            request.x = try optionalDouble(args, "x")
            request.y = try optionalDouble(args, "y")
            request.width = try optionalDouble(args, "width")
            request.height = try optionalDouble(args, "height")
            request.text = try optionalString(args, "text")
            request.key = try optionalString(args, "key")
            request.modifiers = try optionalStringArray(args, "modifiers")
            request.button = try optionalString(args, "button")
            request.count = try optionalInt(args, "count")
            request.minimized = try optionalBool(args, "minimized")
            request.all = try optionalBool(args, "all")
            request.display = try optionalUInt32(args, "display")
            request.maxDepth = try optionalInt(args, "max_depth")
            request.limit = try optionalInt(args, "limit")
            request.tier = try optionalString(args, "tier")
            request.maxEdge = try optionalInt(args, "max_edge")
            request.format = try optionalString(args, "format")
            request.quality = try optionalDouble(args, "quality")
            request.level = try optionalString(args, "level")
            request.boxes = try optionalBool(args, "boxes")
            request.maxChars = try optionalInt(args, "max_chars")
        } catch let error as MCPControlRequestError {
            return .failure(error)
        } catch {
            return .failure(.invalidArguments(error.localizedDescription))
        }

        // Required-argument checks mirror MacControlValidator for fast feedback
        // before paying for a socket round-trip.
        switch name {
        case "capture_window", "ocr_window", "focus_window", "move_resize_window", "minimize_window", "ui_elements":
            guard request.windowID != nil else {
                return .failure(.invalidArguments("'window_id' is required for \(name)."))
            }
        case "capture_region", "ocr_region":
            guard request.x != nil, request.y != nil, request.width != nil, request.height != nil else {
                return .failure(.invalidArguments("'x', 'y', 'width' and 'height' are required for \(name)."))
            }
        case "click":
            guard request.x != nil, request.y != nil else {
                return .failure(.invalidArguments("'x' and 'y' are required for click."))
            }
        case "type_text":
            guard let text = request.text, !text.isEmpty else {
                return .failure(.invalidArguments("'text' is required for type_text."))
            }
        case "press_key":
            guard let key = request.key, !key.isEmpty else {
                return .failure(.invalidArguments("'key' is required for press_key."))
            }
        case "ax_press":
            guard request.windowID != nil else {
                return .failure(.invalidArguments("'window_id' is required for ax_press."))
            }
            if request.path == nil, request.index == nil, request.title == nil, request.role == nil {
                return .failure(.invalidArguments("Provide 'path', 'index', or 'role' and/or 'title' for ax_press."))
            }
        default:
            break
        }
        return .success(request)
    }

    // MARK: - Schema helpers

    private static func tool(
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

    private static func captureOptionProperties(_ base: [String: Any]) -> [String: Any] {
        var properties = base
        properties["tier"] = str("'full'|'l'(1600)|'m'(1280,default)|'s'(1024)|'xs'(800) long edge.")
        properties["max_edge"] = integer("Custom max long-edge px (64-6000); overrides tier.")
        properties["format"] = str("'jpeg' (default) or 'png'.")
        properties["quality"] = number("JPEG quality 0.1-1.0 (default 0.8).")
        return properties
    }

    private static func ocrProperties(_ base: [String: Any]) -> [String: Any] {
        var properties = base
        properties["level"] = str("'accurate' (default) or 'fast'.")
        properties["boxes"] = bool("Include line bounding boxes in screen points (adds tokens; default false).")
        properties["max_chars"] = integer("Max text chars returned (200-50000, default 6000).")
        return properties
    }

    private static func str(_ description: String) -> [String: Any] {
        ["type": "string", "description": description]
    }

    private static func number(_ description: String) -> [String: Any] {
        ["type": "number", "description": description]
    }

    private static func integer(_ description: String) -> [String: Any] {
        ["type": "integer", "description": description]
    }

    private static func bool(_ description: String) -> [String: Any] {
        ["type": "boolean", "description": description]
    }

    // MARK: - Argument coercion

    private static func isBooleanNumber(_ value: Any) -> Bool {
        guard let number = value as? NSNumber else { return false }
        return CFGetTypeID(number) == CFBooleanGetTypeID()
    }

    private static func optionalString(_ args: [String: Any], _ key: String) throws -> String? {
        guard let value = args[key] else { return nil }
        if value is NSNull { return nil }
        guard let string = value as? String else {
            throw MCPControlRequestError.invalidArguments("'\(key)' must be a string.")
        }
        return string
    }

    private static func optionalDouble(_ args: [String: Any], _ key: String) throws -> Double? {
        guard let value = args[key] else { return nil }
        if value is NSNull { return nil }
        guard let number = value as? NSNumber, !isBooleanNumber(value) else {
            throw MCPControlRequestError.invalidArguments("'\(key)' must be a number.")
        }
        let double = number.doubleValue
        guard double.isFinite else {
            throw MCPControlRequestError.invalidArguments("'\(key)' must be a finite number.")
        }
        return double
    }

    private static func optionalInt(_ args: [String: Any], _ key: String) throws -> Int? {
        guard let value = args[key] else { return nil }
        if value is NSNull { return nil }
        guard let number = value as? NSNumber, !isBooleanNumber(value) else {
            throw MCPControlRequestError.invalidArguments("'\(key)' must be an integer.")
        }
        let double = number.doubleValue
        guard double.isFinite, double == double.rounded(), abs(double) <= 9_007_199_254_740_992 else {
            throw MCPControlRequestError.invalidArguments("'\(key)' must be an integer.")
        }
        return Int(double)
    }

    private static func optionalInt32(_ args: [String: Any], _ key: String) throws -> Int32? {
        guard let value = try optionalInt(args, key) else { return nil }
        guard value > 0, value <= Int(Int32.max) else {
            throw MCPControlRequestError.invalidArguments("'\(key)' must be a positive 32-bit integer.")
        }
        return Int32(value)
    }

    private static func optionalUInt32(_ args: [String: Any], _ key: String) throws -> UInt32? {
        guard let value = try optionalInt(args, key) else { return nil }
        guard value >= 0, value <= Int(UInt32.max) else {
            throw MCPControlRequestError.invalidArguments("'\(key)' must be a non-negative 32-bit integer.")
        }
        return UInt32(value)
    }

    private static func optionalBool(_ args: [String: Any], _ key: String) throws -> Bool? {
        guard let value = args[key] else { return nil }
        if value is NSNull { return nil }
        guard let number = value as? NSNumber, isBooleanNumber(value) else {
            throw MCPControlRequestError.invalidArguments("'\(key)' must be a boolean.")
        }
        return number.boolValue
    }

    private static func optionalIntArray(_ args: [String: Any], _ key: String) throws -> [Int]? {
        guard let value = args[key] else { return nil }
        if value is NSNull { return nil }
        if let array = value as? [Any] {
            var result: [Int] = []
            for item in array {
                guard let number = item as? NSNumber, !isBooleanNumber(item) else {
                    throw MCPControlRequestError.invalidArguments("'\(key)' must be an array of integers.")
                }
                let double = number.doubleValue
                guard double.isFinite, double == double.rounded(), abs(double) <= 9_007_199_254_740_992 else {
                    throw MCPControlRequestError.invalidArguments("'\(key)' must be an array of integers.")
                }
                result.append(Int(double))
            }
            return result
        }
        if let string = value as? String {
            let pieces = string.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            var result: [Int] = []
            for piece in pieces {
                guard let int = Int(piece) else {
                    throw MCPControlRequestError.invalidArguments("'\(key)' must be an array of integers.")
                }
                result.append(int)
            }
            return result
        }
        throw MCPControlRequestError.invalidArguments("'\(key)' must be an array of integers.")
    }

    private static func optionalStringArray(_ args: [String: Any], _ key: String) throws -> [String]? {
        guard let value = args[key] else { return nil }
        if value is NSNull { return nil }
        if let array = value as? [String] {
            return array
        }
        if let array = value as? [Any] {
            var result: [String] = []
            for item in array {
                guard let string = item as? String else {
                    throw MCPControlRequestError.invalidArguments("'\(key)' must be an array of strings.")
                }
                result.append(string)
            }
            return result
        }
        if let string = value as? String {
            return string.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        }
        throw MCPControlRequestError.invalidArguments("'\(key)' must be an array of strings.")
    }
}
