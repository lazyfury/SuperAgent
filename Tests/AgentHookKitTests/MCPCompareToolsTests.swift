import AppCore
import CoreGraphics
import Foundation
import Testing
@testable import AgentHookKit

private func makeCompareTestImage(
    width: Int,
    height: Int,
    background: (CGFloat, CGFloat, CGFloat),
    block: CGRect? = nil
) -> CGImage {
    let context = CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: width * 4,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    context.setFillColor(CGColor(red: background.0, green: background.1, blue: background.2, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    if let block {
        context.setFillColor(CGColor(red: 0.95, green: 0.95, blue: 0.95, alpha: 1))
        context.fill(block)
    }
    return context.makeImage()!
}

private func writeComparePNG(_ image: CGImage, to url: URL) throws {
    let data = try #require(ImageTranscoder.encode(image, format: .png, quality: 1))
    try data.write(to: url)
}

private func makeCompareTempDir() throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("MCPCompareTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func mcpObject(_ data: Data?) -> [String: Any] {
    guard let data,
          let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
    return object
}

private func sendMCP(_ handler: SuperAgentMCPHandler, _ object: [String: Any]) -> [String: Any] {
    let data = try! JSONSerialization.data(withJSONObject: object)
    return mcpObject(handler.handle(line: data))
}

private func mcpInitialize(_ handler: SuperAgentMCPHandler) {
    _ = sendMCP(handler, [
        "jsonrpc": "2.0", "id": 1, "method": "initialize",
        "params": ["protocolVersion": "2025-06-18", "clientInfo": ["name": "test", "version": "1"]],
    ])
}

private func mcpStructured(_ response: [String: Any]) -> [String: Any] {
    (response["result"] as? [String: Any])?["structuredContent"] as? [String: Any] ?? [:]
}

private func mcpIsError(_ response: [String: Any]) -> Bool {
    (response["result"] as? [String: Any])?["isError"] as? Bool ?? false
}

struct MCPCompareToolTests {
    @Test func compareImagesDiffReturnsMetrics() throws {
        let dir = try makeCompareTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let baseline = dir.appendingPathComponent("base.png")
        let candidate = dir.appendingPathComponent("cand.png")
        try writeComparePNG(makeCompareTestImage(width: 100, height: 100, background: (0.1, 0.1, 0.1)), to: baseline)
        try writeComparePNG(
            makeCompareTestImage(
                width: 100, height: 100, background: (0.1, 0.1, 0.1),
                block: CGRect(x: 10, y: 70, width: 20, height: 20)
            ),
            to: candidate
        )
        let output = dir.appendingPathComponent("comparison.png")

        let result = MCPCompareToolCatalog.perform(arguments: [
            "images": [baseline.path, candidate.path],
            "mode": "diff",
            "format": "png",
            "out": output.path,
            "max_edge": 800,
        ])
        let value = try #require(try? result.get())
        let object = try #require(value.objectValue)
        #expect(object["path"]?.stringValue == output.path)
        #expect(object["mode"]?.stringValue == "diff")
        #expect(object["image_count"]?.numberValue == 2)
        #expect(object["format"]?.stringValue == "png")
        #expect(object["max_edge"]?.numberValue == 800)
        let comparisons = try #require(object["comparisons"]?.arrayValue)
        #expect(comparisons.count == 1)
        let metric = try #require(comparisons.first?.objectValue)
        #expect(metric["candidate_index"]?.numberValue == 1)
        #expect((metric["changed_pixels"]?.numberValue ?? 0) > 300)
        let box = try #require(metric["bounding_box"]?.objectValue)
        #expect(box["x"]?.numberValue == 10)
        #expect(box["width"]?.numberValue == 20)
        #expect(FileManager.default.fileExists(atPath: output.path))

        // Validation errors.
        if case .success = MCPCompareToolCatalog.perform(arguments: ["images": [baseline.path]]) {
            Issue.record("one image must be rejected")
        }
        if case .success = MCPCompareToolCatalog.perform(arguments: [
            "images": [baseline.path, candidate.path], "mode": "sideways",
        ]) {
            Issue.record("unknown mode must be rejected")
        }
        if case .success = MCPCompareToolCatalog.perform(arguments: [
            "images": [baseline.path, candidate.path], "columns": 9,
        ]) {
            Issue.record("columns 9 must be rejected")
        }
    }

    @Test func compareImagesGridWorksWithoutApp() throws {
        let dir = try makeCompareTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let first = dir.appendingPathComponent("a.png")
        let second = dir.appendingPathComponent("b.png")
        try writeComparePNG(makeCompareTestImage(width: 120, height: 80, background: (0.2, 0.3, 0.9)), to: first)
        try writeComparePNG(makeCompareTestImage(width: 120, height: 80, background: (0.9, 0.3, 0.2)), to: second)
        let result = MCPCompareToolCatalog.perform(arguments: [
            "images": [first.path, second.path],
            "format": "png",
        ])
        let value = try #require(try? result.get())
        let object = try #require(value.objectValue)
        #expect(object["mode"]?.stringValue == "grid")
        let defaultOutput = dir.appendingPathComponent("a-compare.png")
        #expect(object["path"]?.stringValue == defaultOutput.path)
        #expect(FileManager.default.fileExists(atPath: defaultOutput.path))
        #expect(object["comparisons"] == nil)
    }
}

struct MCPCaptureSequenceToolTests {
    @Test func repeatsRegionCaptureAndBuildsDiffSheet() throws {
        let dir = try makeCompareTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let baseline = makeCompareTestImage(width: 100, height: 100, background: (0.1, 0.1, 0.1))
        let changed = makeCompareTestImage(
            width: 100, height: 100, background: (0.1, 0.1, 0.1),
            block: CGRect(x: 10, y: 70, width: 20, height: 20)
        )
        var requests: [ScreenRequest] = []
        var call = 0
        let result = MCPCaptureSequenceTool.perform(arguments: [
            "x": 15, "y": 25, "width": 100, "height": 100,
            "count": 3, "interval_ms": 0, "mode": "diff", "format": "png",
        ], capture: { request in
            requests.append(request)
            call += 1
            let path = dir.appendingPathComponent("cap-\(call).png")
            try? writeComparePNG(call == 2 ? changed : baseline, to: path)
            return .success(.object(["path": .string(path.path)]))
        })
        let value = try #require(try? result.get())
        let object = try #require(value.objectValue)
        #expect(requests.count == 3)
        #expect(requests.allSatisfy {
            $0.action == "capture_region" && $0.x == 15 && $0.y == 25 && $0.width == 100 && $0.height == 100
        })
        #expect(requests.first?.tier == "l")
        #expect(requests.first?.format == "png")
        let captures = try #require(object["captures"]?.arrayValue)
        #expect(captures.count == 3)
        #expect(object["count"]?.numberValue == 3)
        #expect(object["mode"]?.stringValue == "diff")
        let comparisons = try #require(object["comparisons"]?.arrayValue)
        #expect(comparisons.count == 2)
        let firstMetric = try #require(comparisons[0].objectValue)
        let secondMetric = try #require(comparisons[1].objectValue)
        #expect((firstMetric["changed_pixels"]?.numberValue ?? 0) > 300)
        #expect(secondMetric["changed_pixels"]?.numberValue == 0)
        let outputPath = try #require(object["path"]?.stringValue)
        #expect(FileManager.default.fileExists(atPath: outputPath))
        #expect(URL(fileURLWithPath: outputPath).lastPathComponent.hasPrefix("compare-"))
    }

    @Test func validatesArgumentsAndPropagatesCaptureFailure() {
        let valid: [String: Any] = ["x": 0, "y": 0, "width": 50, "height": 50]
        func expectFailure(_ args: [String: Any]) {
            if case .success = MCPCaptureSequenceTool.perform(arguments: args, capture: { _ in
                ScreenResult.success(.object(["path": .string("/tmp/x.png")]))
            }) {
                Issue.record("arguments should be rejected: \(args)")
            }
        }
        expectFailure(["x": 0, "y": 0, "width": 50]) // missing height
        expectFailure(valid.merging(["count": 1]) { $1 })
        expectFailure(valid.merging(["interval_ms": 6000]) { $1 })
        expectFailure(valid.merging(["mode": "overlay"]) { $1 })
        expectFailure(valid.merging(["tier": "huge"]) { $1 })
        expectFailure(valid.merging(["format": "webp"]) { $1 })

        let failure = MCPCaptureSequenceTool.perform(arguments: valid, capture: { _ in
            ScreenResult.failure("Screen Recording permission is required.")
        })
        guard case .failure(let error) = failure else {
            Issue.record("capture failure must propagate")
            return
        }
        #expect(error.message.contains("Screen Recording permission"))
    }

    @Test func mcpHandlerRoutesPickSequenceAndCompare() throws {
        let dir = try makeCompareTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let baseline = makeCompareTestImage(width: 60, height: 40, background: (0.2, 0.2, 0.2))
        let changed = makeCompareTestImage(
            width: 60, height: 40, background: (0.2, 0.2, 0.2),
            block: CGRect(x: 5, y: 5, width: 15, height: 15)
        )
        let box = SequenceCaptureBox()
        let handler = SuperAgentMCPHandler(
            ask: { _ in HumanHelpClient.Result(error: "unused") },
            capture: { request in
                box.requests.append(request)
                if request.action == ScreenAction.pickRegion.rawValue {
                    return .success(.object([
                        "x": .number(100), "y": .number(120),
                        "width": .number(60), "height": .number(40),
                    ]))
                }
                if request.action == ScreenAction.captureRegion.rawValue {
                    box.captureIndex += 1
                    let path = dir.appendingPathComponent("mcpc-\(box.captureIndex).png")
                    try? writeComparePNG(box.captureIndex == 2 ? changed : baseline, to: path)
                    return .success(.object(["path": .string(path.path)]))
                }
                return .failure("unexpected action")
            },
            ocr: { _ in ScreenResult.success(.object([:])) }
        )
        mcpInitialize(handler)

        let picked = sendMCP(handler, [
            "jsonrpc": "2.0", "id": 2, "method": "tools/call",
            "params": ["name": "pick_region", "arguments": [:]],
        ])
        #expect(!mcpIsError(picked))
        #expect(box.requests.last?.action == "pick_region")
        #expect(mcpStructured(picked)["x"] as? Int == 100)
        #expect(mcpStructured(picked)["width"] as? Int == 60)

        let sequence = sendMCP(handler, [
            "jsonrpc": "2.0", "id": 3, "method": "tools/call",
            "params": [
                "name": "capture_sequence",
                "arguments": [
                    "x": 100, "y": 120, "width": 60, "height": 40,
                    "count": 2, "interval_ms": 0, "mode": "diff", "format": "png",
                ],
            ],
        ])
        #expect(!mcpIsError(sequence))
        let seqStructured = mcpStructured(sequence)
        let captures = try #require(seqStructured["captures"] as? [String])
        #expect(captures.count == 2)
        #expect((seqStructured["comparisons"] as? [[String: Any]])?.count == 1)
        #expect(FileManager.default.fileExists(atPath: seqStructured["path"] as? String ?? ""))

        let compared = sendMCP(handler, [
            "jsonrpc": "2.0", "id": 4, "method": "tools/call",
            "params": [
                "name": "compare_images",
                "arguments": ["images": captures, "mode": "grid", "format": "png"],
            ],
        ])
        #expect(!mcpIsError(compared))
        let comparedStructured = mcpStructured(compared)
        #expect(comparedStructured["image_count"] as? Int == 2)
        #expect(FileManager.default.fileExists(atPath: comparedStructured["path"] as? String ?? ""))
    }

    @Test func captureSequenceIsGatedByScreenRecordingPermission() {
        let box = SequenceCaptureBox()
        let handler = SuperAgentMCPHandler(
            ask: { _ in HumanHelpClient.Result(error: "unused") },
            capture: { request in
                box.requests.append(request)
                if request.action == ScreenAction.permissions.rawValue {
                    return .success(.object(["screen_recording": .bool(false)]))
                }
                return .success(.object(["path": .string("/tmp/never.png")]))
            },
            ocr: { _ in ScreenResult.success(.object([:])) }
        )
        mcpInitialize(handler)
        _ = sendMCP(handler, [
            "jsonrpc": "2.0", "id": 5, "method": "tools/call",
            "params": ["name": "permissions", "arguments": [:]],
        ])
        let countAfterPermissions = box.requests.count
        let blocked = sendMCP(handler, [
            "jsonrpc": "2.0", "id": 6, "method": "tools/call",
            "params": [
                "name": "capture_sequence",
                "arguments": ["x": 0, "y": 0, "width": 10, "height": 10, "count": 2, "interval_ms": 0],
            ],
        ])
        #expect(mcpIsError(blocked))
        let structured = mcpStructured(blocked)
        #expect(structured["error_code"] as? String == "permission_unavailable")
        #expect((structured["disabled_tools"] as? [String])?.contains("capture_sequence") == true)
        #expect(box.requests.count == countAfterPermissions, "disabled sequence must be short-circuited")

        let tools = sendMCP(handler, ["jsonrpc": "2.0", "id": 7, "method": "tools/list"])
        let list = (tools["result"] as? [String: Any])?["tools"] as? [[String: Any]] ?? []
        let seqDescription = list.first(where: { ($0["name"] as? String) == "capture_sequence" })?["description"] as? String
        #expect(seqDescription?.contains("Currently UNAVAILABLE") == true)
        let pickDescription = list.first(where: { ($0["name"] as? String) == "pick_region" })?["description"] as? String
        #expect(pickDescription?.contains("Currently UNAVAILABLE") != true)
    }
}

private final class SequenceCaptureBox: @unchecked Sendable {
    var requests: [ScreenRequest] = []
    var captureIndex = 0
}
