#if os(macOS)
import MetalKit
import Meridian
import XCTest
@testable import MeridianStudio

final class GraphViewportTests: XCTestCase {
    @MainActor func testToggleQuadResizeAndProgressiveDecision() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("Metal device required") }
        let request = try RenderSettings(width: 2048, height: 1280, scale: 1.5, exposure: -0.5)
        let stack = CompositeStack(graph: .init(nodes: [
            .init(id: "src", kind: .beauty),
            .init(id: "blur", kind: .blur, input: "src", radius: 5)
        ], output: "blur"))
        var environment = Game(terrain: false).environment
        environment.grade = stack
        var config = ViewportRenderSettings(mode: .pathTrace, samples: 12)
        func preview(quad: Bool) throws -> GraphViewport? {
            let look = config.resolvedPresentation(shot: nil, environment: environment)
            return try GraphViewport(stack: look.grade, settings: request, device: device, quad: quad)
        }
        let single = try XCTUnwrap(preview(quad: false))
        XCTAssertNil(single.fallback)
        let decision = ViewportPathTraceDecision.decide(settings: config, playing: false,
                                                        hasEditMix: single.fallback != nil, interacting: false,
                                                        wasTracing: true, hasRenderer: true)
        guard case .trace = decision.action else { return XCTFail("GPU graph blocked path tracing") }
        XCTAssertFalse(decision.shouldResetHistory)
        let quad = try XCTUnwrap(preview(quad: true))
        XCTAssertLessThan(quad.settings.renderWidth, single.settings.renderWidth)
        XCTAssertEqual(quad.settings.exposure, single.settings.exposure)
        if device.hasUnifiedMemory { XCTAssertNil(quad.fallback) } else { XCTAssertNotNil(quad.fallback) }
        config.liveGrade = false
        XCTAssertNil(try preview(quad: false))
        XCTAssertNil(try preview(quad: true))
        config.liveGrade = true
        config.mode = .raster
        XCTAssertEqual(try preview(quad: false)?.settings.renderWidth, single.settings.renderWidth)
        environment.grade?.enabled = false
        XCTAssertNil(try preview(quad: false))
        XCTAssertNil(try GraphViewport(stack: .init(exposure: 1), settings: request, device: device))
    }
}
#endif
