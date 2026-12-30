import AppCore
import CoreGraphics
import Foundation
import Testing

struct JSONValueTests {
    @Test func roundTripsNestedPayload() throws {
        let value = JSONValue.object([
            "ok": .bool(true),
            "count": .number(2),
            "name": .string("Super Agent"),
            "nothing": .null,
            "items": .array([.number(1), .string("two"), .object(["x": .number(3.5)])]),
        ])
        let data = try JSONEncoder().encode(value)
        let decoded = try JSONDecoder().decode(JSONValue.self, from: data)
        #expect(decoded == value)
        #expect(decoded.objectValue?["ok"]?.boolValue == true)
        #expect(decoded.objectValue?["count"]?.numberValue == 2)
        #expect(decoded.objectValue?["nothing"] == .null)
        #expect(decoded.jsonText().contains("\"name\":\"Super Agent\""))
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

struct ScreenValidatorTests {
    @Test func normalizesActionAndFilters() {
        guard case .success(let request) = ScreenValidator.normalize(ScreenRequest(
            action: "  List_Windows ",
            app: "  Safari  ",
            title: "  Docs ",
            limit: 1000
        )) else {
            Issue.record("expected valid request")
            return
        }
        #expect(request.action == "list_windows")
        #expect(request.app == "Safari")
        #expect(request.title == "Docs")
        #expect(request.limit == ScreenValidator.maxListLimit)
    }

    @Test func requiresFieldsPerAction() {
        func error(_ request: ScreenRequest) -> String? {
            switch ScreenValidator.normalize(request) {
            case .success: return nil
            case .failure(let error): return error.message
            }
        }
        #expect(error(ScreenRequest(action: "dance"))?.contains("Unknown action") == true)
        #expect(error(ScreenRequest(action: "capture_window"))?.contains("window_id") == true)
        #expect(error(ScreenRequest(action: "ocr_window"))?.contains("window_id") == true)
        #expect(error(ScreenRequest(action: "capture_region", x: 0, y: 0, width: 0, height: 10)) != nil)
        #expect(error(ScreenRequest(action: "capture_region", x: 0, y: 0, width: 10, height: 10)) == nil)
        #expect(error(ScreenRequest(action: "ocr_region", x: 0, y: 0, width: 10, height: 10)) == nil)
        #expect(error(ScreenRequest(action: "ocr_region", y: 0, width: 10, height: 10))?.contains("'x' and 'y'") == true)
        #expect(error(ScreenRequest(action: "list_windows", pid: 0)) != nil)
        #expect(error(ScreenRequest(action: "capture_screen", x: .infinity)) != nil)
        #expect(error(ScreenRequest(action: "capture_screen", quality: .nan)) != nil)
        // Removed control actions are no longer accepted.
        #expect(error(ScreenRequest(action: "click"))?.contains("Unknown action") == true)
        #expect(error(ScreenRequest(action: "list_apps"))?.contains("Unknown action") == true)
    }

    @Test func captureOptionsDefaultAndNormalize() {
        func normalize(_ request: ScreenRequest) -> ScreenRequest? {
            switch ScreenValidator.normalize(request) {
            case .success(let value): return value
            case .failure: return nil
            }
        }

        let defaults = normalize(ScreenRequest(action: "capture_screen"))
        #expect(defaults?.tier == "m")
        #expect(defaults?.format == "jpeg")
        #expect(defaults?.quality == 0.8)
        #expect(defaults?.maxEdge == nil)

        let explicit = normalize(ScreenRequest(
            action: "capture_window",
            windowID: 4,
            tier: " L ",
            format: "JPG",
            quality: 0.6
        ))
        #expect(explicit?.tier == "l")
        #expect(explicit?.format == "jpeg")
        #expect(explicit?.quality == 0.6)

        let custom = normalize(ScreenRequest(action: "capture_region", x: 0, y: 0, width: 10, height: 10, maxEdge: 900))
        #expect(custom?.tier == nil)
        #expect(custom?.maxEdge == 900)
        #expect(custom?.format == "jpeg")

        #expect(normalize(ScreenRequest(action: "capture_screen", tier: "huge")) == nil)
        #expect(normalize(ScreenRequest(action: "capture_screen", format: "gif")) == nil)
        #expect(normalize(ScreenRequest(action: "capture_screen", maxEdge: 10)) == nil)
        #expect(normalize(ScreenRequest(action: "capture_screen", quality: 2)) == nil)
    }

    @Test func ocrActionsValidateFieldsAndDefaults() {
        func normalize(_ request: ScreenRequest) -> ScreenRequest? {
            switch ScreenValidator.normalize(request) {
            case .success(let value): return value
            case .failure: return nil
            }
        }
        let defaults = normalize(ScreenRequest(action: "ocr_screen"))
        #expect(defaults?.level == "accurate")
        #expect(defaults?.boxes == false)
        #expect(defaults?.maxChars == OCRResultCapper.defaultMaxChars)

        let explicit = normalize(ScreenRequest(
            action: "ocr_region",
            x: 1, y: 2, width: 3, height: 4,
            level: " FAST ", boxes: true, maxChars: 800
        ))
        #expect(explicit?.level == "fast")
        #expect(explicit?.boxes == true)
        #expect(explicit?.maxChars == 800)

        #expect(normalize(ScreenRequest(action: "ocr_screen", level: "turbo")) == nil)
        #expect(normalize(ScreenRequest(action: "ocr_screen", maxChars: 10)) == nil)
        #expect(normalize(ScreenRequest(action: "ocr_screen", maxChars: 100_000)) == nil)
    }
}

struct ScreenPermissionTests {
    @Test func permissionCheckDoesNotRequireScreenRecording() {
        #expect(!ScreenAction.permissions.requiresScreenRecording)
        #expect(!ScreenAction.listWindows.requiresScreenRecording)
        #expect(!ScreenAction.screenInfo.requiresScreenRecording)
        for action in [ScreenAction.captureScreen, .captureWindow, .captureRegion,
                       .ocrScreen, .ocrWindow, .ocrRegion] {
            #expect(action.requiresScreenRecording)
        }
    }

    @Test func permissionStatusJSON() {
        let status = ScreenPermissionStatus(screenRecording: true)
        #expect(status.json.objectValue?["screen_recording"]?.boolValue == true)
        #expect(status.json.objectValue?["accessibility"] == nil)
        let denied = ScreenPermissionStatus()
        #expect(denied.json.objectValue?["screen_recording"]?.boolValue == false)
    }
}

struct ScreenGeometryTests {
    @Test func convertsCocoaAndTopLeftRectangles() {
        let cocoa = CGRect(x: 10, y: 50, width: 100, height: 40)
        let topLeft = ScreenGeometry.topLeftRect(fromCocoa: cocoa, mainHeight: 900)
        #expect(topLeft == CGRect(x: 10, y: 810, width: 100, height: 40))
        let roundTrip = ScreenGeometry.cocoaRect(fromTopLeft: topLeft, mainHeight: 900)
        #expect(roundTrip == cocoa)
        #expect(ScreenGeometry.topLeftPoint(fromCocoa: CGPoint(x: 20, y: 30), mainHeight: 900)
            == CGPoint(x: 20, y: 870))
        #expect(ScreenGeometry.cocoaPoint(fromTopLeft: CGPoint(x: 20, y: 870), mainHeight: 900)
            == CGPoint(x: 20, y: 30))
        #expect(ScreenGeometry.intersectionArea(
            CGRect(x: 0, y: 0, width: 10, height: 10),
            CGRect(x: 5, y: 5, width: 10, height: 10)
        ) == 25)
        #expect(ScreenGeometry.intersectionArea(
            CGRect(x: 0, y: 0, width: 10, height: 10),
            CGRect(x: 20, y: 20, width: 10, height: 10)
        ) == 0)
    }
}

struct OCRResultCapperTests {
    @Test func capsPlainTextAtLineBoundaries() {
        let data = JSONValue.object([
            "text": .string("alpha\nbeta\ngamma\ndelta"),
            "returned_lines": .number(4),
        ])
        let capped = OCRResultCapper.capped(data, maxChars: 16)
        let object = capped.objectValue
        #expect(object?["text"]?.stringValue == "alpha\nbeta\ngamma")
        #expect(object?["truncated"]?.boolValue == true)
        #expect(object?["returned_lines"]?.numberValue == 3)
    }

    @Test func capsBoxesTogetherWithText() {
        let lines: [JSONValue] = [
            .object(["text": .string("first"), "x": .number(1)]),
            .object(["text": .string("second"), "x": .number(2)]),
            .object(["text": .string("third"), "x": .number(3)]),
        ]
        let data = JSONValue.object([
            "text": .string("first\nsecond\nthird"),
            "lines": .array(lines),
            "returned_lines": .number(3),
        ])
        let capped = OCRResultCapper.capped(data, maxChars: 8)
        let object = capped.objectValue
        #expect(object?["text"]?.stringValue == "first")
        #expect(object?["returned_lines"]?.numberValue == 1)
        #expect(object?["lines"]?.arrayValue?.count == 1)
        #expect(object?["truncated"]?.boolValue == true)
    }

    @Test func leavesShortTextUnchanged() {
        let data = JSONValue.object(["text": .string("short")])
        let capped = OCRResultCapper.capped(data, maxChars: 100)
        #expect(capped == data)
        #expect(capped.objectValue?["truncated"] == nil)
    }
}
