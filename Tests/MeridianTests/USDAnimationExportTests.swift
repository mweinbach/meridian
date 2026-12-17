import XCTest
@testable import Meridian

final class USDAnimationExportTests: XCTestCase {
    /// A pan sequence with a lit, recoloured crate, a blinking marker and a camera entity.
    private func scene() throws -> Game {
        let game = Game(seed: 3, terrain: false)
        try game.upsert(Entity(id: "Crate", position: D3(1, 0, 0)))
        var lamp = Entity(id: "Lamp", mesh: "sphere", position: D3(0, 2, 0))
        lamp.light = PointLight(position: .zero, intensity: 10, radius: 8, cone: SpotCone(direction: V3(0, -1, 0)))
        try game.upsert(lamp)
        try game.upsert(Entity(id: "Marker", position: D3(-2, 0, 0)))
        var cam = Entity(id: "Lens", position: D3(0, 1.5, 6))
        cam.camera = CameraRig(focalLength: 35, sensorHeightMM: 24, fStop: 2.8, focusDistance: 4, near: 0.05, far: 500)
        try game.upsert(cam)
        var cut = Cutscene(duration: 120, cameras: [CameraKey(tick: 0, position: D3(0, 2, 8)), CameraKey(tick: 120, position: D3(4, 2, 8))])
        cut.tracks = [
            PropertyTrack(target: .entity("Crate"), path: "position", keys: [(0, [1, 0, 0]), (120, [1, 3, 0])], interpolation: .linear),
            PropertyTrack(target: .entity("Crate"), path: "color", keys: [(0, [1, 1, 1]), (120, [1, 0, 0])], interpolation: .linear),
            PropertyTrack(target: .entity("Lamp"), path: "light.intensity", keys: [(0, [10]), (60, [40])], interpolation: .linear),
            PropertyTrack(target: .entity("Marker"), path: "hidden", keys: [(0, [0]), (30, [1]), (90, [0])], interpolation: .constant),
            PropertyTrack(target: .entity("Lens"), path: "camera.focalLength", keys: [(0, [35]), (120, [85])], interpolation: .linear)
        ]
        cut.shots = [Shot(name: "open", start: 0, end: 48), Shot(name: "close", start: 48, end: 120, camera: "Lens")]
        try game.setCutscene(cut, named: "Pan")
        return game
    }

    private func layer(_ game: Game, _ options: USDExportOptions) throws -> (USDLayer, String) {
        let text = try game.exportUSD(options).layer
        return (try USDParser.parse(Data(text.utf8)), text)
    }

    private func options(_ edit: (inout USDExportOptions) -> Void) -> USDExportOptions {
        var o = USDExportOptions()
        edit(&o)
        return o
    }

    func testCurveKeepsEndsOfLinesAndHeldSteps() {
        var line = USDCurve(tolerance: 1e-6)
        for t in 0...10 { line.add(t, [Double(t) * 0.5]) }
        XCTAssertEqual(line.finished.map(\.time), [0, 10])
        var still = USDCurve(tolerance: 1e-6)
        for t in 0...10 { still.add(t, [2]) }
        XCTAssertEqual(still.finished.map(\.time), [0])
        var step = USDCurve(tolerance: 1e-6)
        for t in 0...10 { step.add(t, [t < 5 ? 0 : 1]) }
        // The held value keeps its last frame, so USD's linear blend spans one frame
        // only; a value before the first sample is implied, so the lead-in drops.
        XCTAssertEqual(step.finished.map(\.time), [4, 5])
        var legacy = USDCurve(tolerance: nil)
        for t in 0...4 { legacy.add(t, [Double(t)]) }
        XCTAssertEqual(legacy.finished.count, 5)
    }

    func testShotRangeUsesTheRequestedRateAndIsDeterministic() throws {
        let game = try scene()
        let o = options { $0.sequence = "Pan"; $0.shot = "close"; $0.frameRate = 30; $0.cameras = true }
        let (stage, text) = try layer(game, o)
        // Ticks 48..<120 at 60 per second are frames 24...59 at 30, on the movie render's ticks.
        XCTAssertEqual(stage.metadata["timeCodesPerSecond"]?.number, 30)
        XCTAssertEqual(stage.metadata["framesPerSecond"]?.number, 30)
        XCTAssertEqual(stage.metadata["startTimeCode"]?.number, 24)
        XCTAssertEqual(stage.metadata["endTimeCode"]?.number, 59)
        XCTAssertEqual(try game.exportUSD(o).layer, text)
        XCTAssertEqual(game.tick, 0)
        let crate = try XCTUnwrap(stage.index["/World/Crate"]?.attributes["xformOp:transform"])
        // Straight motion reduces to its two ends.
        XCTAssertEqual(crate.samples.map(\.time), [24, 59])
        XCTAssertEqual(crate.samples.last?.value.items.last?.numbers[1] ?? 0, 3 * 118.0 / 120, accuracy: 1e-9)
    }

    func testCameraEntityExportsNoGeometryWithoutTheCamerasOption() throws {
        let (stage, _) = try layer(try scene(), options { $0.sequence = "Pan"; $0.frameRate = 30 })
        let lens = try XCTUnwrap(stage.index["/World/Lens"])
        XCTAssertEqual(lens.type, "Xform")
        XCTAssertTrue(lens.children.isEmpty, "the renderer never draws a camera entity, so the stage has no mesh for it")
    }

    func testCameraEntityLensIsInTenthsOfAStageUnit() throws {
        let game = try scene()
        let (stage, _) = try layer(game, options { $0.sequence = "Pan"; $0.frameRate = 30; $0.cameras = true; $0.aspect = 2 })
        let lens = try XCTUnwrap(stage.index["/World/Lens"])
        XCTAssertEqual(lens.type, "Camera")
        // The entity's placeholder cube is never drawn, and would enclose the lens.
        XCTAssertTrue(lens.children.isEmpty)
        let focal = try XCTUnwrap(lens.attributes["focalLength"])
        XCTAssertEqual(focal.samples.first?.value.number ?? 0, 0.35, accuracy: 1e-6)
        XCTAssertEqual(focal.samples.last?.value.number ?? 0, 0.35 + 0.5 * 118 / 120, accuracy: 1e-6)
        XCTAssertEqual(focal.samples.count, 2)
        XCTAssertEqual(lens.attributes["verticalAperture"]?.value?.number ?? 0, 0.24, accuracy: 1e-6)
        XCTAssertEqual(lens.attributes["horizontalAperture"]?.value?.number ?? 0, 0.48, accuracy: 1e-6)
        XCTAssertEqual(lens.attributes["fStop"]?.value?.number ?? 0, 2.8, accuracy: 1e-6)
        XCTAssertEqual(lens.attributes["focusDistance"]?.value?.number ?? 0, 4, accuracy: 1e-6)
        XCTAssertEqual(lens.attributes["clippingRange"]?.value?.numbers ?? [], [0.05, 500], accuracy: 1e-6)
        // The view camera follows the sequence keys in the same units.
        let view = try XCTUnwrap(stage.index["/World/Camera"])
        // Linear keys pan in a straight line until the second shot cuts to the lens.
        XCTAssertEqual(view.attributes["xformOp:transform"]?.samples.map(\.time), [0, 23, 24])
        XCTAssertLessThan(view.attributes["verticalAperture"]?.value?.number ?? 99, 1)
    }

    func testLightsVisibilityAndMaterialFactorsAreSampled() throws {
        let game = try scene()
        let (stage, _) = try layer(game, options { $0.sequence = "Pan"; $0.frameRate = 60 })
        let light = try XCTUnwrap(stage.index["/World/Lamp/Light"])
        XCTAssertEqual(light.attributes["inputs:intensity"]?.samples.map(\.time), [0, 60])
        XCTAssertNotNil(light.attributes["inputs:shaping:cone:angle"]?.value)
        let marker = try XCTUnwrap(stage.index["/World/Marker"]?.attributes["visibility"])
        XCTAssertEqual(marker.samples.map(\.time), [0, 30, 90])
        XCTAssertEqual(marker.samples.map { $0.value.text }, ["inherited", "invisible", "inherited"])
        let mesh = try XCTUnwrap(stage.index["/World/Crate/Geom0"])
        let bound = try XCTUnwrap(mesh.relationships["material:binding"]?.first)
        XCTAssertTrue(bound.hasSuffix("_animated"), bound)
        let surface = try XCTUnwrap(stage.index[bound + "/Surface"]?.attributes["inputs:diffuseColor"])
        XCTAssertEqual(surface.samples.count, 2)
        XCTAssertEqual(surface.samples.last?.value.numbers ?? [], [1, 1.0 / 120, 1.0 / 120], accuracy: 1e-6)
    }

    func testDefaultExportWritesNoNewAttributes() throws {
        let game = try scene()
        let (stage, text) = try layer(game, USDExportOptions())
        XCTAssertNil(stage.index["/World/Lens"]?.type == "Camera" ? stage.index["/World/Lens"] : nil)
        XCTAssertFalse(text.contains("fStop"))
        XCTAssertFalse(text.contains("SkelRoot"))
        XCTAssertFalse(text.contains("creaseIndices"))
        XCTAssertEqual(stage.index["/World/Camera"]?.attributes["verticalAperture"]?.value?.number, 24)
    }

    func testLoopExportSpansOneCycle() throws {
        let game = try scene()
        try game.setLoop(SceneLoop(duration: 40, tracks: [
            PropertyTrack(target: .entity("Marker"), path: "yaw", keys: [(0, [0]), (40, [Double.pi])])
        ]), named: "Spin")
        let (stage, _) = try layer(game, options { $0.loop = "Spin"; $0.frameRate = 30 })
        XCTAssertEqual(stage.metadata["startTimeCode"]?.number, 0)
        XCTAssertEqual(stage.metadata["endTimeCode"]?.number, 20)
        XCTAssertGreaterThan(stage.index["/World/Marker"]?.attributes["xformOp:transform"]?.samples.count ?? 0, 2)
    }

    func testInvalidRangesAreRefused() throws {
        let game = try scene()
        let bad: [(String, USDExportOptions)] = [
            ("shot", options { $0.shot = "close" }),
            ("missing shot", options { $0.sequence = "Pan"; $0.shot = "nope" }),
            ("fps", options { $0.frameRate = 0 }),
            ("fps with stride", options { $0.frameRate = 24; $0.stride = 2 }),
            ("tolerance", options { $0.tolerance = 2 }),
            ("order", options { $0.start = 10; $0.end = 5 }),
            ("loop with sequence", options { $0.loop = "x"; $0.sequence = "Pan" }),
            ("subdivision", options { $0.subdivision = true }),
            ("missing loop", options { $0.loop = "nope" })
        ]
        for (label, o) in bad { XCTAssertThrowsError(try game.exportUSD(o), label) }
    }
}

private func XCTAssertEqual(_ a: [Double], _ b: [Double], accuracy: Double, file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertEqual(a.count, b.count, file: file, line: line)
    for (x, y) in zip(a, b) { XCTAssertEqual(x, y, accuracy: accuracy, file: file, line: line) }
}
