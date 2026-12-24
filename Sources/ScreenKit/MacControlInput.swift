import AppCore
import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

extension SystemMacControl {
    // MARK: - Mouse

    func click(_ request: MacControlRequest) -> MacControlResult {
        guard let x = request.x, let y = request.y else {
            return .failure("'x' and 'y' are required for click.")
        }
        let point = CGPoint(x: x, y: y)
        guard screenDescriptors().contains(where: { $0.topLeftFrame.contains(point) }) else {
            return .failure("Point (\(x), \(y)) is outside all displays. Use screen_info to see display frames.")
        }
        let buttonName = request.button ?? "left"
        let count = request.count ?? 1
        let source = CGEventSource(stateID: .hidSystemState)

        if let move = CGEvent(
            mouseEventSource: source,
            mouseType: .mouseMoved,
            mouseCursorPosition: point,
            mouseButton: .left
        ) {
            move.post(tap: .cghidEventTap)
        }
        usleep(20_000)

        let isRight = buttonName == "right"
        let downType: CGEventType = isRight ? .rightMouseDown : .leftMouseDown
        let upType: CGEventType = isRight ? .rightMouseUp : .leftMouseUp
        let cgButton: CGMouseButton = isRight ? .right : .left
        for step in 1...max(1, count) {
            guard let down = CGEvent(
                mouseEventSource: source,
                mouseType: downType,
                mouseCursorPosition: point,
                mouseButton: cgButton
            ), let up = CGEvent(
                mouseEventSource: source,
                mouseType: upType,
                mouseCursorPosition: point,
                mouseButton: cgButton
            ) else {
                return .failure("Could not create mouse events.")
            }
            down.setIntegerValueField(.mouseEventClickState, value: Int64(step))
            up.setIntegerValueField(.mouseEventClickState, value: Int64(step))
            down.post(tap: .cghidEventTap)
            usleep(40_000)
            up.post(tap: .cghidEventTap)
            usleep(70_000)
        }
        return .success(jsonObject([
            ("clicked", .bool(true)),
            ("x", .number(Double(x))),
            ("y", .number(Double(y))),
            ("button", .string(buttonName)),
            ("count", .number(Double(count))),
        ]))
    }

    // MARK: - Keyboard

    func typeText(_ request: MacControlRequest) -> MacControlResult {
        guard let text = request.text, !text.isEmpty else {
            return .failure("'text' is required for type_text.")
        }
        guard text.count <= MacControlValidator.maxTextLength else {
            return .failure("'text' is too long (max \(MacControlValidator.maxTextLength) characters).")
        }
        let source = CGEventSource(stateID: .hidSystemState)
        // Group graphemes into small UTF-16 chunks so surrogate pairs and
        // combining marks stay intact while keeping event count low.
        var chunks: [[UniChar]] = []
        var current: [UniChar] = []
        for character in text {
            let units = Array(String(character).utf16)
            if !current.isEmpty, current.count + units.count > 16 {
                chunks.append(current)
                current = []
            }
            current.append(contentsOf: units)
        }
        if !current.isEmpty { chunks.append(current) }

        for var units in chunks {
            guard let down = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true),
                  let up = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false) else {
                return .failure("Could not create keyboard events.")
            }
            down.keyboardSetUnicodeString(stringLength: units.count, unicodeString: &units)
            up.keyboardSetUnicodeString(stringLength: units.count, unicodeString: &units)
            down.post(tap: .cghidEventTap)
            up.post(tap: .cghidEventTap)
            usleep(2_500)
        }
        usleep(60_000)
        return .success(jsonObject([
            ("typed", .bool(true)),
            ("characters", .number(Double(text.count))),
            ("utf16_units", .number(Double(text.utf16.count))),
        ]))
    }

    func pressKey(_ request: MacControlRequest) -> MacControlResult {
        guard let key = request.key, !key.isEmpty else {
            return .failure("'key' is required for press_key.")
        }
        let combo: MacKeyCombo
        do {
            combo = try MacKeyMapping.parse(key: key, modifiers: request.modifiers)
        } catch {
            return .failure(error.localizedDescription)
        }
        var flags: CGEventFlags = []
        if combo.modifiers.contains(.command) { flags.insert(.maskCommand) }
        if combo.modifiers.contains(.shift) { flags.insert(.maskShift) }
        if combo.modifiers.contains(.option) { flags.insert(.maskAlternate) }
        if combo.modifiers.contains(.control) { flags.insert(.maskControl) }

        let source = CGEventSource(stateID: .hidSystemState)
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(combo.keyCode), keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(combo.keyCode), keyDown: false) else {
            return .failure("Could not create keyboard events.")
        }
        down.flags = flags
        up.flags = flags
        down.post(tap: .cghidEventTap)
        usleep(35_000)
        up.post(tap: .cghidEventTap)
        usleep(60_000)
        return .success(jsonObject([
            ("pressed", .bool(true)),
            ("key", .string(combo.keyName)),
            ("key_code", .number(Double(combo.keyCode))),
            ("modifiers", .array(combo.modifiers.names.map { .string($0) })),
        ]))
    }
}
