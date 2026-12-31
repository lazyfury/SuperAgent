import AppCore
import Foundation

// MARK: - compare_images (local tool)

public struct MCPCompareRequest: Equatable, Sendable {
    public var images: [URL]
    public var output: URL
    public var mode: ImageCompareMode
    public var columns: Int?
    public var maxEdge: Int?
    public var tierLabel: String
    public var format: ImageOutputFormat
    public var quality: Double
}

public enum MCPCompareToolCatalog {
    public static let toolName = "compare_images"

    public static var tools: [[String: Any]] {
        [
            MCPArgumentParsing.tool(
                toolName,
                "Combine several images into one comparison sheet. mode=grid tiles all images in a labelled grid; mode=diff compares each image against the first (baseline) and renders [baseline, capture, heatmap] rows with changed-pixel ratios and bounding boxes. Pure local operation (no app needed). Default tier l, JPEG q0.85.",
                [
                    "images": [
                        "type": "array",
                        "description": "Image paths (2-12), in order; the first is the baseline in diff mode.",
                        "items": ["type": "string"],
                    ],
                    "mode": MCPArgumentParsing.str("'grid' (default) or 'diff'."),
                    "out": MCPArgumentParsing.str("Output path (default: <first-input>-compare.<ext>)."),
                    "columns": MCPArgumentParsing.integer("Grid columns 1-6 (default auto; grid mode only)."),
                    "tier": MCPArgumentParsing.str("'full'|'l'(1600,default)|'m'(1280)|'s'(1024)|'xs'(800) long edge of the sheet."),
                    "max_edge": MCPArgumentParsing.integer("Custom max long-edge px (64-6000); overrides tier."),
                    "format": MCPArgumentParsing.str("'jpeg' (default) or 'png'."),
                    "quality": MCPArgumentParsing.number("JPEG quality 0.1-1.0 (default 0.85)."),
                ], ["images"]
            ),
        ]
    }

    public static func makeRequest(arguments args: [String: Any]) throws -> MCPCompareRequest {
        guard let rawImages = args["images"] as? [Any] else {
            throw MCPScreenRequestError.invalidArguments("'images' must be an array of image paths.")
        }
        var images: [URL] = []
        for item in rawImages {
            guard let path = item as? String, !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw MCPScreenRequestError.invalidArguments("'images' must contain non-empty path strings.")
            }
            images.append(URL(fileURLWithPath: path))
        }
        guard images.count >= ImageComparer.minimumImages else {
            throw MCPScreenRequestError.invalidArguments("'images' needs at least \(ImageComparer.minimumImages) paths.")
        }
        guard images.count <= ImageComparer.maximumImages else {
            throw MCPScreenRequestError.invalidArguments("'images' accepts at most \(ImageComparer.maximumImages) paths.")
        }

        let modeRaw = (try MCPArgumentParsing.optionalString(args, "mode") ?? "grid").lowercased()
        guard let mode = ImageCompareMode(rawValue: modeRaw) else {
            throw MCPScreenRequestError.invalidArguments("'mode' must be 'grid' or 'diff'.")
        }
        var columns: Int?
        if let value = try MCPArgumentParsing.optionalInt(args, "columns") {
            guard (1...6).contains(value) else {
                throw MCPScreenRequestError.invalidArguments("'columns' must be between 1 and 6.")
            }
            columns = value
        }

        let tierArg = try MCPArgumentParsing.optionalString(args, "tier")
        let tierRaw = (tierArg ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let tier: ImageSizeTier
        if tierRaw.isEmpty {
            tier = ImageComparer.defaultTier
        } else if let parsed = ImageSizeTier(rawValue: tierRaw) {
            tier = parsed
        } else {
            throw MCPScreenRequestError.invalidArguments("Unknown tier '\(tierRaw)'. Available: full, l, m, s, xs.")
        }
        var maxEdge = tier.maxEdge
        var maxEdgeOverride: Int?
        if let edge = try MCPArgumentParsing.optionalInt(args, "max_edge") {
            guard (ImageTranscoder.minimumEdge...ImageTranscoder.maximumEdge).contains(edge) else {
                throw MCPScreenRequestError.invalidArguments("'max_edge' must be between \(ImageTranscoder.minimumEdge) and \(ImageTranscoder.maximumEdge).")
            }
            maxEdge = edge
            maxEdgeOverride = edge
        }
        let tierLabel: String
        if maxEdgeOverride != nil {
            tierLabel = (tierArg != nil && maxEdge == tier.maxEdge) ? tier.rawValue : "custom"
        } else {
            tierLabel = tier.rawValue
        }

        var formatRaw = (try MCPArgumentParsing.optionalString(args, "format") ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        let outArg = try MCPArgumentParsing.optionalString(args, "out")
        if formatRaw.isEmpty, let out = outArg?.lowercased(), out.hasSuffix(".png") {
            formatRaw = "png"
        }
        let format: ImageOutputFormat
        switch formatRaw {
        case "", "jpeg", "jpg": format = .jpeg
        case "png": format = .png
        default:
            throw MCPScreenRequestError.invalidArguments("'format' must be 'jpeg' or 'png'.")
        }

        var quality = ImageComparer.defaultQuality
        if let value = try MCPArgumentParsing.optionalDouble(args, "quality") {
            guard (ImageTranscoder.minimumQuality...ImageTranscoder.maximumQuality).contains(value) else {
                throw MCPScreenRequestError.invalidArguments("'quality' must be between \(ImageTranscoder.minimumQuality) and \(ImageTranscoder.maximumQuality).")
            }
            quality = value
        }

        let output: URL
        if let out = outArg, !out.isEmpty {
            output = URL(fileURLWithPath: out)
        } else {
            let base = images[0].deletingPathExtension()
            output = base.deletingLastPathComponent()
                .appendingPathComponent(base.lastPathComponent + "-compare")
                .appendingPathExtension(format.fileExtension)
        }

        return MCPCompareRequest(
            images: images,
            output: output,
            mode: mode,
            columns: columns,
            maxEdge: maxEdge,
            tierLabel: tierLabel,
            format: format,
            quality: quality
        )
    }

    public static func perform(arguments args: [String: Any]) -> Result<JSONValue, MCPScreenRequestError> {
        do {
            let request = try makeRequest(arguments: args)
            let started = Date()
            let result: ImageCompareResult
            do {
                result = try ImageComparer.compare(
                    files: request.images,
                    output: request.output,
                    mode: request.mode,
                    columns: request.columns,
                    maxEdge: request.maxEdge,
                    format: request.format,
                    quality: request.quality,
                    tierLabel: request.tierLabel
                )
            } catch {
                throw MCPScreenRequestError.operationFailed("compare_images failed: \(error.localizedDescription)")
            }
            var pairs: [(String, JSONValue)] = [
                ("path", .string(result.path)),
                ("width", .number(Double(result.width))),
                ("height", .number(Double(result.height))),
                ("bytes", .number(Double(result.bytes))),
                ("format", .string(result.format.rawValue)),
                ("mode", .string(result.mode.rawValue)),
                ("image_count", .number(Double(result.imageCount))),
                ("tier", .string(result.tier)),
                ("quality", .number((request.quality * 100).rounded() / 100)),
                ("duration_ms", .number(Double(Int((Date().timeIntervalSince(started) * 1000).rounded())))),
            ]
            if let edge = result.maxEdge { pairs.append(("max_edge", .number(Double(edge)))) }
            if !result.comparisons.isEmpty {
                pairs.append(("comparisons", comparisonsJSON(result.comparisons)))
            }
            return .success(.object(Dictionary(uniqueKeysWithValues: pairs)))
        } catch let error as MCPScreenRequestError {
            return .failure(error)
        } catch {
            return .failure(.operationFailed(error.localizedDescription))
        }
    }

    static func comparisonsJSON(_ comparisons: [ImageComparisonMetric]) -> JSONValue {
        .array(comparisons.map { metric in
            var object: [String: JSONValue] = [
                "baseline_index": .number(Double(metric.baselineIndex)),
                "candidate_index": .number(Double(metric.candidateIndex)),
                "changed_pixels": .number(Double(metric.changedPixels)),
                "total_pixels": .number(Double(metric.totalPixels)),
                "changed_ratio": .number((metric.changedRatio * 1_000_000).rounded() / 1_000_000),
            ]
            if let box = metric.boundingBox {
                object["bounding_box"] = .object([
                    "x": .number(Double(box.x)),
                    "y": .number(Double(box.y)),
                    "width": .number(Double(box.width)),
                    "height": .number(Double(box.height)),
                ])
            }
            return .object(object)
        })
    }
}

// MARK: - capture_sequence (repeat same region + compare)

public struct MCPCaptureSequenceRequest: Equatable, Sendable {
    public var screen: ScreenRequest
    public var count: Int
    public var intervalMs: Int
    public var mode: ImageCompareMode
    public var columns: Int?
    public var output: URL?
    public var maxEdge: Int?
    public var tierLabel: String
    public var format: ImageOutputFormat
    public var quality: Double
}

public enum MCPCaptureSequenceTool {
    public static let toolName = "capture_sequence"
    public static let defaultCount = 3
    public static let minimumCount = 2
    public static let maximumCount = 6
    public static let defaultIntervalMs = 500
    public static let maximumIntervalMs = 5000

    public static var tools: [[String: Any]] {
        [
            MCPArgumentParsing.tool(
                toolName,
                "Capture the same screen region several times (e.g. after UI interactions), then combine the captures into one comparison sheet. mode=diff (default) compares each capture with the first and highlights changed pixels; mode=grid tiles all captures. Returns captures[] plus the combined comparison image and metrics. Needs Screen Recording; call permissions first and skip this tool while screen_recording=false.",
                [
                    "x": MCPArgumentParsing.number("Left edge in screen points."),
                    "y": MCPArgumentParsing.number("Top edge in screen points."),
                    "width": MCPArgumentParsing.number("Width in points (> 0)."),
                    "height": MCPArgumentParsing.number("Height in points (> 0)."),
                    "count": MCPArgumentParsing.integer("Number of captures (2-6, default 3)."),
                    "interval_ms": MCPArgumentParsing.integer("Delay between captures in ms (0-5000, default 500)."),
                    "mode": MCPArgumentParsing.str("'diff' (default) or 'grid'."),
                    "out": MCPArgumentParsing.str("Comparison image output path (default: compare-<timestamp>.jpg beside the captures)."),
                    "columns": MCPArgumentParsing.integer("Grid columns 1-6 (grid mode only)."),
                    "tier": MCPArgumentParsing.str("'full'|'l'(1600,default)|'m'|'s'|'xs' long edge for captures and the sheet."),
                    "max_edge": MCPArgumentParsing.integer("Custom max long-edge px (64-6000); overrides tier."),
                    "format": MCPArgumentParsing.str("'jpeg' (default) or 'png'."),
                    "quality": MCPArgumentParsing.number("JPEG quality 0.1-1.0 (default 0.85)."),
                ], ["x", "y", "width", "height"]
            ),
        ]
    }

    public static func makeRequest(arguments args: [String: Any]) throws -> MCPCaptureSequenceRequest {
        guard let x = try MCPArgumentParsing.optionalDouble(args, "x"),
              let y = try MCPArgumentParsing.optionalDouble(args, "y"),
              let width = try MCPArgumentParsing.optionalDouble(args, "width"),
              let height = try MCPArgumentParsing.optionalDouble(args, "height"),
              width > 0, height > 0 else {
            throw MCPScreenRequestError.invalidArguments("'x', 'y', 'width' and 'height' (> 0) are required for capture_sequence.")
        }
        let count = try MCPArgumentParsing.optionalInt(args, "count") ?? defaultCount
        guard (minimumCount...maximumCount).contains(count) else {
            throw MCPScreenRequestError.invalidArguments("'count' must be between \(minimumCount) and \(maximumCount).")
        }
        let intervalMs = try MCPArgumentParsing.optionalInt(args, "interval_ms") ?? defaultIntervalMs
        guard (0...maximumIntervalMs).contains(intervalMs) else {
            throw MCPScreenRequestError.invalidArguments("'interval_ms' must be between 0 and \(maximumIntervalMs).")
        }
        let modeRaw = (try MCPArgumentParsing.optionalString(args, "mode") ?? "diff").lowercased()
        guard let mode = ImageCompareMode(rawValue: modeRaw) else {
            throw MCPScreenRequestError.invalidArguments("'mode' must be 'diff' or 'grid'.")
        }
        var columns: Int?
        if let value = try MCPArgumentParsing.optionalInt(args, "columns") {
            guard (1...6).contains(value) else {
                throw MCPScreenRequestError.invalidArguments("'columns' must be between 1 and 6.")
            }
            columns = value
        }

        let tierArg = try MCPArgumentParsing.optionalString(args, "tier")
        let tierRaw = (tierArg ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let tier: ImageSizeTier
        if tierRaw.isEmpty {
            tier = ImageComparer.defaultTier
        } else if let parsed = ImageSizeTier(rawValue: tierRaw) {
            tier = parsed
        } else {
            throw MCPScreenRequestError.invalidArguments("Unknown tier '\(tierRaw)'. Available: full, l, m, s, xs.")
        }
        var maxEdge = tier.maxEdge
        var maxEdgeOverride: Int?
        if let edge = try MCPArgumentParsing.optionalInt(args, "max_edge") {
            guard (ImageTranscoder.minimumEdge...ImageTranscoder.maximumEdge).contains(edge) else {
                throw MCPScreenRequestError.invalidArguments("'max_edge' must be between \(ImageTranscoder.minimumEdge) and \(ImageTranscoder.maximumEdge).")
            }
            maxEdge = edge
            maxEdgeOverride = edge
        }
        let tierLabel: String
        if maxEdgeOverride != nil {
            tierLabel = (tierArg != nil && maxEdge == tier.maxEdge) ? tier.rawValue : "custom"
        } else {
            tierLabel = tier.rawValue
        }

        let outArg = try MCPArgumentParsing.optionalString(args, "out")
        var formatRaw = (try MCPArgumentParsing.optionalString(args, "format") ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        if formatRaw.isEmpty, let out = outArg?.lowercased(), out.hasSuffix(".png") {
            formatRaw = "png"
        }
        let format: ImageOutputFormat
        switch formatRaw {
        case "", "jpeg", "jpg": format = .jpeg
        case "png": format = .png
        default:
            throw MCPScreenRequestError.invalidArguments("'format' must be 'jpeg' or 'png'.")
        }
        var quality = ImageComparer.defaultQuality
        if let value = try MCPArgumentParsing.optionalDouble(args, "quality") {
            guard (ImageTranscoder.minimumQuality...ImageTranscoder.maximumQuality).contains(value) else {
                throw MCPScreenRequestError.invalidArguments("'quality' must be between \(ImageTranscoder.minimumQuality) and \(ImageTranscoder.maximumQuality).")
            }
            quality = value
        }

        var screen = ScreenRequest(
            action: ScreenAction.captureRegion.rawValue,
            x: x, y: y, width: width, height: height
        )
        screen.tier = tier.rawValue
        screen.maxEdge = maxEdgeOverride
        screen.format = format.rawValue
        screen.quality = quality

        return MCPCaptureSequenceRequest(
            screen: screen,
            count: count,
            intervalMs: intervalMs,
            mode: mode,
            columns: columns,
            output: outArg.map { URL(fileURLWithPath: $0) },
            maxEdge: maxEdge,
            tierLabel: tierLabel,
            format: format,
            quality: quality
        )
    }

    public static func perform(
        arguments args: [String: Any],
        capture: (ScreenRequest) -> ScreenResult
    ) -> Result<JSONValue, MCPScreenRequestError> {
        do {
            let request = try makeRequest(arguments: args)
            let started = Date()
            var paths: [String] = []
            paths.reserveCapacity(request.count)
            for index in 0..<request.count {
                if index > 0, request.intervalMs > 0 {
                    Thread.sleep(forTimeInterval: Double(request.intervalMs) / 1000.0)
                }
                let result = capture(request.screen)
                guard result.ok else {
                    return .failure(.operationFailed(result.error ?? "Capture \(index + 1) failed."))
                }
                guard let path = result.data?.objectValue?["path"]?.stringValue else {
                    return .failure(.operationFailed("Capture \(index + 1) returned no file path."))
                }
                paths.append(path)
            }
            let files = paths.map { URL(fileURLWithPath: $0) }
            let output: URL
            if let explicit = request.output {
                output = explicit
            } else {
                let stamp = Int(Date().timeIntervalSince1970)
                let suffix = UUID().uuidString.prefix(6).lowercased()
                output = files[0].deletingLastPathComponent()
                    .appendingPathComponent("compare-\(stamp)-\(suffix).\(request.format.fileExtension)")
            }
            let comparison: ImageCompareResult
            do {
                comparison = try ImageComparer.compare(
                    files: files,
                    output: output,
                    mode: request.mode,
                    columns: request.columns,
                    maxEdge: request.maxEdge,
                    format: request.format,
                    quality: request.quality,
                    tierLabel: request.tierLabel
                )
            } catch {
                return .failure(.operationFailed("capture_sequence compare failed: \(error.localizedDescription)"))
            }

            var pairs: [(String, JSONValue)] = [
                ("path", .string(comparison.path)),
                ("width", .number(Double(comparison.width))),
                ("height", .number(Double(comparison.height))),
                ("bytes", .number(Double(comparison.bytes))),
                ("format", .string(comparison.format.rawValue)),
                ("mode", .string(comparison.mode.rawValue)),
                ("count", .number(Double(paths.count))),
                ("interval_ms", .number(Double(request.intervalMs))),
                ("captures", .array(paths.map { .string($0) })),
                ("tier", .string(comparison.tier)),
                ("quality", .number((request.quality * 100).rounded() / 100)),
                ("duration_ms", .number(Double(Int((Date().timeIntervalSince(started) * 1000).rounded())))),
            ]
            if let edge = comparison.maxEdge { pairs.append(("max_edge", .number(Double(edge)))) }
            if !comparison.comparisons.isEmpty {
                pairs.append(("comparisons", MCPCompareToolCatalog.comparisonsJSON(comparison.comparisons)))
            }
            return .success(.object(Dictionary(uniqueKeysWithValues: pairs)))
        } catch let error as MCPScreenRequestError {
            return .failure(error)
        } catch {
            return .failure(.operationFailed(error.localizedDescription))
        }
    }
}
