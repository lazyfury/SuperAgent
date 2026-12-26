import AppCore
import CoreGraphics
import Foundation
import Testing

struct JSONValueTests {
    @Test func roundTripsNestedPayload() throws {
        let value = JSONValue.object([
            "ok": .bool(true),
            "count": .number(2),
            "name": .string("Agent Helper"),
            "nothing": .null,
            "items": .array([.number(1), .string("two"), .object(["x": .number(3.5)])]),
        ])
        let data = try JSONEncoder().encode(value)
        let decoded = try JSONDecoder().decode(JSONValue.self, from: data)
        #expect(decoded == value)
        #expect(decoded.objectValue?["ok"]?.boolValue == true)
        #expect(decoded.objectValue?["count"]?.numberValue == 2)
        #expect(decoded.objectValue?["nothing"] == .null)
        #expect(decoded.jsonText().contains("\"name\":\"Agent Helper\""))
    }

    @Test func toAnyConvertsWholeNumbersToInt() {
        let any = JSONValue.object([
            "whole": .number(42),
            "fraction": .number(1.5),
            "flag": .bool(true),
            "empty": .null,
        ]).toAny()
        let dict = any as? [String: Any]
        #expect(dict?["whole"] as? Int == 42)
        #expect(dict?["fraction"] as? Double == 1.5)
        #expect(dict?["flag"] as? Bool == true)
        #expect(dict?["empty"] is NSNull)
    }
}

struct MacControlValidatorTests {
    @Test func normalizesActionStringAndDefaults() {
        let result = MacControlValidator.normalize(MacControlRequest(
            action: "  Click ",
            role: "  button ",
            x: 10,
            y: 20
        ))
        guard case .success(let request) = result else {
            Issue.record("expected valid request")
            return
        }
        #expect(request.action == "click")
        #expect(request.button == "left")
        #expect(request.count == 1)
        #expect(request.role == "button")
    }

    @Test func requiresFieldsPerAction() {
        func error(_ request: MacControlRequest) -> String? {
            switch MacControlValidator.normalize(request) {
            case .success: return nil
            case .failure(let error): return error.message
            }
        }
        #expect(error(MacControlRequest(action: "dance"))?.contains("Unknown action") == true)
        #expect(error(MacControlRequest(action: "capture_window"))?.contains("window_id") == true)
        #expect(error(MacControlRequest(action: "capture_region", x: 0, y: 0, width: 0, height: 10)) != nil)
        #expect(error(MacControlRequest(action: "capture_region", x: 0, y: 0, width: 10, height: 10)) == nil)
        #expect(error(MacControlRequest(action: "click", x: 10))?.contains("'x' and 'y'") == true)
        #expect(error(MacControlRequest(action: "type_text", text: "   ")) != nil)
        #expect(error(MacControlRequest(action: "type_text", text: String(repeating: "a", count: 4001)))?.contains("too long") == true)
        #expect(error(MacControlRequest(action: "press_key", key: "not-a-key"))?.contains("Unknown key") == true)
        #expect(error(MacControlRequest(action: "press_key", key: "cmd+a")) == nil)
        #expect(error(MacControlRequest(action: "move_resize_window", windowID: 1))?.contains("at least one") == true)
        #expect(error(MacControlRequest(action: "move_resize_window", windowID: 1, width: 100)) == nil)
        #expect(error(MacControlRequest(action: "ax_press", windowID: 1))?.contains("path") == true)
        #expect(error(MacControlRequest(action: "ax_press", windowID: 1, path: [0, 2])) == nil)
        #expect(error(MacControlRequest(action: "ax_press", windowID: 1, path: [-1])) != nil)
        #expect(error(MacControlRequest(action: "click", x: 1, y: 2, button: "middle")) != nil)
        #expect(error(MacControlRequest(action: "click", x: 1, y: 2, count: 5)) != nil)
        #expect(error(MacControlRequest(action: "list_windows", pid: 0)) != nil)
        #expect(error(MacControlRequest(action: "click", x: .infinity, y: 2)) != nil)
    }

    @Test func clampsDepthsLimitsAndUppercasesRole() {
        let raw = MacControlRequest(
            action: "ax_press",
            windowID: 9,
            title: "  Save  ",
            role: "button",
            maxDepth: 99,
            limit: 1000
        )
        guard case .success(let request) = MacControlValidator.normalize(raw) else {
            Issue.record("expected valid request")
            return
        }
        #expect(request.role == "AXButton")
        #expect(request.title == "Save")
        #expect(request.maxDepth == MacControlValidator.maxDepthLimit)
        #expect(request.limit == MacControlValidator.maxElementLimit)

        guard case .success(let listRequest) = MacControlValidator.normalize(
            MacControlRequest(action: "list_windows", limit: 5000)
        ) else {
            Issue.record("expected valid request")
            return
        }
        #expect(listRequest.limit == MacControlValidator.maxListLimit)
    }

    @Test func captureOptionsDefaultAndNormalize() {
        func normalize(_ request: MacControlRequest) -> MacControlRequest? {
            switch MacControlValidator.normalize(request) {
            case .success(let value): return value
            case .failure: return nil
            }
        }

        let defaults = normalize(MacControlRequest(action: "capture_screen"))
        #expect(defaults?.tier == "m")
        #expect(defaults?.format == "jpeg")
        #expect(defaults?.quality == 0.8)
        #expect(defaults?.maxEdge == nil)

        let explicit = normalize(MacControlRequest(
            action: "capture_window",
            windowID: 4,
            tier: " L ",
            format: "JPG",
            quality: 0.6
        ))
        #expect(explicit?.tier == "l")
        #expect(explicit?.format == "jpeg")
        #expect(explicit?.quality == 0.6)

        let custom = normalize(MacControlRequest(action: "capture_region", x: 0, y: 0, width: 10, height: 10, maxEdge: 900))
        #expect(custom?.tier == nil)
        #expect(custom?.maxEdge == 900)
        #expect(custom?.format == "jpeg")

        #expect(normalize(MacControlRequest(action: "capture_screen", tier: "huge")) == nil)
        #expect(normalize(MacControlRequest(action: "capture_screen", format: "webp")) == nil)
        #expect(normalize(MacControlRequest(action: "capture_screen", quality: 0.0)) == nil)
        #expect(normalize(MacControlRequest(action: "capture_screen", quality: 1.5)) == nil)
        #expect(normalize(MacControlRequest(action: "capture_screen", maxEdge: 10)) == nil)
        #expect(normalize(MacControlRequest(action: "capture_screen", maxEdge: 9000)) == nil)
        #expect(normalize(MacControlRequest(action: "capture_screen", quality: .nan)) == nil)
    }

    @Test func ocrActionsValidateFieldsAndDefaults() {
        func normalize(_ request: MacControlRequest) -> MacControlRequest? {
            switch MacControlValidator.normalize(request) {
            case .success(let value): return value
            case .failure: return nil
            }
        }
        #expect(normalize(MacControlRequest(action: "ocr_screen"))?.level == "accurate")
        #expect(normalize(MacControlRequest(action: "ocr_screen"))?.boxes == false)
        #expect(normalize(MacControlRequest(action: "ocr_screen", boxes: true))?.boxes == true)
        #expect(normalize(MacControlRequest(action: "ocr_screen"))?.maxChars == 6000)
        #expect(normalize(MacControlRequest(action: "ocr_screen", maxChars: 500))?.maxChars == 500)
        #expect(normalize(MacControlRequest(action: "ocr_screen", maxChars: 100)) == nil)
        #expect(normalize(MacControlRequest(action: "ocr_screen", maxChars: 50001)) == nil)
        #expect(normalize(MacControlRequest(action: "ocr_screen", level: "FAST"))?.level == "fast")
        #expect(normalize(MacControlRequest(action: "ocr_screen", level: "slow")) == nil)
        #expect(normalize(MacControlRequest(action: "ocr_window")) == nil)
        #expect(normalize(MacControlRequest(action: "ocr_window", windowID: 3))?.level == "accurate")
        #expect(normalize(MacControlRequest(action: "ocr_region", x: 1, y: 2)) == nil)
        #expect(normalize(MacControlRequest(action: "ocr_region", x: 1, y: 2, width: 10, height: 10)) != nil)
        #expect(MacControlAction.ocrScreen.requiresScreenCapture)
        #expect(MacControlAction.ocrWindow.isOCR)
        #expect(!MacControlAction.captureScreen.isOCR)
    }
}

struct MacKeyMappingTests {
    @Test func parsesCombosAndAliases() throws {
        let combo = try MacKeyMapping.parse(key: "cmd+shift+a")
        #expect(combo.keyCode == 0)
        #expect(combo.keyName == "a")
        #expect(combo.modifiers.contains(.command))
        #expect(combo.modifiers.contains(.shift))
        #expect(!combo.modifiers.contains(.option))

        let enter = try MacKeyMapping.parse(key: " Enter ")
        #expect(enter.keyCode == 36)
        #expect(enter.keyName == "return")

        let keycode = try MacKeyMapping.parse(key: "keycode:36")
        #expect(keycode.keyCode == 36)

        let explicit = try MacKeyMapping.parse(key: "tab", modifiers: ["alt", "ctrl"])
        #expect(explicit.keyCode == 48)
        #expect(explicit.modifiers.contains(.option))
        #expect(explicit.modifiers.contains(.control))
    }

    @Test func rejectsUnknownKeysAndModifiers() {
        #expect(throws: MacKeyMappingError.self) { _ = try MacKeyMapping.parse(key: "") }
        #expect(throws: MacKeyMappingError.self) { _ = try MacKeyMapping.parse(key: "definitely-not-a-key") }
        #expect(throws: MacKeyMappingError.self) { _ = try MacKeyMapping.parse(key: "hyper+a") }
        #expect(throws: MacKeyMappingError.self) { _ = try MacKeyMapping.parse(key: "keycode:999") }
    }
}

struct MacScreenGeometryTests {
    @Test func convertsCocoaAndTopLeftRectangles() {
        let cocoa = CGRect(x: 0, y: 63, width: 1280, height: 740)
        let topLeft = MacScreenGeometry.topLeftRect(fromCocoa: cocoa, mainHeight: 832)
        #expect(topLeft == CGRect(x: 0, y: 29, width: 1280, height: 740))
        let back = MacScreenGeometry.cocoaRect(fromTopLeft: topLeft, mainHeight: 832)
        #expect(back == cocoa)

        let point = MacScreenGeometry.topLeftPoint(fromCocoa: CGPoint(x: 100, y: 832), mainHeight: 832)
        #expect(point == CGPoint(x: 100, y: 0))
        #expect(MacScreenGeometry.intersectionArea(
            CGRect(x: 0, y: 0, width: 100, height: 100),
            CGRect(x: 50, y: 50, width: 100, height: 100)
        ) == 2500)
        #expect(MacScreenGeometry.intersectionArea(
            CGRect(x: 0, y: 0, width: 10, height: 10),
            CGRect(x: 20, y: 20, width: 10, height: 10)
        ) == 0)
    }
}

@MainActor
struct MacControlSettingsTests {
    @Test func inputSettingDefaultsOffAndPersists() {
        let suite = "mac-control-settings-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = SettingsStore(defaults: defaults)
        #expect(store.macControlAllowInput == false)
        #expect(store.snapshot.macControlAllowInput == false)
        store.macControlAllowInput = true
        #expect(defaults.bool(forKey: SettingsStore.Keys.macControlAllowInput) == true)

        let reloaded = SettingsStore(defaults: defaults)
        #expect(reloaded.macControlAllowInput == true)
    }
}


struct OCRResultCapperTests {
    @Test func capsPlainTextAtLineBoundaries() {
        let lines = (0..<20).map { "line-\($0)-abcdefghij" } // 20 chars each
        let data = JSONValue.object([
            "text": .string(lines.joined(separator: "\n")),
            "line_count": .number(20),
        ])
        let capped = OCRResultCapper.capped(data, maxChars: 100)
        let obj = capped.objectValue
        #expect(obj?["truncated"]?.boolValue == true)
        #expect(obj?["line_count"]?.numberValue == 20)
        #expect((obj?["text"]?.stringValue?.count ?? 999) <= 100)
        #expect(obj?["returned_lines"]?.numberValue == 5)
        // Unchanged when under the limit.
        let small = JSONValue.object(["text": .string("short"), "line_count": .number(1)])
        #expect(OCRResultCapper.capped(small, maxChars: 100) == small)
    }

    @Test func capsBoxesTogetherWithText() {
        let lineObjects = (0..<10).map { i in
            JSONValue.object([
                "text": .string("item\(i)"),
                "x": .number(Double(i)),
                "y": .number(0),
                "width": .number(10),
                "height": .number(10),
            ])
        }
        let data = JSONValue.object([
            "text": .string((0..<10).map { "item\($0)" }.joined(separator: "\n")),
            "lines": .array(lineObjects),
            "line_count": .number(10),
        ])
        let capped = OCRResultCapper.capped(data, maxChars: 20)
        let obj = capped.objectValue
        #expect(obj?["truncated"]?.boolValue == true)
        #expect((obj?["lines"]?.arrayValue?.count ?? 10) < 10)
        #expect(obj?["returned_lines"]?.numberValue == Double(obj?["lines"]?.arrayValue?.count ?? -1))
        #expect((obj?["text"]?.stringValue?.count ?? 999) <= 20)
    }
}
