import Foundation

/// Keyboard modifier flags for synthetic key events.
public struct MacKeyModifiers: OptionSet, Equatable, Sendable {
    public let rawValue: UInt

    public init(rawValue: UInt) {
        self.rawValue = rawValue
    }

    public static let command = MacKeyModifiers(rawValue: 1 << 0)
    public static let shift = MacKeyModifiers(rawValue: 1 << 1)
    public static let option = MacKeyModifiers(rawValue: 1 << 2)
    public static let control = MacKeyModifiers(rawValue: 1 << 3)

    public var names: [String] {
        var result: [String] = []
        if contains(.command) { result.append("cmd") }
        if contains(.shift) { result.append("shift") }
        if contains(.option) { result.append("alt") }
        if contains(.control) { result.append("ctrl") }
        return result
    }
}

public struct MacKeyCombo: Equatable, Sendable {
    public var keyCode: UInt16
    public var keyName: String
    public var modifiers: MacKeyModifiers

    public init(keyCode: UInt16, keyName: String, modifiers: MacKeyModifiers) {
        self.keyCode = keyCode
        self.keyName = keyName
        self.modifiers = modifiers
    }
}

public struct MacKeyMappingError: Error, Equatable, Sendable, LocalizedError {
    public let message: String

    public init(_ message: String) {
        self.message = message
    }

    public var errorDescription: String? { message }
}

/// US-layout ANSI virtual key codes and a small combo parser
/// (`"cmd+shift+a"`, `key: "return"`, `modifiers: ["cmd", "shift"]`).
public enum MacKeyMapping {
    public static let keyCodes: [String: UInt16] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9,
        "b": 11, "q": 12, "w": 13, "e": 14, "r": 15, "y": 16, "t": 17,
        "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "=": 24, "9": 25, "7": 26,
        "-": 27, "8": 28, "0": 29, "]": 30, "o": 31, "u": 32, "[": 33, "i": 34, "p": 35,
        "return": 36, "l": 37, "j": 38, "'": 39, "k": 40, ";": 41, "\\": 42, ",": 43,
        "/": 44, "n": 45, "m": 46, ".": 47, "tab": 48, "space": 49, "`": 50,
        "delete": 51, "escape": 53,
        "f1": 122, "f2": 120, "f3": 99, "f4": 118, "f5": 96, "f6": 97,
        "f7": 98, "f8": 100, "f9": 101, "f10": 109, "f11": 103, "f12": 111,
        "home": 115, "pageup": 116, "forwarddelete": 117, "end": 119, "pagedown": 121,
        "left": 123, "right": 124, "down": 125, "up": 126, "capslock": 57,
        "help": 114,
    ]

    public static let aliases: [String: String] = [
        "enter": "return",
        "esc": "escape",
        "backspace": "delete",
        "del": "forwarddelete",
        "fwddelete": "forwarddelete",
        "arrowup": "up",
        "arrowdown": "down",
        "arrowleft": "left",
        "arrowright": "right",
        "pgup": "pageup",
        "pgdn": "pagedown",
        "minus": "-",
        "equal": "=",
        "equals": "=",
        "leftbracket": "[",
        "rightbracket": "]",
        "backslash": "\\",
        "semicolon": ";",
        "quote": "'",
        "apostrophe": "'",
        "comma": ",",
        "period": ".",
        "dot": ".",
        "slash": "/",
        "grave": "`",
        "caps_lock": "capslock",
        "insert": "help",
    ]

    public static func parse(key: String, modifiers: [String]? = nil) throws -> MacKeyCombo {
        var flags = MacKeyModifiers()
        let raw = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else {
            throw MacKeyMappingError("'key' is empty.")
        }

        let parts = raw.split(separator: "+", omittingEmptySubsequences: true)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard var token = parts.last else {
            throw MacKeyMappingError("'key' is empty.")
        }
        for part in parts.dropLast() {
            flags.formUnion(try modifierFlag(part))
        }
        for modifier in modifiers ?? [] {
            let trimmed = modifier.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            // Allow entries like "cmd+shift" as well as single modifiers.
            for piece in trimmed.split(separator: "+") {
                flags.formUnion(try modifierFlag(String(piece)))
            }
        }

        token = token.lowercased()
        if token.hasPrefix("keycode:") || token.hasPrefix("code:") {
            let numberText = token.split(separator: ":", maxSplits: 1).last.map(String.init) ?? ""
            guard let code = UInt16(numberText), code < 128 else {
                throw MacKeyMappingError("Invalid key code '\(token)'. Use 0-127.")
            }
            return MacKeyCombo(keyCode: code, keyName: "keycode:\(code)", modifiers: flags)
        }
        if let alias = aliases[token] {
            token = alias
        }
        if let code = keyCodes[token] {
            return MacKeyCombo(keyCode: code, keyName: token, modifiers: flags)
        }
        // A single uppercase char like "A" was lowercased above; characters
        // with Shift are expected to pass "shift+a" or uppercase ASCII.
        throw MacKeyMappingError("Unknown key '\(key)'. Examples: a, return, tab, space, escape, left, f5, cmd+shift+a, keycode:36.")
    }

    private static func modifierFlag(_ raw: String) throws -> MacKeyModifiers {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "cmd", "command", "meta", "super", "⌘":
            return .command
        case "shift", "⇧":
            return .shift
        case "alt", "option", "opt", "⌥":
            return .option
        case "ctrl", "control", "⌃":
            return .control
        default:
            throw MacKeyMappingError("Unknown modifier '\(raw)'. Use cmd, shift, alt/option, ctrl/control.")
        }
    }
}
