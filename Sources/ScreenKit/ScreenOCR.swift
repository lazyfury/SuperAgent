import AppCore
import AppKit
import CoreGraphics
import Foundation
import ScreenCaptureKit
import Vision

/// One OCR result line with its bounding box normalized to the captured
/// logical frame (top-left origin).
struct OCRTextLine: Sendable {
    let text: String
    let confidence: Float
    let normalizedRect: CGRect
}

extension SystemScreenDriver {
    // MARK: - Text recognition (macOS Vision)

    func ocrScreen(_ request: ScreenRequest) async -> ScreenResult {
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
        let scale = max(1, descriptor.scale)
        let frame = descriptor.topLeftFrame
        let dimensions = clampedPixelSize(width: frame.width * scale, height: frame.height * scale)
        let level = request.level ?? "accurate"
        do {
            let lines = try await captureAndRecognize(
                displayID: descriptor.displayID,
                windowID: nil,
                sourceRect: nil,
                width: dimensions.width,
                height: dimensions.height,
                level: level
            )
            return ocrResult(
                lines: lines, frame: frame, level: level, boxes: request.boxes ?? false,
                maxChars: request.maxChars ?? OCRResultCapper.defaultMaxChars,
                extras: [
                    ("display", .number(Double(descriptor.displayID))),
                    ("scale", .number(Double(descriptor.scale))),
                ]
            )
        } catch {
            return .failure("OCR screen failed: \(error.localizedDescription)")
        }
    }

    func ocrWindow(_ request: ScreenRequest) async -> ScreenResult {
        _ = NSApplication.shared
        guard let windowID = request.windowID else {
            return .failure("'window_id' is required for ocr_window.")
        }
        guard let record = windowRecord(id: windowID) else {
            return .failure("Window \(windowID) was not found. Use list_windows to refresh window ids.")
        }
        if AXIsProcessTrusted(), let axWindow = axWindow(for: record),
           axBool(axWindow, kAXMinimizedAttribute) == true {
            return .failure("Window \(windowID) is minimized. Restore it first, then try again.")
        }
        let descriptors = screenDescriptors()
        let center = CGPoint(x: record.bounds.midX, y: record.bounds.midY)
        let descriptor = descriptors.first { $0.topLeftFrame.contains(center) } ?? descriptors.first
        let scale = max(1, descriptor?.scale ?? 1)
        let frame = record.bounds
        let dimensions = clampedPixelSize(width: frame.width * scale, height: frame.height * scale)
        let level = request.level ?? "accurate"
        do {
            let lines = try await captureAndRecognize(
                displayID: nil,
                windowID: windowID,
                sourceRect: nil,
                width: dimensions.width,
                height: dimensions.height,
                level: level
            )
            return ocrResult(
                lines: lines, frame: frame, level: level, boxes: request.boxes ?? false,
                maxChars: request.maxChars ?? OCRResultCapper.defaultMaxChars,
                extras: [
                    ("window_id", .number(Double(windowID))),
                    ("app", .string(record.ownerName)),
                    ("title", .string(record.title)),
                    ("scale", .number(Double(scale))),
                ]
            )
        } catch {
            return .failure("OCR window failed: \(error.localizedDescription)")
        }
    }

    func ocrRegion(_ request: ScreenRequest) async -> ScreenResult {
        _ = NSApplication.shared
        guard let x = request.x, let y = request.y,
              let width = request.width, let height = request.height,
              width > 0, height > 0 else {
            return .failure("'x', 'y', 'width' and 'height' (> 0) are required for ocr_region.")
        }
        let region = CGRect(x: x, y: y, width: width, height: height)
        let descriptors = screenDescriptors()
        let candidates = descriptors.map { descriptor in
            (descriptor, ScreenGeometry.intersectionArea(region, descriptor.topLeftFrame))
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
        let dimensions = clampedPixelSize(width: clipped.width * scale, height: clipped.height * scale)
        let level = request.level ?? "accurate"
        do {
            let lines = try await captureAndRecognize(
                displayID: descriptor.displayID,
                windowID: nil,
                sourceRect: localRect,
                width: dimensions.width,
                height: dimensions.height,
                level: level
            )
            return ocrResult(
                lines: lines, frame: clipped, level: level, boxes: request.boxes ?? false,
                maxChars: request.maxChars ?? OCRResultCapper.defaultMaxChars,
                extras: [
                    ("display", .number(Double(descriptor.displayID))),
                    ("scale", .number(Double(scale))),
                ]
            )
        } catch {
            return .failure("OCR region failed: \(error.localizedDescription)")
        }
    }

    // MARK: - Capture + Vision pipeline

    private func captureAndRecognize(
        displayID: UInt32?,
        windowID: UInt32?,
        sourceRect: CGRect?,
        width: Int,
        height: Int,
        level: String
    ) async throws -> [OCRTextLine] {
        let cache = contentCache
        var content = try await cache.content()
        if let windowID {
            var window = content.windows.first(where: { $0.windowID == windowID })
            if window == nil {
                cache.invalidate()
                content = try await cache.content()
                window = content.windows.first(where: { $0.windowID == windowID })
            }
            guard let window else {
                throw ScreenDriverError("Window \(windowID) is not available for capture (it may be minimized or not capturable).")
            }
            let filter = SCContentFilter(desktopIndependentWindow: window)
            let config = SCStreamConfiguration()
            config.width = width
            config.height = height
            config.showsCursor = false
            config.capturesAudio = false
            let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            return try await Self.recognizeTextLines(in: image, level: level)
        }

        guard let scDisplay = content.displays.first(where: { $0.displayID == (displayID ?? CGMainDisplayID()) })
            ?? content.displays.first else {
            throw ScreenDriverError("Display \(displayID ?? CGMainDisplayID()) is not available for capture.")
        }
        let filter = SCContentFilter(display: scDisplay, excludingWindows: [])
        let config = SCStreamConfiguration()
        if let sourceRect { config.sourceRect = sourceRect }
        config.width = width
        config.height = height
        config.showsCursor = false
        config.capturesAudio = false
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        return try await Self.recognizeTextLines(in: image, level: level)
    }

    /// Runs Vision on a background task; the synchronous `VNImageRequestHandler`
    /// work would otherwise block the main actor for hundreds of milliseconds.
    nonisolated private static func recognizeTextLines(in image: CGImage, level: String) async throws -> [OCRTextLine] {
        let box = SendableImage(image: image)
        return try await Task.detached(priority: .userInitiated) {
            try recognizeTextLinesSync(in: box.image, level: level)
        }.value
    }

    nonisolated private static func recognizeTextLinesSync(in image: CGImage, level: String) throws -> [OCRTextLine] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = level == "fast" ? .fast : .accurate
        request.recognitionLanguages = ["zh-Hans", "en-US"]
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        do {
            try handler.perform([request])
        } catch {
            throw ScreenDriverError("Vision OCR failed: \(error.localizedDescription)")
        }
        let observations = request.results ?? []
        var lines: [OCRTextLine] = []
        lines.reserveCapacity(observations.count)
        for observation in observations {
            guard let candidate = observation.topCandidates(1).first else { continue }
            let text = candidate.string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, candidate.confidence >= 0.4 else { continue }
            let box = observation.boundingBox
            // Vision boxes use a normalized bottom-left origin; convert to a
            // normalized top-left rect so it maps directly onto our frame.
            let normalized = CGRect(
                x: box.minX,
                y: 1 - box.maxY,
                width: box.width,
                height: box.height
            )
            lines.append(OCRTextLine(text: text, confidence: candidate.confidence, normalizedRect: normalized))
        }
        return lines
    }

    private func ocrResult(
        lines: [OCRTextLine],
        frame: CGRect,
        level: String,
        boxes: Bool,
        maxChars: Int,
        extras: [(String, JSONValue?)]
    ) -> ScreenResult {
        let text = lines.map(\.text).joined(separator: "\n")
        var pairs: [(String, JSONValue?)] = [
            ("text", .string(text)),
            ("line_count", .number(Double(lines.count))),
            ("level", .string(level)),
            ("frame", jsonPointRect(frame)),
        ]
        if boxes {
            // Boxes are opt-in because emitting coordinates for every line can
            // cost more tokens than a small screenshot; text-only stays cheap.
            let blocks: [JSONValue] = lines.map { line in
                let r = line.normalizedRect
                let screenRect = CGRect(
                    x: frame.minX + r.minX * frame.width,
                    y: frame.minY + r.minY * frame.height,
                    width: r.width * frame.width,
                    height: r.height * frame.height
                )
                return .object([
                    "text": .string(line.text),
                    "x": .number(Double(Int(screenRect.minX.rounded()))),
                    "y": .number(Double(Int(screenRect.minY.rounded()))),
                    "width": .number(Double(Int(screenRect.width.rounded()))),
                    "height": .number(Double(Int(screenRect.height.rounded()))),
                ])
            }
            pairs.append(("lines", .array(blocks)))
        }
        pairs.append(contentsOf: extras)
        // Cap on the server as well so oversized OCR results never hit the IPC
        // line limit. CLI/MCP clients still apply the same idempotent capper
        // for compatibility with older app builds.
        return .success(OCRResultCapper.capped(jsonObject(pairs), maxChars: maxChars))
    }
}
