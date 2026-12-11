import XCTest
@testable import Meridian

final class TriggerTests: XCTestCase {
    func testClosedDoorBlocksBothPromptAndInteractionUntilClear() throws {
        let game = try stage()
        try game.upsert(Entity(id: "switch", position: D3(0, 1.1, -2.5), scale: V3(0.2, 0.4, 0.2), solid: true))
        game.setView(.thirdPerson, at: .zero)
        try game.setMission(title: "Room", steps: [MissionStep(target: "switch", title: "Press", radius: 3, requiresSight: true)])
        XCTAssertFalse(try XCTUnwrap(game.missionStatus).canInteract)
        XCTAssertFalse(game.interact())
        try game.slide(Slide(target: "door", to: D3(0, 4, -2), duration: 50))
        game.step(ticks: 5)
        XCTAssertFalse(game.interact())
        game.step(ticks: 45)
        XCTAssertTrue(try XCTUnwrap(game.missionStatus).canInteract)
        XCTAssertTrue(game.interact())
    }

    private func stage() throws -> Game {
        let game = Game(terrain: false)
        try game.upsert(Entity(id: "floor", position: D3(0, -0.5, 0), scale: V3(20, 1, 20), solid: true))
        try game.upsert(Entity(id: "door", position: D3(0, 1, -2), scale: V3(3, 2, 0.1), body: Body(kind: .kinematic)))
        try game.upsert(Entity(id: "zone", position: D3(0, 1, 0), scale: V3(4, 2, 2), hidden: true, body: Body(kind: .trigger)))
        var lamp = Entity(id: "lamp", position: D3(0, 2.2, -1.5), hidden: true)
        lamp.light = PointLight(position: .zero)
        try game.upsert(lamp)
        game.register(sound: try AudioClip(sampleRate: 48000, frames: Array(repeating: V2(0.3, 0.3), count: 48000)), as: "open")
        game.setView(.firstPerson, at: D3(0, 0, 4))
        return game
    }

    func testCrossingOnceReversalAndMidMotionRestore() throws {
        let game = try stage()
        let open = Slide(target: "door", to: D3(0, 4, -2), duration: 40)
        let close = Slide(target: "door", to: D3(0, 1, -2), duration: 30)
        try game.setTrigger(TriggerBinding(enter: TriggerAction(show: "lamp", sound: "open", slide: open),
                                           exit: TriggerAction(hide: "lamp", slide: close)), on: "zone")
        game.step(ticks: 3)
        XCTAssertTrue(game.slides.isEmpty)
        game.setView(.firstPerson, at: .zero)
        game.step()
        XCTAssertEqual(game.triggers["zone"]?.inside, true)
        XCTAssertEqual(game.slides["door"]?.tick, 0)
        XCTAssertEqual(SoundScene(game).sources.first?.offset, 0)
        XCTAssertEqual(game.scene().lights.count, 1)
        let start = D3(0, 1, 0), end = D3(0, 1, -5)
        XCTAssertEqual(game.castSegment(from: start, to: end)?.id, "door")
        game.step(ticks: 20)
        XCTAssertEqual(game.entities["door"]?.position.y, 2.5)
        XCTAssertEqual(game.soundEvents.count, 1)
        XCTAssertNil(game.castSegment(from: start, to: end))
        let copy = Game(terrain: false)
        copy.register(sound: game.sound("open")!, as: "open")
        try copy.load(game.save())
        for level in [game, copy] {
            level.step(ticks: 3)
            XCTAssertEqual(level.soundEvents.count, 1)
            level.setView(.firstPerson, at: D3(0, 0, 3))
            level.step()
            XCTAssertTrue(level.scene().lights.isEmpty)
            XCTAssertEqual(level.slides["door"]?.start, level.entities["door"]?.position)
            level.step(ticks: 30)
            XCTAssertNil(level.slides["door"])
            XCTAssertEqual(level.entities["door"]?.position, close.to)
            XCTAssertEqual(level.entities["door"]?.velocity, .zero)
            XCTAssertEqual(level.castSegment(from: start, to: end)?.id, "door")
        }
        XCTAssertEqual(try game.save(), try copy.save())
    }

    func testSequenceEntryExitAndSingleUseAreDistinctEdges() throws {
        let game = try stage()
        try game.setCutscene(Cutscene(duration: 4, cameras: [.init(tick: 0, position: .zero)]), named: "Reveal")
        let actions = TriggerBinding(enter: TriggerAction(show: "lamp", cutscene: "Reveal"),
                                     exit: TriggerAction(hide: "lamp"), once: true)
        try game.setTrigger(actions, on: "zone")
        XCTAssertThrowsError(try game.setCutscene(nil, named: "Reveal"))
        game.setView(.firstPerson, at: .zero)
        game.step()
        XCTAssertEqual(game.cutsceneStatus?.tick, 0)
        game.step(ticks: 9)
        XCTAssertNil(game.cutsceneStatus)
        XCTAssertEqual(game.entities["lamp"]?.hidden, false)
        game.setView(.firstPerson, at: D3(0, 0, 4))
        game.step()
        XCTAssertEqual(game.triggers["zone"]?.finished, true)
        game.setView(.firstPerson, at: .zero)
        game.step()
        XCTAssertNil(game.playback)
        XCTAssertEqual(game.entities["lamp"]?.hidden, true)
    }

    func testSlideCarriesRiderAndChildColliderThroughTheSpatialIndex() throws {
        let game = Game(terrain: false)
        let origin = D3(1e12, 0, -1e12)
        try game.upsert(Entity(id: "lift", position: origin, scale: V3(4, 1, 4), body: Body(kind: .kinematic)))
        try game.upsert(Entity(id: "rail", position: D3(0.4, 1, 0), scale: V3(0.04, 1, 0.8), parent: "lift", solid: true))
        game.setView(.thirdPerson, at: origin + D3(0, 0.5, 0))
        _ = game.collisionIndex
        try game.slide(Slide(target: "lift", to: origin + D3(3, 5, 0), duration: 90))
        game.step(ticks: 90)
        XCTAssertLessThan((game.player!.feet - origin - D3(3, 5.5, 0)).norm, 0.002)
        XCTAssertEqual(game.player?.supportID, "lift")
        XCTAssertNil(game.lastFootfall)
        let hit = game.castSegment(from: origin + D3(4.6, 7, 0), to: origin + D3(4.6, 5.6, 0))
        XCTAssertEqual(hit?.id, "rail")
    }

    func testInvalidTargetRollbackDeletionAndClonedReferences() throws {
        let game = try stage()
        try game.upsert(Entity(id: "sign", position: .zero, parent: "zone", hidden: true))
        let binding = TriggerBinding(enter: TriggerAction(show: "sign", slide: Slide(target: "door", to: D3(0, 4, -2), duration: 60)))
        try game.setTrigger(binding, on: "zone")
        XCTAssertFalse(game.remove("door"))
        XCTAssertFalse(game.remove("sign"))
        let saved = try game.save()
        XCTAssertThrowsError(try game.setTrigger(TriggerBinding(enter: TriggerAction(sound: "bad")), on: "zone"))
        XCTAssertThrowsError(try game.upsert(Entity(id: "door", position: .zero)))
        XCTAssertThrowsError(try game.setTrigger(binding, on: "floor"))
        XCTAssertThrowsError(try game.slide(Slide(target: "door", to: .zero, duration: 0)))
        XCTAssertEqual(saved, try game.save())
        try game.clone("zone", as: "copy", offset: D3(4, 0, 0))
        XCTAssertEqual(game.triggers["copy"]?.enter?.show, "copy/sign")
        XCTAssertEqual(game.triggers["copy"]?.enter?.slide?.target, "door")
        XCTAssertTrue(game.remove("zone"))
        XCTAssertTrue(game.remove("copy"))
        XCTAssertTrue(game.remove("door"))
    }
}
