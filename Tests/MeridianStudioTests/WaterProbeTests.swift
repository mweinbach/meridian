#if os(macOS)
import AppKit
import MetalKit
import Meridian
import XCTest
@testable import MeridianStudio

final class WaterProbeTests: XCTestCase {
    @MainActor func testWaterAimMarksOnlyTheViewportCenter() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Metal unavailable") }
        let editor = try Editor(url: nil)
        try editor.newScene(.blank)
        let stage = StageView(editor: editor, renderer: try AppleRenderer())
        defer { stage.stop() }
        let size = CGSize(width: 240, height: 144)
        stage.frame = CGRect(origin: .zero, size: size)
        stage.layoutSubtreeIfNeeded()
        let view = try XCTUnwrap(stage.subviews.compactMap { $0 as? MTKView }.first)
        view.drawableSize = size
        func capture(_ visible: Bool) throws -> NSBitmapImageRep {
            stage.waterAim = visible
            let image = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 240, pixelsHigh: 144,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 32))
            try stage.composite(in: stage, bitmap: image)
            return image
        }
        let plain = try capture(false), marked = try capture(true), restored = try capture(false)
        var changed = 0
        for y in 56..<88 {
            for x in 104..<136 {
                let reference = plain.colorAt(x: x, y: y)
                XCTAssertEqual(reference, restored.colorAt(x: x, y: y))
                if reference != marked.colorAt(x: x, y: y) {
                    changed += 1
                    let radius = hypot(Double(x)-119.5, Double(y)-71.5)
                    XCTAssertGreaterThan(radius, 2)
                    XCTAssertLessThan(radius, 8)
                }
            }
        }
        XCTAssertGreaterThan(changed, 32)
        XCTAssertFalse(editor.canUndo)
    }

    @MainActor func testMeshProbeIsReadOnlyAndPlacementIsOneEdit() throws {
        let editor = try Editor(url: nil)
        try editor.newScene(.blank)
        let game = editor.game, x = 1_000_000_000.25
        game.camera = Camera(position: D3(x, 1, 3))
        game.environment.ocean = Ocean(direction: V2(-2, 3))
        try game.upsert(Entity(id: "Pile", position: D3(x, 1, -12), scale: V3(2, 4, 2), surface: .wood))
        let original = try game.save()
        XCTAssertTrue(try XCTUnwrap(editor.probeWaterInView()).contains("Pile · wood"))
        XCTAssertEqual(try game.save(), original)
        XCTAssertFalse(editor.canUndo)
        editor.addBreakerInView()
        let wave = try XCTUnwrap(game.environment.ocean?.breakers?.first)
        XCTAssertEqual(wave.center, SIMD2(x, -11))
        XCTAssertEqual(wave.direction, V2(-2, 3))
        XCTAssertEqual(wave.firstTick, 120)
        editor.undo()
        XCTAssertEqual(try game.save(), original)
        editor.redo()
        XCTAssertEqual(game.environment.ocean?.breakers, [wave])
    }

    @MainActor func testCenterFindsVisibleLandOpenWaterAndSkyFallback() throws {
        let editor = try Editor(url: nil)
        try editor.newScene(.terrain)
        let game = editor.game
        game.camera = Camera(position: D3(0, 4, 4), pitch: -.pi/4, far: 64)
        game.environment.ocean = Ocean(height: 0)
        try game.sculpt(TerrainEdit(center: .zero, radius: 25, mode: .flatten, value: 1))
        try game.upsert(Entity(id: "Buried", position: D3(0, 0.25, 0.25), scale: V3(repeating: 0.1)))
        let land = try XCTUnwrap(editor.waterTarget())
        XCTAssertEqual(land.label, "Terrain")
        XCTAssertEqual(land.point.z, 1, accuracy: 0.01)
        game.environment.ocean?.level = 2
        let water = try XCTUnwrap(editor.waterTarget())
        XCTAssertEqual(water.label, "Open water")
        XCTAssertEqual(water.point.z, 2, accuracy: 0.001)
        game.camera.pitch = 0
        game.camera.far = 8
        XCTAssertEqual(try XCTUnwrap(editor.waterTarget()).point, D3(0, 4, -2))
    }

    @MainActor func testProbeReadsTheReturnCurrentWithoutChangingPlayback() throws {
        let editor = try Editor(url:nil)
        try editor.newScene(.blank)
        let game = editor.game
        let wave = Ocean.Breaker(center:.zero,direction:V2(0,1),width:2.35,height:1.32,
                                 firstTick:91,duration:0.91,seed:401)
        game.camera = Camera(position:D3(0,2,1.53),pitch:-.pi/2)
        game.environment.ocean = Ocean(height:0,breakers:[wave])
        try game.upsert(Entity(id:"Sill",position:D3(0,0.49,0.3),scale:V3(2.66,0.24,1.98)))
        XCTAssertFalse(try XCTUnwrap(editor.probeWaterInView()).contains("Return foam"))
        game.step(ticks:212)
        let before = try game.save()
        let result = try XCTUnwrap(editor.probeWaterInView())
        XCTAssertTrue(result.contains("Return foam"),result)
        XCTAssertEqual(try game.save(),before)
        XCTAssertFalse(editor.canUndo)
    }

    @MainActor func testProbeSeparatesHitMaterialFromOvertoppedSurfaceBelow() throws {
        let editor = try Editor(url: nil)
        try editor.newScene(.blank)
        let game = editor.game
        let wave = Ocean.Breaker(center: .zero, direction: V2(0, 1), width: 3.1, height: 1.6,
                                 firstTick: 0, duration: 1.48, seed: 804)
        game.camera = Camera(position: D3(0, 4, 0), pitch: -.pi/2)
        game.environment.ocean = Ocean(height: 0, breakers: [wave])
        try game.upsert(Entity(id: "Rock", position: D3(0, 0.26, 0), scale: V3(12, 0.2, 12), surface: .stone))
        try game.upsert(Entity(id: "Deck", position: D3(0, 2, 0), scale: V3(2, 0.2, 3), surface: .wood))
        game.step(ticks: 75)
        let probe = try XCTUnwrap(editor.probeWaterInView())
        XCTAssertTrue(probe.contains("Deck · wood"), probe)
        XCTAssertTrue(probe.contains("film on Rock · stone"), probe)
        XCTAssertEqual(game.tick, 75)
        XCTAssertFalse(editor.canUndo)
    }

    @MainActor func testPausedViewportInspectsTheClickedSurfaceAndDropsStaleReadings() async throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Metal unavailable") }
        let editor = try Editor(url:nil,audioEnabled:false)
        try editor.newScene(.blank)
        editor.game.camera = Camera(position:D3(0,3,0),pitch:-.pi/2,fovY:0.8)
        editor.game.environment.ocean = Ocean(height:0.08,windSpeed:7)
        try editor.game.upsert(Entity(id:"Pier",position:D3(0,0,0),scale:V3(0.51,1,0.51),surface:.wood))
        editor.toggleDirector()
        editor.newSequence("Foreshore")
        let stage = StageView(editor:editor,renderer:try AppleRenderer())
        defer { stage.stop() }
        stage.frame = CGRect(x:0,y:0,width:640,height:360)
        stage.layoutSubtreeIfNeeded()
        let metal = try XCTUnwrap(stage.subviews.compactMap { $0 as? MTKView }.first)
        metal.drawableSize = stage.bounds.size
        editor.previewSequence(at:26,paused:true)
        stage.inspectWater(at:V2(320,180))
        XCTAssertNil(stage.waterReading)
        await editor.sequenceSeek?.value
        XCTAssertTrue(editor.canProbeSequence)
        editor.stats = "Previous frame"
        let (capture,settings) = try stage.prepareCapture()
        let count = capture.visibleDraws(aspect:settings.renderAspect).reduce(0) { $0+$1.mesh.indices.count/3 }
        XCTAssertTrue(editor.stats.hasPrefix("\(count.formatted()) tris"))
        XCTAssertFalse(editor.stats.contains("FPS"))
        let paused = try editor.game.save()
        stage.inspectWater(at:V2(320,180))
        XCTAssertTrue(try XCTUnwrap(stage.waterReading).text.contains("Pier · wood"))
        stage.inspectWater(at:V2(570,180))
        XCTAssertTrue(try XCTUnwrap(stage.waterReading).text.contains("Open water"))
        XCTAssertEqual(stage.waterReading?.uv,V2(570.0/640,0.5))
        editor.addBreakerInView()
        XCTAssertEqual(try editor.game.save(),paused)
        editor.previewSequence(at:11,paused:true)
        XCTAssertNil(stage.waterReading)
        await editor.sequenceSeek?.value
        stage.inspectWater(at:V2(320,180))
        XCTAssertTrue(try XCTUnwrap(stage.waterReading).text.contains("tick 11"))
        editor.playOrPauseSequence()
        XCTAssertNil(stage.waterReading)
        XCTAssertFalse(editor.canProbeSequence)
        editor.togglePlay()
    }
}
#endif
