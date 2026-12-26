import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import AppCore

private func makeTestImage(width: Int, height: Int) -> CGImage {
    let context = CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    context.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width / 2, height: height / 2))
    return context.makeImage()!
}

struct ImageTranscoderTests {
    @Test func tierEdges() {
        #expect(ImageSizeTier.full.maxEdge == nil)
        #expect(ImageSizeTier.l.maxEdge == 1600)
        #expect(ImageSizeTier.m.maxEdge == 1280)
        #expect(ImageSizeTier.s.maxEdge == 1024)
        #expect(ImageSizeTier.xs.maxEdge == 800)
        #expect(ImageTranscoder.defaultTier == .m)
        #expect(ImageTranscoder.defaultQuality == 0.8)
    }

    @Test func fittedSizePreservesAspectAndCapsLongestEdge() {
        let fitted = ImageTranscoder.fittedSize(width: 2560, height: 1664, maxEdge: 1280)
        #expect(fitted.width == 1280)
        #expect(fitted.height == 832)
        // Already smaller: unchanged.
        let small = ImageTranscoder.fittedSize(width: 800, height: 520, maxEdge: 1280)
        #expect(small.width == 800)
        #expect(small.height == 520)
        // nil applies only the hard 6000px cap.
        let capped = ImageTranscoder.fittedSize(width: 9000, height: 3000, maxEdge: nil)
        #expect(capped.width == 6000)
        #expect(capped.height == 2000)
        // Never zero.
        let edge = ImageTranscoder.fittedSize(width: 1, height: 10_000, maxEdge: 64)
        #expect(edge.width == 1)
        #expect(edge.height == 64)
    }

    @Test func scalesAndEncodesJPEGAndPNG() throws {
        let image = makeTestImage(width: 400, height: 200)
        let scaled = try #require(ImageTranscoder.scaledImage(image, maxEdge: 200))
        #expect(scaled.width == 200)
        #expect(scaled.height == 100)

        let jpeg = try #require(ImageTranscoder.encode(scaled, format: .jpeg, quality: 0.8))
        let png = try #require(ImageTranscoder.encode(scaled, format: .png, quality: 0.8))
        #expect(jpeg.starts(with: [0xFF, 0xD8]))
        #expect(png.starts(with: [0x89, 0x50, 0x4E, 0x47]))
        #expect(ImageOutputFormat.jpeg.fileExtension == "jpg")
        #expect(ImageOutputFormat.png.fileExtension == "png")
    }

    @Test func resizeFileWritesExpectedSizeAndFormat() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("image-transcoder-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let source = makeTestImage(width: 1000, height: 500)
        let sourceData = try #require(ImageTranscoder.encode(source, format: .png, quality: 1))
        let input = directory.appendingPathComponent("input.png")
        try sourceData.write(to: input)

        let output = directory.appendingPathComponent("out.jpg")
        let result = try ImageTranscoder.resizeFile(
            input: input,
            output: output,
            maxEdge: 300,
            format: .jpeg,
            quality: 0.75,
            tierLabel: "custom"
        )
        #expect(result.width == 300)
        #expect(result.height == 150)
        #expect(result.bytes > 0)
        #expect(result.format == .jpeg)
        #expect(result.quality == 0.75)
        #expect(result.tier == "custom")
        #expect(result.maxEdge == 300)
        #expect(FileManager.default.fileExists(atPath: output.path))

        let encoded = try Data(contentsOf: output)
        #expect(encoded.count == result.bytes)
        let loadedSource = try #require(CGImageSourceCreateWithData(encoded as CFData, nil))
        let loaded = try #require(CGImageSourceCreateImageAtIndex(loadedSource, 0, nil))
        #expect(loaded.width == 300)
        #expect(loaded.height == 150)

        #expect(throws: ImageTranscodeError.self) {
            _ = try ImageTranscoder.resizeFile(
                input: directory.appendingPathComponent("missing.png"),
                output: output,
                maxEdge: 300,
                format: .jpeg,
                quality: 0.8,
                tierLabel: "m"
            )
        }
    }
}
