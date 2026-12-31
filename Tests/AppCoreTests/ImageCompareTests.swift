import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import AppCore

private func makeTestImage(
    width: Int,
    height: Int,
    background: (CGFloat, CGFloat, CGFloat),
    blocks: [(CGRect, (CGFloat, CGFloat, CGFloat))] = []
) -> CGImage {
    let space = CGColorSpaceCreateDeviceRGB()
    let context = CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: width * 4,
        space: space,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    context.setFillColor(CGColor(red: background.0, green: background.1, blue: background.2, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    for (rect, color) in blocks {
        context.setFillColor(CGColor(red: color.0, green: color.1, blue: color.2, alpha: 1))
        context.fill(rect)
    }
    return context.makeImage()!
}

private func writePNG(_ image: CGImage, to url: URL) throws {
    let data = try #require(ImageTranscoder.encode(image, format: .png, quality: 1))
    try data.write(to: url)
}

struct ImageCompareTests {
    private func tempDir() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("ImageCompareTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func gridCombinesImagesIntoOneSheet() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let first = dir.appendingPathComponent("a.png")
        let second = dir.appendingPathComponent("b.png")
        try writePNG(makeTestImage(width: 200, height: 100, background: (0.2, 0.4, 0.8)), to: first)
        try writePNG(makeTestImage(width: 200, height: 100, background: (0.8, 0.3, 0.2)), to: second)
        let output = dir.appendingPathComponent("sheet.png")

        let result = try ImageComparer.compare(
            files: [first, second],
            output: output,
            mode: .grid,
            columns: nil,
            maxEdge: 1600,
            format: .png,
            quality: 1,
            tierLabel: "custom"
        )
        #expect(result.mode == .grid)
        #expect(result.imageCount == 2)
        #expect(result.comparisons.isEmpty)
        #expect(result.width > 300)
        #expect(result.height > 100)
        #expect(result.bytes > 0)
        #expect(FileManager.default.fileExists(atPath: output.path))

        let source = try #require(CGImageSourceCreateWithURL(output as CFURL, nil))
        let sheet = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(sheet.width == result.width)
        #expect(sheet.height == result.height)

        // maxEdge caps the sheet's long edge.
        let capped = try ImageComparer.compare(
            files: [first, second],
            output: dir.appendingPathComponent("capped.png"),
            mode: .grid,
            columns: 2,
            maxEdge: 300,
            format: .png,
            quality: 1,
            tierLabel: "custom"
        )
        #expect(max(capped.width, capped.height) <= 300)
        #expect(capped.maxEdge == 300)
    }

    @Test func diffDetectsChangedPixelsAndBoundingBox() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let baselineURL = dir.appendingPathComponent("baseline.png")
        let candidateURL = dir.appendingPathComponent("candidate.png")
        let baseline = makeTestImage(width: 100, height: 100, background: (0.1, 0.1, 0.1))
        // 20x20 bright block near the top of the image.
        let candidate = makeTestImage(
            width: 100,
            height: 100,
            background: (0.1, 0.1, 0.1),
            blocks: [(CGRect(x: 10, y: 70, width: 20, height: 20), (0.95, 0.95, 0.95))]
        )
        try writePNG(baseline, to: baselineURL)
        try writePNG(candidate, to: candidateURL)
        let output = dir.appendingPathComponent("diff.png")

        let result = try ImageComparer.compare(
            files: [baselineURL, candidateURL],
            output: output,
            mode: .diff,
            columns: nil,
            maxEdge: nil,
            format: .png,
            quality: 1,
            tierLabel: "full"
        )
        #expect(result.mode == .diff)
        #expect(result.comparisons.count == 1)
        let metric = try #require(result.comparisons.first)
        #expect(metric.baselineIndex == 0)
        #expect(metric.candidateIndex == 1)
        #expect(metric.totalPixels == 10_000)
        #expect(metric.changedPixels >= 380 && metric.changedPixels <= 420, "changed=\(metric.changedPixels)")
        #expect(abs(metric.changedRatio - Double(metric.changedPixels) / 10_000) < 0.000001)
        let box = try #require(metric.boundingBox)
        #expect(box.x == 10)
        #expect(box.width == 20)
        #expect(box.height == 20)
        // y is reported in top-left origin pixel coordinates.
        #expect(box.y == 10, "bounding box y=\(box.y)")
        #expect(result.width > 300)
        #expect(result.height > 100)
        #expect(FileManager.default.fileExists(atPath: output.path))
    }

    @Test func identicalImagesHaveZeroDiffAndThreeImagesProduceTwoRows() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let image = makeTestImage(width: 80, height: 60, background: (0.3, 0.5, 0.7))
        let urls = (0..<3).map { index -> URL in
            let url = dir.appendingPathComponent("img\(index).png")
            try? writePNG(image, to: url)
            return url
        }
        // Identical pair: zero changes, nil bounding box.
        let single = try ImageComparer.compare(
            files: [urls[0], urls[1]],
            output: dir.appendingPathComponent("same.png"),
            mode: .diff,
            maxEdge: nil,
            format: .png,
            quality: 1,
            tierLabel: "full"
        )
        let zero = try #require(single.comparisons.first)
        #expect(zero.changedPixels == 0)
        #expect(zero.changedRatio == 0)
        #expect(zero.boundingBox == nil)

        // Three images in diff mode produce two comparison rows.
        let three = try ImageComparer.compare(
            files: urls,
            output: dir.appendingPathComponent("three.png"),
            mode: .diff,
            maxEdge: nil,
            format: .png,
            quality: 1,
            tierLabel: "full"
        )
        #expect(three.comparisons.count == 2)
        #expect(three.height > single.height)
        #expect(three.comparisons.map(\.candidateIndex) == [1, 2])
    }

    @Test func diffNormalizesDifferentSizedCandidates() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let baselineURL = dir.appendingPathComponent("base.png")
        let candidateURL = dir.appendingPathComponent("big.png")
        try writePNG(makeTestImage(width: 50, height: 50, background: (0, 0, 0)), to: baselineURL)
        try writePNG(
            makeTestImage(
                width: 100,
                height: 100,
                background: (0, 0, 0),
                blocks: [(CGRect(x: 0, y: 0, width: 50, height: 50), (1, 1, 1))]
            ),
            to: candidateURL
        )
        let result = try ImageComparer.compare(
            files: [baselineURL, candidateURL],
            output: dir.appendingPathComponent("sized.png"),
            mode: .diff,
            maxEdge: nil,
            format: .png,
            quality: 1,
            tierLabel: "full"
        )
        let metric = try #require(result.comparisons.first)
        #expect(metric.totalPixels == 2500)
        // The white bottom-left quadrant occupies a quarter of the normalized image.
        #expect(metric.changedPixels >= 600 && metric.changedPixels <= 650, "changed=\(metric.changedPixels)")
    }

    @Test func validationErrors() {
        let url = URL(fileURLWithPath: "/tmp/does-not-exist.png")
        #expect(throws: ImageCompareError.tooFewImages) {
            try ImageComparer.compare(
                files: [url], output: URL(fileURLWithPath: "/tmp/out.png"),
                mode: .grid, maxEdge: nil, format: .png, quality: 1, tierLabel: "full"
            )
        }
        #expect(throws: ImageCompareError.tooManyImages) {
            try ImageComparer.compare(
                files: Array(repeating: url, count: ImageComparer.maximumImages + 1),
                output: URL(fileURLWithPath: "/tmp/out.png"),
                mode: .grid, maxEdge: nil, format: .png, quality: 1, tierLabel: "full"
            )
        }
        #expect(throws: ImageCompareError.invalidColumns) {
            try ImageComparer.compare(
                files: [url, url], output: URL(fileURLWithPath: "/tmp/out.png"),
                mode: .grid, columns: 0, maxEdge: nil, format: .png, quality: 1, tierLabel: "full"
            )
        }
        #expect(throws: ImageCompareError.unreadableImage(url.path)) {
            try ImageComparer.compare(
                files: [url, url], output: URL(fileURLWithPath: "/tmp/out.png"),
                mode: .grid, maxEdge: nil, format: .png, quality: 1, tierLabel: "full"
            )
        }
    }

    @Test func screenRegionStoreRoundTrip() {
        let suite = "ImageCompareTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(ScreenRegionStore.load(from: defaults) == nil)
        let region = ScreenRegion(x: 12.5, y: 34, width: 400, height: 300)
        ScreenRegionStore.save(region, to: defaults)
        #expect(ScreenRegionStore.load(from: defaults) == region)
    }
}
