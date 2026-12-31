import CoreGraphics
import CoreText
import Foundation
import ImageIO

/// How multiple images are combined into one comparison sheet.
public enum ImageCompareMode: String, Codable, Equatable, Sendable, CaseIterable {
    /// Tile all images into a labelled grid.
    case grid
    /// Compare each image against the first (baseline): [baseline, capture, diff].
    case diff
}

/// Integer pixel rectangle in a bitmap (top-left origin).
public struct PixelRect: Codable, Equatable, Sendable {
    public var x: Int
    public var y: Int
    public var width: Int
    public var height: Int

    public init(x: Int, y: Int, width: Int, height: Int) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }
}

/// Quantitative difference between the baseline and one candidate image.
public struct ImageComparisonMetric: Codable, Equatable, Sendable {
    public var baselineIndex: Int
    public var candidateIndex: Int
    public var changedPixels: Int
    public var totalPixels: Int
    public var changedRatio: Double
    /// Bounding box of changed pixels in baseline image pixels (top-left origin).
    public var boundingBox: PixelRect?

    public init(
        baselineIndex: Int,
        candidateIndex: Int,
        changedPixels: Int,
        totalPixels: Int,
        changedRatio: Double,
        boundingBox: PixelRect?
    ) {
        self.baselineIndex = baselineIndex
        self.candidateIndex = candidateIndex
        self.changedPixels = changedPixels
        self.totalPixels = totalPixels
        self.changedRatio = changedRatio
        self.boundingBox = boundingBox
    }
}

public struct ImageCompareResult: Codable, Equatable, Sendable {
    public var path: String
    public var width: Int
    public var height: Int
    public var bytes: Int
    public var format: ImageOutputFormat
    public var mode: ImageCompareMode
    public var imageCount: Int
    public var comparisons: [ImageComparisonMetric]
    public var tier: String
    public var maxEdge: Int?

    public init(
        path: String,
        width: Int,
        height: Int,
        bytes: Int,
        format: ImageOutputFormat,
        mode: ImageCompareMode,
        imageCount: Int,
        comparisons: [ImageComparisonMetric],
        tier: String,
        maxEdge: Int?
    ) {
        self.path = path
        self.width = width
        self.height = height
        self.bytes = bytes
        self.format = format
        self.mode = mode
        self.imageCount = imageCount
        self.comparisons = comparisons
        self.tier = tier
        self.maxEdge = maxEdge
    }
}

public enum ImageCompareError: Error, Equatable, Sendable, LocalizedError {
    case tooFewImages
    case tooManyImages
    case unreadableImage(String)
    case invalidColumns
    case composeFailed
    case encodeFailed
    case writeFailed(String)

    public var errorDescription: String? {
        switch self {
        case .tooFewImages:
            return "At least \(ImageComparer.minimumImages) images are required."
        case .tooManyImages:
            return "At most \(ImageComparer.maximumImages) images can be combined at once."
        case .unreadableImage(let path):
            return "Could not read image at \(path)."
        case .invalidColumns:
            return "'columns' must be between 1 and 6."
        case .composeFailed:
            return "Could not compose the comparison image."
        case .encodeFailed:
            return "Could not encode the comparison image."
        case .writeFailed(let path):
            return "Could not write the comparison image to \(path)."
        }
    }
}

/// Pure CoreGraphics/CoreText image composition + pixel diffing, shared by the
/// CLI and MCP `compare_images` / `capture_sequence` tools.
public enum ImageComparer {
    public static let minimumImages = 2
    public static let maximumImages = 12
    public static let defaultTier: ImageSizeTier = .l
    public static let defaultQuality = 0.85
    /// Per-channel delta (0–255) above which a pixel is counted as changed.
    public static let diffThreshold = 24
    public static let maxCellWidth: CGFloat = 520

    private static let background = CGColor(srgbRed: 0.08, green: 0.08, blue: 0.09, alpha: 1)
    private static let labelColor = CGColor(srgbRed: 0.92, green: 0.92, blue: 0.95, alpha: 1)
    private static let diffColor: (UInt8, UInt8, UInt8) = (255, 41, 82)
    private static let margin: CGFloat = 12
    private static let gap: CGFloat = 10
    private static let labelHeight: CGFloat = 24
    private static let fontSize: CGFloat = 13

    // MARK: File entry point

    public static func compare(
        files: [URL],
        output: URL,
        mode: ImageCompareMode,
        columns: Int? = nil,
        maxEdge: Int?,
        format: ImageOutputFormat,
        quality: Double,
        tierLabel: String
    ) throws -> ImageCompareResult {
        guard files.count >= minimumImages else { throw ImageCompareError.tooFewImages }
        guard files.count <= maximumImages else { throw ImageCompareError.tooManyImages }
        if let columns, mode == .grid, !(1...6).contains(columns) {
            throw ImageCompareError.invalidColumns
        }
        var images: [CGImage] = []
        images.reserveCapacity(files.count)
        for file in files {
            guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
                throw ImageCompareError.unreadableImage(file.path)
            }
            images.append(image)
        }
        let labels = (0..<images.count).map { "Capture \($0 + 1)" }
        let composed = try compose(images: images, labels: labels, mode: mode, columns: columns)
        guard let finalImage = ImageTranscoder.scaledImage(composed.image, maxEdge: maxEdge) else {
            throw ImageCompareError.composeFailed
        }
        guard let data = ImageTranscoder.encode(finalImage, format: format, quality: quality) else {
            throw ImageCompareError.encodeFailed
        }
        do {
            try FileManager.default.createDirectory(
                at: output.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try data.write(to: output, options: .atomic)
        } catch {
            throw ImageCompareError.writeFailed(output.path)
        }
        return ImageCompareResult(
            path: output.path,
            width: finalImage.width,
            height: finalImage.height,
            bytes: data.count,
            format: format,
            mode: mode,
            imageCount: files.count,
            comparisons: composed.comparisons,
            tier: tierLabel,
            maxEdge: maxEdge
        )
    }

    // MARK: Composition

    public static func compose(
        images: [CGImage],
        labels: [String],
        mode: ImageCompareMode,
        columns: Int? = nil
    ) throws -> (image: CGImage, comparisons: [ImageComparisonMetric]) {
        guard images.count >= minimumImages else { throw ImageCompareError.tooFewImages }
        guard images.count <= maximumImages else { throw ImageCompareError.tooManyImages }
        switch mode {
        case .grid:
            return (try composeGrid(images: images, labels: labels, columns: columns), [])
        case .diff:
            return try composeDiff(images: images, labels: labels)
        }
    }

    private static func composeGrid(images: [CGImage], labels: [String], columns: Int?) throws -> CGImage {
        let count = images.count
        let cols = columns ?? (count <= 3 ? count : Int(ceil(sqrt(Double(count)))))
        let rows = Int(ceil(Double(count) / Double(cols)))
        let maxWidth = images.map { CGFloat($0.width) }.max() ?? 1
        let cellWidth = min(maxWidth, maxCellWidth)
        let sizes = images.map { scaledSize(width: $0.width, height: $0.height, fitWidth: cellWidth) }
        let cellHeight = sizes.map(\.height).max() ?? 1
        let totalWidth = Int((margin * 2 + CGFloat(cols) * cellWidth + CGFloat(cols - 1) * gap).rounded(.up))
        let totalHeight = Int((margin * 2 + CGFloat(rows) * (labelHeight + cellHeight) + CGFloat(rows - 1) * gap).rounded(.up))
        guard let context = makeContext(width: totalWidth, height: totalHeight) else {
            throw ImageCompareError.composeFailed
        }
        context.interpolationQuality = .high
        context.setFillColor(background)
        context.fill(CGRect(x: 0, y: 0, width: totalWidth, height: totalHeight))

        for (index, image) in images.enumerated() {
            let row = index / cols
            let col = index % cols
            let size = sizes[index]
            let cellX = margin + CGFloat(col) * (cellWidth + gap)
            let rowTopY = CGFloat(totalHeight) - margin - CGFloat(row) * (labelHeight + cellHeight + gap)
            drawLabel(
                labels.indices.contains(index) ? labels[index] : "Capture \(index + 1)",
                topLeft: CGPoint(x: cellX + 2, y: rowTopY),
                in: context
            )
            let imageY = rowTopY - labelHeight - cellHeight + (cellHeight - size.height) / 2
            context.draw(image, in: CGRect(x: cellX, y: imageY, width: size.width, height: size.height))
        }
        guard let image = context.makeImage() else { throw ImageCompareError.composeFailed }
        return image
    }

    private static func composeDiff(
        images: [CGImage],
        labels: [String]
    ) throws -> (image: CGImage, comparisons: [ImageComparisonMetric]) {
        let baseline = images[0]
        let panelWidth = min(CGFloat(baseline.width), maxCellWidth)
        let panelHeight = max(1, (panelWidth * CGFloat(baseline.height) / CGFloat(baseline.width)).rounded())
        let rows = images.count - 1
        let totalWidth = Int((margin * 2 + panelWidth * 3 + gap * 2).rounded(.up))
        let totalHeight = Int((margin * 2 + CGFloat(rows) * (labelHeight + panelHeight) + CGFloat(rows - 1) * gap).rounded(.up))
        guard let context = makeContext(width: totalWidth, height: totalHeight) else {
            throw ImageCompareError.composeFailed
        }
        context.interpolationQuality = .high
        context.setFillColor(background)
        context.fill(CGRect(x: 0, y: 0, width: totalWidth, height: totalHeight))

        var metrics: [ImageComparisonMetric] = []
        let baselineLabel = labels.indices.contains(0) ? labels[0] : "Capture 1"

        for candidateIndex in 1..<images.count {
            let row = candidateIndex - 1
            let normalized = normalizedImage(
                images[candidateIndex],
                width: baseline.width,
                height: baseline.height
            ) ?? images[candidateIndex]
            let diff = pixelDiff(baseline: baseline, candidate: normalized)
            metrics.append(ImageComparisonMetric(
                baselineIndex: 0,
                candidateIndex: candidateIndex,
                changedPixels: diff.changedPixels,
                totalPixels: diff.totalPixels,
                changedRatio: diff.changedRatio,
                boundingBox: diff.boundingBox
            ))

            let rowTopY = CGFloat(totalHeight) - margin - CGFloat(row) * (labelHeight + panelHeight + gap)
            let imageY = rowTopY - labelHeight - panelHeight
            let x0 = margin
            let x1 = margin + panelWidth + gap
            let x2 = margin + 2 * (panelWidth + gap)
            let candidateLabel = labels.indices.contains(candidateIndex) ? labels[candidateIndex] : "Capture \(candidateIndex + 1)"

            drawLabel("A · \(baselineLabel)", topLeft: CGPoint(x: x0 + 2, y: rowTopY), in: context)
            drawLabel("B · \(candidateLabel)", topLeft: CGPoint(x: x1 + 2, y: rowTopY), in: context)
            drawLabel(
                String(format: "Diff %d · %.2f%%", candidateIndex + 1, diff.changedRatio * 100),
                topLeft: CGPoint(x: x2 + 2, y: rowTopY),
                in: context
            )

            let panelSize = CGSize(width: panelWidth, height: panelHeight)
            context.draw(baseline, in: CGRect(origin: CGPoint(x: x0, y: imageY), size: panelSize))
            context.draw(normalized, in: CGRect(origin: CGPoint(x: x1, y: imageY), size: panelSize))
            context.draw(diff.image, in: CGRect(origin: CGPoint(x: x2, y: imageY), size: panelSize))
        }
        guard let image = context.makeImage() else { throw ImageCompareError.composeFailed }
        return (image, metrics)
    }

    // MARK: Pixel diff

    struct PixelDiffResult {
        let image: CGImage
        let changedPixels: Int
        let totalPixels: Int
        let changedRatio: Double
        let boundingBox: PixelRect?
    }

    static func pixelDiff(baseline: CGImage, candidate: CGImage) -> PixelDiffResult {
        let width = baseline.width
        let height = baseline.height
        let total = max(1, width * height)
        guard width > 0, height > 0,
              let baseBytes = rgbaBytes(of: baseline, width: width, height: height),
              let candidateBytes = rgbaBytes(of: candidate, width: width, height: height) else {
            let empty = makeContext(width: max(1, width), height: max(1, height))?.makeImage()
            return PixelDiffResult(
                image: empty ?? baseline,
                changedPixels: 0,
                totalPixels: total,
                changedRatio: 0,
                boundingBox: nil
            )
        }

        var diffBytes = [UInt8](repeating: 0, count: width * height * 4)
        var changed = 0
        var minX = width
        var minY = height
        var maxX = -1
        var maxY = -1
        let threshold = diffThreshold

        for row in 0..<height {
            let rowOffset = row * width * 4
            for col in 0..<width {
                let index = rowOffset + col * 4
                let dr = abs(Int(baseBytes[index]) - Int(candidateBytes[index]))
                let dg = abs(Int(baseBytes[index + 1]) - Int(candidateBytes[index + 1]))
                let db = abs(Int(baseBytes[index + 2]) - Int(candidateBytes[index + 2]))
                if max(dr, max(dg, db)) > threshold {
                    diffBytes[index] = diffColor.0
                    diffBytes[index + 1] = diffColor.1
                    diffBytes[index + 2] = diffColor.2
                    diffBytes[index + 3] = 255
                    changed += 1
                    if col < minX { minX = col }
                    if col > maxX { maxX = col }
                    if row < minY { minY = row }
                    if row > maxY { maxY = row }
                } else {
                    let luma = 0.299 * Double(baseBytes[index])
                        + 0.587 * Double(baseBytes[index + 1])
                        + 0.114 * Double(baseBytes[index + 2])
                    let dimmed = UInt8(max(0, min(255, Int((luma * 0.34).rounded()))))
                    diffBytes[index] = dimmed
                    diffBytes[index + 1] = dimmed
                    diffBytes[index + 2] = dimmed
                    diffBytes[index + 3] = 255
                }
            }
        }

        var diffImage = baseline
        diffBytes.withUnsafeMutableBytes { raw in
            guard let baseAddress = raw.baseAddress else { return }
            let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
            guard let context = CGContext(
                      data: baseAddress,
                      width: width,
                      height: height,
                      bitsPerComponent: 8,
                      bytesPerRow: width * 4,
                      space: space,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                  ) else { return }
            if let image = context.makeImage() {
                diffImage = image
            }
        }

        let box: PixelRect? = changed > 0
            ? PixelRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
            : nil
        return PixelDiffResult(
            image: diffImage,
            changedPixels: changed,
            totalPixels: total,
            changedRatio: Double(changed) / Double(total),
            boundingBox: box
        )
    }

    // MARK: Helpers

    private static func scaledSize(width: Int, height: Int, fitWidth: CGFloat) -> CGSize {
        guard width > 0, height > 0 else { return CGSize(width: 1, height: 1) }
        let targetWidth = min(CGFloat(width), fitWidth)
        let targetHeight = max(1, (CGFloat(height) * targetWidth / CGFloat(width)).rounded())
        return CGSize(width: max(1, targetWidth.rounded()), height: targetHeight)
    }

    private static func normalizedImage(_ image: CGImage, width: Int, height: Int) -> CGImage? {
        if image.width == width, image.height == height { return image }
        guard let context = makeContext(width: width, height: height) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }

    private static func makeContext(width: Int, height: Int) -> CGContext? {
        guard width > 0, height > 0 else { return nil }
        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        return CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
    }

    private static func rgbaBytes(of image: CGImage, width: Int, height: Int) -> [UInt8]? {
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let ok = bytes.withUnsafeMutableBytes { raw -> Bool in
            guard let baseAddress = raw.baseAddress,
                  let context = CGContext(
                      data: baseAddress,
                      width: width,
                      height: height,
                      bitsPerComponent: 8,
                      bytesPerRow: width * 4,
                      space: space,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                  ) else { return false }
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return ok ? bytes : nil
    }

    private static func drawLabel(_ text: String, topLeft: CGPoint, in context: CGContext) {
        let font = CTFontCreateWithName("Helvetica-Bold" as CFString, fontSize, nil)
        let attributes: [CFString: Any] = [
            kCTFontAttributeName: font,
            kCTForegroundColorAttributeName: labelColor,
        ]
        guard let attributed = CFAttributedStringCreate(nil, text as CFString, attributes as CFDictionary) else {
            return
        }
        let line = CTLineCreateWithAttributedString(attributed)
        context.textPosition = CGPoint(x: topLeft.x, y: topLeft.y - 17)
        CTLineDraw(line, context)
    }
}
