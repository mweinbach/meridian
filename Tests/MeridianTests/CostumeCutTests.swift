import XCTest
@testable import Meridian

final class CostumeCutTests: XCTestCase {
    private func stage() throws -> Game {
        let game = Game(terrain: false)
        try game.upsert(Entity(id: "Carrier", position: D3(0, 1, 0)))
        try game.modelShape(ShapeRecipe(kind: "plane", radius: 0.054, height: 0.339, segments: 12), as: "Knit")
        var scarf = Entity(id: "Scarf", mesh: "Knit", position: D3(-0.05, 0.29, -0.28), pitch: 1.16)
        scarf.parent = "Carrier"
        scarf.cloth = ClothSettings(collisions: false, fabric: FabricSettings(preset: .wool))
        try game.upsert(scarf)
        try game.setCutscene(Cutscene(duration: 20, cameras: [.init(tick: 0, position: D3(1, 2, 3))],
            actors: ["Carrier": [
                .init(tick: 0, position: D3(0.56, 1, -0.27), yaw: 0.7, interpolation: .cut),
                .init(tick: 7, position: D3(0.02, 1, -0.11), yaw: -1.27)
            ]]), named: "Reach")
        game.environment.weather = Weather(wind: V3(1.2, 0.1, -0.3), wetness: 0.35)
        game.setView(.thirdPerson, at: .zero)
        try game.preRoll(ticks: 50)
        return game
    }

    private func check(_ game: Game, file: StaticString = #filePath, line: UInt = #line) throws {
        let report = try XCTUnwrap(game.clothReport("Scarf"), file: file, line: line)
        XCTAssertLessThan(report.maxWarpStrain, 0.04, file: file, line: line)
        XCTAssertLessThan(report.maxWeftStrain, 0.04, file: file, line: line)
        XCTAssertLessThan(report.peakSpeed, 3, file: file, line: line)
    }

    func testMissionTransitionAndInShotCutCarryWetClothWithoutAnImpulse() throws {
        let game = try stage()
        try game.setMission(title: "Shift", steps: [.init(target: "Carrier", title: "Read", cutscene: "Reach")])
        let old = try XCTUnwrap(game.clothReport("Scarf"))
        XCTAssertTrue(game.interact())
        let after = try XCTUnwrap(game.clothReport("Scarf"))
        XCTAssertEqual(after.saturation, old.saturation)
        XCTAssertEqual(after.peakSpeed, old.peakSpeed, accuracy: 0.00005)
        for _ in 0..<10 {
            game.step()
            try check(game)
        }
        try game.seekCutscene(to: 3)
        game.step()
        try check(game)
        XCTAssertTrue(game.skipCutscene())
        game.step()
        try check(game)
        XCTAssertEqual(game.missionStatus?.finished, true)
    }

    func testTriggerAndNaturalReleaseKeepTheSameFixedStepHistoryAcrossSave() throws {
        let game = try stage()
        var trigger = Entity(id: "Gate", position: D3(0, 1, 0), scale: V3(repeating: 3))
        trigger.body = Body(kind: .trigger)
        try game.upsert(trigger)
        try game.setTrigger(TriggerBinding(enter: TriggerAction(cutscene: "Reach"), once: true), on: "Gate")
        game.step()
        XCTAssertEqual(game.playback?.name, "Reach")
        try check(game)
        let restored = Game(terrain: false)
        try restored.load(game.save())
        for _ in 0..<22 {
            game.step()
            restored.step()
            try check(game)
        }
        XCTAssertNil(game.playback)
        XCTAssertEqual(try game.save(), try restored.save())
    }
}
