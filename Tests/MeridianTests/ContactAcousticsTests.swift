import Foundation
import XCTest
@testable import Meridian

final class ContactAcousticsTests: XCTestCase {
    private let striker = ContactRadiator(.preset(.wood), size: V3(0.08, 0.16, 0.08), radius: 0.04)
    private let panel = ContactRadiator(.preset(.metal), size: V3(1, 0.012, 0.8))

    private func samples(_ excitation: ContactExcitation, count: Int = 8192, seed: UInt64 = 123) -> [Float] {
        var source = ContactResonator(excitation, seed: seed)
        return (0..<count).map { _ in source.sample() }
    }

    private func energy(_ samples: [Float]) -> Double {
        samples.reduce(0) { $0 + Double($1 * $1) }
    }

    private func deck(_ depth: Float? = nil, density: Double = 1000, audio: Bool = true) throws -> Game {
        let game = Game(terrain: false)
        game.usesRecordedAudio = audio
        game.physics.waterDensity = density
        try game.upsert(Entity(id: "Deck", position: D3(0, -0.0625, 0), scale: V3(2, 0.125, 3),
                               solid: true, surface: .wood))
        if let depth {
            var lake = Entity(id: "Puddle", position: .zero)
            lake.basin = BasinSettings(columns: 22, rows: 32, cellSize: 0.05, level: depth, friction: 0)
            try game.upsert(lake)
        }
        game.setView(.firstPerson, at: .zero)
        return game
    }

    func testAnalyticHertzDurationAndForceIntegrateToImpulse() {
        let base = ContactExcitation(striker, panel, effectiveMass: 2, closingSpeed: 3)
        let heavier = ContactExcitation(striker, panel, effectiveMass: 4, closingSpeed: 3)
        let faster = ContactExcitation(striker, panel, effectiveMass: 2, closingSpeed: 6)
        XCTAssertEqual(heavier.duration / base.duration, pow(2, 0.4), accuracy: 1e-9)
        XCTAssertEqual(faster.duration / base.duration, pow(2, -0.2), accuracy: 1e-9)
        XCTAssertEqual(base.peakForce * base.duration * 2 / .pi, base.normalImpulse, accuracy: 1e-9)
        XCTAssertGreaterThan(faster.peakForce, base.peakForce)
        XCTAssertGreaterThan(energy(samples(faster)), energy(samples(base)))
        let swapped = ContactExcitation(panel, striker, effectiveMass: 2, closingSpeed: 3)
        XCTAssertEqual(swapped.duration, base.duration, accuracy: 1e-10)
        XCTAssertEqual(energy(samples(swapped)), energy(samples(base)), accuracy: 1e-4)
    }

    func testDecimalSlabDoesNotCauseAFalseLandingAtSpawn() throws {
        let game = Game(terrain: false)
        try game.upsert(Entity(id: "Slab", position: D3(0, -0.08, 0), scale: V3(5, 0.16, 5), solid: true))
        game.setView(.firstPerson, at: .zero)
        XCTAssertEqual(game.player?.grounded, true)
        game.step(Input(move: V3(0, 0, 2)))
        let step = try XCTUnwrap(game.lastFootfall)
        XCTAssertFalse(step.landing)
        XCTAssertEqual(step.support, "Slab")
        game.setView(.firstPerson, at: D3(0, 0.0001, 0))
        XCTAssertEqual(game.player?.grounded, false)
    }

    func testDistributedLoadingExtendsOnlyTheFrictionComponent() {
        // A compact stiff pair has no flexural modes below the acoustic
        // cutoff. Isolate the excitation without a radiating panel tail.
        let pellet = ContactRadiator(.preset(.metal), size: V3(repeating: 0.008))
        func slip(sweep: Double?) -> ContactExcitation {
            ContactExcitation(pellet, pellet, effectiveMass: 1, closingSpeed: 0, normalImpulse: 2,
                              tangentSpeed: 1.2, frictionWork: 0.11, sweepSeconds: sweep)
        }
        let plain = samples(slip(sweep: nil)), continuous = samples(slip(sweep: 0.08))
        XCTAssertGreaterThan(energy(Array(continuous[2800..<3550])), 0.00001)
        XCTAssertEqual(energy(Array(plain[2800..<3550])), 0)
    }

    func testWaterReactsToLoadingEvenWhenNoSoundIsRequested() throws {
        let silent = try deck(0.035, audio: false), audible = try deck(0.035, audio: true)
        var mixer = GameSound()
        for _ in 0..<32 {
            let walk = Input(move: V3(0, 0, 1.8))
            silent.step(walk)
            audible.step(walk)
            mixer.update(audible)
            _ = mixer.render(frames: 800)
        }
        XCTAssertEqual(silent.basinState("Puddle"), audible.basinState("Puddle"))
        XCTAssertEqual(silent.player, audible.player)
        XCTAssertGreaterThan(try XCTUnwrap(silent.basinReport("Puddle")).peakSpeed, 0)
    }

    func testChangingShapeOrMaterialChangesTheRadiationAndDamping() {
        let a = ContactExcitation(striker, panel, effectiveMass: 1.4, closingSpeed: 4)
        let small = ContactRadiator(panel.material, size: V3(0.6, 0.012, 0.52))
        let b = ContactExcitation(striker, small, effectiveMass: 1.4, closingSpeed: 4)
        var damped = panel.material
        damped.lossFactor = 0.44
        let c = ContactExcitation(striker, ContactRadiator(damped, size: panel.size), effectiveMass: 1.4, closingSpeed: 4)
        let ringing = samples(a), shorter = samples(c)
        XCTAssertNotEqual(ringing, samples(b))
        XCTAssertGreaterThan(energy(Array(ringing.suffix(2048))), energy(Array(shorter.suffix(2048))))
        XCTAssertEqual(ringing, samples(a))
        let quiet = ContactExcitation(striker, panel, effectiveMass: 2, closingSpeed: 0, normalImpulse: 8)
        XCTAssertEqual(energy(samples(quiet)), 0)
        let scrape = ContactExcitation(striker, panel, effectiveMass: 2, closingSpeed: 0,
                                       normalImpulse: 8, tangentSpeed: 0.7, frictionWork: 0.08)
        XCTAssertGreaterThan(energy(samples(scrape)), 1e-5)
    }

    func testWetFootUsesActualLiquidDepthAndReturnsMomentumToTheGrid() throws {
        let dry = try deck(), thin = try deck(0.008), deep = try deck(0.06, density: 1150)
        let input = Input(move: V3(0, 0, 2.7))
        var blocks = [[Float]]()
        for world in [dry, thin, deep] {
            var mixer = GameSound()
            mixer.update(world)
            world.step(input)
            mixer.update(world)
            XCTAssertEqual(world.lastFootfall?.surface, .wood)
            blocks.append(mixer.render(frames: 4096))
        }
        let dryHit = try XCTUnwrap(dry.lastFootfall?.excitation)
        let wetHit = try XCTUnwrap(thin.lastFootfall?.excitation)
        let deepHit = try XCTUnwrap(deep.lastFootfall?.excitation)
        XCTAssertEqual(dryHit.displacedWaterMass, 0)
        XCTAssertEqual(wetHit.waterDepth, 0.008, accuracy: 1e-6)
        XCTAssertEqual(deepHit.waterDepth, 0.06, accuracy: 1e-6)
        XCTAssertEqual(deepHit.waterDensity, 1150)
        XCTAssertGreaterThan(deepHit.waterWork, wetHit.waterWork)
        XCTAssertGreaterThan(wetHit.waterImpulse.norm, 0)
        XCTAssertLessThan(deepHit.waterImpulse.y, 0)
        XCTAssertLessThan(try XCTUnwrap(deep.basinReport("Puddle")?.momentum.y), 0)
        XCTAssertNotEqual(blocks[0], blocks[1])
        XCTAssertNotEqual(blocks[1], blocks[2])
        XCTAssertTrue(blocks.flatMap { $0 }.allSatisfy { $0.isFinite && abs($0) <= 1 })
    }

    func testSimulatedFootwearResolvesNamedSolidsAndSuppressesRecordedBank() throws {
        let game = try deck(audio: false)
        let oak = PhysicalMaterial(density: 605, youngModulus: 12.8e9, lossFactor: 0.07)
        try game.setPhysicalMaterial(oak, named: "Oak")
        var deck = try XCTUnwrap(game.entities["Deck"])
        deck.physicalMaterial = "Oak"
        try game.upsert(deck)
        try game.setFootwear("rubber")
        let clip = try AudioClip(sampleRate: 48_000, frames: [V2](repeating: V2(0.8, 0.8), count: 3000))
        game.register(sound: clip, as: "Author")
        try game.setFootstepSounds(["wood": ["Author"]])
        var mixer = GameSound()
        mixer.update(game)
        game.step(Input(move: V3(0, 0, 3)))
        let hit = try XCTUnwrap(game.lastFootfall?.excitation)
        XCTAssertEqual(hit.a.material, .preset(.rubber))
        XCTAssertEqual(hit.b.material, oak)
        XCTAssertEqual(hit.b.size, V3(2, 0.125, 3))
        XCTAssertEqual(game.lastFootfall?.support, "Deck")
        XCTAssertNil(game.lastFootfall?.sound)
        let scene = SoundScene(game)
        XCTAssertTrue(scene.sources.isEmpty)
        mixer.update(scene)
        XCTAssertGreaterThan(energy(mixer.render(frames: 2048)), 1e-3)
    }

    func testContactHistoryCatchesSkippedTickAndNeverRetriggers() throws {
        let game = Game(terrain: false)
        game.camera.position = D3(0, 1, 2)
        try game.upsert(Entity(id: "Floor", position: D3(0, -0.12, 0), scale: V3(3, 0.24, 3), solid: true,
                               surface: .metal))
        try game.upsert(Entity(id: "Weight", position: D3(0.6, 0.106, 0), scale: V3(repeating: 0.2),
                               velocity: D3(0,-2,0), body: Body(mass: 2, restitution: 0.5, shape: .sphere), surface: .wood))
        var mixer = GameSound()
        mixer.update(game)
        game.step()
        let event = try XCTUnwrap(game.contactSoundEvents.first)
        XCTAssertEqual(event.tick, 1)
        XCTAssertGreaterThan(event.excitation.normalImpulse, 1)
        XCTAssertGreaterThan(event.excitation.impactEnergy, 0)
        XCTAssertEqual(Set([event.excitation.a.material.density, event.excitation.b.material.density]),
                       Set([PhysicalMaterial.preset(.wood).density, PhysicalMaterial.preset(.metal).density]))
        game.step(ticks: 2)
        let scene = SoundScene(game)
        mixer.update(scene)
        var other = mixer
        let first = mixer.render(frames: 433)
        mixer.update(scene)
        let block = first + mixer.render(frames: 3537)
        XCTAssertEqual(block, other.render(frames: 3970))
        let left = stride(from: 0, to: block.count, by: 2).map { block[$0] }
        let right = stride(from: 1, to: block.count, by: 2).map { block[$0] }
        XCTAssertGreaterThan(energy(right), energy(left))
        XCTAssertGreaterThan(energy(right), 1e-6)
        game.step(ticks: 420)
        XCTAssertTrue(game.contactSoundEvents.isEmpty)
        var quiet = GameSound()
        quiet.update(game)
        XCTAssertEqual(energy(quiet.render(frames: 1200)), 0)
    }

    func testSoundPathRespectsDistanceAndTheSampleClock() throws {
        let game = Game(terrain: false)
        let camera = Camera(position: .zero)
        let near = try XCTUnwrap(ContactArrival(point: D3(0, 0, -3.43), game: game, camera: camera, near: 1, reach: 80))
        let far = try XCTUnwrap(ContactArrival(point: D3(0, 0, -6.86), game: game, camera: camera, near: 1, reach: 80))
        XCTAssertEqual(near.delay, 480)
        XCTAssertEqual(far.delay, 960)
        XCTAssertEqual(near.pan.x, 2 * far.pan.x, accuracy: 1e-5)
        let hit = ContactExcitation(striker, panel, effectiveMass: 2, closingSpeed: 1)
        var voices = ContactVoices(limit: 2)
        for i in 0..<20 { voices.trigger(hit, arrival: near, seed: UInt64(i)) }
        XCTAssertEqual(voices.count, 2)
        for _ in 0..<480 { XCTAssertEqual(voices.sample(), .zero) }
        XCTAssertTrue((0..<512).contains { _ in voices.sample() != .zero })
    }

    func testRollingReliefIsDistinctFromDissipatedSlipWork() throws {
        func contact(spin: Float) throws -> ContactExcitation {
            let game = Game(terrain: false)
            try game.upsert(Entity(id: "floor", position: D3(0, -0.0625, 0), scale: V3(4, 0.125, 1.2),
                                   solid: true, surface: .wood))
            try game.upsert(Entity(id: "ball", position: D3(0, 0.1, 0), scale: V3(repeating: 0.2),
                                   velocity: D3(2.2, 0, 0), body: Body(mass: 1.2, angularVelocity: V3(0, 0, spin),
                                                                      shape: .sphere), surface: .metal))
            game.step()
            return try XCTUnwrap(game.contactSoundEvents.first).excitation
        }
        let slide = try contact(spin: 0), roll = try contact(spin: -22)
        XCTAssertGreaterThan(slide.frictionWork, roll.frictionWork)
        XCTAssertGreaterThan(roll.rollingWork, slide.rollingWork)
        XCTAssertGreaterThan(roll.rollingSpeed, 2)
        XCTAssertLessThan(roll.tangentSpeed, 0.01)
        XCTAssertEqual(roll.impactEnergy, 0, accuracy: 1e-6)
        XCTAssertGreaterThan(energy(samples(roll)), 0)
    }
}
