import XCTest
@testable import Meridian

final class AvatarInspectionTests: XCTestCase {
    private func stage(_ mode: ViewMode = .thirdPerson, origin: D3 = .zero) throws -> Game {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Examples/Models")
        let game = Game(terrain: false)
        try game.register(SceneAsset(kind: "model", path: "Courier.gltf"), as: "courier", assetRoot: root)
        try game.upsert(Entity(id: "hero", mesh: "courier", position: origin))
        try game.upsert(Entity(id: "floor", position: origin - D3(0, 0.5, 0), scale: V3(50, 1, 50),
                               hidden: true, solid: true))
        var pin = Entity(id: "pin", position: D3(0, 1.62, 0.06), scale: V3(repeating: 0.03), parent: "hero")
        pin.joint = "mixamorig:Head"
        try game.upsert(pin)
        try game.setAvatar(PlayerAvatar(entity: "hero", idle: "Wave", walk: "Stride",
                                       leftFoot: "mixamorig:LeftFoot", rightFoot: "mixamorig:RightFoot", groundFeet: true))
        try game.setMission(title: "Inspect", steps: [MissionStep(target: "floor", title: "Check the floor")])
        game.setView(mode, at: origin)
        return game
    }

    func testCinematicGroomCoverageIsReadyBeforeTheCutAndHonorsTextureBudget() throws {
        let game = try stage(.firstPerson)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let hair = HairGroom(guides: [.init(points: [V3(0,0.1,0), V3(0.1,0.2,0.04)],
                                                 width: 0.004, response: 0)])
        try JSONEncoder().encode(hair).write(to: root.appendingPathComponent("hair.groom.json"))
        try game.register(SceneAsset(kind: "groom", path: "hair.groom.json"), as: "locks", assetRoot: root)
        let raw = try Texture2D(width: 2, height: 2, pixels: [V4(1,1,1,1), .zero, .zero, V4(1,1,1,1)])
        game.register(texture: raw, as: "strands")
        for i in 0..<2 {
            var e = Entity(id: "guide-\(i)", mesh: "locks", position: D3(0,1.62,0), parent: "hero")
            e.texture = "strands"
            e.alphaCutoff = 0.4
            e.joint = "mixamorig:Head"
            try game.upsert(e)
        }
        XCTAssertTrue(game.scene().residentTextures.isEmpty)
        try game.setCutscene(Cutscene(duration: 12, cameras: [.init(tick: 0, position: D3(0,1,3))]), named: "Reverse")
        let first = game.scene()
        XCTAssertEqual(first.residentTextures.count, 1)
        let warm = try XCTUnwrap(first.residentTextures.first)
        XCTAssertFalse(warm === raw)
        try game.playCutscene("Reverse")
        XCTAssertTrue(game.scene().allDraws.contains { $0.material.albedo === warm })
        game.environment.textureBudgetMiB = 16
        XCTAssertTrue(game.scene().residentTextures.isEmpty)
    }

    func testFirstPersonBodyAndAttachmentsAreVisibleOnlyToTheObserver() throws {
        let game = try stage(.firstPerson)
        let saved = try game.save()
        let normal = game.scene(indirect: false)
        XCTAssertTrue(normal.allDraws.isEmpty)
        let orbit = try XCTUnwrap(AvatarInspection(in: game))
        let frame = try XCTUnwrap(orbit.scene(in: game, aspect: 16 / 9, indirect: false))
        let model = try XCTUnwrap(game.model("courier"))
        XCTAssertEqual(frame.allDraws.count, model.parts.count + 1)
        XCTAssertTrue(frame.draws.contains { $0.scale.x == 0.03 })
        XCTAssertEqual(frame.shadowRadius, frame.camera.lens?.shadowRadius)
        XCTAssertLessThan(try XCTUnwrap(frame.shadowRadius), 2)
        XCTAssertGreaterThan(frame.camera.position.z, 0.8)
        XCTAssertEqual(game.viewCamera, normal.camera)
        XCTAssertTrue(game.scene(indirect: false).allDraws.isEmpty)
        XCTAssertEqual(try game.save(), saved)
    }

    func testFirstPersonClothPreparesTheSameThreeTexturesAsTheCut() throws {
        let game = try stage(.firstPerson)
        try game.modelShape(ShapeRecipe(kind: "plane", radius: 0.2, height: 0.4, segments: 5), as: "sheet")
        let maps = try ["weave","threads","gloss"].map { key in
            let texture = try Texture2D(width: 2, height: 2, pixels: [V4(1,1,1,1), .zero, .zero, V4(1,1,1,1)])
            game.register(texture: texture, as: key)
            return texture
        }
        var cloth = Entity(id: "scarf", mesh: "sheet", position: D3(0,1.4,0), parent: "hero")
        cloth.cloth = ClothSettings()
        cloth.texture = "weave"
        cloth.normalMap = "threads"
        cloth.orm = "gloss"
        cloth.alphaCutoff = 0.4
        try game.upsert(cloth)
        try game.setCutscene(Cutscene(duration: 60, cameras: [.init(tick: 0, position: D3(0,1,3))]), named: "Cut")
        let prepared = game.scene().residentTextures
        XCTAssertEqual(prepared.count, 3)
        XCTAssertFalse(prepared.contains { $0 === maps[0] })
        try game.playCutscene("Cut")
        let fabric = try XCTUnwrap(game.scene().allDraws.first { $0.material.normalMap === maps[1] })
        for map in [fabric.material.albedo, fabric.material.normalMap, fabric.material.orm] {
            XCTAssertTrue(prepared.contains { $0 === map })
        }
    }

    func testOrbitConsumesLookButAdvancesTheSamePlayerAndMission() throws {
        let game = try stage(origin: D3(100_000_000, 0, -50_000_000))
        let other = try game.fork()
        var orbit = try XCTUnwrap(AvatarInspection(in: game))
        let before = try XCTUnwrap(orbit.camera(in: game, aspect: 1))
        var input = Input(move: V3(0, 0, 1.46), look: V2(1.6, 0.7))
        orbit.steer(&input, seconds: 0.2)
        XCTAssertEqual(input.look, .zero)
        XCTAssertEqual(input.move, V3(0, 0, 1.46))
        XCTAssertNotEqual(orbit.camera(in: game, aspect: 1), before)
        for _ in 0..<10 {
            game.step(input)
            other.step(Input(move: input.move))
            let frame = try XCTUnwrap(orbit.scene(in: game, aspect: 1, indirect: false))
            let head = try XCTUnwrap(game.jointPosition("mixamorig:Head", on: "hero"))
            let direction = normalized(V3(head - frame.camera.position))
            XCTAssertGreaterThan(dot(direction, frame.camera.forward), 0.98)
        }
        XCTAssertEqual(game.mission?.elapsedTicks, 10)
        XCTAssertEqual(try game.save(), try other.save())
    }

    func testPortraitToFullBodyAndObstructedBoom() throws {
        let game = try stage()
        var orbit = try XCTUnwrap(AvatarInspection(in: game))
        orbit.zoom(by: -20)
        let close = try XCTUnwrap(orbit.camera(in: game, aspect: 1))
        orbit.zoom(by: 20)
        let wide = try XCTUnwrap(orbit.camera(in: game, aspect: 9 / 16))
        XCTAssertGreaterThan(wide.position.z, close.position.z * 3)
        func vertical(_ point: D3) -> Float {
            let offset = V3(point - wide.position)
            return dot(offset, wide.up) / (dot(offset, wide.forward) * tanf(wide.fovY * 0.5))
        }
        XCTAssertTrue((-1 ... -0.65).contains(vertical(.zero)))
        XCTAssertTrue((0.45 ... 1).contains(vertical(try XCTUnwrap(game.jointPosition("mixamorig:Head", on: "hero")))))
        try game.upsert(Entity(id: "glass", position: D3(0, 1, 0.9), scale: V3(4, 3, 0.1), solid: true))
        let blocked = try XCTUnwrap(orbit.camera(in: game, aspect: 1))
        XCTAssertLessThan(blocked.position.z, 0.85)
        XCTAssertGreaterThan(blocked.position.z, 0.4)
        orbit.orbit(V2(.pi, 0))
        let reverse = try XCTUnwrap(orbit.camera(in: game, aspect: 1))
        XCTAssertLessThan(reverse.position.z, -3)
        XCTAssertGreaterThan(dot(reverse.forward, -wide.forward), 0.98)
    }

    func testInspectionYieldsToNewCutsceneAndNeverRevealsAnAuthoredHiddenAvatar() throws {
        let game = try stage()
        let orbit = try XCTUnwrap(AvatarInspection(in: game))
        let shot = Cutscene(duration: 60, cameras: [CameraKey(tick: 0, position: D3(0, 2, 8))])
        try game.setCutscene(shot, named: "cut")
        try game.playCutscene("cut")
        XCTAssertNil(AvatarInspection(in: game))
        XCTAssertNil(orbit.camera(in: game, aspect: 1))
        game.stopCutscene()
        var hero = try XCTUnwrap(game.entities["hero"])
        hero.hidden = true
        try game.upsert(hero)
        XCTAssertNil(AvatarInspection(in: game))
        XCTAssertNil(orbit.camera(in: game, aspect: 1))
        try game.setAvatar(nil)
        XCTAssertNil(AvatarInspection(in: game))
    }

    func testRetractedThirdPersonBoomAndSwimmingKeepAnExternalEye() throws {
        let game = try stage()
        try game.upsert(Entity(id: "wall", position: D3(0, 1, 0.41), scale: V3(3, 3, 0.08), hidden: true, solid: true))
        game.step()
        XCTAssertEqual(game.presentedEntity("hero")?.hidden, true)
        var orbit = try XCTUnwrap(AvatarInspection(in: game))
        let shot = try XCTUnwrap(orbit.scene(in: game, aspect: 1, indirect: false))
        XCTAssertFalse(shot.draws.isEmpty)
        XCTAssertLessThan(shot.camera.position.z, 0.37)
        XCTAssertGreaterThan((shot.camera.position - D3(0, 1.5, 0)).norm, 0.45)
        XCTAssertTrue(game.scene(indirect: false).allDraws.isEmpty)
        XCTAssertTrue(game.remove("wall"))
        game.environment.ocean = Ocean(level: 1.6, height: 0.25)
        game.step()
        XCTAssertEqual(game.player?.swimming, true)
        orbit.zoom(by: 2)
        orbit.orbit(V2(0, -2))
        let afloat = try XCTUnwrap(orbit.camera(in: game, aspect: 1))
        XCTAssertGreaterThan(afloat.position.y, 1.85)
    }
}
