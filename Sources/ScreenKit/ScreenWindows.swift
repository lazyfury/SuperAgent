import AppCore
import AppKit
import ApplicationServices
import CoreGraphics
import Darwin
import Foundation

struct MacWindowRecord {
    let id: UInt32
    let pid: Int32
    let ownerName: String
    let title: String
    let bounds: CGRect
    let layer: Int
    let alpha: Double
    let onScreen: Bool

    func json(frontmostPid: Int32?, bundleID: String?) -> JSONValue {
        jsonObject([
            ("window_id", .number(Double(id))),
            ("pid", .number(Double(pid))),
            ("app", .string(ownerName)),
            ("bundle_id", bundleID.map { .string($0) }),
            ("title", .string(title)),
            ("x", .number(Double(bounds.minX))),
            ("y", .number(Double(bounds.minY))),
            ("width", .number(Double(bounds.width))),
            ("height", .number(Double(bounds.height))),
            ("layer", .number(Double(layer))),
            ("alpha", .number(alpha)),
            ("on_screen", .bool(onScreen)),
            ("frontmost_app", .bool(pid == frontmostPid)),
        ])
    }
}

extension SystemScreenDriver {
    func cString(_ buffer: [CChar], length: Int) -> String {
        guard length > 0 else { return "" }
        let bytes = buffer.prefix(length).map { UInt8(bitPattern: $0) }
        return String(decoding: bytes, as: UTF8.self)
    }

    // MARK: - Window enumeration

    func windowRecords(all: Bool) -> [MacWindowRecord] {
        let options: CGWindowListOption = all
            ? [.optionAll]
            : [.optionOnScreenOnly, .excludeDesktopElements]
        let raw = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] ?? []
        var records: [MacWindowRecord] = []
        records.reserveCapacity(raw.count)
        for info in raw {
            guard let id = (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                  let pid = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value else {
                continue
            }
            let owner = info[kCGWindowOwnerName as String] as? String ?? ""
            let name = info[kCGWindowName as String] as? String ?? ""
            let boundsDict = info[kCGWindowBounds as String] as? [String: Any] ?? [:]
            let bounds = CGRect(dictionaryRepresentation: boundsDict as CFDictionary) ?? .zero
            let layer = (info[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0
            let alpha = (info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1
            let onScreen = (info[kCGWindowIsOnscreen as String] as? NSNumber)?.boolValue ?? false
            if !all {
                // Normal application windows only: skip menu bar extras, Dock,
                // tiny helper windows and zero-size placeholders.
                guard layer == 0, bounds.width >= 60, bounds.height >= 40 else { continue }
            }
            records.append(MacWindowRecord(
                id: id,
                pid: pid,
                ownerName: owner,
                title: name,
                bounds: bounds,
                layer: layer,
                alpha: alpha,
                onScreen: onScreen
            ))
        }
        return records
    }

    func windowRecord(id: UInt32) -> MacWindowRecord? {
        windowRecords(all: true).first { $0.id == id }
    }

    func listWindows(_ request: ScreenRequest) -> ScreenResult {
        let all = request.all ?? false
        let limit = request.limit ?? 100
        let frontmostPid = NSWorkspace.shared.frontmostApplication?.processIdentifier
        var totalMatched = 0
        var items: [JSONValue] = []
        var bundleIDs: [Int32: String] = [:]
        for record in windowRecords(all: all) {
            if let pid = request.pid, record.pid != pid { continue }
            if let app = request.app, !app.isEmpty {
                let matchesName = record.ownerName.localizedCaseInsensitiveContains(app)
                let bundle = bundleIDs[record.pid] ?? {
                    let value = NSRunningApplication(processIdentifier: record.pid)?.bundleIdentifier ?? ""
                    bundleIDs[record.pid] = value
                    return value
                }()
                let matchesBundle = !bundle.isEmpty && bundle.localizedCaseInsensitiveContains(app)
                guard matchesName || matchesBundle else { continue }
            }
            if let title = request.title, !title.isEmpty,
               !record.title.localizedCaseInsensitiveContains(title) { continue }
            totalMatched += 1
            if items.count >= limit { continue }
            let bundleID = bundleIDs[record.pid] ?? {
                let value = NSRunningApplication(processIdentifier: record.pid)?.bundleIdentifier ?? ""
                bundleIDs[record.pid] = value
                return value
            }()
            items.append(record.json(
                frontmostPid: frontmostPid,
                bundleID: bundleID.isEmpty ? nil : bundleID
            ))
        }
        return .success(jsonObject([
            ("count", .number(Double(items.count))),
            ("total", .number(Double(totalMatched))),
            ("truncated", .bool(totalMatched > items.count)),
            ("frontmost_app", frontmostPid.map { pid in
                jsonObject([
                    ("pid", .number(Double(pid))),
                    ("name", NSWorkspace.shared.frontmostApplication?.localizedName.map { .string($0) }),
                ])
            }),
            ("windows", .array(items)),
        ]))
    }

    // MARK: - Read-only AX helpers (used only to detect minimized windows)

    func axAttribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value
    }

    func axString(_ element: AXUIElement, _ name: String) -> String? {
        axAttribute(element, name) as? String
    }

    func axBool(_ element: AXUIElement, _ name: String) -> Bool? {
        (axAttribute(element, name) as? NSNumber)?.boolValue
    }

    func axPoint(_ element: AXUIElement) -> CGPoint? {
        guard let raw = axAttribute(element, kAXPositionAttribute), CFGetTypeID(raw) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero
        guard AXValueGetValue(raw as! AXValue, .cgPoint, &point) else { return nil }
        return point
    }

    func axSize(_ element: AXUIElement) -> CGSize? {
        guard let raw = axAttribute(element, kAXSizeAttribute), CFGetTypeID(raw) == AXValueGetTypeID() else { return nil }
        var size = CGSize.zero
        guard AXValueGetValue(raw as! AXValue, .cgSize, &size) else { return nil }
        return size
    }

    /// Maps a CG window record to its AX window element by pid + title/frame.
    func axWindow(for record: MacWindowRecord) -> AXUIElement? {
        let appElement = AXUIElementCreateApplication(record.pid)
        guard let raw = axAttribute(appElement, kAXWindowsAttribute) else { return nil }
        let windows = raw as? [AXUIElement] ?? []
        guard !windows.isEmpty else { return nil }
        var best: (AXUIElement, Int)?
        for window in windows {
            let title = axString(window, kAXTitleAttribute) ?? ""
            let position = axPoint(window) ?? .zero
            let size = axSize(window) ?? .zero
            var score = 0
            if !record.title.isEmpty, title == record.title {
                score += 4
            } else if !record.title.isEmpty, !title.isEmpty,
                      title.localizedCaseInsensitiveContains(record.title)
                        || record.title.localizedCaseInsensitiveContains(title) {
                score += 1
            }
            if abs(position.x - record.bounds.minX) <= 3, abs(position.y - record.bounds.minY) <= 3 {
                score += 2
            }
            if abs(size.width - record.bounds.width) <= 3, abs(size.height - record.bounds.height) <= 3 {
                score += 2
            }
            if score > (best?.1 ?? 0) {
                best = (window, score)
            }
        }
        if let best, best.1 > 0 { return best.0 }
        return windows.count == 1 ? windows[0] : nil
    }

    // MARK: - Screens

    struct ScreenDescriptor {
        let index: Int
        let screen: NSScreen
        let displayID: CGDirectDisplayID
        let topLeftFrame: CGRect
        let topLeftVisibleFrame: CGRect
        let scale: CGFloat
    }

    var mainScreenHeight: CGFloat {
        primaryScreen?.frame.height ?? 0
    }

    var primaryScreen: NSScreen? {
        NSScreen.screens.first(where: { $0.frame.origin == .zero })
            ?? NSScreen.screens.first
            ?? NSScreen.main
    }

    func screenDescriptors() -> [ScreenDescriptor] {
        let mainHeight = primaryScreen?.frame.height ?? 0
        return NSScreen.screens.enumerated().map { index, screen in
            let displayID = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
                ?? CGMainDisplayID()
            return ScreenDescriptor(
                index: index,
                screen: screen,
                displayID: displayID,
                topLeftFrame: ScreenGeometry.topLeftRect(fromCocoa: screen.frame, mainHeight: mainHeight),
                topLeftVisibleFrame: ScreenGeometry.topLeftRect(fromCocoa: screen.visibleFrame, mainHeight: mainHeight),
                scale: screen.backingScaleFactor
            )
        }
    }

    func screenInfo() -> ScreenResult {
        let descriptors = screenDescriptors()
        let mainHeight = mainScreenHeight
        let mainID = CGMainDisplayID()
        let cursorCocoa = NSEvent.mouseLocation
        let cursor = ScreenGeometry.topLeftPoint(fromCocoa: cursorCocoa, mainHeight: mainHeight)
        let frontmost = NSWorkspace.shared.frontmostApplication
        let displays: [JSONValue] = descriptors.map { descriptor in
            jsonObject([
                ("id", .number(Double(descriptor.displayID))),
                ("index", .number(Double(descriptor.index))),
                ("main", .bool(descriptor.displayID == mainID)),
                ("frame", jsonPointRect(descriptor.topLeftFrame)),
                ("visible_frame", jsonPointRect(descriptor.topLeftVisibleFrame)),
                ("scale", .number(Double(descriptor.scale))),
                ("pixel_width", .number(Double((descriptor.topLeftFrame.width * descriptor.scale).rounded()))),
                ("pixel_height", .number(Double((descriptor.topLeftFrame.height * descriptor.scale).rounded()))),
            ])
        }
        return .success(jsonObject([
            ("coordinate_space", .string("top-left screen points on the primary display")),
            ("displays", .array(displays)),
            ("cursor", .object([
                "x": .number(Double(cursor.x)),
                "y": .number(Double(cursor.y)),
            ])),
            ("frontmost_app", frontmost.map { app in
                jsonObject([
                    ("pid", .number(Double(app.processIdentifier))),
                    ("name", .string(app.localizedName ?? "")),
                    ("bundle_id", app.bundleIdentifier.map { .string($0) }),
                ])
            }),
        ]))
    }
}
