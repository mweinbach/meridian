import XCTest
@testable import Meridian

final class CutsceneTests: XCTestCase {
    private let origin = D3(1e12, 0, -1e12)

    private func staged() throws -> Game {
        let game = Game(terrain: false)
        game.camera = Camera(position: origin + D3(0, 2, 4))
        try game.upsert(Entity(id: "hero", position: origin, velocity: D3(1, 0, 0)))
        try game.upsert(Entity(id: "eye", position: D3(0, 1.6, 0), parent: "hero", hidden: true))
        let shot = Cutscene(duration: 60, cameras: [
            CameraKey(tick: 0, position: origin + D3(-2, 2, 6), fovY: 1, target: "eye", interpolation: .smooth),
            CameraKey(tick: 30, position: origin + D3(2, 2, 6), fovY: 0.5, target: "eye", interpolation: .cut),
            CameraKey(tick: 45, position: D3(0, 1, 3), anchor: "hero", target: "eye")
        ], actors: ["hero": [ActorKey(tick: 0, position: origin), ActorKey(tick: 60, position: origin + D3(3, 0, 0))]],
        cues: [CutsceneCue(tick: 15, duration: 15, caption: "Stand by.")])
        try game.setCutscene(shot, named: "arrival")
        return game
    }

    func testStagingTracksParentWithFloatingOriginAndReturnsControl() throws {
        let game = try staged(), previous = game.camera
        try game.playCutscene("arrival")
        game.step(Input(move: V3(0, 2, 8), look: V2(2, 3)), ticks: 15)
        XCTAssertEqual(game.camera, previous)
        XCTAssertEqual(game.viewCamera.position, origin + D3(0, 2, 6))
        XCTAssertEqual(game.viewCamera.fovY, 0.75)
        XCTAssertEqual(game.cutsceneStatus?.caption, "Stand by.")
        let target = try XCTUnwrap(game.presentedEntity("eye"))
        XCTAssertEqual(target.position, origin + D3(0.75, 1.6, 0))
        let view = game.scene()
        XCTAssertGreaterThan(dot(view.camera.forward, normalized(V3(target.position - view.camera.position))), 0.99999)
        XCTAssertEqual(view.allDraws.first?.offset, V3(0.75, -2, -6))
        XCTAssertEqual(game.worldEntity("hero")!.position.x - origin.x, 0.25, accuracy: 0.002)
        game.step(ticks: 29)
        XCTAssertNil(game.cutsceneStatus?.caption)
        XCTAssertEqual(game.viewCamera.position, origin + D3(2, 2, 6))
        game.step()
        XCTAssertEqual(game.viewCamera.position, origin + D3(2.25, 1, 3))
        game.step(ticks: 15)
        XCTAssertNil(game.playback)
        XCTAssertEqual(game.viewCamera, previous)
        XCTAssertEqual(game.presentedEntity("hero"), game.worldEntity("hero"))
        game.step(Input(move: V3(0, 0, 6)))
        XCTAssertLessThan(game.viewCamera.position.z, previous.position.z)
    }

    func testSeekPauseRestoreAndAngleWrapping() throws {
        let game = try staged()
        try game.setCutscene(Cutscene(duration: 20, cameras: [
            CameraKey(tick: 0, position: .zero, yaw: 3), CameraKey(tick: 20, position: .zero, yaw: -3)
        ], skippable: false), named: "turn")
        try game.playCutscene("turn")
        game.pauseCutscene()
        try game.seekCutscene(to: 10)
        XCTAssertEqual(abs(game.viewCamera.yaw), .pi, accuracy: 0.001)
        XCTAssertFalse(game.skipCutscene())
        let copy = Game()
        try copy.load(game.save())
        XCTAssertEqual(game.cutsceneStatus, copy.cutsceneStatus)
        XCTAssertEqual(game.viewCamera, copy.viewCamera)
        copy.step(ticks: 120)
        XCTAssertEqual(copy.tick, 0)
        XCTAssertThrowsError(try copy.seekCutscene(to: 20))
        XCTAssertEqual(copy.playback?.tick, 10)
        copy.pauseCutscene(false)
        copy.step(ticks: 10)
        XCTAssertNil(copy.playback)
    }

    func testMissionStartsOneShotAndFreezesObjectiveClock() throws {
        let game = try staged()
        game.setView(.firstPerson, at: origin)
        try game.setMission(title: "Watch", steps: [
            MissionStep(target: "hero", title: "Start", automatic: true, cutscene: "arrival"),
            MissionStep(target: "hero", title: "End", automatic: true)
        ])
        game.step()
        XCTAssertEqual(game.playback?.tick, 0)
        XCTAssertThrowsError(try game.setCutscene(nil, named: "arrival"))
        XCTAssertFalse(game.remove("hero"))
        game.step(ticks: 5)
        XCTAssertEqual(game.mission?.elapsedTicks, 1)
        XCTAssertEqual(game.mission?.completedCount, 1)
        XCTAssertTrue(game.interact())
        XCTAssertNil(game.playback)
        game.step()
        XCTAssertEqual(game.mission?.completedCount, 2)
    }

    func testInvalidTracksAndDanglingReferencesAreTransactional() throws {
        let game = try staged()
        try game.playCutscene("arrival", at: 10)
        let before = try game.save()
        var shot = try XCTUnwrap(game.activeCutscene)
        shot.cameras[1].tick = 0
        XCTAssertThrowsError(try game.setCutscene(shot, named: "arrival"))
        XCTAssertThrowsError(try game.setMission(title: "Oops", steps: [MissionStep(target: "hero", title: "X", cutscene: "lost")]))
        XCTAssertThrowsError(try game.upsert(Entity(id: "floor", position: .zero, parent: "eye", solid: true)))
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: before) as? [String: Any])
        json["playback"] = ["name": "arrival", "tick": -1, "paused": true]
        XCTAssertThrowsError(try game.load(JSONSerialization.data(withJSONObject: json)))
        XCTAssertEqual(try game.save(), before)
        XCTAssertFalse(game.remove("eye"))
    }

    func testCycleAndShotSkyDoNotOverwriteAuthoredLights() throws {
        let game = Game(terrain: false)
        let dawn = SkyKey(tick: 0, sunDirection: V3(1, 0, 0), sunColor: .zero, fogDensity: 0)
        let dusk = SkyKey(tick: 60, sunDirection: V3(-1, 0, 0), sunColor: V3(repeating: 2), fogDensity: 0.1,
                          weather: Weather(wind: V3(4, 0, 0), rain: 1, wetness: 1))
        game.environment.lights = [PointLight(position: .zero)]
        game.environment.cycle = DayCycle(duration: 120, keys: [dawn, dusk])
        let authored = game.environment
        game.step(ticks: 30)
        let sky = game.currentEnvironment
        XCTAssertEqual(sky.sunDirection.y, 1, accuracy: 0.0001)
        XCTAssertEqual(sky.weather?.rain, 0.5)
        XCTAssertEqual(sky.weather?.wind.x, 2)
        XCTAssertEqual(sky.lights, authored.lights)
        try game.setCutscene(Cutscene(duration: 90, cameras: [CameraKey(tick: 0, position: .zero)], sky: [dawn]), named: "dark")
        try game.playCutscene("dark")
        XCTAssertEqual(game.scene().sunColor, .zero)
        game.step(ticks: 90)
        XCTAssertEqual(game.currentEnvironment.sunColor, dawn.sunColor)
        XCTAssertEqual(authored, game.environment)
    }

    func testPortableSubtitlesReplaceGameToolsAndRespectBoundaries() throws {
        let game = try staged()
        var hud = PortableHUD()
        try game.playCutscene("arrival")
        hud.layout(game, width: 480, height: 320)
        let skip = hud.strokes.count
        XCTAssertGreaterThan(skip, 0)
        try game.seekCutscene(to: 15)
        hud.layout(game, width: 480, height: 320)
        XCTAssertGreaterThan(hud.strokes.count, skip)
        // A still shows the caption without a skip prompt it could not answer.
        let live = hud.strokes.count
        hud.layout(game, width: 480, height: 320, skip: false)
        XCTAssertEqual(hud.strokes.count, live - skip)
        try game.seekCutscene(to: 30)
        hud.layout(game, width: 480, height: 320)
        XCTAssertEqual(hud.strokes.count, skip)
    }
}
