import Foundation
import XCTest
@testable import Meridian

final class FluidSoundTests: XCTestCase {
    private func impulse(_ speed: Float = 2, surface: FootstepSurface = .metal,
                         moving: Bool = false, at origin: D3 = .zero) throws -> Game {
        let game = Game(terrain: false)
        game.physics.gravity = 0
        game.camera = Camera(position: origin + D3(-3, 0, 0))
        var tank = Entity(id: "tank", position: origin)
        tank.liquid = LiquidSettings(size: V3(repeating: 1), spacing: 0.1,
            fillMin: V3(0.39, 0.45, 0.45), fillMax: V3(0.49, 0.55, 0.55),
            initialVelocity: V3(speed, 0, 0), viscosity: 0)
        try game.upsert(tank)
        try game.upsert(Entity(id: "stop", position: origin + D3(0.1,0,0),
            scale: V3(0.2,0.4,0.4), solid: true, body: moving ? Body() : nil, surface: surface))
        game.step()
        return game
    }

    private func energy(_ samples: [Float]) -> V2 {
        var sum = V2.zero
        for i in stride(from: 0, to: samples.count, by: 2) {
            let v = V2(samples[i], samples[i+1])
            sum += v * v
        }
        return sum
    }

    func testInelasticWorkIsSeparateFromMomentumThatTheBodyKeeps() throws {
        let fixed = try impulse()
        let mobile = try impulse(moving: true)
        let blocked = try XCTUnwrap(fixed.liquidState("tank")?.dissipation)
        let shared = try XCTUnwrap(mobile.liquidState("tank")?.dissipation)
        // A litre at 2 m/s carries 2 J. The equal-mass collision leaves
        // 0.5 J of translation on each side and dissipates the other 1 J.
        XCTAssertEqual(blocked.energy, 2, accuracy: 0.00001)
        XCTAssertEqual(shared.energy, 1, accuracy: 0.00001)
        XCTAssertEqual(shared.boundaryEnergy, shared.energy, accuracy: 0.00001)
        XCTAssertEqual(try XCTUnwrap(mobile.fluidRadiation("tank")).power, 60, accuracy: 0.001)
        let faster = try XCTUnwrap(impulse(4).fluidRadiation("tank"))
        let slow = try XCTUnwrap(fixed.fluidRadiation("tank"))
        XCTAssertEqual(faster.power / slow.power, 4, accuracy: 0.0001)
        XCTAssertEqual(slow.speed, 2, accuracy: 1e-6)
        XCTAssertEqual(slow.volumeRate, 0.06, accuracy: 1e-7)
        let rubber = try XCTUnwrap(impulse(surface: .rubber).fluidRadiation("tank"))
        XCTAssertEqual(slow.power, rubber.power)
        XCTAssertGreaterThan(slow.coupling, 10 * rubber.coupling)
        let hard = try XCTUnwrap(FluidSoundSource(id: "a", flow: slow, camera: fixed.camera))
        let soft = try XCTUnwrap(FluidSoundSource(id: "a", flow: rubber, camera: fixed.camera))
        XCTAssertGreaterThan(hard.tone.filters.z, soft.tone.filters.z)
        XCTAssertEqual(hard.tone.spectrum.radius(0.5), soft.tone.spectrum.radius(0.5))
        XCTAssertEqual(slow.pressure, 101325)
        fixed.step()
        XCTAssertNil(fixed.fluidRadiation("tank"))
    }

    func testMinnaertPressurePulseAndNonAudibleLimits() {
        func f(_ radius: Float, _ pressure: Float, _ density: Float) -> Float {
            BubbleCloud.frequency(radius: radius, pressure: pressure, density: density)
        }
        let base = f(0.001, 101325, 1000)
        XCTAssertEqual(base, 3283, accuracy: 2)
        XCTAssertEqual(f(0.002, 101325, 1000) * 2, base, accuracy: 0.01)
        XCTAssertEqual(f(0.001, 405300, 1000), base * 2, accuracy: 0.01)
        XCTAssertEqual(f(0.001, 101325, 4000), base * 0.5, accuracy: 0.01)
        var cloud = BubbleCloud(seed: 45)
        cloud.excite(radius: 0.00001, pressure: 101325, density: 1000, gain: 1)
        XCTAssertEqual(cloud.sample(), 0)
        cloud.excite(radius: 0.001, pressure: 101325, density: 1000, gain: 1)
        var first: Float = 0, tail: Float = 0, zeroes = 0
        var prev: Float = 0
        for i in 0..<4800 {
            let p = cloud.sample()
            if i < 480 {
                first += p * p
                if prev * p < 0 { zeroes += 1 }
            }
            if i >= 4320 { tail += p * p }
            prev = p
        }
        XCTAssertGreaterThan(first, 1)
        XCTAssertEqual(Float(zeroes) * 50, base, accuracy: 70)
        XCTAssertEqual(tail, 0)
    }

    func testGravitySetsDropEnergyAndThereIsNoSupportHum() throws {
        func drop(_ gravity: Double) throws -> (Double, Int) {
            let game = Game(terrain: false)
            game.physics.gravity = gravity
            var drop = Entity(id: "drop", position: .zero)
            drop.liquid = LiquidSettings(size: V3(repeating: 1), spacing: 0.1,
                fillMin: V3(repeating: 0.45), fillMax: V3(repeating: 0.55), viscosity: 0)
            try game.upsert(drop)
            var loss = 0.0, tick = 0
            for _ in 0..<120 {
                game.step()
                if let source = game.fluidRadiation("drop") {
                    loss += source.power * Game.timeStep
                    tick = game.tick
                    XCTAssertGreaterThan(source.pressure, 101325)
                }
            }
            XCTAssertNil(game.fluidRadiation("drop"))
            var mixer = GameSound()
            mixer.update(game)
            XCTAssertTrue(mixer.render(frames: 1000).allSatisfy { $0 == 0 })
            return (loss, tick)
        }
        let earth = try drop(9.80665), quarter = try drop(9.80665 / 4)
        XCTAssertEqual(earth.0, 0.45 * 9.80665, accuracy: 0.16)
        XCTAssertEqual(earth.0 / quarter.0, 4, accuracy: 0.25)
        XCTAssertEqual(quarter.1, 2 * earth.1, accuracy: 2)
        XCTAssertEqual(try drop(0).0, 0)
    }

    func testJetMeasuresActualDischargeAndDryInletHasNone() throws {
        let jet = LiquidJet(center: V3(-0.4, -0.25, 0), radius: 0.26, velocity: V3(1.4, 2, 0),
                            nozzleRadius: 0.045, turbulence: 0.06)
        func meter(_ active: Bool) throws -> (Double, Double, Double) {
            let game = Game(terrain: false)
            var volume = Entity(id: "rinse", position: .zero)
            var pump = jet
            if !active { pump.center.y = 0.42 }
            volume.liquid = LiquidSettings(size: V3(1.4, 1, 0.5), spacing: 0.1,
                                         fillMax: V3(1,0.3,1), iterations: 2, jet: pump)
            try game.upsert(volume)
            game.camera.position = D3(0, 0.5, 2)
            var power = 0.0, discharge = 0.0
            var sound = GameSound(), intensity = 0.0
            for _ in 0..<60 {
                game.step()
                discharge += game.liquidState("rinse")?.dissipation?.dischargedVolume ?? 0
                power += game.fluidRadiation("rinse")?.power ?? 0
                sound.update(game)
                intensity += Double(energy(sound.render(frames: 800)).sum())
            }
            return (discharge, power, intensity)
        }
        let running = try meter(true), dry = try meter(false)
        XCTAssertGreaterThan(running.0, 0.005)
        XCTAssertLessThanOrEqual(running.0, Double(Float.pi * 0.045 * 0.045 * length(jet.velocity)) + 0.00001)
        XCTAssertEqual(dry.0, 0)
        XCTAssertGreaterThan(running.1, dry.1)
        XCTAssertGreaterThan(running.2, dry.2)
    }

    func testSourceDelayOcclusionAndStereoAtLargeCoordinates() throws {
        let game = try impulse(at: D3(1e11, 0, -1e11))
        let source = try XCTUnwrap(game.fluidRadiation("tank"))
        let cue = try XCTUnwrap(FluidSoundSource(id: "a", flow: source, camera: game.camera))
        let shadow = try XCTUnwrap(FluidSoundSource(id: "a", flow: source, camera: game.camera,
                                                    transmission: AcousticTransmission(gain: 0.25, filter: 0.115)))
        var farther = game.camera
        farther.position = source.point + 2 * (game.camera.position - source.point)
        let far = try XCTUnwrap(FluidSoundSource(id: "a", flow: source, camera: farther))
        XCTAssertEqual(cue.pressure.y, 2 * far.pressure.y, accuracy: 0.00001)
        XCTAssertEqual(cue.pressure.y, 4 * shadow.pressure.y, accuracy: 0.00001)
        XCTAssertGreaterThan(cue.pressure.y, 4 * cue.pressure.x)
        var voice = FluidMixer()
        voice.update([cue], tick: game.tick, seed: 88)
        for _ in 0..<cue.delayedFrames { XCTAssertEqual(voice.sample(), .zero) }
        let firstArrival = voice.sample()
        XCTAssertEqual(firstArrival.x, 0)
        XCTAssertNotEqual(firstArrival.y, 0)
        for _ in 1..<Int(abs(cue.interaural)) { XCTAssertEqual(voice.sample().x, 0) }
        XCTAssertNotEqual(voice.sample().x, 0)
        var camera = game.camera
        camera.position.x += 100
        XCTAssertTrue(FluidSoundSource.capture(game, camera: camera).isEmpty)
    }

    func testPressureIsPowerNormalizedAcrossDifferentFlowSpectra() throws {
        func output(_ speed: Double) throws -> (Double, Double) {
            let flow = try XCTUnwrap(FluidRadiation(point: D3(0,0,-1), power: 60,
                volumeRate: 0.12 / (speed * speed), head: 0.08, density: 1000, gravity: 9.80665,
                surfaceTension: 0.073, lengthScale: 0.05, exposure: 0))
            let source = try XCTUnwrap(FluidSoundSource(id: "flow", flow: flow,
                                          camera: Camera(position: .zero)))
            var mixer = FluidMixer()
            var total = 0.0
            for tick in 0..<24 {
                mixer.update([source], tick: tick, seed: 1)
                for _ in 0..<800 {
                    let sample = Double(mixer.sample().x)
                    if tick >= 4 { total += sample * sample }
                }
            }
            return (sqrt(total / 16000), Double(source.pressure.x))
        }
        for speed in [0.3, 3, 8] {
            let (measured, requested) = try output(speed)
            XCTAssertGreaterThan(measured, 0.02)
            XCTAssertEqual(measured, requested, accuracy: requested * 0.2)
        }
    }

    func testAnAirGapBreaksThePressureColumnAboveAnImpact() throws {
        let game = Game(terrain: false)
        game.physics.gravity = 0
        var e = Entity(id: "stack", position: .zero)
        e.liquid = LiquidSettings(size: V3(0.1, 0.8, 0.1), spacing: 0.1,
                                  fillMax: V3(1, 0.25, 1), viscosity: 0)
        try game.upsert(e)
        let lower = D3(0, -0.35, 0)
        XCTAssertEqual(try XCTUnwrap(game.fluidContact(at: lower)).depth, 0.15, accuracy: 1e-5)
        try game.stirLiquid("stack", at: D3(0,-0.25,0), velocity: V3(0,1,0), radius: 0.04)
        game.step(ticks: 15)
        try game.stirLiquid("stack", at: lower, velocity: V3(0,-1,0), radius: 0.04)
        game.physics.gravity = WorldPhysics.standardGravity
        game.step()
        let airborne = try XCTUnwrap(game.liquidState("stack")).positions[1]
        XCTAssertGreaterThan(airborne.y, -0.12)
        XCTAssertLessThan(airborne.y, 0.2)
        let event = try XCTUnwrap(game.fluidRadiation("stack"))
        let column = try XCTUnwrap(game.fluidContact(at: event.point))
        XCTAssertEqual(event.head, 0.05, accuracy: 1e-5)
        XCTAssertEqual(event.pressure, game.physics.airPressure + column.pressure, accuracy: 0.001)
    }

    func testHorizontalImpulseCannotBecomeSilentAtLowSubstepCount() throws {
        for count in [1, 2, 6] {
            for solid in [false, true] {
                let game = Game(terrain: false)
                var tank = Entity(id: "pool", position: .zero)
                let start: Float = solid ? 0.4 : 0.9
                tank.liquid = LiquidSettings(size: V3(repeating: 1), spacing: 0.1,
                    fillMin: V3(start, 0.45, 0.45), fillMax: V3(start + 0.1, 0.55, 0.55),
                    initialVelocity: V3(0.15,0,0), viscosity: 0, substeps: count)
                try game.upsert(tank)
                if solid {
                    try game.upsert(Entity(id: "block", position: D3(0.1,0,0), scale: V3(0.2,0.5,0.5), solid: true))
                }
                game.step()
                let record = try XCTUnwrap(game.liquidState("pool")?.dissipation)
                XCTAssertEqual(record.boundaryEnergy, 0.5 * 0.15 * 0.15, accuracy: 1e-6)
                XCTAssertNotNil(game.fluidRadiation("pool"))
            }
        }
    }

    private func fallingDrop(distance: Double) throws -> Game {
        let game = Game(terrain: false)
        game.camera = Camera(position: D3(0, 0.72, distance))
        var tank = Entity(id: "drop", position: .zero)
        tank.liquid = LiquidSettings(size: V3(repeating: 1), spacing: 0.1,
                fillMin: V3(0.45,0.65,0.45), fillMax: V3(0.55,0.75,0.55), viscosity: 0)
        try game.upsert(tank)
        try game.upsert(Entity(id: "plate", position: D3(0,-0.3,0), scale: V3(0.75,0.1,0.75),
                               solid: true, surface: .metal))
        return game
    }

    func testDistantStrikeReachesTheSameSampleAtSixtyThirtyTwentyFourAndFifteenHz() throws {
        func render(_ intervals: [Int]) throws -> [Float] {
            let game = try fallingDrop(distance: 24)
            var sound = GameSound(), result = [Float](), index = 0
            while game.tick < 36 {
                let stride = min(36 - game.tick, intervals[index % intervals.count])
                sound.update(game)
                result += sound.render(frames: 800 * stride)
                game.step(ticks: stride)
                index += 1
            }
            return result
        }
        let reference = try render([1])
        XCTAssertGreaterThan(energy(reference).sum(), 1e-7)
        for schedule in [[2], [3, 2], [4]] {
            let actual = try render(schedule)
            XCTAssertTrue(actual.elementsEqual(reference), "Changed event timing at \(schedule)")
        }
    }

    func testOverdueNearbyImpulseSurvivesOneMailboxSkipExactlyOnce() throws {
        let game = try fallingDrop(distance: 1.4)
        game.step(ticks: 16)
        var sound = GameSound()
        sound.update(game)
        game.step(ticks: 2) // The entire contact is on tick 17.
        XCTAssertNil(game.fluidRadiation("drop"))
        let missed = try game.fork()
        XCTAssertEqual(missed.fluidSoundHistory?.recent.map(\.emittedTick), [17])
        sound.update(game)
        let burst = sound.render(frames: 800)
        XCTAssertGreaterThan(energy(burst).sum(), 0.001)
        var continuous = sound
        sound.update(game)
        XCTAssertTrue(sound.render(frames: 2000).elementsEqual(continuous.render(frames: 2000)))
        let checkpoint = try game.save()
        try game.load(checkpoint)
        sound.update(game)
        XCTAssertTrue(sound.render(frames: 800).allSatisfy { $0 == 0 })
        missed.step(ticks: 30)
        XCTAssertTrue(missed.fluidSoundHistory?.recent.isEmpty == true)
    }

    func testMovingListenerCannotResurrectAnOlderFlightPath() throws {
        let game = try impulse()
        let work = try XCTUnwrap(game.fluidRadiation("tank"))
        let far = try XCTUnwrap(FluidSoundSource(id: "a", flow: work, camera: Camera(position: D3(38,0,0))))
        let near = try XCTUnwrap(FluidSoundSource(id: "a", flow: work, camera: Camera(position: D3(-2,0,0))))
        var moved = FluidMixer(), direct = FluidMixer()
        moved.update([far], tick: 9, seed: 7)
        for _ in 0..<800 { XCTAssertEqual(moved.sample(), .zero) }
        moved.update([near], tick: 10, seed: 7)
        direct.update([near], tick: 10, seed: 7)
        for _ in 0..<(far.delayedFrames + 100) { XCTAssertEqual(moved.sample(), direct.sample()) }
    }

    func testBatchedCameraCutDoesNotDependOnWhichSourceWasPublishedFirst() throws {
        let work = try XCTUnwrap(impulse().fluidRadiation("tank"))
        func cue(_ key: String, _ offset: Double, _ tick: Int) throws -> FluidSoundSource {
            let camera = Camera(position: work.point + D3(offset,0,0))
            var result = try XCTUnwrap(FluidSoundSource(id: key, flow: work, camera: camera))
            result.emittedTick = tick
            return result
        }
        let unrelated = try cue("other", 1, 9), near = try cue("drop", -2, 10)
        let far = try cue("drop", 38, 9), coincident = try cue("drop", 2 + 343.0 / 60, 9)
        XCTAssertEqual(coincident.delayedFrames, near.delayedFrames + 800)
        func render(_ controls: [FluidSoundSource]) -> [V2] {
            var mixer = FluidMixer()
            mixer.update([], tick: 8, seed: 7)
            mixer.update(controls, tick: 10, seed: 7)
            return (0..<(far.delayedFrames + 100)).map { _ in mixer.sample() }
        }
        let reference = render([far, unrelated, near])
        XCTAssertTrue(reference.contains { $0 != .zero })
        XCTAssertTrue(render([unrelated, far, near]).elementsEqual(reference))
        XCTAssertTrue(render([unrelated, coincident, near]).elementsEqual(reference))
    }

    private func dividedPool(columns: Int, cell: Float, x: Double) throws -> Game {
        let game = Game(terrain: false)
        let barrier = BasinPatch(center: .zero, size: V2(2 * cell, 8 * cell), height: 2)
        var e = Entity(id: "pool", position: .zero)
        e.basin = BasinSettings(columns: columns, rows: 8, cellSize: cell, level: 0.5, patches: [barrier])
        try game.upsert(e)
        for sign in [-1.0, 1.0] {
            try game.adjustBasin("pool", at: SIMD2(sign * x, 0), radius: 1.6 * cell,
                                 volume: Double(cell * cell) * 0.4, velocity: V2(-1.5 * Float(sign),0))
        }
        game.step()
        return game
    }

    private func regions(_ game: Game, radius: Float) throws -> [Int: FluidRadiation] {
        let state = try XCTUnwrap(game.basinState("pool"))
        let tank = try XCTUnwrap(game.entities["pool"])
        var result: [Int: FluidRadiation] = [:]
        state.localRadiation(grid: try XCTUnwrap(tank.basin), physics: game.physics,
                             origin: tank.position, frame: Basis(tank), listener: .zero, reach: radius) {
            result[$0 ?? -1] = $1
        }
        return result
    }

    func testSeparatedSourcesRetainBankPositionsAndShareOneWorkCeiling() throws {
        let game = try dividedPool(columns: 64, cell: 0.25, x: 4)
        let state = try XCTUnwrap(game.basinState("pool"))
        let whole = try XCTUnwrap(game.fluidRadiation("pool"))
        let banks = try regions(game, radius: 64)
        XCTAssertEqual(banks.count, 2)
        XCTAssertLessThan(try XCTUnwrap(banks[0]).point.x, -3)
        XCTAssertGreaterThan(try XCTUnwrap(banks[1]).point.x, 3)
        XCTAssertEqual(whole.point.x, 0, accuracy: 0.001)
        let sum = banks.values.reduce(0.0) { $0 + $1.power }
        XCTAssertEqual(sum, whole.power, accuracy: whole.power * 1e-8)
        XCTAssertLessThanOrEqual(sum * Game.timeStep, try XCTUnwrap(state.dissipatedEnergy) + 1e-7)
        let cues = FluidSoundSource.capture(game, camera: Camera(position: D3(0,1,1)))
        XCTAssertEqual(cues.count, 2)
        XCTAssertTrue(cues.contains { $0.pressure.x > $0.pressure.y })
        XCTAssertTrue(cues.contains { $0.pressure.y > $0.pressure.x })
        let moved = FluidSoundSource.capture(game, camera: Camera(position: D3(0.5,1,1)))
        XCTAssertEqual(cues.map(\.key), moved.map(\.key))
        let loaded = Game()
        try loaded.load(game.save())
        XCTAssertEqual(try regions(loaded, radius: 64), banks)
        XCTAssertEqual(loaded.fluidRadiation("pool"), whole)
    }

    func testNearEndIsAudibleWhenTheCentroidIsFarAndHugeGridsStayBounded() throws {
        for (columns, cell, x) in [(160, Float(1), 76.0), (320, Float(8), 1244.0)] {
            let game = try dividedPool(columns: columns, cell: cell, x: x)
            let aggregate = try XCTUnwrap(game.fluidRadiation("pool"))
            let listener = Camera(position: D3(-x,1,0))
            XCTAssertGreaterThan((listener.position - aggregate.point).norm, 64)
            let sources = FluidSoundSource.capture(game, camera: listener)
            XCTAssertFalse(sources.isEmpty)
            XCTAssertLessThanOrEqual(sources.count, FluidMixer.maximumSources)
            let budget = try XCTUnwrap(game.basinState("pool")?.excitation)
            XCTAssertLessThanOrEqual(budget.regions.count, BasinExcitation.maximumCachedRegions)
            if cell == 8 { XCTAssertTrue(budget.regions.isEmpty) }
            let all = try regions(game, radius: 3000)
            let sum = all.values.reduce(0.0) { $0 + $1.power }
            XCTAssertEqual(sum, aggregate.power, accuracy: aggregate.power * 1e-7)
        }
    }

    private func landed(_ drops: [BasinSpray.Drop], in grid: BasinSettings, gravity: Double = 9.80665) throws -> Game {
        let game = Game(terrain: false)
        game.physics = WorldPhysics(gravity: gravity)
        var tank = Entity(id: "pool", position: .zero)
        tank.basin = grid
        try game.upsert(tank)
        var state = BasinState(settings: grid), spray = BasinSpray()
        spray.drops = drops
        state.flight = spray
        game.basinStates["pool"] = state
        game.step()
        return game
    }

    func testVerticalSprayReturnsWorkAndAirToOnlyItsWetImpactCell() throws {
        let grid = BasinSettings(columns: 64, rows: 8, cellSize: 0.25, level: 0.5, friction: 0, aeration: 0.2)
        let drop = BasinSpray.Drop(position: V3(-3.82,0.51,0.18), velocity: V3(0,-6,0), volume: 4e-7)
        let game = try landed([drop], in: grid)
        let state = try XCTUnwrap(game.basinState("pool"))
        let hit = try XCTUnwrap(state.landings?.first)
        XCTAssertEqual(hit.point, V3(drop.position.x, 0.5, drop.position.z))
        let sound = try XCTUnwrap(game.fluidRadiation("pool"))
        XCTAssertEqual(sound.point, D3(hit.point))
        XCTAssertEqual(sound.power * Game.timeStep, hit.energy, accuracy: 1e-10)
        XCTAssertEqual(sound.volumeRate * Game.timeStep, drop.volume, accuracy: 1e-12)
        XCTAssertGreaterThan(sound.airFraction, 0)
        let air = try XCTUnwrap(state.airDepth)
        XCTAssertEqual(air.indices.filter { air[$0] > 0 }, [hit.cell])
        let local = try regions(game, radius: 64)
        XCTAssertEqual(local, [0:sound])
        let copy = Game()
        try copy.load(game.save())
        XCTAssertNil(copy.basinState("pool")?.excitation)
        XCTAssertEqual(copy.fluidRadiation("pool"), sound)
        XCTAssertEqual(try regions(copy, radius: 64), local)
        try copy.adjustBasin("pool", at: .zero, radius: 0.4, volume: 0.03)
        XCTAssertNil(copy.basinState("pool")?.landings)
        XCTAssertNil(copy.fluidRadiation("pool"))
        game.step()
        XCTAssertNil(game.basinState("pool")?.landings)
        XCTAssertNil(game.fluidRadiation("pool"))
    }

    func testSeparateLandingsWithoutHorizontalFlowOrFoamRespectIndividualBudgets() throws {
        let grid = BasinSettings(columns: 320, rows: 8, cellSize: 8, level: 0.0625, aeration: 0)
        let a = BasinSpray.Drop(position: V3(-1244,0.07,1), velocity: V3(0,-2,0), volume: 9e-7)
        let b = BasinSpray.Drop(position: V3(1244,0.07,1), velocity: V3(0,-6,0), volume: 9e-7)
        let game = try landed([a,b], in: grid, gravity: 0)
        let state = try XCTUnwrap(game.basinState("pool"))
        XCTAssertEqual(state.substeps, 0)
        XCTAssertNil(state.airDepth)
        XCTAssertNil(state.excitation)
        let local = try regions(game, radius: 3000)
        XCTAssertEqual(local.count, 2)
        let hits = try XCTUnwrap(state.landings)
        XCTAssertEqual(hits.count, 2)
        for hit in hits {
            let source = try XCTUnwrap(local[hit.cell])
            XCTAssertEqual(source.point, D3(hit.point))
            XCTAssertEqual(source.power * Game.timeStep, hit.energy, accuracy: 1e-12)
        }
        let total = try XCTUnwrap(game.fluidRadiation("pool"))
        XCTAssertEqual(total.power * Game.timeStep, try XCTUnwrap(state.dissipatedEnergy), accuracy: 1e-12)
        XCTAssertEqual(FluidSoundSource.capture(game, camera: Camera(position: D3(-1244,1,0))).count, 1)
        var dry = grid
        dry.level = 0
        dry.aeration = 1
        let empty = try landed([b], in: dry, gravity: 0)
        XCTAssertEqual(try XCTUnwrap(empty.fluidRadiation("pool")).airFraction, 0)
        XCTAssertNil(empty.basinState("pool")?.airDepth)
    }

    func testDistantHighPowerSprayCannotCrowdOutAnAudibleNearDrop() throws {
        let grid = BasinSettings(columns: 128, rows: 128, cellSize: 1, level: 0.0625)
        let drop = BasinSpray.Drop(position: V3(1.11,0.067,0.12), velocity: V3(0,-1,0), volume: 1e-8)
        var drops = [drop]
        for i in 0..<20 {
            let angle = Float(i) * Float.pi / 10
            let position = V3(63 * cosf(angle), 0.067, 63 * sinf(angle))
            drops.append(.init(position: position, velocity: V3(0,-20,0), volume: 1e-6))
        }
        let game = try landed(drops, in: grid)
        let camera = Camera(position: D3(0,0.1,0))
        let banks = try regions(game, radius: 64)
        XCTAssertGreaterThan(banks.count, 2 * FluidMixer.maximumSources)
        let near = try XCTUnwrap(banks.values.first { $0.point.norm < 2 })
        XCTAssertTrue(banks.values.filter { $0.point.norm > 2 }.allSatisfy { $0.power / (64 * 64) > near.power })
        let sources = FluidSoundSource.capture(game, camera: camera)
        XCTAssertTrue(sources.contains { $0.delayedFrames < 300 })
        XCTAssertLessThanOrEqual(sources.count, FluidMixer.maximumSources)
    }

    func testBasinWorkCannotExceedItsAcceptedMechanicalLoss() throws {
        let g = Game(terrain: false)
        var entity = Entity(id: "Channel", position: .zero)
        entity.basin = BasinSettings(columns: 48, rows: 16, cellSize: 0.125, level: 0.5,
                                     fillMax: V2(0.4, 1), highResolution: true)
        try g.upsert(entity)
        var total = 0.0
        for _ in 0..<32 {
            let before = try XCTUnwrap(g.basinReport("Channel")).energy
            g.step()
            let after = try XCTUnwrap(g.basinReport("Channel")).energy
            let loss = try XCTUnwrap(g.basinState("Channel")?.dissipatedEnergy)
            XCTAssertEqual(loss, max(0, before - after), accuracy: 1e-8)
            let radiation = g.fluidRadiation("Channel")
            let output = (radiation?.power ?? 0) * Game.timeStep
            XCTAssertLessThanOrEqual(output, loss + 1e-9)
            total += output
        }
        XCTAssertGreaterThan(total, 1)
        let loaded = Game()
        try loaded.load(g.save())
        XCTAssertEqual(loaded.fluidRadiation("Channel"), g.fluidRadiation("Channel"))
    }

    func testFoamAndAudioShareARebuildableMomentCache() throws {
        let game = Game(terrain: false)
        var e = Entity(id: "pool", position: .zero)
        e.basin = BasinSettings(columns: 32, rows: 16, level: 0.35, fillMax: V2(0.5, 1))
        try game.upsert(e)
        game.step(ticks: 11)
        let encoded = try game.save()
        let original = try XCTUnwrap(game.fluidRadiation("pool"))
        XCTAssertNotNil(game.basinState("pool")?.excitation)
        let loaded = Game()
        try loaded.load(encoded)
        XCTAssertNil(loaded.basinState("pool")?.excitation)
        XCTAssertEqual(loaded.fluidRadiation("pool"), original)
        let changed = WorldPhysics(gravity: 1.62, waterDensity: 880)
        for scene in [game, loaded] { scene.physics = changed }
        XCTAssertEqual(game.fluidRadiation("pool"), loaded.fluidRadiation("pool"))
        XCTAssertNotEqual(game.fluidRadiation("pool"), original)
        for delta in [-0.001, 0.001, 0] {
            try game.adjustBasin("pool", at: SIMD2(-1, 0), radius: 0.35, volume: delta,
                                 velocity: delta == 0 ? V2(1,0) : .zero)
            XCTAssertNil(game.basinState("pool")?.excitation)
            XCTAssertNil(game.fluidRadiation("pool"))
            game.step()
            XCTAssertNotNil(game.basinState("pool")?.excitation)
        }
    }

    func testLiveMixerPauseBlockSizesCheckpointAndFiniteTail() throws {
        let game = try impulse()
        var a = GameSound(), b = GameSound()
        a.update(game)
        b.update(game)
        let before = a.render(frames: 100)
        XCTAssertEqual(before, Array(repeating: 0, count: 200))
        a.update(SoundScene(game, paused: true))
        XCTAssertTrue(a.render(frames: 110).allSatisfy { $0 == 0 })
        a.update(game)
        let part = before + a.render(frames: 789) + a.render(frames: 811)
        let expected = b.render(frames: 1700)
        XCTAssertEqual(part, expected)
        XCTAssertGreaterThan(energy(expected).sum(), 0.001)
        let saved = try game.save()
        try game.load(saved)
        a.update(game)
        XCTAssertEqual(a.render(frames: 1700), expected)
        _ = a.render(frames: 48_000)
        XCTAssertTrue(a.render(frames: 128).allSatisfy { $0 == 0 })
    }

    func testSluiceActiveFrontThenMirrorAndRest() throws {
        func channel(_ sign: Float, gravity: Double = 9.80665) throws -> Game {
            let game = Game(terrain: false)
            game.physics = WorldPhysics(gravity: gravity, waterDensity: 1025)
            var e = Entity(id: "Race", position: .zero)
            let pier = BasinPatch(center: V2(-sign * 0.65, 0), size: V2(0.3,0.7), height: 1.2)
            e.basin = BasinSettings(columns: 64, rows: 24, cellSize: 0.1, level: 0.39, patches: [pier], friction: 0.021)
            try game.upsert(e)
            game.step()
            XCTAssertNil(game.fluidRadiation("Race"))
            try game.adjustBasin("Race", at: SIMD2<Double>(-2.1 * Double(sign), 0), radius: 0.88,
                                 volume: 0.32, velocity: V2(sign * 1.25, 0))
            game.step(ticks: 18)
            return game
        }
        let a = try channel(1), b = try channel(-1)
        let left = try XCTUnwrap(a.fluidRadiation("Race")), right = try XCTUnwrap(b.fluidRadiation("Race"))
        XCTAssertGreaterThan(left.power, 0.1)
        XCTAssertEqual(left.power, right.power, accuracy: left.power * 0.001)
        XCTAssertEqual(left.point.x, -right.point.x, accuracy: 0.001)
        XCTAssertGreaterThan(left.airFraction, 0)
        XCTAssertEqual(left.density, 1025)
        XCTAssertGreaterThan(left.pressure, 101325)
        XCTAssertGreaterThan(left.radius, 0)
        let restored = try a.fork()
        XCTAssertEqual(a.fluidRadiation("Race"), restored.fluidRadiation("Race"))
    }

    func testShoreFoamSharesExistingPressureWithTheSameBubblePopulation() throws {
        let wave = Ocean.Breaker(center: .zero, direction: V2(0,1), width: 3.1,
                                 height: 1.45, firstTick: 60, duration: 1.06, seed: 91)
        let game = Game(terrain: false)
        game.environment.ocean = Ocean(height: 0, breakers: [wave])
        game.camera = Camera(position: D3(0, 1.5, 4))
        try game.upsert(Entity(id: "rock", position: D3(0, 0.13, 0.36),
                               scale: V3(2.8,0.68,1.88), surface: .stone))
        let bed = try XCTUnwrap(game.breakerBeds[0])
        let model = BreakerAcoustics(bed)
        let peak = try XCTUnwrap((0..<240).max {
            (model.sample(age: Float($0)/60)?.power ?? 0) < (model.sample(age: Float($1)/60)?.power ?? 0)
        })
        let sheet = try XCTUnwrap(model.sample(age: Float(peak)/60))
        XCTAssertGreaterThan(sheet.volumeRate, 0)
        XCTAssertGreaterThan(sheet.head, 0)
        game.step(ticks: wave.firstTick + peak)
        let scene = SoundScene(game)
        let control = try XCTUnwrap(scene.oceanControl)
        XCTAssertTrue(scene.fluids.isEmpty)
        let saved = try game.save()
        let source = try XCTUnwrap(game.breakerRadiation()[0])
        XCTAssertEqual(try game.save(), saved)
        XCTAssertGreaterThan(source.power, 0)
        XCTAssertEqual(Float(source.pressure), try XCTUnwrap(control.spectrum).pressure)
        XCTAssertGreaterThan(control.bubbleShare.min(), 0)
        XCTAssertLessThanOrEqual(control.bubbleShare.max(), 0.16001)
        XCTAssertGreaterThan(try XCTUnwrap(control.spectrum).pressure, 101325)
        var a = BreakerVoice(), b = BreakerVoice()
        var broadband = control
        broadband.bubbleShare = .zero
        broadband.spectrum = nil
        var burst = 0.0, prior = 0.0, difference = 0.0
        for _ in 0..<24_000 {
            let x = a.sample(control), y = b.sample(broadband)
            burst += Double((x*x).sum())
            prior += Double((y*y).sum())
            difference += Double(((x-y)*(x-y)).sum())
        }
        XCTAssertGreaterThan(difference, prior * 0.001)
        XCTAssertEqual(burst / prior, 1, accuracy: 0.18)
        game.physics.gravity = 0
        XCTAssertNil(SoundScene(game).oceanControl?.spectrum)
        XCTAssertTrue(game.breakerRadiation().isEmpty)
    }
}
