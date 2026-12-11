import XCTest
@testable import Meridian

final class ReplayTests: XCTestCase {
    func testInputAndButtonEdgesSurviveReloadAndReturnToPlayer() throws {
        let game = Game(terrain: false)
        try game.upsert(Entity(id: "floor", position: D3(0, -0.5, 0), scale: V3(10, 1, 10), solid: true, surface: .metal))
        try game.upsert(Entity(id: "contact", position: D3(0, 0, -2)))
        game.setView(.firstPerson, at: .zero)
        try game.setMission(title: "Test", steps: [
            MissionStep(target: "contact", title: "Once", radius: 2),
            MissionStep(target: "contact", title: "Again", radius: 2)
        ])
        let replay = GameReplay(duration: 40, keys: [
            .init(tick: 2, move: V3(0, 0, 6)), .init(tick: 22, action: .interact),
            .init(tick: 35, action: .interact)
        ])
        try game.playReplay(replay)
        let live = Input(move: V3(4, 0, 0))
        game.step(live, ticks: 15)
        XCTAssertEqual(game.player!.feet.z, -1.3, accuracy: 0.00001)
        XCTAssertEqual(game.player!.feet.x, 0)
        XCTAssertEqual(game.replay?.tick, 15)
        let copy = try game.fork()
        game.step(live, ticks: 19)
        XCTAssertEqual(game.mission?.completedCount, 1)
        game.step(live, ticks: 6)
        XCTAssertEqual(game.mission?.completedCount, 2)
        XCTAssertNil(game.replay)
        copy.step(ticks: 25)
        XCTAssertEqual(try game.save(), try copy.save())
        game.step(live)
        XCTAssertGreaterThan(game.player!.feet.x, 0)
    }

    func testInvalidKeysAndPausedSequenceDoNotConsumeInputs() throws {
        let game = Game(terrain: false)
        try game.setCutscene(Cutscene(duration: 50, cameras: [CameraKey(tick: 0, position: .zero)]), named: "Intro")
        try game.playCutscene("Intro")
        try game.playReplay(GameReplay(duration: 17, keys: [.init(tick: 4, action: .interact), .init(tick: 6, move: V3(0, 0, 3))]))
        game.pauseCutscene()
        let before = try game.save()
        game.advance(Input(), seconds: 0.017)
        XCTAssertThrowsError(try game.playReplay(GameReplay(duration: 10, keys: [.init(tick: 3), .init(tick: 3)])))
        XCTAssertThrowsError(try game.playReplay(GameReplay(duration: 10, keys: [.init(tick: 10)])))
        XCTAssertEqual(before, try game.save())
        game.pauseCutscene(false)
        game.step(ticks: 5)
        XCTAssertNil(game.playback)
        game.step(ticks: 12)
        XCTAssertEqual(game.camera.position.z, -0.55, accuracy: 0.00001)
    }
}
