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

extension SystemMacControl {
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

    func listWindows(_ request: MacControlRequest) -> MacControlResult {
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

    // MARK: - Apps

    func listApps(_ request: MacControlRequest) -> MacControlResult {
        let limit = request.limit ?? 150
        let query = request.query
        let frontmostPid = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let apps = NSWorkspace.shared.runningApplications
        var matched: [NSRunningApplication] = []
        for app in apps {
            let name = app.localizedName ?? ""
            let bundle = app.bundleIdentifier ?? ""
            let path = app.executableURL?.path ?? ""
            if let query, !query.isEmpty {
                let hit = name.localizedCaseInsensitiveContains(query)
                    || bundle.localizedCaseInsensitiveContains(query)
                    || path.localizedCaseInsensitiveContains(query)
                guard hit else { continue }
            }
            matched.append(app)
        }
        matched.sort { lhs, rhs in
            if lhs.processIdentifier == frontmostPid { return true }
            if rhs.processIdentifier == frontmostPid { return false }
            let lp = policyRank(lhs.activationPolicy)
            let rp = policyRank(rhs.activationPolicy)
            if lp != rp { return lp < rp }
            let ln = (lhs.localizedName ?? "").lowercased()
            let rn = (rhs.localizedName ?? "").lowercased()
            if ln != rn { return ln < rn }
            return lhs.processIdentifier < rhs.processIdentifier
        }
        let shown = Array(matched.prefix(limit))
        let items: [JSONValue] = shown.map { app in
            jsonObject([
                ("pid", .number(Double(app.processIdentifier))),
                ("name", .string(app.localizedName ?? "")),
                ("bundle_id", app.bundleIdentifier.map { JSONValue.string($0) }),
                ("path", app.executableURL.map { JSONValue.string($0.path) }),
                ("policy", .string(policyName(app.activationPolicy))),
                ("active", .bool(app.isActive)),
                ("hidden", .bool(app.isHidden)),
                ("terminated", .bool(app.isTerminated)),
                ("frontmost", .bool(app.processIdentifier == frontmostPid)),
            ])
        }
        return .success(jsonObject([
            ("count", .number(Double(items.count))),
            ("total", .number(Double(matched.count))),
            ("truncated", .bool(matched.count > items.count)),
            ("apps", .array(items)),
        ]))
    }

    private func policyRank(_ policy: NSApplication.ActivationPolicy) -> Int {
        switch policy {
        case .regular: return 0
        case .accessory: return 1
        case .prohibited: return 2
        @unknown default: return 3
        }
    }

    private func policyName(_ policy: NSApplication.ActivationPolicy) -> String {
        switch policy {
        case .regular: return "regular"
        case .accessory: return "accessory"
        case .prohibited: return "prohibited"
        @unknown default: return "unknown"
        }
    }

    // MARK: - Processes

    func listProcesses(_ request: MacControlRequest) -> MacControlResult {
        let limit = request.limit ?? 150
        let query = request.query
        let capacity = proc_listallpids(nil, 0)
        var pids = [pid_t](repeating: 0, count: max(1, Int(capacity) + 128))
        let got = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        let pidCount = max(0, Int(got))
        struct Entry {
            let pid: Int32
            let ppid: Int32
            let name: String
            let path: String
        }
        var entries: [Entry] = []
        entries.reserveCapacity(pidCount)
        for pid in pids.prefix(pidCount) where pid > 0 {
            var nameBuffer = [CChar](repeating: 0, count: 256)
            let nameLength = proc_name(pid, &nameBuffer, UInt32(nameBuffer.count))
            var pathBuffer = [CChar](repeating: 0, count: 4096)
            let pathLength = proc_pidpath(pid, &pathBuffer, UInt32(pathBuffer.count))
            let path = pathLength > 0 ? cString(pathBuffer, length: Int(pathLength)) : ""
            var name = nameLength > 0 ? cString(nameBuffer, length: Int(nameLength)) : ""
            if name.isEmpty {
                name = (path as NSString).lastPathComponent
            }
            if let query, !query.isEmpty {
                let lower = query.lowercased()
                guard name.lowercased().contains(lower) || path.lowercased().contains(lower) else { continue }
            }
            var info = proc_bsdinfo()
            let infoSize = Int32(MemoryLayout<proc_bsdinfo>.size)
            let ppid: Int32
            if proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, infoSize) == infoSize {
                ppid = Int32(info.pbi_ppid)
            } else {
                ppid = 0
            }
            entries.append(Entry(pid: pid, ppid: ppid, name: name, path: path))
        }
        entries.sort { lhs, rhs in
            let ln = lhs.name.lowercased()
            let rn = rhs.name.lowercased()
            if ln != rn { return ln < rn }
            return lhs.pid < rhs.pid
        }
        let shown = Array(entries.prefix(limit))
        let items: [JSONValue] = shown.map { entry in
            jsonObject([
                ("pid", .number(Double(entry.pid))),
                ("ppid", .number(Double(entry.ppid))),
                ("name", .string(entry.name)),
                ("path", .string(entry.path)),
            ])
        }
        return .success(jsonObject([
            ("count", .number(Double(items.count))),
            ("total", .number(Double(entries.count))),
            ("truncated", .bool(entries.count > items.count)),
            ("processes", .array(items)),
        ]))
    }

    // MARK: - AX helpers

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

    func axChildren(_ element: AXUIElement) -> [AXUIElement] {
        (axAttribute(element, kAXChildrenAttribute) as? [AXUIElement]) ?? []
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

    struct AXNode {
        let element: AXUIElement
        let path: [Int]
        let depth: Int
    }

    func collectAXNodes(root: AXUIElement, maxDepth: Int, limit: Int) -> (nodes: [AXNode], truncated: Bool) {
        var nodes: [AXNode] = []
        var truncated = false
        func visit(_ element: AXUIElement, path: [Int], depth: Int) {
            if nodes.count >= limit {
                truncated = true
                return
            }
            nodes.append(AXNode(element: element, path: path, depth: depth))
            let children = axChildren(element)
            if depth >= maxDepth {
                if !children.isEmpty { truncated = true }
                return
            }
            for (index, child) in children.enumerated() {
                if nodes.count >= limit {
                    truncated = true
                    break
                }
                visit(child, path: path + [index], depth: depth + 1)
            }
        }
        visit(root, path: [], depth: 0)
        return (nodes, truncated)
    }

    func axNodeTitle(_ element: AXUIElement) -> String {
        if let title = axString(element, kAXTitleAttribute), !title.isEmpty { return title }
        if let description = axString(element, kAXDescriptionAttribute), !description.isEmpty { return description }
        return ""
    }

    func axNodeJSON(_ node: AXNode, index: Int) -> JSONValue {
        let element = node.element
        let role = axString(element, kAXRoleAttribute) ?? ""
        let title = axString(element, kAXTitleAttribute)
        let description = axString(element, kAXDescriptionAttribute)
        let identifier = axString(element, kAXIdentifierAttribute)
        let subrole = axString(element, kAXSubroleAttribute)
        var valueString: String?
        if let raw = axAttribute(element, kAXValueAttribute) {
            if let string = raw as? String {
                valueString = string
            } else if let number = raw as? NSNumber {
                valueString = number.stringValue
            }
        }
        let position = axPoint(element)
        let size = axSize(element)
        var actionNames: [String] = []
        var rawActions: CFArray?
        if AXUIElementCopyActionNames(element, &rawActions) == .success,
           let actions = rawActions as? [String] {
            actionNames = actions
        }
        return jsonObject([
            ("index", .number(Double(index))),
            ("path", .array(node.path.map { .number(Double($0)) })),
            ("depth", .number(Double(node.depth))),
            ("role", .string(role)),
            ("subrole", subrole.map { .string(String($0.prefix(80))) }),
            ("title", title.flatMap { $0.isEmpty ? nil : .string(String($0.prefix(200))) }),
            ("description", description.flatMap { $0.isEmpty ? nil : .string(String($0.prefix(200))) }),
            ("identifier", identifier.flatMap { $0.isEmpty ? nil : .string(String($0.prefix(120))) }),
            ("value", valueString.flatMap { $0.isEmpty ? nil : .string(String($0.prefix(200))) }),
            ("enabled", axBool(element, kAXEnabledAttribute).map { .bool($0) }),
            ("focused", axBool(element, kAXFocusedAttribute).map { .bool($0) }),
            ("x", position.map { .number(Double($0.x)) }),
            ("y", position.map { .number(Double($0.y)) }),
            ("width", size.map { .number(Double($0.width)) }),
            ("height", size.map { .number(Double($0.height)) }),
            ("actions", actionNames.isEmpty ? nil : .array(actionNames.map { .string($0) })),
        ])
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
                topLeftFrame: MacScreenGeometry.topLeftRect(fromCocoa: screen.frame, mainHeight: mainHeight),
                topLeftVisibleFrame: MacScreenGeometry.topLeftRect(fromCocoa: screen.visibleFrame, mainHeight: mainHeight),
                scale: screen.backingScaleFactor
            )
        }
    }

    func screenInfo() -> MacControlResult {
        let descriptors = screenDescriptors()
        let mainHeight = mainScreenHeight
        let mainID = CGMainDisplayID()
        let cursorCocoa = NSEvent.mouseLocation
        let cursor = MacScreenGeometry.topLeftPoint(fromCocoa: cursorCocoa, mainHeight: mainHeight)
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

    // MARK: - UI elements

    func uiElements(_ request: MacControlRequest) -> MacControlResult {
        guard let windowID = request.windowID else { return .failure("'window_id' is required.") }
        guard let record = windowRecord(id: windowID) else {
            return .failure("Window \(windowID) was not found. Use list_windows to refresh window ids.")
        }
        guard let window = axWindow(for: record) else {
            return .failure("Could not access the accessibility window for window_id \(windowID).")
        }
        let maxDepth = request.maxDepth ?? 4
        let limit = request.limit ?? 120
        let (nodes, truncated) = collectAXNodes(root: window, maxDepth: maxDepth, limit: limit)
        let elements = nodes.enumerated().map { index, node in axNodeJSON(node, index: index) }
        return .success(jsonObject([
            ("window_id", .number(Double(windowID))),
            ("app", .string(record.ownerName)),
            ("title", .string(record.title)),
            ("count", .number(Double(elements.count))),
            ("truncated", .bool(truncated)),
            ("elements", .array(elements)),
        ]))
    }

    func resolveAXTarget(
        window: AXUIElement,
        request: MacControlRequest
    ) -> Result<(element: AXUIElement, role: String, title: String, path: [Int], index: Int?), MacControlDriverError> {
        if let path = request.path {
            var current = window
            for (depth, childIndex) in path.enumerated() {
                let children = axChildren(current)
                guard childIndex < children.count else {
                    return .failure(MacControlDriverError("Element path \(path.map(String.init).joined(separator: ",")) is invalid at depth \(depth)."))
                }
                current = children[childIndex]
            }
            let role = axString(current, kAXRoleAttribute) ?? ""
            return .success((current, role, axNodeTitle(current), path, nil))
        }
        if let wantedIndex = request.index {
            let maxDepth = request.maxDepth ?? 4
            let limit = request.limit ?? 120
            let (nodes, _) = collectAXNodes(root: window, maxDepth: maxDepth, limit: limit)
            guard wantedIndex >= 0, wantedIndex < nodes.count else {
                return .failure(MacControlDriverError("Element index \(wantedIndex) is out of range (available: 0..<\(nodes.count))."))
            }
            let node = nodes[wantedIndex]
            let role = axString(node.element, kAXRoleAttribute) ?? ""
            return .success((node.element, role, axNodeTitle(node.element), node.path, wantedIndex))
        }
        let roleFilter = request.role ?? "AXButton"
        let titleFilter = request.title
        let (nodes, _) = collectAXNodes(root: window, maxDepth: 8, limit: MacControlValidator.maxElementLimit)
        for node in nodes {
            let role = axString(node.element, kAXRoleAttribute) ?? ""
            guard role == roleFilter else { continue }
            if let titleFilter {
                let title = axNodeTitle(node.element)
                let matches = title.compare(titleFilter, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
                    || title.localizedCaseInsensitiveContains(titleFilter)
                guard matches else { continue }
            }
            return .success((node.element, role, axNodeTitle(node.element), node.path, nil))
        }
        let detail = titleFilter.map { "\(roleFilter) titled '\($0)'" } ?? roleFilter
        return .failure(MacControlDriverError("No accessibility element matching \(detail) found in window \(request.windowID ?? 0)."))
    }

    // MARK: - Window actions

    func focusWindow(_ request: MacControlRequest) -> MacControlResult {
        guard let windowID = request.windowID, let record = windowRecord(id: windowID) else {
            return .failure("Window \(request.windowID ?? 0) was not found. Use list_windows to refresh window ids.")
        }
        // Activating the app makes the raise visible; a bare process may not
        // have a NSRunningApplication yet, so still try the AX raise.
        NSRunningApplication(processIdentifier: record.pid)?.activate(options: [.activateAllWindows])
        guard let window = axWindow(for: record) else {
            return .failure("Could not access the accessibility window for window_id \(windowID).")
        }
        _ = AXUIElementPerformAction(window, kAXRaiseAction as CFString)
        _ = AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
        _ = AXUIElementSetAttributeValue(window, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        usleep(120_000)
        return .success(jsonObject([
            ("focused", .bool(true)),
            ("window_id", .number(Double(windowID))),
            ("pid", .number(Double(record.pid))),
            ("app", .string(record.ownerName)),
            ("title", .string(record.title)),
        ]))
    }

    func moveResizeWindow(_ request: MacControlRequest) -> MacControlResult {
        guard let windowID = request.windowID, let record = windowRecord(id: windowID) else {
            return .failure("Window \(request.windowID ?? 0) was not found. Use list_windows to refresh window ids.")
        }
        guard let window = axWindow(for: record) else {
            return .failure("Could not access the accessibility window for window_id \(windowID).")
        }
        let currentPosition = axPoint(window) ?? .zero
        let currentSize = axSize(window) ?? .zero
        if request.x != nil || request.y != nil {
            var point = CGPoint(
                x: request.x ?? Double(currentPosition.x),
                y: request.y ?? Double(currentPosition.y)
            )
            guard let value = AXValueCreate(.cgPoint, &point) else {
                return .failure("Could not create a position value.")
            }
            let error = AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, value)
            guard error == .success else {
                return .failure("Could not move window (AX error \(error.rawValue)).")
            }
        }
        if request.width != nil || request.height != nil {
            var size = CGSize(
                width: request.width ?? Double(currentSize.width),
                height: request.height ?? Double(currentSize.height)
            )
            guard let value = AXValueCreate(.cgSize, &size) else {
                return .failure("Could not create a size value.")
            }
            let error = AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, value)
            guard error == .success else {
                return .failure("Could not resize window (AX error \(error.rawValue)).")
            }
        }
        usleep(120_000)
        let position = axPoint(window) ?? .zero
        let size = axSize(window) ?? .zero
        return .success(jsonObject([
            ("window_id", .number(Double(windowID))),
            ("x", .number(Double(position.x))),
            ("y", .number(Double(position.y))),
            ("width", .number(Double(size.width))),
            ("height", .number(Double(size.height))),
        ]))
    }

    func minimizeWindow(_ request: MacControlRequest) -> MacControlResult {
        guard let windowID = request.windowID, let record = windowRecord(id: windowID) else {
            return .failure("Window \(request.windowID ?? 0) was not found. Use list_windows to refresh window ids.")
        }
        guard let window = axWindow(for: record) else {
            return .failure("Could not access the accessibility window for window_id \(windowID).")
        }
        let target = request.minimized ?? true
        let error = AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, target ? kCFBooleanTrue : kCFBooleanFalse)
        guard error == .success else {
            return .failure("Could not \(target ? "minimize" : "restore") window (AX error \(error.rawValue)).")
        }
        usleep(120_000)
        return .success(jsonObject([
            ("window_id", .number(Double(windowID))),
            ("minimized", .bool(axBool(window, kAXMinimizedAttribute) ?? target)),
        ]))
    }

    func axPress(_ request: MacControlRequest) -> MacControlResult {
        guard let windowID = request.windowID, let record = windowRecord(id: windowID) else {
            return .failure("Window \(request.windowID ?? 0) was not found. Use list_windows to refresh window ids.")
        }
        guard let window = axWindow(for: record) else {
            return .failure("Could not access the accessibility window for window_id \(windowID).")
        }
        let target: (element: AXUIElement, role: String, title: String, path: [Int], index: Int?)
        switch resolveAXTarget(window: window, request: request) {
        case .success(let value):
            target = value
        case .failure(let error):
            return .failure(error.message)
        }
        var rawActions: CFArray?
        var actions: [String] = []
        if AXUIElementCopyActionNames(target.element, &rawActions) == .success,
           let names = rawActions as? [String] {
            actions = names
        }
        let error = AXUIElementPerformAction(target.element, kAXPressAction as CFString)
        guard error == .success else {
            let available = actions.isEmpty ? "none" : actions.joined(separator: ", ")
            return .failure("AXPress failed (AX error \(error.rawValue)). Available actions: \(available).")
        }
        usleep(80_000)
        return .success(jsonObject([
            ("pressed", .bool(true)),
            ("window_id", .number(Double(windowID))),
            ("role", .string(target.role)),
            ("title", .string(target.title)),
            ("path", .array(target.path.map { .number(Double($0)) })),
            ("index", target.index.map { .number(Double($0)) }),
        ]))
    }
}
