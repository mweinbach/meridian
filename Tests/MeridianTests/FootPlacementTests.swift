import XCTest
@testable import Meridian

final class FootPlacementTests: XCTestCase {
    private func seam(step: Double = 0) throws -> Game {
        let game = Game(terrain: false)
        for side in [-1.0, 1.0] {
            let y = side < 0 ? 0 : step
            try game.upsert(Entity(id: side < 0 ? "left" : "right", position: D3(side * 2, y - 0.5, 0),
                                   scale: V3(4, 1, 100), solid: true, surface: side < 0 ? .wood : .metal))
        }
        game.setView(.thirdPerson, at: D3(0, step, 0))
        return game
    }

    /// Compare every sole vertex against the actual surface in world space.
    private func checkSoles(_ game: Game, height: (D3) -> Double) throws {
        let player = try XCTUnwrap(game.player)
        let rest = try XCTUnwrap(player.draws(camera: game.camera, cinematic: true).last)
        let actual = try XCTUnwrap(game.scene().allDraws.last)
        XCTAssertTrue(rest.mesh.topology === actual.mesh.topology)
        var count = 0
        for (base, posed) in zip(rest.mesh.vertices, actual.mesh.vertices) where base.position.y == 0 {
            let world = game.camera.position + D3(actual.transform(posed.position))
            XCTAssertEqual(world.y, height(world), accuracy: 0.0001)
            count += 1
        }
        XCTAssertGreaterThan(count, 40)
    }

    func testSolesConformToDifferentStepHeightsAndInclinedDeck() throws {
        let seam = try seam(step: 0.18)
        try checkSoles(seam) { $0.x < 0 ? 0 : 0.18 }
        let game = Game(terrain: false)
        let angle: Float = 0.28
        try game.upsert(Entity(id: "ramp", position: D3(0, -0.5 / cos(Double(angle)), 0), scale: V3(8, 1, 8),
                               solid: true, pitch: angle))
        game.setView(.thirdPerson, at: .zero)
        try checkSoles(game) { -$0.z * tan(Double(angle)) }
    }

    func testAlternatingFeetChooseTheCorrectSurfaceAtASeam() throws {
        let game = try seam()
        var surfaces: [FootstepSurface] = []
        for _ in 0..<75 {
            game.step(Input(move: V3(0, 0, 4)))
            guard let step = game.lastFootfall, step.tick == game.tick else { continue }
            XCTAssertEqual(step.surface, step.left ? .wood : .metal)
            XCTAssertEqual(step.point.x < 0, step.left)
            surfaces.append(step.surface)
        }
        XCTAssertGreaterThan(surfaces.count, 3)
        XCTAssertEqual(Set(surfaces), [.metal, .wood])
    }

    func testCoincidentActorStepsRetainStereoAndExpireWithoutRetriggering() throws {
        let game = try seam()
        game.setView(.fly)
        game.camera.position = D3(0, 1.4, 0)
        for side in [-1.0, 1.0] {
            let id = side < 0 ? "a" : "b"
            try game.upsert(Entity(id: id, position: D3(side * 2, 0, 0)))
            try game.navigate(id, to: D3(side * 2, 0, -5), speed: 3)
        }
        var mixer = GameSound()
        mixer.update(game)
        game.step(ticks: 15)
        mixer.update(game)
        game.step(ticks: 10)
        let scene = SoundScene(game)
        XCTAssertEqual(scene.footsteps.map(\.event.actor), ["a", "b"])
        XCTAssertGreaterThan(scene.footsteps[0].pan.x, scene.footsteps[0].pan.y)
        XCTAssertGreaterThan(scene.footsteps[1].pan.y, scene.footsteps[1].pan.x)
        mixer.update(scene)
        mixer.update(scene)
        XCTAssertEqual(mixer.footstepVoiceCount, 2)
        XCTAssertTrue(mixer.render(frames: 2048).contains { abs($0) > 0.005 })
        game.step(ticks: 13)
        XCTAssertTrue(game.recentFootfalls.isEmpty)
        // The low-loss metal support can still be vibrating after the
        // wooden one dies out. Reposting the same snapshot must not renew it.
        let halfTail = Int(ContactResonator.maximumTailSeconds * 24_000)
        _ = mixer.render(frames: halfTail)
        XCTAssertEqual(mixer.footstepVoiceCount, 1)
        mixer.update(scene)
        _ = mixer.render(frames: halfTail + 24_000)
        XCTAssertEqual(mixer.footstepVoiceCount, 0)
        mixer.update(scene)
        XCTAssertEqual(mixer.footstepVoiceCount, 0)
    }

    func testRecordedContactsStartAtSampleZeroAndTailsCanOverlap() throws {
        let game = try seam()
        let clip = try AudioClip(sampleRate: 48000, frames: Array(repeating: V2(0.6, 0.6), count: 48000))
        game.register(sound: clip, as: "boot")
        try game.setFootstepSounds(["wood": ["boot"], "metal": ["boot"]])
        let walk = Input(move: V3(0, 0, 5))
        game.step(walk)
        XCTAssertEqual(SoundScene(game).sources.first?.offset, 0)
        game.step(walk, ticks: 20)
        let control = SoundScene(game)
        XCTAssertEqual(control.sources.count, 2)
        XCTAssertEqual(control.sources.map(\.offset).max(), 16000)
        XCTAssertTrue(control.footsteps.isEmpty)
        let saved = try game.save()
        try game.load(saved)
        XCTAssertEqual(SoundScene(game).sources.map(\.offset), control.sources.map(\.offset))
    }
}
