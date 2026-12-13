import Foundation
import XCTest
@testable import Meridian

final class CameraRollTests: XCTestCase {
    func testRollTurnsTheViewAboutItsAxisAndLevelCamerasSaveUnchanged() throws {
        let level = Camera(position: D3(1, 2, 3), yaw: 0.4, pitch: -0.2)
        var rolled = level
        rolled.roll = .pi / 2
        XCTAssertEqual(rolled.forward, level.forward, "roll keeps the view axis")
        XCTAssertLessThan(length(rolled.right - level.up), 1e-5, "a quarter turn counter-clockwise puts right where up was")
        XCTAssertLessThan(length(rolled.up + level.right), 1e-5)
        XCTAssertEqual(dot(rolled.right, rolled.up), 0, accuracy: 1e-6)
        rolled.roll = .nan
        XCTAssertFalse(rolled.isValid)

        let json = String(decoding: try JSONEncoder().encode(level), as: UTF8.self)
        XCTAssertFalse(json.contains("roll"), "a level camera encodes exactly as before")
        XCTAssertEqual(try JSONDecoder().decode(Camera.self, from: Data(json.utf8)), level)
    }

    func testCameraEntitiesPresentTheirRollAndSequenceKeysStayLevel() throws {
        let game = try ShotTests.staged()
        var rig = try XCTUnwrap(game.entities["cam A"])
        rig.yaw = 0.3
        rig.pitch = -0.1
        rig.roll = 0.25
        try game.upsert(rig)
        let view = try XCTUnwrap(game.cameraView("cam A"))
        XCTAssertEqual(try XCTUnwrap(view.roll), 0.25, accuracy: 1e-5)
        XCTAssertEqual(view.yaw, 0.3, accuracy: 1e-5)
        XCTAssertEqual(view.pitch, -0.1, accuracy: 1e-5)

        // The free camera may carry roll from looking through; sequence keys never inherit it.
        game.camera = view
        let wide = try game.posed(sequence: "scene", at: 10).viewCamera
        XCTAssertNil(wide.roll)
        XCTAssertEqual(try XCTUnwrap(try game.posed(sequence: "scene", at: 80).viewCamera.roll), 0.25, accuracy: 1e-5)

        // A rolled view renders: the software rasterizer uses the rolled basis.
        let settings = try RenderSettings(width: 32, height: 18)
        XCTAssertNoThrow(SoftwareRenderer().render(game.scene(from: view, aspect: settings.renderAspect), settings: settings))
    }

    func testPlacingAParentedCameraRoundTripsThroughItsRig() throws {
        let game = try ShotTests.staged()
        var dolly = Entity(id: "dolly", position: D3(2, 0, -1), scale: V3(2, 2, 2))
        dolly.yaw = 0.7
        dolly.roll = 0.1
        try game.upsert(dolly)
        try game.reparent("cam A", to: "dolly")
        var eye = Camera(position: D3(-1, 3, 4), yaw: -0.5, pitch: 0.2)
        eye.roll = 0.15
        let placed = try game.placingCamera("cam A", at: eye)
        XCTAssertEqual(placed.parent, "dolly")
        XCTAssertEqual(placed.scale, game.entities["cam A"]!.scale, "placement keeps the local scale")
        try game.upsert(placed)
        let view = try XCTUnwrap(game.cameraView("cam A"))
        XCTAssertLessThan((view.position - eye.position).norm, 1e-4)
        XCTAssertLessThan(length(view.forward - eye.forward), 1e-4)
        XCTAssertLessThan(length(view.up - eye.up), 1e-4)
        XCTAssertThrowsError(try game.placingCamera("prop", at: eye), "only camera entities are placed")
    }

    func testMovesKeyParentedCamerasInTheirRigsFrame() throws {
        let game = try ShotTests.staged()
        var rig = Entity(id: "rig", position: D3(0, 0, 0))
        rig.yaw = 0.5
        try game.upsert(rig)
        try game.reparent("cam A", to: "rig")
        var sequence = try XCTUnwrap(game.cutscenes["scene"])
        // The rig itself travels, so the camera's world path is not its local path.
        sequence.tracks = [PropertyTrack(target: .entity("rig"), path: "position", keys: [(60, [0, 0, 0]), (100, [4, 0, 0])])]
        try game.setCutscene(sequence, named: "scene")
        let start = try XCTUnwrap(try game.posed(sequence: "scene", at: 60).cameraView("cam A"))
        var dolly = CameraMove(kind: .dolly, from: 60, to: 100)
        dolly.distance = 2
        let result = try game.applyCameraMove(dolly, in: "scene")
        XCTAssertEqual(result.camera, "cam A")
        XCTAssertEqual(result.paths, ["position"])
        let end = try XCTUnwrap(try game.posed(sequence: "scene", at: 100).cameraView("cam A"))
        XCTAssertLessThan((end.position - (start.position + D3(start.forward) * 2)).norm, 1e-4,
                          "the world path is the dolly even though the rig moved underneath")

        var look = CameraMove(kind: .lookAt, from: 60, to: 100)
        look.target = "prop"
        let aimed = try game.applyCameraMove(look, in: "scene")
        XCTAssertEqual(aimed.paths, ["pitch", "yaw"], "a level rig needs no roll keys")
        let framed = try XCTUnwrap(try game.posed(sequence: "scene", at: 100).cameraView("cam A"))
        let toward = game.entities["prop"]!.position - framed.position
        XCTAssertGreaterThan((D3(framed.forward) * (toward * (1 / toward.norm))).sum(), 0.999)
    }
}
