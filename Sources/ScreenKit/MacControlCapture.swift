import AppCore
import AppKit
import CoreGraphics
import Foundation
import ImageIO
import ScreenCaptureKit
import UniformTypeIdentifiers

struct CapturedImage: Sendable {
    let data: Data
    let width: Int
    let height: Int
}

/// Short-lived cache for `SCShareableContent` enumeration (12–16 ms per call).
final class ShareableContentCache: @unchecked Sendable {
    private let lock = NSLock()
    private var cached: (content: SCShareableContent, date: Date)?
    private let maxAge: TimeInterval

    init(maxAge: TimeInterval = 1.0) {
        self.maxAge = maxAge
    }

    func content() async throws -> SCShareableContent {
        if let hit = lock.withLock({ () -> SCShareableContent? in
            guard let cached, Date().timeIntervalSince(cached.date) < maxAge else { return nil }
            return cached.content
        }) {
            return hit
        }

        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        lock.withLock { cached = (content, Date()) }
        return content
    }

    func invalidate() {
        lock.withLock { cached = nil }
    }
}

/// Resolved image output options for one capture request.
struct CaptureOutputOptions: Sendable {
    let tier: String
    let maxEdge: Int?
    let format: ImageOutputFormat
    let quality: Double

    init(_ request: MacControlRequest) {
        let tierRaw = request.tier ?? ImageTranscoder.defaultTier.rawValue
        if let explicitEdge = request.maxEdge {
            self.maxEdge = explicitEdge
            self.tier = request.tier ?? "custom"
        } else {
            self.maxEdge = ImageSizeTier(rawValue: tierRaw)?.maxEdge
            self.tier = tierRaw
        }
        self.format = ImageOutputFormat(rawValue: request.format ?? "") ?? .jpeg
        self.quality = request.quality ?? ImageTranscoder.defaultQuality
    }
}

/// Keeps screenshots within a sane size (max edge / 6k safety cap) while
/// preserving the requested aspect ratio.
nonisolated func clampedPixelSize(width: CGFloat, height: CGFloat, maxEdge: Int? = nil) -> (width: Int, height: Int) {
    ImageTranscoder.fittedSize(
        width: max(1, Int(width.rounded())),
        height: max(1, Int(height.rounded())),
        maxEdge: maxEdge
    )
}

nonisolated func makeImageData(from image: CGImage, options: CaptureOutputOptions) -> Data? {
    ImageTranscoder.encode(image, format: options.format, quality: options.quality)
}

extension SystemMacControl {
    // MARK: - Screen capture

    func captureScreen(_ request: MacControlRequest) -> MacControlResult {
        _ = NSApplication.shared
        let descriptors = screenDescriptors()
        guard !descriptors.isEmpty else {
            return .failure("No display is available for capture.")
        }
        let mainID = CGMainDisplayID()
        let descriptor: ScreenDescriptor?
        if let display = request.display {
            descriptor = descriptors.first { $0.displayID == display }
        } else {
            descriptor = descriptors.first { $0.displayID == mainID } ?? descriptors.first
        }
        guard let descriptor else {
            return .failure("Display \(request.display ?? 0) was not found. Use screen_info to list display ids.")
        }

        let options = CaptureOutputOptions(request)
        let scale = max(1, descriptor.scale)
        let frame = descriptor.topLeftFrame
        let dimensions = clampedPixelSize(
            width: frame.width * scale,
            height: frame.height * scale,
            maxEdge: options.maxEdge
        )
        let displayID = descriptor.displayID
        let outputWidth = dimensions.width
        let outputHeight = dimensions.height
        let contentCache = self.contentCache
        do {
            let captured = try runSyncCapture { () -> CapturedImage in
                let content = try await contentCache.content()
                let scDisplay: SCDisplay?
                if let match = content.displays.first(where: { $0.displayID == displayID }) {
                    scDisplay = match
                } else if request.display == nil {
                    scDisplay = content.displays.first
                } else {
                    scDisplay = nil
                }
                guard let scDisplay else {
                    throw MacControlDriverError("Display \(displayID) is not available for capture.")
                }
                let filter = SCContentFilter(display: scDisplay, excludingWindows: [])
                let config = SCStreamConfiguration()
                config.width = outputWidth
                config.height = outputHeight
                config.showsCursor = false
                config.capturesAudio = false
                let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
                guard let data = makeImageData(from: image, options: options) else {
                    throw MacControlDriverError("Could not encode the screenshot as \(options.format.label.uppercased()).")
                }
                return CapturedImage(data: data, width: image.width, height: image.height)
            }
            let saved = try saveCapture(captured.data, prefix: "screen", options: options)
            return .success(jsonObject([
                ("path", .string(saved.path)),
                ("bytes", .number(Double(saved.bytes))),
                ("width", .number(Double(captured.width))),
                ("height", .number(Double(captured.height))),
                ("format", .string(options.format.label)),
                ("tier", .string(options.tier)),
                ("quality", .number(options.quality)),
                ("max_edge", options.maxEdge.map { .number(Double($0)) }),
                ("logical_width", .number(Double(frame.width))),
                ("logical_height", .number(Double(frame.height))),
                ("pixel_to_point", .number(Double(frame.width) / Double(max(1, captured.width)))),
                ("display", .number(Double(displayID))),
                ("frame", jsonPointRect(frame)),
                ("scale", .number(Double(descriptor.scale))),
            ]))
        } catch {
            return .failure("Screen capture failed: \(error.localizedDescription)")
        }
    }

    func captureWindow(_ request: MacControlRequest) -> MacControlResult {
        _ = NSApplication.shared
        guard let windowID = request.windowID else {
            return .failure("'window_id' is required for capture_window.")
        }
        guard let record = windowRecord(id: windowID) else {
            return .failure("Window \(windowID) was not found. Use list_windows to refresh window ids.")
        }
        // Minimized windows have no capturable content; fail with a clear hint.
        if AXIsProcessTrusted(), let axWindow = axWindow(for: record),
           axBool(axWindow, kAXMinimizedAttribute) == true {
            return .failure("Window \(windowID) is minimized. Restore it first (minimize_window with minimized=false), then capture again.")
        }

        let descriptors = screenDescriptors()
        let center = CGPoint(x: record.bounds.midX, y: record.bounds.midY)
        let descriptor = descriptors.first { $0.topLeftFrame.contains(center) } ?? descriptors.first
        let scale = max(1, descriptor?.scale ?? 1)
        let options = CaptureOutputOptions(request)
        let frame = record.bounds
        let dimensions = clampedPixelSize(
            width: frame.width * scale,
            height: frame.height * scale,
            maxEdge: options.maxEdge
        )
        let contentCache = self.contentCache
        do {
            let captured = try runSyncCapture { () -> CapturedImage in
                var content = try await contentCache.content()
                var window = content.windows.first(where: { $0.windowID == windowID })
                if window == nil {
                    contentCache.invalidate()
                    content = try await contentCache.content()
                    window = content.windows.first(where: { $0.windowID == windowID })
                }
                guard let window else {
                    throw MacControlDriverError("Window \(windowID) is not available for capture (it may be minimized or not capturable).")
                }
                let filter = SCContentFilter(desktopIndependentWindow: window)
                let config = SCStreamConfiguration()
                config.width = dimensions.width
                config.height = dimensions.height
                config.showsCursor = false
                config.capturesAudio = false
                let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
                guard let data = makeImageData(from: image, options: options) else {
                    throw MacControlDriverError("Could not encode the screenshot as \(options.format.label.uppercased()).")
                }
                return CapturedImage(data: data, width: image.width, height: image.height)
            }
            let saved = try saveCapture(captured.data, prefix: "window-\(windowID)", options: options)
            return .success(jsonObject([
                ("path", .string(saved.path)),
                ("bytes", .number(Double(saved.bytes))),
                ("width", .number(Double(captured.width))),
                ("height", .number(Double(captured.height))),
                ("format", .string(options.format.label)),
                ("tier", .string(options.tier)),
                ("quality", .number(options.quality)),
                ("max_edge", options.maxEdge.map { .number(Double($0)) }),
                ("logical_width", .number(Double(frame.width))),
                ("logical_height", .number(Double(frame.height))),
                ("pixel_to_point", .number(Double(frame.width) / Double(max(1, captured.width)))),
                ("window_id", .number(Double(windowID))),
                ("app", .string(record.ownerName)),
                ("title", .string(record.title)),
                ("frame", jsonPointRect(frame)),
                ("scale", .number(Double(scale))),
            ]))
        } catch {
            return .failure("Window capture failed: \(error.localizedDescription)")
        }
    }

    func captureRegion(_ request: MacControlRequest) -> MacControlResult {
        _ = NSApplication.shared
        guard let x = request.x, let y = request.y,
              let width = request.width, let height = request.height,
              width > 0, height > 0 else {
            return .failure("'x', 'y', 'width' and 'height' (> 0) are required for capture_region.")
        }
        let region = CGRect(x: x, y: y, width: width, height: height)
        let descriptors = screenDescriptors()
        let candidates = descriptors.map { descriptor in
            (descriptor, MacScreenGeometry.intersectionArea(region, descriptor.topLeftFrame))
        }
        guard let best = candidates.max(by: { $0.1 < $1.1 }), best.1 > 0 else {
            return .failure("Region \(Int(x)),\(Int(y)) \(Int(width))x\(Int(height)) is outside all displays.")
        }
        let descriptor = best.0
        let clipped = region.intersection(descriptor.topLeftFrame)
        guard !clipped.isNull, clipped.width >= 1, clipped.height >= 1 else {
            return .failure("Region is too small after clamping to the display.")
        }
        let scale = max(1, descriptor.scale)
        let localRect = CGRect(
            x: clipped.minX - descriptor.topLeftFrame.minX,
            y: clipped.minY - descriptor.topLeftFrame.minY,
            width: clipped.width,
            height: clipped.height
        )
        let options = CaptureOutputOptions(request)
        let dimensions = clampedPixelSize(
            width: clipped.width * scale,
            height: clipped.height * scale,
            maxEdge: options.maxEdge
        )
        let displayID = descriptor.displayID
        let outputWidth = dimensions.width
        let outputHeight = dimensions.height
        let contentCache = self.contentCache
        do {
            let captured = try runSyncCapture { () -> CapturedImage in
                let content = try await contentCache.content()
                guard let scDisplay = content.displays.first(where: { $0.displayID == displayID })
                    ?? content.displays.first(where: { $0.displayID == CGMainDisplayID() }) else {
                    throw MacControlDriverError("Display \(displayID) is not available for capture.")
                }
                let filter = SCContentFilter(display: scDisplay, excludingWindows: [])
                let config = SCStreamConfiguration()
                config.sourceRect = localRect
                config.width = outputWidth
                config.height = outputHeight
                config.showsCursor = false
                config.capturesAudio = false
                let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
                guard let data = makeImageData(from: image, options: options) else {
                    throw MacControlDriverError("Could not encode the screenshot as \(options.format.label.uppercased()).")
                }
                return CapturedImage(data: data, width: image.width, height: image.height)
            }
            let saved = try saveCapture(captured.data, prefix: "region", options: options)
            return .success(jsonObject([
                ("path", .string(saved.path)),
                ("bytes", .number(Double(saved.bytes))),
                ("width", .number(Double(captured.width))),
                ("height", .number(Double(captured.height))),
                ("format", .string(options.format.label)),
                ("tier", .string(options.tier)),
                ("quality", .number(options.quality)),
                ("max_edge", options.maxEdge.map { .number(Double($0)) }),
                ("logical_width", .number(Double(clipped.width))),
                ("logical_height", .number(Double(clipped.height))),
                ("pixel_to_point", .number(Double(clipped.width) / Double(max(1, captured.width)))),
                ("region", jsonPointRect(clipped)),
                ("display", .number(Double(displayID))),
                ("scale", .number(Double(scale))),
            ]))
        } catch {
            return .failure("Region capture failed: \(error.localizedDescription)")
        }
    }

    // MARK: - Saving / pruning

    func saveCapture(_ data: Data, prefix: String, options: CaptureOutputOptions) throws -> (path: String, bytes: Int) {
        do {
            try fileManager.createDirectory(
                at: capturesDirectory,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        } catch {
            throw MacControlDriverError("Could not create the capture directory: \(error.localizedDescription)")
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let stamp = formatter.string(from: Date())
        let suffix = UUID().uuidString.prefix(6).lowercased()
        let url = capturesDirectory.appendingPathComponent("\(prefix)-\(stamp)-\(suffix).\(options.format.fileExtension)")
        do {
            try data.write(to: url, options: .atomic)
            try? fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } catch {
            throw MacControlDriverError("Could not save the screenshot: \(error.localizedDescription)")
        }
        pruneCaptures(keepingNewest: 500)
        return (url.path, data.count)
    }

    /// Deletes captures older than 24h and trims to the newest `maxCount` files.
    func pruneCaptures(keepingNewest maxCount: Int) {
        guard let items = try? fileManager.contentsOfDirectory(
            at: capturesDirectory,
            includingPropertiesForKeys: [.contentModificationDateKey, .creationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return
        }
        let allowedExtensions: Set<String> = ["png", "jpg", "jpeg"]
        var kept: [(URL, Date)] = []
        let now = Date()
        for file in items where allowedExtensions.contains(file.pathExtension.lowercased()) {
            let values = try? file.resourceValues(forKeys: [.contentModificationDateKey, .creationDateKey])
            let date = values?.contentModificationDate ?? values?.creationDate ?? .distantPast
            if now.timeIntervalSince(date) > 24 * 3600 {
                try? fileManager.removeItem(at: file)
            } else {
                kept.append((file, date))
            }
        }
        if kept.count > maxCount {
            let sorted = kept.sorted { $0.1 < $1.1 }
            for (file, _) in sorted.prefix(kept.count - maxCount) {
                try? fileManager.removeItem(at: file)
            }
        }
    }
}
