import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Named size tiers shared by screen capture and the image CLI helper.
/// Tiers are expressed as the maximum long-edge pixel size.
public enum ImageSizeTier: String, Codable, Equatable, Sendable, CaseIterable {
    case full
    case l
    case m
    case s
    case xs

    public var maxEdge: Int? {
        switch self {
        case .full: return nil
        case .l: return 1600
        case .m: return 1280
        case .s: return 1024
        case .xs: return 800
        }
    }
}

public enum ImageOutputFormat: String, Codable, Equatable, Sendable, CaseIterable {
    case jpeg
    case png

    public var fileExtension: String {
        switch self {
        case .jpeg: return "jpg"
        case .png: return "png"
        }
    }

    public var utType: UTType {
        switch self {
        case .jpeg: return .jpeg
        case .png: return .png
        }
    }

    public var label: String { rawValue }
}

public struct ImageResizeResult: Equatable, Sendable {
    public let path: String
    public let width: Int
    public let height: Int
    public let bytes: Int
    public let format: ImageOutputFormat
    public let quality: Double
    public let tier: String
    public let maxEdge: Int?

    public init(
        path: String,
        width: Int,
        height: Int,
        bytes: Int,
        format: ImageOutputFormat,
        quality: Double,
        tier: String,
        maxEdge: Int?
    ) {
        self.path = path
        self.width = width
        self.height = height
        self.bytes = bytes
        self.format = format
        self.quality = quality
        self.tier = tier
        self.maxEdge = maxEdge
    }
}

public enum ImageTranscodeError: Error, Equatable, Sendable, LocalizedError {
    case unreadableImage(String)
    case resizeFailed
    case encodeFailed
    case writeFailed(String)

    public var errorDescription: String? {
        switch self {
        case .unreadableImage(let path): return "Could not read image at \(path)."
        case .resizeFailed: return "Could not resize the image."
        case .encodeFailed: return "Could not encode the image."
        case .writeFailed(let path): return "Could not write the image to \(path)."
        }
    }
}

/// Pure CoreGraphics/ImageIO image scaling and encoding helpers, shared by
/// ScreenKit captures and the standalone `agenthelper image resize` command.
public enum ImageTranscoder {
    public static let defaultTier: ImageSizeTier = .m
    public static let defaultQuality = 0.8
    public static let minimumQuality = 0.1
    public static let maximumQuality = 1.0
    public static let minimumEdge = 64
    public static let maximumEdge = 6000

    /// Scales width/height to fit `maxEdge` on the long edge while preserving
    /// the aspect ratio. `nil` only applies the hard 6000px safety cap.
    public static func fittedSize(width: Int, height: Int, maxEdge: Int?) -> (width: Int, height: Int) {
        let sourceWidth = max(1, width)
        let sourceHeight = max(1, height)
        let cap = min(maxEdge ?? maximumEdge, maximumEdge)
        let longest = max(sourceWidth, sourceHeight)
        guard longest > cap else { return (sourceWidth, sourceHeight) }
        let factor = Double(cap) / Double(longest)
        return (
            max(1, Int((Double(sourceWidth) * factor).rounded())),
            max(1, Int((Double(sourceHeight) * factor).rounded()))
        )
    }

    /// Resamples `image` so its long edge is at most `maxEdge`.
    public static func scaledImage(_ image: CGImage, maxEdge: Int?) -> CGImage? {
        let target = fittedSize(width: image.width, height: image.height, maxEdge: maxEdge)
        if target.width == image.width, target.height == image.height { return image }
        guard let context = CGContext(
            data: nil,
            width: target.width,
            height: target.height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: target.width, height: target.height))
        return context.makeImage()
    }

    public static func encode(_ image: CGImage, format: ImageOutputFormat, quality: Double) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data,
            format.utType.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }
        var properties: [CFString: Any] = [:]
        if format == .jpeg {
            properties[kCGImageDestinationLossyCompressionQuality] = min(max(quality, 0), 1)
        }
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }

    /// Loads `input`, scales it according to `maxEdge`, and writes `output`.
    public static func resizeFile(
        input: URL,
        output: URL,
        maxEdge: Int?,
        format: ImageOutputFormat,
        quality: Double,
        tierLabel: String
    ) throws -> ImageResizeResult {
        guard let source = CGImageSourceCreateWithURL(input as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw ImageTranscodeError.unreadableImage(input.path)
        }
        guard let resized = scaledImage(image, maxEdge: maxEdge) else {
            throw ImageTranscodeError.resizeFailed
        }
        guard let data = encode(resized, format: format, quality: quality) else {
            throw ImageTranscodeError.encodeFailed
        }
        do {
            try FileManager.default.createDirectory(
                at: output.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try data.write(to: output, options: .atomic)
        } catch {
            throw ImageTranscodeError.writeFailed(output.path)
        }
        return ImageResizeResult(
            path: output.path,
            width: resized.width,
            height: resized.height,
            bytes: data.count,
            format: format,
            quality: quality,
            tier: tierLabel,
            maxEdge: maxEdge
        )
    }
}
