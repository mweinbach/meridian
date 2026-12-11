import XCTest
@testable import Meridian

final class GamepadTests: XCTestCase {
    func testPromptDeviceIgnoresDriftAndSwitchesOnRealInput() {
        let game = Game(terrain: false)
        var pad = GamepadController()
        pad.update(.init(movement: V2(0.01, -0.03)))
        XCTAssertFalse(pad.showsPrompts)
        pad.update(.init(aim: V2(0.2, 0)))
        pad.update(.init())
        XCTAssertTrue(pad.showsPrompts)
        _ = pad.input(for: game, merging: Input(move: V3(0, 0, 5)))
        XCTAssertFalse(pad.showsPrompts)
        pad.update(.init(buttons: .interact))
        pad.update(.init())
        XCTAssertTrue(pad.showsPrompts)
        pad.reset()
        XCTAssertFalse(pad.showsPrompts)
    }

    func testSticksHaveRadialDeadZoneAndBoundedDiagonalSpeed() {
        let game = Game(terrain: false)
        game.setView(.firstPerson, at: .zero)
        var pad = GamepadController(deadZone: 0.2, turnRate: V2(3, 2))
        let keyboard = Input(move: V3(1, 0, 2), look: V2(0.1, 0.2))
        pad.update(.init(movement: V2(0.11, -0.11), aim: V2(-0.1, 0.1)))
        XCTAssertEqual(pad.input(for: game, merging: keyboard), keyboard)

        pad.update(.init(movement: V2(1, 1), aim: V2(0, 0.6), buttons: .sprint))
        let run = pad.input(for: game, merging: keyboard)
        XCTAssertEqual(run.move.x, run.move.z)
        XCTAssertEqual((run.move * run.move).sum().squareRoot(), 10, accuracy: 0.00001)
        XCTAssertEqual(run.look.x, 0.1)
        XCTAssertEqual(run.look.y, 0.7, accuracy: 0.00001)

        pad.update(.init(movement: V2(0, -1), aim: V2(-1, 0)))
        XCTAssertEqual(pad.input(for: game), Input(move: V3(0, 0, -5), look: V2(-3, 0)))
    }

    func testTapSurvivesSubtickAndResetDropsPendingInput() {
        let game = Game(terrain: false)
        game.setView(.firstPerson, at: .zero)
        var pad = GamepadController()
        pad.update(.init(buttons: [.jump, .view]))
        pad.update(.init())
        XCTAssertEqual(pad.input(for: game).move.y, 1)
        game.advance(Input(), seconds: Game.timeStep / 4)
        let firstTick = pad.input(for: game)
        XCTAssertEqual(firstTick.move.y, 1)
        XCTAssertEqual(game.viewMode, .thirdPerson)
        game.step(firstTick)
        XCTAssertEqual(pad.input(for: game), Input())
        pad.update(.init(movement: V2(1, 0), buttons: [.jump, .view]))
        pad.reset()
        XCTAssertEqual(pad.input(for: game), Input())
        XCTAssertEqual(game.viewMode, .thirdPerson)
    }

    func testOnePressCannotSkipAndCompleteOrRestartTheMission() throws {
        let game = Game(terrain: false)
        try game.upsert(Entity(id: "switch", position: .zero))
        game.setView(.firstPerson, at: .zero)
        try game.setMission(title: "Switch", steps: [
            MissionStep(target: "switch", title: "Off"), MissionStep(target: "switch", title: "On")
        ])
        try game.setCutscene(Cutscene(duration: 60, cameras: [.init(tick: 0, position: .zero)]), named: "Opening")
        try game.playCutscene("Opening")
        var pad = GamepadController()
        for expected in [0, 1, 2, 0] {
            pad.update(.init())
            for _ in 0..<4 {
                pad.update(.init(buttons: .interact))
                game.step(pad.input(for: game))
                XCTAssertNil(game.playback)
                XCTAssertEqual(game.mission?.completedCount, expected)
            }
        }
    }

    func testReplayConsumesLiveButtonEdges() throws {
        let game = Game(terrain: false)
        try game.playReplay(GameReplay(duration: 1, keys: [.init(tick: 0)]))
        var pad = GamepadController()
        pad.update(.init(movement: V2(0, 1), buttons: .view))
        XCTAssertEqual(pad.input(for: game), Input())
        game.step()
        XCTAssertNil(game.replay)
        XCTAssertEqual(pad.input(for: game).move.z, 25)
        XCTAssertEqual(game.viewMode, .fly)
    }
}
