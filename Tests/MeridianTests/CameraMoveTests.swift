import Foundation
import XCTest
@testable import Meridian

final class CameraMoveTests: XCTestCase {
    private func track(_ game: Game, _ target: AnimationTarget, _ path: String) throws -> PropertyTrack {
        try XCTUnwrap(game.cutscenes["scene"]?.tracks?.first { $0.target == target && $0.path == path }, path)
    }

    private func view(_ game: Game, at tick: Int, shot: String? = nil) throws -> Camera {
        try game.posed(sequence: "scene", at: tick, shot: shot).viewCamera
    }

    func testDollyCraneAndOrbitBakeOrdinaryKeysOnCameraEntities() throws {
        let game = try ShotTests.staged()
        let start = try XCTUnwrap(game.cameraView("cam A"))
        var dolly = CameraMove(kind: .dolly, from: 60, to: 100)
        dolly.distance = 2
        let result = try game.applyCameraMove(dolly, in: "scene")
        XCTAssertEqual(result, CameraMoveResult(camera: "cam A", paths: ["position"], keys: 11), "the shot at from supplies the camera")
        let position = try track(game, .entity("cam A"), "position")
        XCTAssertEqual(position.channels[0].keys.first?.interpolation, .bezier)
        let end = try view(game, at: 100)
        XCTAssertLessThan((end.position - (start.position + D3(start.forward) * 2)).norm, 1e-6)
        XCTAssertEqual(end.yaw, start.yaw, accuracy: 1e-6)
        XCTAssertLessThan((try view(game, at: 60).position - start.position).norm, 1e-9)
        XCTAssertEqual(game.entities["cam A"]?.position, start.position, "moves key tracks, never the saved pose")

        var crane = CameraMove(kind: .crane, from: 100, to: 119)
        crane.height = 1
        crane.target = "prop"
        try game.applyCameraMove(crane, in: "scene")
        let top = try view(game, at: 119)
        XCTAssertEqual(top.position.y, end.position.y + 1, accuracy: 1e-6)
        let aim = D3(top.forward), toward = game.entities["prop"]!.position - top.position
        XCTAssertGreaterThan((aim * (toward * (1 / toward.norm))).sum(), 0.9999)

        // Orbiting the legacy camera about the hero keeps its distance.
        var orbit = CameraMove(kind: .orbit, from: 0, to: 59)
        orbit.target = "hero"
        orbit.degrees = 90
        try game.applyCameraMove(orbit, in: "scene")
        XCTAssertNotNil(try track(game, .camera, "yaw"))
        let first = try view(game, at: 0), last = try view(game, at: 59)
        let hero = game.entities["hero"]!.position
        XCTAssertEqual((first.position - hero).norm, (last.position - hero).norm, accuracy: 1e-6)
        XCTAssertEqual(last.position.y, first.position.y, accuracy: 1e-9)

        var bad = CameraMove(kind: .orbit, from: 10, to: 5)
        XCTAssertNotNil(bad.problem)
        bad = CameraMove(kind: .dolly, from: 0, to: 500)
        bad.distance = 1
        XCTAssertThrowsError(try game.applyCameraMove(bad, in: "scene"))
        bad = CameraMove(kind: .follow, from: 0, to: 10)
        XCTAssertThrowsError(try game.applyCameraMove(bad, in: "scene"), "follow needs a target")
    }

    func testShakeIsSeededAndFollowAndFocusPullTrackTheSubject() throws {
        func shaken(_ seed: UInt64) throws -> PropertyTrack {
            let game = try ShotTests.staged()
            var shake = CameraMove(kind: .shake, from: 0, to: 59)
            shake.amplitude = 2
            shake.seed = seed
            try game.applyCameraMove(shake, in: "scene")
            return try track(game, .camera, "yaw")
        }
        XCTAssertEqual(try shaken(7), try shaken(7))
        XCTAssertNotEqual(try shaken(7), try shaken(8))
        for key in try shaken(7).channels[0].keys { XCTAssertLessThanOrEqual(abs(key.value), 2 * .pi / 180 + 1e-6) }
        for x in stride(from: 0.0, to: 40, by: 0.37) {
            XCTAssertLessThanOrEqual(abs(CameraMove.noise(3, axis: 0, at: x)), 1)
        }

        let game = try ShotTests.staged()
        var follow = CameraMove(kind: .follow, from: 0, to: 59)
        follow.target = "hero"
        follow.damping = 0.25
        try game.applyCameraMove(follow, in: "scene")
        let moved = try game.posed(sequence: "scene", at: 59)
        let lag = moved.viewCamera.position - (moved.presentedEntity("hero")!.position + D3(0, 2, 6) - D3(0, 1, -5))
        XCTAssertLessThan(lag.x, -0.05, "damping trails the subject")
        XCTAssertGreaterThan(lag.x, -1)

        var entity = game.entities["cam A"]!
        entity.camera?.focusTarget = nil
        try game.upsert(entity)
        var pull = CameraMove(kind: .focusPull, from: 60, to: 119)
        pull.target = "prop"
        let result = try game.applyCameraMove(pull, in: "scene")
        XCTAssertEqual(result.paths, ["camera.focusDistance"])
        let eye = try view(game, at: 119)
        let distance = ((game.entities["prop"]!.position - eye.position) * D3(eye.forward)).sum()
        XCTAssertEqual(Double(try XCTUnwrap(eye.lens?.focusDistance)), distance, accuracy: 1e-3)
        entity.camera?.focusTarget = "hero"
        try game.upsert(entity)
        XCTAssertThrowsError(try game.applyCameraMove(pull, in: "scene"), "a focus target already drives focus")
    }

    func testFramingVisibilityAndFocusQueries() throws {
        let game = try ShotTests.staged()
        let framed = try game.framing(["prop"], fill: 0.5, direction: D3(0, 0, 1))
        let props = try XCTUnwrap(game.bounds(of: ["prop"]))
        let centre = (props.low + props.high) * 0.5, radius = (props.high - props.low).norm / 2
        XCTAssertEqual(framed.position.x, centre.x, accuracy: 1e-9)
        XCTAssertEqual((framed.position - centre).norm, radius / sin(0.5 * Double(framed.fovY) / 2), accuracy: 1e-6)
        let seen = game.visibleEntities(from: framed)
        XCTAssertEqual(seen.first?.id, "prop")
        XCTAssertEqual(try XCTUnwrap(seen.first).x, 0, accuracy: 1e-3)
        XCTAssertFalse(seen.contains { $0.id == "cam A" })
        var behind = framed
        behind.yaw += .pi
        XCTAssertFalse(game.visibleEntities(from: behind).contains { $0.id == "prop" })

        var lensed = framed
        lensed.lens = CameraLens(fStop: 1.4, focusDistance: Float((framed.position - centre).norm))
        XCTAssertTrue(try game.focus(on: "prop", from: lensed).inFocus)
        let hero = try game.focus(on: "hero", from: lensed)
        XCTAssertFalse(hero.inFocus)
        XCTAssertGreaterThan(hero.circleOfConfusionMM, hero.acceptableMM)
        XCTAssertTrue(try game.focus(on: "hero", from: framed).inFocus, "a pinhole keeps everything sharp")
        XCTAssertThrowsError(try game.framing(["ghost"], fill: 0.5))
    }
}
