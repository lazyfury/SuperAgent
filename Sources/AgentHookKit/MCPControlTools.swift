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
                "Check whether Agent Helper has Screen Recording, Accessibility and Post Events permissions. Calls that need a missing permission fail with a clear error.",
                [:], []
            ),
            tool(
                "list_apps",
                "List running applications (pid, name, bundle id, path, activation policy, active/hidden flags).",
                [
                    "query": str("Optional case-insensitive filter on app name, bundle id or path."),
                    "limit": integer("Maximum apps to return (1-500, default 150)."),
                ], []
            ),
            tool(
                "list_processes",
                "List running processes (pid, ppid, name, executable path). Useful for finding agent/CLI processes without windows.",
                [
                    "query": str("Optional case-insensitive filter on process name or path."),
                    "limit": integer("Maximum processes to return (1-500, default 150)."),
                ], []
            ),
            tool(
                "list_windows",
                "List windows with window_id, pid, app, title, screen-point bounds (top-left origin) and layer. Defaults to normal on-screen layer-0 windows; pass all=true for every window including off-screen/panels. Use window_id with capture_window and window actions, or bounds for click coordinates.",
                [
                    "app": str("Filter by app name or bundle id (case-insensitive substring)."),
                    "pid": integer("Filter by owning process id."),
                    "title": str("Filter by window title (case-insensitive substring)."),
                    "all": bool("Include all layers and off-screen windows (default false)."),
                    "limit": integer("Maximum windows to return (1-500, default 100)."),
                ], []
            ),
            tool(
                "screen_info",
                "Get display frames and scales, visible frames, cursor position, primary display height and the frontmost app. All coordinates returned by this tool use screen points with a top-left origin on the primary display.",
                [:], []
            ),
            tool(
                "ui_elements",
                "Read the accessibility (AX) element tree of a window: role, title, description, value, position/size, enabled, actions and `path` (child indexes from the window). Use the returned `path` with ax_press for reliable clicks on buttons, or coordinates with click. Requires Accessibility permission.",
                [
                    "window_id": integer("Window id from list_windows (required)."),
                    "max_depth": integer("Tree depth to traverse (1-8, default 4)."),
                    "limit": integer("Maximum elements to return (1-500, default 120)."),
                ], ["window_id"]
            ),
            tool(
                "capture_screen",
                "Capture a full display as a PNG (default: main display). Returns the saved file path plus pixel/point dimensions. Requires Screen Recording permission. Screenshots are Retina pixels: divide pixel coordinates by the display scale from screen_info before using them as screen points.",
                [
                    "display": integer("Optional display id from screen_info; defaults to the main display."),
                ], []
            ),
            tool(
                "capture_window",
                "Capture a single window as a PNG by window_id (works even when the window is covered by other windows; minimized windows must be restored first). Returns path, pixel dimensions and the window frame. Requires Screen Recording permission.",
                [
                    "window_id": integer("Window id from list_windows (required)."),
                ], ["window_id"]
            ),
            tool(
                "capture_region",
                "Capture a screen region as a PNG. x/y/width/height are screen points with a top-left origin (same coordinate space as list_windows bounds and click). The region is clamped to the display it intersects most. Returns the file path and actual captured region. Requires Screen Recording permission.",
                [
                    "x": number("Left edge in screen points (required)."),
                    "y": number("Top edge in screen points (required)."),
                    "width": number("Region width in points (> 0, required)."),
                    "height": number("Region height in points (> 0, required)."),
                ], ["x", "y", "width", "height"]
            ),
            tool(
                "focus_window",
                "Bring a window to the front: activates its owning app, raises the window and makes it main/focused. Requires Accessibility permission.",
                [
                    "window_id": integer("Window id from list_windows (required)."),
                ], ["window_id"]
            ),
            tool(
                "move_resize_window",
                "Move and/or resize a window to the given screen-point frame (top-left origin). Any subset of x/y/width/height may be provided. Returns the resulting frame. Requires Accessibility permission.",
                [
                    "window_id": integer("Window id from list_windows (required)."),
                    "x": number("New left edge in screen points."),
                    "y": number("New top edge in screen points."),
                    "width": number("New width in points (> 0)."),
                    "height": number("New height in points (> 0)."),
                ], ["window_id"]
            ),
            tool(
                "minimize_window",
                "Minimize or restore a window (minimized defaults to true). Requires Accessibility permission.",
                [
                    "window_id": integer("Window id from list_windows (required)."),
                    "minimized": bool("true to minimize, false to restore (default true)."),
                ], ["window_id"]
            ),
            tool(
                "ax_press",
                "Press an accessibility element (AXPress) inside a window without moving the mouse: target it by `path` (child indexes from ui_elements, preferred), `index`, or `role` (default AXButton) and `title`. Prefer this over raw coordinate clicks when possible. Requires Accessibility permission and that the user enabled agent input in Agent Helper settings.",
                [
                    "window_id": integer("Window id from list_windows (required)."),
                    "path": [
                        "type": "array",
                        "description": "Element path (child indexes from the window root) as returned by ui_elements.",
                        "items": ["type": "integer"],
                    ],
                    "index": integer("Element index returned by ui_elements (with default depth/limit)."),
                    "role": str("AX role, e.g. AXButton (default AXButton when using title)."),
                    "title": str("Element title to match."),
                ], ["window_id"]
            ),
            tool(
                "click",
                "Synthesize a mouse click at screen-point coordinates (top-left origin). Optional button left/right and click count 1-3. Coordinate-based: prefer ui_elements/ax_press for buttons when possible, and verify with a screenshot afterwards. Requires Accessibility/Post Events permission and the user-enabled input setting.",
                [
                    "x": number("Click X in screen points (required)."),
                    "y": number("Click Y in screen points (required)."),
                    "button": str("'left' (default) or 'right'."),
                    "count": integer("Click count 1-3 (default 1)."),
                ], ["x", "y"]
            ),
            tool(
                "type_text",
                "Type text into the focused control via synthetic Unicode keyboard events (up to 4000 characters). Click a field first if needed. Use press_key for shortcuts or Return. Requires the user-enabled input setting.",
                [
                    "text": str("Text to type (required, non-empty)."),
                ], ["text"]
            ),
            tool(
                "press_key",
                "Press a key or key combo, e.g. key='return', key='tab', key='a', key='cmd+shift+a', or key='escape' with explicit modifiers ['cmd','shift']. Supported: letters, digits, return/enter, tab, space, escape, delete/backspace, forwarddelete, arrows, home/end/pageup/pagedown, f1-f12, punctuation, or keycode:36. Requires the user-enabled input setting.",
                [
                    "key": str("Key name, single character, combo like 'cmd+shift+a', or 'keycode:36' (required)."),
                    "modifiers": [
                        "type": "array",
                        "description": "Optional modifier names: cmd/command, shift, alt/option, ctrl/control.",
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
        } catch let error as MCPControlRequestError {
            return .failure(error)
        } catch {
            return .failure(.invalidArguments(error.localizedDescription))
        }

        // Required-argument checks mirror MacControlValidator for fast feedback
        // before paying for a socket round-trip.
        switch name {
        case "capture_window", "focus_window", "move_resize_window", "minimize_window", "ui_elements":
            guard request.windowID != nil else {
                return .failure(.invalidArguments("'window_id' is required for \(name)."))
            }
        case "capture_region":
            guard request.x != nil, request.y != nil, request.width != nil, request.height != nil else {
                return .failure(.invalidArguments("'x', 'y', 'width' and 'height' are required for capture_region."))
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
