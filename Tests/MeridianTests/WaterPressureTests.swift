import XCTest
@testable import Meridian

final class WaterPressureTests: XCTestCase {
    private func stream(gravity: Double = 9.80665, viscosity: Double = 0.001,
                        depth: Double = 0.06, gas: Double = 0.4) throws -> FluidRadiation {
        try XCTUnwrap(FluidRadiation(point: D3(0,0,-1), power: 120, volumeRate: 0.12, head: depth,
                                       density: 1000, gravity: gravity, surfaceTension: 0.073, lengthScale: 0.06,
                                       exposure: 1, entrained: gas, dynamicViscosity: viscosity))
    }

    func testTimingRedistributesTheSamePowerWithoutCreatingASprayLoop() throws {
        func response(gravity: Double, changeAt: Int? = nil) throws -> Double {
            var envelope = WaterPressureEnvelope()
            var control = SplashRelease(try stream(gravity: gravity, gas: 1))
            let input = V3(0.01, 0.025, 1)
            var total = D3.zero, moment = 0.0
            for i in 0..<96_000 {
                if changeAt == i { control = SplashRelease(try stream(gravity: 28, gas: 0)) }
                let value = envelope.sample(power: i == 0 ? input : .zero, release: control)
                total += D3(value * value)
                moment += Double(i) * Double(value.z * value.z)
            }
            for axis in 0..<3 { XCTAssertEqual(total[axis], Double(input[axis]), accuracy: 0.0001) }
            return moment / total.z
        }
        let earth = try response(gravity: 9.80665)
        XCTAssertGreaterThan(try response(gravity: 2.45), earth)
        XCTAssertLessThan(try response(gravity: 0), earth)
        XCTAssertLessThan(try response(gravity: 9.80665, changeAt: 600), earth)
        let viscous = SplashRelease(try stream(viscosity: 12))
        XCTAssertLessThan(viscous.fraction, SplashRelease(try stream()).fraction)
    }

    func testSmallSecondLoadCannotRetimeTheFirstSpray() throws {
        let slow = SplashRelease(try stream(gravity:2.45,gas:1))
        let fast = SplashRelease(try stream(gravity:32,gas:1))
        var a = WaterPressureEnvelope(), b = a
        var energy = D3.zero, difference = 0.0
        for i in 0..<80_000 {
            let initial = i == 0 ? V3(0.4,0.6,1) : .zero
            let input = i == 800 ? V3(0.000004,0.000006,0.00001) : initial
            let control = a.sample(power:initial,release:slow,discreteLoads:true)
            let actual = b.sample(power:input,release:i < 800 ? slow : fast,discreteLoads:true)
            energy += D3(actual * actual)
            difference += abs(Double(control.z*control.z - actual.z*actual.z))
        }
        XCTAssertEqual(energy.x + energy.y,1.00001,accuracy:0.0001)
        XCTAssertEqual(energy.z,1.00001,accuracy:0.0001)
        XCTAssertLessThan(difference,0.001)
    }

    func testChangingHydrostaticHeadDoesNotSweepTheBroadbandFilter() throws {
        let camera = Camera(position: .zero)
        let shallow = try XCTUnwrap(FluidSoundSource(id: "flow", flow: stream(depth: 0.001), camera: camera))
        let deep = try XCTUnwrap(FluidSoundSource(id: "flow", flow: stream(depth: 0.5), camera: camera))
        XCTAssertEqual(shallow.tone.filters, deep.tone.filters)
        XCTAssertEqual(shallow.tone.highPass, deep.tone.highPass)
        XCTAssertLessThan(shallow.tone.spectrum.pressure, deep.tone.spectrum.pressure)
        let noAir = BubbleSpectrum(try stream(gas: 0))
        XCTAssertEqual(noAir.rate, 0)
        var bubbles = BubbleCloud(seed: 5)
        for _ in 0..<2000 { XCTAssertEqual(bubbles.field(noAir, rms: 0.1), .zero) }
    }

    func testEntrainedPulsesSettleWithoutSustainingASweptNote() throws {
        let spectrum = BubbleSpectrum(try stream())
        for seed: UInt64 in 1...16 {
            // Stop admitting air after the first arrival so the next
            // pulse cannot mask the pitch or decay of this one.
            var cloud = BubbleCloud(seed: seed)
            var last: Float = 0
            for _ in 0..<12_000 {
                last = cloud.field(spectrum, rms: 0.095).x
                if last != 0 { break }
            }
            var crossings = [Float](), peak = abs(last), tail: Float = 0
            for i in 1...4800 {
                let x = cloud.field(nil, rms: 0).x
                if x == 0 { break }
                if x.sign != last.sign {
                    crossings.append(Float(i) - x / (x - last))
                    if crossings.count == 15 { break }
                }
                if crossings.count < 4 { peak = max(peak, abs(x)) }
                if crossings.count >= 11 { tail = max(tail, abs(x)) }
                last = x
            }
            guard crossings.count == 15 else { return XCTFail("Missing pulse for seed \(seed)") }
            // Compare two whole periods near onset and five cycles later.
            let early = crossings[4] - crossings[0], late = crossings[14] - crossings[10]
            XCTAssertEqual(early / late, 1, accuracy: 0.07, "Pitch drift for seed \(seed)")
            XCTAssertLessThan(tail / peak, 0.18, "Sustained ring for seed \(seed)")
        }
    }

    func testAerationAddsIntermittentBurstsWithoutReplacingThemWithHiss() throws {
        // Track 5 ms pressure variation and sample-to-sample differences
        // at fixed power. A gain change alone cannot satisfy these ratios.
        func measure(_ air: Double) throws -> (rms: Double, variation: Double, roughness: Double) {
            let tone = WaterTone(try stream(gas: air))
            var field = WaterPressureField(tone, seed: 3)
            var prior = 0.0, changes = 0.0, total = 0.0, sum = 0.0
            for _ in 0..<200 {
                var energy = 0.0
                for _ in 0..<240 {
                    let x = Double(field.sample(tone, spread: V2(1,0)).x)
                    changes += (x - prior) * (x - prior)
                    prior = x
                    energy += x * x
                }
                total += energy
                sum += sqrt(energy / 240)
            }
            let mean = sum / 200, rms = sqrt(total / 48_000)
            return (rms, sqrt(rms * rms - mean * mean) / mean, changes / total)
        }
        let smooth = try measure(0), froth = try measure(0.4)
        XCTAssertEqual(froth.rms / smooth.rms, 1, accuracy: 0.25)
        XCTAssertGreaterThan(froth.variation, smooth.variation * 1.4)
        XCTAssertGreaterThan(froth.roughness, 0.02)
        XCTAssertLessThan(froth.roughness, 0.18)
    }

    func testInterfaceCullsBackFacingReflectionsBeforeChoosingTheStrongest() throws {
        let game = Game(terrain: false)
        game.physics.reflectionPaths = 1
        try game.upsert(Entity(id: "floor", position: D3(0,-0.25,-1), scale: V3(6,0.2,6),
                               solid: true, surface: .metal))
        try game.upsert(Entity(id: "side", position: D3(1.1,0.7,-1), scale: V3(0.2,3,6),
                               solid: true, surface: .wood))
        let listener = D3(0,1,0), source = D3(0,0,-2)
        let up = D3(0,1,0)
        func paths(_ axis: D3?) -> [String] {
            game.acousticPath(from: listener, to: source, atInterface: true, surfaceNormal: axis).reflections.map(\.entity)
        }
        XCTAssertEqual(paths(nil), ["floor"])
        XCTAssertEqual(paths(up), ["side"])
        XCTAssertEqual(paths(-up), ["floor"])
        XCTAssertEqual(game.acousticPath(from: listener, to: source).reflections.first?.entity, "floor")
    }

    func testFiniteSourceSuppressesCoherentCombWithoutLosingFlightTime() throws {
        let game = Game(terrain: false)
        try game.upsert(Entity(id: "wall", position: D3(1.5,0,-0.5), scale: V3(0.2,6,6),
                               solid: true, surface: .metal))
        let camera = Camera(position: .zero)
        let flow = try stream()
        let path = game.acousticPath(from: camera.position, to: flow.point)
        let first = try XCTUnwrap(path.reflections.first)
        let cue = try XCTUnwrap(FluidSoundSource(id: "flow", flow: flow, camera: camera, propagation: path))
        let spread = try XCTUnwrap(cue.echoes.first)
        let point = ReflectionTap(first, camera: camera, samplesPerMeter: 48000/343, base: cue.delayedFrames, level: 1)
        XCTAssertEqual(spread.left, point.left)
        XCTAssertEqual(spread.right, point.right)
        XCTAssertGreaterThan(spread.filter, 0)
        XCTAssertLessThan(spread.filter, point.filter * 0.3)
    }

    func testWaterMonitorRejectsWeatherAndRecordingsAndClearsThePriorScene() throws {
        let game = Game(terrain: false)
        game.environment.weather = Weather(wind: V3(4,0,2), rain: 1)
        let clip = try AudioClip(sampleRate: 48_000, frames: Array(repeating: V2(0.3,0.4), count: 9600))
        game.register(sound: clip, as: "noise")
        try game.playSound("noise", at: .zero)
        let before = try game.save()
        var sound = GameSound()
        sound.update(game)
        XCTAssertTrue(sound.render(frames: 800).contains { $0 != 0 })
        sound.update(SoundScene(game, waterOnly: true))
        XCTAssertTrue(sound.render(frames: 2400).allSatisfy { $0 == 0 })
        XCTAssertEqual(try game.save(), before)
        game.environment.ocean = Ocean(height: 0, windSpeed: 5)
        let flat = try AudioClip(wave: GameSound.preview(game, frames: 6400, simulating: Input(), waterOnly: true))
        XCTAssertTrue(flat.frames.allSatisfy { $0 == .zero })
        game.environment.ocean = Ocean(height: 0.5)
        let moving = try AudioClip(wave: GameSound.preview(game, frames: 6400, simulating: Input(), waterOnly: true))
        XCTAssertTrue(moving.frames.contains { $0 != .zero })
        XCTAssertEqual(game.tick, 0)
        XCTAssertTrue(game.usesRecordedAudio)
    }

    func testWaterMonitorSeparatesWetSolePressureFromDryFootMovement() throws {
        let g = Game(terrain: false)
        try g.upsert(Entity(id: "deck", position: D3(0,-0.05,0), scale: V3(3,0.1,4), solid: true, surface: .wood))
        g.setView(.firstPerson, at: .zero)
        func capture(_ waterOnly: Bool) throws -> [V2] {
            try AudioClip(wave: GameSound.preview(g, frames: 9600, simulating: Input(move: V3(0,0,2)),
                                                  solo: "player", waterOnly: waterOnly)).frames
        }
        XCTAssertTrue(try capture(true).allSatisfy { $0 == .zero })
        XCTAssertTrue(try capture(false).contains { $0 != .zero })
        var pool = Entity(id: "pool", position: .zero)
        pool.basin = BasinSettings(columns: 16, rows: 20, cellSize: 0.08, level: 0.04)
        try g.upsert(pool)
        let saved = try g.save()
        let liquid = try capture(true)
        XCTAssertTrue(liquid.contains { $0 != .zero })
        XCTAssertNotEqual(liquid, try capture(false))
        XCTAssertEqual(try g.save(), saved)
    }

    func testASealedSubmergedContactCannotDrawFreshAirFromTheSurface() throws {
        let side = ContactRadiator(.preset(.metal), size: V3(repeating: 0.2), radius: 0.1)
        func sample(_ depth: Double) throws -> ContactWater {
            let hit = ContactExcitation(side, side, effectiveMass: 1.5, closingSpeed: 2,
                                        waterDepth: depth, waterVelocity: D3(0,-2,0))
            return try XCTUnwrap(ContactWater(hit, seed: 1))
        }
        let surface = try sample(0.02), submerged = try sample(0.25)
        XCTAssertGreaterThan(surface.tone.spectrum.rate, 0)
        XCTAssertGreaterThan(surface.tone.release.fraction, 0)
        XCTAssertEqual(submerged.tone.spectrum.rate, 0)
        XCTAssertEqual(submerged.tone.release.fraction, 0)
        XCTAssertGreaterThan(submerged.tone.spectrum.pressure, surface.tone.spectrum.pressure)
    }

    func testContinuousWetSlipDoesNotRetriggerAnAttackAtEveryPhysicsTick() throws {
        let faces = ContactRadiator(.preset(.wood), size: V3(0.15,0.06,0.23), radius: 0.05)
        let slip = ContactExcitation(faces, faces, effectiveMass: 2, closingSpeed: 0, normalImpulse: 1,
                                     tangentSpeed: 0.8, frictionWork: 0.02, waterDepth: 0.012,
                                     waterVelocity: D3(0.8,0,0))
        var wet = try XCTUnwrap(ContactWater(slip, seed: 4))
        XCTAssertTrue(wet.continuous)
        XCTAssertEqual(wet.duration, 800)
        var last = [Float]()
        for tick in 0..<24 {
            for frame in 0..<800 {
                _ = wet.sample(age: frame)
                if tick == 23 { last.append(wet.level) }
            }
        }
        XCTAssertGreaterThan(try XCTUnwrap(last.min()), 0)
        XCTAssertLessThan(try XCTUnwrap(last.max()) - XCTUnwrap(last.min()), wet.peak * 0.001)
        XCTAssertEqual(wet.sample(age: wet.end), 0)
    }

    func testSameSeedAndSurfaceProducesTheSameWaterAcrossPartialAudioBlocks() throws {
        let game = Game(seed: 640, terrain: false)
        game.environment.ocean = Ocean(height: 0.7, windSpeed: 7, breakers: [
            Ocean.Breaker(center: SIMD2(0,-2), direction: V2(0,1), width: 2.1, height: 1, firstTick: 0)
        ])
        game.environment.weather = Weather(wind: V3(5,0,-1), rain: 1)
        let scene = SoundScene(game, waterOnly: true)
        var one = GameSound(), many = GameSound()
        one.update(scene)
        many.update(scene)
        let a = one.render(frames: 9600)
        let b = many.render(frames: 49) + many.render(frames: 4908) + many.render(frames: 4643)
        XCTAssertEqual(a, b)
        XCTAssertTrue(a.contains { abs($0) > 0.01 })
        XCTAssertTrue(a.allSatisfy { $0.isFinite && abs($0) < 1 })
    }
}
