import Foundation
import XCTest
@testable import Meridian

final class ShotTests: XCTestCase {
    /// A wide shot on the sequence's keys, then a close-up through a camera entity.
    static func staged() throws -> Game {
        let game = Game(terrain: false)
        try game.upsert(Entity(id: "hero", position: D3(0, 1, -5), velocity: D3(1, 0, 0)))
        try game.upsert(Entity(id: "prop", position: D3(3, 1, -8), color: V3(0.9, 0.2, 0.1)))
        var rig = Entity(id: "cam A", position: D3(0, 1.5, 1))
        rig.camera = CameraRig(focalLength: 35, fStop: 2.8, focusTarget: "hero")
        try game.upsert(rig)
        var sequence = Cutscene(duration: 120, cameras: [CameraKey(tick: 0, position: D3(0, 2, 6)), CameraKey(tick: 119, position: D3(1, 2, 6))])
        sequence.shots = [Shot(name: "wide", start: 0, end: 60), Shot(name: "close", start: 60, end: 120, camera: "cam A")]
        try game.setCutscene(sequence, named: "scene")
        return game
    }

    func testCameraEntitiesAreViewpointsWithLensesAndAnimatableComponents() throws {
        let game = try Self.staged()
        XCTAssertEqual(game.cameraIDs, ["cam A"])
        XCTAssertFalse(game.scene(indirect: false).allDraws.contains { $0.object == ObjectMatte.id("cam A") }, "cameras are never drawn")
        XCTAssertTrue(game.scene(indirect: false).allDraws.contains { $0.object == ObjectMatte.id("prop") })
        let view = try XCTUnwrap(game.cameraView("cam A"))
        XCTAssertEqual(view.fovY, 2 * atanf(12 / 35), accuracy: 1e-5)
        XCTAssertEqual(view.position, D3(0, 1.5, 1))
        XCTAssertEqual(try XCTUnwrap(view.lens?.focusDistance), 6, accuracy: 1e-4, "focus follows the target along the view axis")

        XCTAssertNotNil(CameraRig(fovY: 1, focalLength: 35).problem, "fovY and focalLength are exclusive")
        XCTAssertNotNil(CameraRig(fStop: 0.1).problem)
        var orphan = Entity(id: "cam B", position: .zero)
        orphan.camera = CameraRig(focusTarget: "ghost")
        XCTAssertThrowsError(try game.upsert(orphan))
        XCTAssertFalse(game.remove("hero"), "a camera's focus target cannot be removed")
        XCTAssertNotNil(game.entities["hero"])

        var animated = try XCTUnwrap(game.cutscenes["scene"])
        animated.tracks = [PropertyTrack(target: .entity("cam A"), path: "camera.fStop", keys: [(0, [2.8]), (60, [8])])]
        try game.setCutscene(animated, named: "scene")
        XCTAssertEqual(try game.posed(sequence: "scene", at: 90).viewCamera.lens?.fStop, 8, "camera tracks reach the view")
        animated.tracks = [PropertyTrack(target: .entity("hero"), path: "camera.fStop", keys: [(0, [2.8])])]
        XCTAssertThrowsError(try game.setCutscene(animated, named: "scene"), "camera paths need a camera component")
        animated.tracks = [PropertyTrack(target: .entity("cam A"), path: "camera.fovY", keys: [(0, [1])])]
        XCTAssertThrowsError(try game.setCutscene(animated, named: "scene"), "a focal-length rig keys focalLength")
    }

    func testShotsCutCamerasAtBoundariesAndPinsHoldAShotThroughHandles() throws {
        let game = try Self.staged()
        try game.playCutscene("scene")
        game.step(ticks: 59)
        XCTAssertEqual(game.currentShot?.name, "wide")
        XCTAssertEqual(game.viewCamera.position.z, 6, accuracy: 1e-9)
        game.step(Input())
        XCTAssertEqual(game.currentShot?.name, "close")
        XCTAssertEqual(game.viewCamera.position, D3(0, 1.5, 1))
        XCTAssertEqual(game.viewCamera.lens?.fStop, 2.8)

        let pinned = try game.fork()
        try pinned.playCutscene("scene")
        try pinned.pinShot("close")
        pinned.step(ticks: 10)
        XCTAssertEqual(pinned.viewCamera.position, D3(0, 1.5, 1), "a pinned shot keeps its camera outside its range")
        XCTAssertThrowsError(try pinned.pinShot("missing"))

        // A sequence without shots plays exactly as before.
        let plain = Game(terrain: false)
        try plain.setCutscene(Cutscene(duration: 30, cameras: [CameraKey(tick: 0, position: D3(0, 2, 6))]), named: "plain")
        try plain.playCutscene("plain")
        plain.step(ticks: 5)
        XCTAssertNil(plain.currentShot)
        XCTAssertEqual(plain.viewCamera.position, D3(0, 2, 6))
    }

    func testShotOverridesHideEntitiesSwapLensesAndValidate() throws {
        let game = try Self.staged()
        var sequence = try XCTUnwrap(game.cutscenes["scene"])
        sequence.shots![0].hide = ["prop"]
        sequence.shots![0].lens = CameraLens(fStop: 1.4, focusDistance: 3)
        sequence.shots![1].exposure = 1
        try game.setCutscene(sequence, named: "scene")
        try game.playCutscene("scene")
        game.step(ticks: 10)
        XCTAssertEqual(game.presentedEntity("prop")?.hidden, true)
        XCTAssertFalse(game.scene(indirect: false).draws.contains { $0.object == ObjectMatte.id("prop") })
        XCTAssertEqual(game.viewCamera.lens?.fStop, 1.4)
        game.step(ticks: 60)
        XCTAssertNotEqual(game.presentedEntity("prop")?.hidden, true, "visibility returns at the cut")
        XCTAssertEqual(game.entities["prop"]?.hidden, nil, "overrides never touch saved entities")

        func rejects(_ edit: (inout [Shot]) -> Void, _ message: String) {
            var broken = sequence
            edit(&broken.shots!)
            XCTAssertThrowsError(try game.setCutscene(broken, named: "scene"), message)
        }
        rejects({ $0[1].start = 50 }, "overlap")
        rejects({ $0[1].end = 121 }, "past the duration")
        rejects({ $0[1].name = "wide" }, "duplicate names")
        rejects({ $0[0].name = "a/b" }, "slash in a name")
        rejects({ $0[1].camera = "prop" }, "not a camera")
        rejects({ $0[1].environment = "dusk" }, "unknown preset")
        rejects({ $0[0].show = ["prop"] }, "hide and show overlap")
        rejects({ $0[0].hide = ["ghost"] }, "unknown entity")
        rejects({ $0.swapAt(0, 1) }, "out of order")
        XCTAssertThrowsError(try game.upsert(Entity(id: "cam A", position: .zero)), "a bound camera keeps its component")
    }

    func testScenesRoundTripCamerasShotsAndEdits() throws {
        let game = try Self.staged()
        try game.setEdit(Edit(clips: [EditClip(sequence: "scene", shot: "close"), EditClip(sequence: "scene", shot: "wide")], fps: 30),
                         named: "cut")
        let restored = Game(terrain: false)
        try restored.load(game.save())
        XCTAssertEqual(restored.cutscenes["scene"]?.shots, game.cutscenes["scene"]?.shots)
        XCTAssertEqual(restored.entities["cam A"]?.camera, game.entities["cam A"]?.camera)
        XCTAssertEqual(restored.edits, game.edits)
        XCTAssertThrowsError(try game.setCutscene(nil, named: "scene"), "an edit's sequence cannot be removed")
        try game.setEdit(nil, named: "cut")
        try game.setCutscene(nil, named: "scene")

        // Scenes without the new fields save byte-for-byte as before.
        let plain = Game(terrain: false)
        try plain.upsert(Entity(id: "crate", position: D3(0, 1, 0)))
        try plain.setCutscene(Cutscene(duration: 30, cameras: [CameraKey(tick: 0, position: D3(0, 2, 6))]), named: "plain")
        let text = String(decoding: try plain.save(), as: UTF8.self)
        for key in ["\"shots\"", "\"edits\"", "focalLength", "focusTarget"] { XCTAssertFalse(text.contains(key), key) }
    }

    func testRenameAndShotEditingKeepReferencesValid() throws {
        let game = try Self.staged()
        XCTAssertThrowsError(try game.setShot(Shot(name: "insert", start: 30, end: 45), named: "insert", in: "scene"),
                             "overlaps the wide shot")
        var wide = try XCTUnwrap(game.cutscenes["scene"]?.shot(named: "wide"))
        wide.end = 30
        try game.setShot(wide, named: "wide", in: "scene")
        try game.setShot(Shot(name: "insert", start: 30, end: 45), named: "insert", in: "scene")
        XCTAssertEqual(game.cutscenes["scene"]?.shots?.map(\.name), ["wide", "insert", "close"])
        try game.setShot(nil, named: "insert", in: "scene")
        XCTAssertEqual(game.cutscenes["scene"]?.shots?.map(\.name), ["wide", "close"])
    }
}
