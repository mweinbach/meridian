#if os(macOS)
import Meridian
import XCTest
@testable import MeridianStudio

final class AdaptiveAndLightLinkStudioTests: XCTestCase {
    func testViewportAdaptiveSettingsClampParseAndFormat() {
        var settings = ViewportRenderSettings()
        XCTAssertNil(settings.noiseThreshold)
        XCTAssertNil(settings.minSamples)

        XCTAssertNil(ViewportRenderSettings.parseNoiseThreshold(""))
        XCTAssertNil(ViewportRenderSettings.parseNoiseThreshold("0"))
        XCTAssertNil(ViewportRenderSettings.parseNoiseThreshold("-0.1"))
        XCTAssertEqual(ViewportRenderSettings.parseNoiseThreshold("0.00001"), AdaptiveSampling.thresholdRange.lowerBound)
        XCTAssertEqual(ViewportRenderSettings.parseNoiseThreshold("2.5"), AdaptiveSampling.thresholdRange.upperBound)
        XCTAssertEqual(ViewportRenderSettings.parseNoiseThreshold("0.02"), 0.02)

        XCTAssertNil(ViewportRenderSettings.parseMinSamples("", samples: 32))
        XCTAssertEqual(ViewportRenderSettings.parseMinSamples("0", samples: 32), 1)
        XCTAssertEqual(ViewportRenderSettings.parseMinSamples("100", samples: 32), 32)
        XCTAssertEqual(ViewportRenderSettings.parseMinSamples("8", samples: 32), 8)

        settings.samples = 16
        settings.noiseThreshold = 0.05
        settings.minSamples = 64
        let clamped = settings.clamped()
        XCTAssertEqual(clamped.noiseThreshold, 0.05)
        XCTAssertEqual(clamped.minSamples, 16)

        settings.noiseThreshold = 0
        let cleared = settings.clamped()
        XCTAssertNil(cleared.noiseThreshold)
        XCTAssertNil(cleared.minSamples)
    }

    func testRenderDraftAdaptiveRoundTripAndAllPasses() throws {
        var draft = RenderDraft(folder: FileManager.default.temporaryDirectory)
        draft.output = .exr
        draft.renderer = .metalPath
        draft.samples = 64
        draft.noiseThreshold = 0.02
        draft.minSamples = 8
        draft.passes = Set(RenderPass.allCases)
        let item = draft.item()
        XCTAssertEqual(item.noiseThreshold, 0.02)
        XCTAssertEqual(item.minSamples, 8)
        XCTAssertEqual(item.passes?.count, RenderPass.allCases.count)
        XCTAssertNil(draft.problem)

        draft.minSamples = 128
        XCTAssertNotNil(draft.problem)

        draft.noiseThreshold = nil
        XCTAssertNil(draft.item().minSamples)
        XCTAssertNil(draft.problem)
    }

    @MainActor func testLightLinkingUndoRedoAnd32LimitRefusal() async throws {
        let editor = try Editor(url: nil, audioEnabled: false)
        try editor.newScene(.blank)
        try editor.game.upsert(Entity(id: "hero", mesh: "cube", position: D3(0, 0.5, -3)))
        try editor.game.setCollection(SceneCollection(name: "heroes", entities: ["hero"]))
        editor.choose(.entity("hero"))

        let linked = AreaLight(intensity: 20, includeCollections: ["heroes"])
        XCTAssertNil(editor.setAreaLight(linked))
        XCTAssertEqual(editor.game.entities["hero"]?.areaLight?.includeCollections, ["heroes"])
        editor.undo()
        XCTAssertNil(editor.game.entities["hero"]?.areaLight)
        editor.redo()
        XCTAssertEqual(editor.game.entities["hero"]?.areaLight?.includeCollections, ["heroes"])

        // Point light via Editor.environment & Editor.modifyLight.
        editor.environment { env in
            env.lights = [PointLight(position: D3(0, 3, 0), intensity: 15, excludeCollections: ["heroes"])]
        }
        XCTAssertEqual(editor.game.environment.lights.first?.excludeCollections, ["heroes"])
        editor.undo()
        XCTAssertTrue(editor.game.environment.lights.isEmpty)

        // Adding 32 environment linked lights while hero areaLight is linked (total 33) is refused.
        editor.message = nil
        editor.environment { env in
            env.lights = (0..<32).map { i in
                PointLight(position: D3(Double(i), 3, 0), intensity: 10, includeCollections: ["heroes"])
            }
        }
        XCTAssertTrue(editor.game.environment.lights.isEmpty)
        XCTAssertNotNil(editor.message)
    }
}
#endif
