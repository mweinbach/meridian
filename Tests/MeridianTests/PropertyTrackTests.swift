import XCTest
@testable import Meridian

final class PropertyTrackTests: XCTestCase {
    private func linear(_ target: AnimationTarget, _ path: String, _ keys: [(Double, [Double])],
                        _ shape: CurveInterpolation = .linear) -> PropertyTrack {
        PropertyTrack(target: target, path: path, keys: keys.map { (tick: $0.0, value: $0.1) }, interpolation: shape)
    }

    private func stage() throws -> Game {
        let game = Game(terrain: false)
        var lamp = Entity(id: "lamp", position: D3(0, 2, -4))
        lamp.light = PointLight(position: .zero, intensity: 10, cone: SpotCone())
        try game.upsert(lamp)
        try game.upsert(Entity(id: "shade", position: D3(0, 0.5, 0), parent: "lamp"))
        try game.upsert(Entity(id: "floor", position: D3(0, -1, 0), scale: V3(10, 0.1, 10), solid: true))
        game.environment.lights = [PointLight(position: D3(3, 3, 3), intensity: 5)]
        return game
    }

    func testRegistryAndValidationMessages() throws {
        let game = try stage()
        XCTAssertTrue(AnimationRegistry.properties(for: .entity("x")).map(\.path).contains("light.cone.outer"))
        XCTAssertEqual(AnimationRegistry.property("rotation", on: .entity("x"))?.kind, .rotation)
        XCTAssertEqual(AnimationRegistry.property("lens.fStop", on: .camera)?.minimum, 0.7)
        XCTAssertNil(AnimationTarget("entity:"))
        XCTAssertEqual(AnimationTarget("light:2"), .light(2))
        XCTAssertNil(AnimationTarget("light:02"))
        XCTAssertEqual(game.animatableValues(of: .entity("lamp"))?.first { $0.property.path == "light.intensity" }?.value, [10])
        XCTAssertNil(game.animatableValues(of: .entity("shade"))?.first { $0.property.path == "light.intensity" }?.value)
        func message(_ tracks: [PropertyTrack]) -> String? {
            do { try game.setCutscene(Cutscene(duration: 60, cameras: [CameraKey(tick: 0, position: .zero)], tracks: tracks), named: "s") }
            catch { return String(describing: error) }
            return nil
        }
        XCTAssertNil(message([linear(.entity("lamp"), "light.intensity", [(0, [10]), (60, [0])])]))
        XCTAssertEqual(message([linear(.entity("ghost"), "color", [(0, [1, 1, 1])])]),
                       "Sequence s: No entity named 'ghost' for track entity:ghost.color")
        XCTAssertTrue(message([linear(.entity("lamp"), "colour", [(0, [1, 1, 1])])])!.contains("Unknown property 'colour' on entity:lamp. Animatable: position, rotation"))
        XCTAssertTrue(message([linear(.entity("shade"), "light.radius", [(0, [1])])])!.contains("needs a light on shade"))
        XCTAssertTrue(message([linear(.light(3), "intensity", [(0, [1])])])!.contains("light:3 does not exist; the environment has 1 light"))
        XCTAssertTrue(message([linear(.entity("lamp"), "color", [(0, [1])])])!.contains("needs 3 channels, got 1"))
        XCTAssertTrue(message([linear(.entity("lamp"), "metallic", [(0, [2])])])!.contains("outside 0.0...1.0"))
        XCTAssertTrue(message([linear(.entity("lamp"), "metallic", [(0, [1]), (61, [0])])])!.contains("outside 0.0...60.0"))
        XCTAssertTrue(message([linear(.entity("lamp"), "hidden", [(0, [1])])])!.contains("needs constant keys"))
        XCTAssertTrue(message([linear(.entity("lamp"), "yaw", [(0, [1])]), linear(.entity("lamp"), "rotation", [(0, [1, 0, 0])])])!
            .contains("conflicts with entity:lamp.yaw"))
        XCTAssertTrue(message([linear(.entity("lamp"), "yaw", [(0, [1])]), linear(.entity("lamp"), "yaw", [(0, [2])])])!.contains("appears twice"))
        XCTAssertTrue(message([linear(.entity("floor"), "position", [(0, [0, 0, 0])])])!.contains("carries the collider floor"))
        XCTAssertNil(message([linear(.entity("floor"), "color", [(0, [1, 0, 0])])]))
        var mismatched = linear(.entity("lamp"), "rotation", [(0, [0, 0, 0]), (30, [1, 0, 0])])
        mismatched.channels[2].keys[1].tick = 31
        XCTAssertTrue(message([mismatched])!.contains("must share key ticks"))
        XCTAssertThrowsError(try JSONDecoder().decode(PropertyTrack.self, from: Data(#"{"target":"sun","path":"x","channels":[]}"#.utf8)))
        XCTAssertThrowsError(try game.setLoop(SceneLoop(duration: 60, tracks: [linear(.camera, "fovY", [(0, [1])])]), named: "cam")) {
            XCTAssertEqual(($0 as? TrackError)?.message, "Loop cam: Camera tracks play only inside a sequence")
        }
    }

    func testRotationTracksInterpolateOnTheSphere() throws {
        // Two orientations a quarter turn apart around a tilted axis. Independent
        // Euler channels wander off the great circle; the rotation track doesn't.
        let a = TrackRotation(yaw: 0.3, pitch: 1.2, roll: 0), b = TrackRotation(yaw: 2.1, pitch: -0.4, roll: 1.3)
        let track = linear(.entity("lamp"), "rotation", [(0, a.angles), (10, b.angles)])
        for step in 0...10 {
            let u = Double(step) / 10
            let sampled = try XCTUnwrap(track.sample(at: Double(step)))
            let q = TrackRotation(yaw: sampled[0], pitch: sampled[1], roll: sampled[2])
            XCTAssertEqual(abs(q.dot(a.slerp(b, u))), 1, accuracy: 1e-6)
        }
        // Roundtrip through Basis matches the entity convention.
        let angles = TrackRotation(yaw: -2.5, pitch: 0.7, roll: -0.2).angles
        XCTAssertEqual(angles[0], -2.5, accuracy: 1e-6)
        XCTAssertEqual(angles[1], 0.7, accuracy: 1e-6)
        XCTAssertEqual(angles[2], -0.2, accuracy: 1e-6)
        // Short arc across the ±π seam, and a smooth spline through three keys.
        let seam = linear(.entity("lamp"), "rotation", [(0, [3, 0, 0]), (10, [-3, 0, 0])])
        XCTAssertEqual(abs(seam.sample(at: 5)![0]), .pi, accuracy: 1e-6)
        let spline = PropertyTrack(target: .entity("lamp"), path: "rotation",
                                   keys: [(0, [0, 0, 0]), (10, [1, 0.2, 0]), (20, [2, 0, 0.3])])
        XCTAssertEqual(spline.sample(at: 10)!, [1, 0.2, 0])
        XCTAssertNotEqual(spline.sample(at: 5)![1], 0.1)
    }

    func testSequenceTracksDriveEntitiesLightsEnvironmentAndCamera() throws {
        let game = try stage()
        game.camera = Camera(position: D3(0, 1, 5))
        let shot = Cutscene(duration: 60, cameras: [CameraKey(tick: 0, position: D3(0, 1, 6))],
                            actors: ["lamp": [ActorKey(tick: 0, position: D3(1, 2, -4))]], tracks: [
            linear(.entity("lamp"), "position", [(0, [0, 2, -4]), (60, [6, 2, -4])]),
            linear(.entity("lamp"), "emission", [(0, [0, 0, 0]), (60, [6, 3, 0])]),
            linear(.entity("lamp"), "light.intensity", [(0, [10]), (60, [70])]),
            linear(.entity("shade"), "hidden", [(0, [0]), (30, [1])], .constant),
            linear(.light(0), "color", [(0, [1, 1, 1]), (60, [1, 0, 0])]),
            linear(.environment, "fogDensity", [(0, [0]), (60, [0.6])]),
            linear(.environment, "sunDirection", [(0, [0, 1, 0]), (60, [0, 1, 0])]),
            linear(.camera, "fovY", [(0, [1]), (60, [0.4])]),
            linear(.camera, "aim", [(0, [0, 2, -4]), (60, [0, 2, -4])]),
            linear(.camera, "lens.focusDistance", [(0, [3]), (60, [9])])
        ])
        try game.setCutscene(shot, named: "glow")
        try game.playCutscene("glow")
        try game.seekCutscene(to: 30)
        // Property tracks follow the actor keys and win where both write.
        let lamp = try XCTUnwrap(game.presentedEntity("lamp"))
        XCTAssertEqual(lamp.position, D3(3, 2, -4))
        XCTAssertEqual(lamp.emission, V3(3, 1.5, 0))
        XCTAssertEqual(game.presentedEntity("shade")?.position, D3(3, 2.5, -4))
        XCTAssertEqual(game.presentedEntity("shade")?.hidden, true)
        XCTAssertEqual(game.worldEntity("lamp")?.position, D3(0, 2, -4))
        XCTAssertEqual(game.entities["lamp"]?.emission, .zero)
        let frame = game.scene(indirect: false)
        XCTAssertEqual(frame.lights.count, 2)
        XCTAssertEqual(frame.lights[0].color, V3(1, 0.5, 0.5))
        XCTAssertEqual(frame.lights[1].intensity, 40)
        XCTAssertEqual(frame.lights[1].position, D3(3, 2, -4))
        XCTAssertEqual(frame.fogDensity, 0.3, accuracy: 1e-6)
        XCTAssertEqual(game.currentEnvironment.sunDirection, V3(0, 1, 0))
        let eye = game.viewCamera
        XCTAssertEqual(eye.fovY, 0.7, accuracy: 1e-6)
        XCTAssertEqual(eye.lens?.focusDistance, 6)
        XCTAssertEqual(eye.lens?.fStop, 64)
        XCTAssertGreaterThan(dot(eye.forward, normalized(V3(D3(0, 2, -4) - eye.position))), 0.99999)
        XCTAssertEqual(game.camera.fovY, 1.05)
        game.stopCutscene()
        XCTAssertEqual(game.presentedEntity("lamp")?.emission, .zero)
        XCTAssertEqual(game.currentEnvironment.fogDensity, SceneEnvironment().fogDensity)
    }

    func testRenameDeleteAndLightRemovalUpdateReferences() throws {
        let game = try stage()
        let shot = Cutscene(duration: 60, cameras: [CameraKey(tick: 0, position: .zero)], tracks: [
            linear(.entity("shade"), "color", [(0, [1, 1, 1])]), linear(.light(0), "intensity", [(0, [1])])
        ])
        try game.setCutscene(shot, named: "s")
        try game.setLoop(SceneLoop(duration: 30, tracks: [linear(.entity("lamp"), "yaw", [(0, [0]), (30, [6.28])])]), named: "spin")
        XCTAssertFalse(game.remove("shade"))
        XCTAssertFalse(game.remove("lamp"))
        XCTAssertEqual(shot.renamingActor("shade", to: "cover").tracks?[0].target, .entity("cover"))
        XCTAssertEqual(shot.removingLight(0).tracks?.count, 1)
        XCTAssertEqual(Cutscene(duration: 1, cameras: [], tracks: [linear(.light(2), "radius", [(0, [1])])]).removingLight(0).tracks?[0].target, .light(1))
        game.renameLoopTargets("lamp", to: "beacon")
        XCTAssertEqual(game.animations["spin"]?.tracks[0].target, .entity("beacon"))
        try game.setLoop(nil, named: "spin")
        try game.setCutscene(nil, named: "s")
        XCTAssertTrue(game.remove("shade"))
    }

    func testRemovingASceneLightRenumbersSequenceAndLoopTracks() throws {
        let game = Game(terrain: false)
        game.environment.lights = [PointLight(position: .zero, intensity: 1), PointLight(position: .zero, intensity: 2),
                                   PointLight(position: .zero, intensity: 3)]
        func dim(_ light: Int) -> PropertyTrack {
            PropertyTrack(target: .light(light), path: "intensity", keys: [(0, [1]), (60, [4])])
        }
        try game.setCutscene(Cutscene(duration: 60, cameras: [CameraKey(tick: 0, position: .zero)], tracks: [dim(0), dim(2)]),
                             named: "shot")
        try game.setLoop(SceneLoop(duration: 60, tracks: [dim(0)]), named: "gone")
        try game.setLoop(SceneLoop(duration: 60, tracks: [dim(1)]), named: "kept")
        try game.removeLight(at: 0)
        XCTAssertEqual(game.environment.lights.map(\.intensity), [2, 3])
        XCTAssertEqual(game.cutscenes["shot"]?.tracks?.map(\.target), [.light(1)])
        XCTAssertNil(game.animations["gone"])
        XCTAssertEqual(game.animations["kept"]?.tracks.map(\.target), [.light(0)])
        XCTAssertNoThrow(try game.load(game.save()))
        XCTAssertThrowsError(try game.removeLight(at: 2))
    }

    func testLoopsPlayOnTheWorldClockWithoutTouchingPhysics() throws {
        let game = try stage()
        try game.upsert(Entity(id: "crate", position: D3(0, 3, 0), body: Body(kind: .dynamic)))
        let control = try game.fork()
        try game.setLoop(SceneLoop(duration: 120, tracks: [
            linear(.entity("lamp"), "yaw", [(0, [0]), (120, [2 * .pi])]),
            PropertyTrack(target: .entity("lamp"), path: "light.intensity", keys: [(0, [2]), (60, [12]), (120, [2])]),
            linear(.environment, "weather.rain", [(0, [0]), (120, [1])])
        ], offset: 30), named: "beacon")
        XCTAssertThrowsError(try game.upsert(Entity(id: "rail", position: .zero, parent: "lamp", solid: true)))
        game.step(ticks: 60)
        control.step(ticks: 60)
        XCTAssertEqual(game.entities["crate"], control.entities["crate"])
        XCTAssertEqual(game.entities["lamp"], control.entities["lamp"])
        XCTAssertEqual(game.worldEntity("lamp"), control.worldEntity("lamp"))
        XCTAssertEqual(game.presentedEntity("lamp")!.yaw, .pi / 2, accuracy: 1e-5)
        XCTAssertEqual(game.presentedEntity("lamp")!.light!.intensity, 7, accuracy: 1e-4)
        XCTAssertEqual(game.presentedEntity("shade")!.position.x, 0.5 * 0, accuracy: 1e-9)
        XCTAssertEqual(game.currentEnvironment.weather?.rain ?? 0, 0.25, accuracy: 1e-6)
        let copy = try game.fork()
        XCTAssertEqual(copy.animations, game.animations)
        let saved = Game(terrain: false)
        try saved.load(game.save())
        XCTAssertEqual(saved.animations, game.animations)
        game.step(ticks: 90)
        copy.step(ticks: 90)
        saved.step(ticks: 90)
        XCTAssertEqual(copy.presentedEntity("lamp"), game.presentedEntity("lamp"))
        XCTAssertEqual(saved.presentedEntity("lamp")?.yaw, game.presentedEntity("lamp")?.yaw)
        XCTAssertEqual(game.presentedEntity("lamp")!.yaw, 0, accuracy: 1e-5)
        XCTAssertEqual(game.scene(indirect: false).lights.last?.intensity ?? 0, 2, accuracy: 1e-4)
        XCTAssertEqual(SceneLoop(duration: 60, tracks: [], offset: -10).time(at: 5), 15)
        XCTAssertEqual(SceneLoop(duration: 60, tracks: []).time(at: 125.5), 5.5)
    }

    func testConvertingActorAndCameraKeysKeepsTheShot() throws {
        let game = try stage()
        try game.upsert(Entity(id: "walker", position: D3(0, 0, 0), yaw: 0.5))
        try game.setCutscene(Cutscene(duration: 90, cameras: [
            CameraKey(tick: 0, position: D3(0, 1, 5), yaw: 3, fovY: 1, interpolation: .smooth),
            CameraKey(tick: 40, position: D3(2, 1, 5), yaw: -3, pitch: 0.2, fovY: 0.6, interpolation: .cut),
            CameraKey(tick: 60, position: D3(4, 1, 5), yaw: 0)
        ], actors: ["walker": [
            ActorKey(tick: 0, position: D3(0, 0, 0), yaw: 3, interpolation: .smooth),
            ActorKey(tick: 30, position: D3(3, 0, 0), yaw: -3, hidden: true, interpolation: .cut),
            ActorKey(tick: 50, position: D3(3, 1, 0), hidden: false)
        ]]), named: "walk")
        try game.playCutscene("walk")
        game.pauseCutscene()
        var before: [(Entity, Camera)] = []
        for tick in 0..<90 { try game.seekCutscene(to: tick); before.append((game.presentedEntity("walker")!, game.viewCamera)) }
        try game.convertActorKeys(in: "walk", actor: "walker")
        try game.convertCameraKeys(in: "walk")
        let converted = try XCTUnwrap(game.cutscenes["walk"])
        XCTAssertNil(converted.actors)
        XCTAssertEqual(converted.cameras.count, 1)
        XCTAssertEqual(Set(converted.tracks!.map(\.label)), ["entity:walker.position", "entity:walker.yaw", "entity:walker.hidden",
            "camera.position", "camera.yaw", "camera.pitch", "camera.fovY"])
        try game.playCutscene("walk")
        game.pauseCutscene()
        for tick in 0..<90 {
            try game.seekCutscene(to: tick)
            let (entity, eye) = before[tick], walker = game.presentedEntity("walker")!, view = game.viewCamera
            XCTAssertEqual(walker.position.x, entity.position.x, accuracy: 1e-6, "tick \(tick)")
            XCTAssertEqual(walker.position.y, entity.position.y, accuracy: 1e-6)
            XCTAssertEqual(sin(walker.yaw), sin(entity.yaw), accuracy: 1e-5)
            XCTAssertEqual(cos(walker.yaw), cos(entity.yaw), accuracy: 1e-5)
            XCTAssertEqual(walker.hidden == true, entity.hidden == true, "tick \(tick)")
            XCTAssertEqual(view.position.x, eye.position.x, accuracy: 1e-6, "tick \(tick)")
            XCTAssertEqual(sin(view.yaw), sin(eye.yaw), accuracy: 1e-5)
            XCTAssertEqual(view.pitch, eye.pitch, accuracy: 1e-6)
            XCTAssertEqual(view.fovY, eye.fovY, accuracy: 1e-6)
        }
        XCTAssertThrowsError(try game.convertCameraKeys(in: "walk"))
        // Anchored and targeted cameras sample the staged shot.
        try game.setCutscene(Cutscene(duration: 30, cameras: [
            CameraKey(tick: 0, position: D3(0, 1, 3), anchor: "walker", target: "lamp"),
            CameraKey(tick: 29, position: D3(1, 1, 3), anchor: "walker", target: "lamp")
        ], actors: ["walker": [ActorKey(tick: 0, position: .zero), ActorKey(tick: 29, position: D3(5, 0, 0))]]), named: "follow")
        try game.playCutscene("follow")
        try game.seekCutscene(to: 17)
        let reference = game.viewCamera
        try game.convertCameraKeys(in: "follow", step: 1)
        try game.playCutscene("follow", at: 17)
        XCTAssertEqual(game.viewCamera.position.x, reference.position.x, accuracy: 1e-9)
        XCTAssertEqual(game.viewCamera.yaw, reference.yaw, accuracy: 1e-6)
    }
}
