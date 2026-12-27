import Foundation
import XCTest
@testable import Meridian

final class CompositeGraphPreviewTests: XCTestCase {
    private var branches: CompositeStack {
        CompositeStack(graph: CompositeGraph(nodes: [
            .init(id: "out", kind: .blend, input: "a", foreground: "b", factor: "a"),
            .init(id: "b", kind: .blur, input: "a", radius: 2),
            .init(id: "a", kind: .transform, input: "src", x: 0.5),
            .init(id: "src", kind: .beauty),
            .init(id: "draft", kind: .image, path: "missing.exr")
        ], output: "out"))
    }

    func testRepeatedInputsReleaseOnLastEdgeAndIgnoreDisconnectedDrafts() throws {
        var plan = CompositeGraphLifetime(try XCTUnwrap(branches.graph).activeNodes)
        XCTAssertFalse(plan.consume("a"))
        XCTAssertFalse(plan.consume("a"))
        XCTAssertTrue(plan.consume("a"))
        XCTAssertEqual(plan.peakImages, 3)
        var bypass = branches
        bypass.graph?.nodes[0].foreground = "draft"
        bypass.graph?.nodes[0].opacity = 0
        let request = try RenderSettings(width: 15, height: 9, scale: 2)
        let live = try CompositeGraphPreview(stack: bypass, settings: request, metalAvailable: true,
                                             floatFiltering: false)
        XCTAssertEqual(live.backend, .metal)
        XCTAssertEqual(live.settings.renderWidth, 30)
        XCTAssertEqual(live.settings.width, 15)
        bypass.graph?.nodes[0].opacity = 1
        let unsupported = try CompositeGraphPreview(stack: bypass, settings: request, metalAvailable: true,
                                                    floatFiltering: false)
        guard case let .cpu(reason) = unsupported.backend else { return XCTFail("Missing explicit fallback") }
        XCTAssertTrue(reason.contains("draft"))
    }

    func testGridBudgetTracksResizeFanOutAndFourPanes() throws {
        let input = try RenderSettings(width: 1920, height: 1080, scale: 2, exposure: -1.25)
        let bytes = 64 * 1024 * 1024
        var previous = Int.max
        for views in [1, 4] {
            let plan = try CompositeGraphPreview(stack: branches, settings: input, metalAvailable: true,
                                                 budgetBytes: bytes, views: views)
            let frame = plan.settings
            XCTAssertEqual(plan.backend, .metal)
            XCTAssertEqual(frame.exposure, input.exposure)
            XCTAssertLessThanOrEqual(frame.renderWidth * frame.renderHeight * plan.bytesPerPixel * views, bytes)
            XCTAssertEqual(frame.renderAspect, input.renderAspect, accuracy: 0.01)
            XCTAssertLessThan(frame.renderWidth, previous)
            previous = frame.renderWidth
        }
        let strip = try RenderSettings(width: 1, height: 4096)
        let tiny = try CompositeGraphPreview(stack: branches, settings: strip, metalAvailable: true, budgetBytes: 1)
        XCTAssertEqual(tiny.settings.renderWidth * tiny.settings.renderHeight, 1)
        let restored = try CompositeGraphPreview(stack: branches, settings: try RenderSettings(width: 71, height: 23),
                                                 metalAvailable: true)
        XCTAssertEqual(restored.settings.renderWidth, 71)
        XCTAssertEqual(restored.settings.renderHeight, 23)
    }

    func testPortableFallbackShowsTheGraphAndPreservesExposure() throws {
        let settings = try RenderSettings(width: 3, height: 1, exposure: 2)
        var stack = branches
        stack.graph?.output = "a"
        let plan = try CompositeGraphPreview(stack: stack, settings: settings, metalAvailable: false)
        guard case let .cpu(reason) = plan.backend else { return XCTFail("CPU-only host selected Metal") }
        XCTAssertFalse(reason.isEmpty)
        let frame = HDRFrame(width: 3, height: 1, pixels: [1, 2, 3].map { V3(repeating: Float($0)) })
        let scene = Game(terrain: false).scene(aspect: 3, forRender: true)
        let result = try CompositeGraphPreview.portableFrame(stack: stack, beauty: frame, scene: scene,
                                                             settings: plan.settings, frameIndex: 0,
                                                             assetRoot: URL(fileURLWithPath: "/"))
        XCTAssertEqual(result.pixels.map(\.x), [0.5, 1.5, 2.5])
        XCTAssertEqual(plan.settings.exposure, 2)
        stack.graph?.output = "absent"
        XCTAssertThrowsError(try CompositeGraphPreview(stack: stack, settings: settings, metalAvailable: false))
    }
}
