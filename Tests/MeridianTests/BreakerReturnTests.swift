import XCTest
@_spi(MeridianShaders) @testable import Meridian

final class BreakerReturnTests: XCTestCase {
    private let source = Ocean.Breaker(center: .zero, direction: V2(0, 1), width: 2.35, height: 1.32,
                                       firstTick: 91, duration: 0.91, interval: 720, seed: 401)

    private func terrace(_ y: Float, from a: Float, to b: Float, x: Float = 0, halfWidth: Float = 1.35) -> OceanObstacle {
        let points = [V3(x - halfWidth, y, a), V3(x - halfWidth, y, b),
                      V3(x + halfWidth, y, b), V3(x + halfWidth, y, a)]
        let vertices = points.map { Vertex(position: $0, normal: V3(0, 1, 0), uv: .zero) }
        let mesh = Mesh(vertices: vertices, indices: [0, 1, 2, 0, 2, 3])
        return OceanObstacle(draw: Draw(mesh: mesh, material: Material(), offset: .zero), surface: .stone)
    }

    func testShorelineHeightMatchesTheFullSpectrumAndHistory() throws {
        let bed = try XCTUnwrap(BreakerBed(wave: source, level: 0,
                                           obstacles: [terrace(0.64, from: -0.64, to: 1.27)]))
        var flow = BreakerFlow(bed: bed)
        flow.advance(to: 92, ocean: Ocean(height: 0), strike: source.firstTick)
        XCTAssertTrue(flow.wake.active)
        var rng = SceneryRandom(9987)
        for sea in [Ocean(height: 1, wavelength: 11),
                    Ocean(height: 0.685, wavelength: 11.9, windSpeed: 8.4, breakers: [source]),
                    Ocean(height: 16, wavelength: 1, windSpeed: 15)] {
            let field = WaveField(sea, anchor: SIMD2(0.12, 0.51), seconds: 3.05, returning: [0: flow])
            for i in 0..<2_000 {
                let p = V2(rng.signed(), rng.signed()) * (i.isMultiple(of: 2) ? 2 : 22)
                let history = rng.unit() * 0.51
                let sample = field.sample(p, history: history)
                let tolerance: Float = sea.height > 1 ? 0.00001 : 0.000001
                XCTAssertEqual(field.height(p, history: history), Float(sample.elevation - sea.level), accuracy: tolerance)
            }
        }
    }

    func testWaterCrossesAnAirGapBeforeTheLowerStepGetsWet() throws {
        let shelf = terrace(0.74, from: -0.63, to: 1.62)
        let step = terrace(0.18, from: 1.62, to: 3)
        let bed = try XCTUnwrap(BreakerBed(wave: source, level: 0, obstacles: [shelf, step]))
        let sea = Ocean(height: 0)
        var flow = BreakerFlow(bed: bed)
        let below = bed.heights.indices.filter { abs(bed.heights[$0] - 0.18) < 0.001 }
        XCTAssertFalse(below.isEmpty)
        XCTAssertFalse(bed.deposits.contains { bed.heights[$0.index] < 0.60 })
        var launch: Int?, contact: Int?, landings = 0
        for tick in 1...134 {
            flow.advance(to: tick, ocean: sea, strike: source.firstTick)
            if launch == nil, flow.falls.contains(where: { $0.position.z > 1.60 }) { launch = tick }
            if contact == nil, below.contains(where: { flow.wet[$0] >= 0 }) { contact = tick }
            landings += flow.impacts.filter { !$0.water && $0.tick == tick }.count
            if tick.isMultiple(of: 5) {
                XCTAssertEqual(flow.volume + flow.drained, flow.supplied, accuracy: 0.00002)
            }
        }
        let delay = try XCTUnwrap(contact) - XCTUnwrap(launch)
        XCTAssertGreaterThanOrEqual(delay, 10)
        XCTAssertLessThanOrEqual(delay, 23)
        XCTAssertGreaterThan(landings, 0)
        XCTAssertTrue(flow.wet.indices.allSatisfy { flow.wet[$0] < 0 || bed.heights[$0] != BreakerBed.void })
    }

    func testSecondaryImpactReadsTheMaterialOfTheReceivingShelf() throws {
        let shelf = terrace(0.74, from: -0.63, to: 1.62)
        let lower = terrace(0.18, from: 1.62, to: 3)
        let ocean = Ocean(height:0)
        for material: FootstepSurface in [.metal,.wood,.rubber,.sand] {
            let step = OceanObstacle(draw:lower.draw,surface:material)
            let bed = try XCTUnwrap(BreakerBed(wave:source,level:0,obstacles:[shelf,step]))
            var flow = BreakerFlow(bed:bed), count = 0
            for tick in 1...115 {
                flow.advance(to:tick,ocean:ocean,strike:source.firstTick)
                for hit in flow.impacts where hit.tick == tick && !hit.water && hit.point.z > 1.65 {
                    XCTAssertEqual(hit.surface,material)
                    XCTAssertLessThan(hit.velocity.y,0)
                    count += 1
                }
            }
            XCTAssertGreaterThan(count,0)
            XCTAssertEqual(flow.volume+flow.drained,flow.supplied,accuracy:0.00002)
        }
    }

    func testFilmFadesAtGrazingFoldsWithoutMovingWater() throws {
        let bed = try XCTUnwrap(BreakerBed(wave:source,level:0,
            obstacles:[terrace(0.48,from:-0.55,to:1.9)]))
        var flow = BreakerFlow(bed:bed)
        flow.advance(to:84,ocean:Ocean(height:0),strike:source.firstTick)
        let volume = flow.volume
        let upper = try XCTUnwrap(flow.draws(camera:Camera(position:D3(0,8,1))).first?.mesh)
        let below = try XCTUnwrap(flow.draws(camera:Camera(position:D3(0,-8,1))).first?.mesh)
        XCTAssertEqual(upper.indices,below.indices)
        XCTAssertEqual(upper.vertices.map(\.position),below.vertices.map(\.position))
        let front = upper.vertices.reduce(Float(0)) { $0+$1.uv.x }
        let back = below.vertices.reduce(Float(0)) { $0+$1.uv.x }
        XCTAssertGreaterThan(front,back+1)
        XCTAssertEqual(flow.volume,volume)
    }

    func testAdjacentMaterialsAndAirGapsCannotSharePooledRunoff() throws {
        func ledge(_ x: Float, _ surface: FootstepSurface) -> OceanObstacle {
            let draw = Draw(mesh: .cube(), material: Material(), offset: V3(x, 0.09, 0.24),
                            scale: V3(0.068, 0.50, 0.62))
            return OceanObstacle(draw: draw, surface: surface)
        }
        let solids = [ledge(-0.034, .wood), ledge(0.034, .metal), ledge(0.136, .metal)]
        let bed = try XCTUnwrap(BreakerBed(wave: source, level: 0, obstacles: solids))
        var edges = [Int32:Set<Int16>]()
        for i in bed.drainage.indices where bed.drainage[i] >= 0 {
            let zone = bed.drainage[i]
            XCTAssertEqual(bed.owner[i], bed.owner[Int(zone)])
            edges[bed.owner[i],default:[]].insert(zone)
        }
        XCTAssertEqual(edges.count, 3)
        let wood = try XCTUnwrap(edges[0])
        let metal = try XCTUnwrap(edges[1])
        XCTAssertTrue(wood.isDisjoint(with: metal))
        XCTAssertTrue(metal.isDisjoint(with: try XCTUnwrap(edges[2])))
    }

    func testGlancingCrestPutsLessWaterOverTheSameHeightLedge() throws {
        func centralDose(_ slope: Float) throws -> Float {
            let corners = [V3(-1, 0.36, -0.17-slope), V3(-1, 0.36, 1.35),
                           V3(1, 0.36, 1.35), V3(1, 0.36, -0.17+slope)]
            let mesh = Mesh(vertices: corners.map { Vertex(position: $0, normal: V3(0,1,0), uv: .zero) },
                            indices: [0,1,2,0,2,3])
            let rock = OceanObstacle(draw: Draw(mesh: mesh, material: Material(), offset: .zero), surface: .stone)
            let bed = try XCTUnwrap(BreakerBed(wave: source, level: 0, obstacles: [rock]))
            let center = bed.index(at: V2(0, 0.29))
            return try XCTUnwrap(bed.deposits.first { $0.index == center }).rate
        }
        let glancing = try centralDose(0.92)
        XCTAssertGreaterThan(glancing, 0)
        XCTAssertLessThan(glancing, try centralDose(0) * 0.78)
    }

    func testTrailingTroughUncoversTheFaceWithTheCorrectVelocity() {
        let ocean = Ocean(height: 0, breakers: [source])
        let start = Double(source.firstTick)/60
        let period = Double(source.duration)
        let t = start + 0.89*period
        let wave = ocean.sample(x: 0, z: 0, seconds: t)
        let prior = ocean.sample(x: 0, z: 0, seconds: t-0.0005)
        let next = ocean.sample(x: 0, z: 0, seconds: t+0.0005)
        XCTAssertLessThan(wave.elevation, -0.1)
        XCTAssertLessThan(wave.velocity.y, -0.1)
        XCTAssertEqual(wave.velocity.y, Float(1000*(next.elevation-prior.elevation)), accuracy: 0.001)
        XCTAssertEqual(wave.crest, 0)
        let field = WaveField(ocean, anchor: .zero, seconds: t)
        XCTAssertTrue(field.canReach(.zero, radius: 0.06, low: -0.35, high: -0.08))
        let end = ocean.sample(x: 0, z: 0, seconds: start+3*period)
        XCTAssertEqual(end.elevation, 0, accuracy: 1e-6)
        XCTAssertEqual(end.velocity, .zero)
    }

    func testThinFlowBeadsUpAndKeepsItsMassWhileDraining() throws {
        let bed = try XCTUnwrap(BreakerBed(wave: source, level: 0,
                                           obstacles: [terrace(0.71, from: -0.62, to: 1.12)]))
        let sea = Ocean(height: 0)
        var flow = BreakerFlow(bed: bed)
        var beads = 0
        for tick in 1...255 {
            flow.advance(to: tick, ocean: sea, strike: source.firstTick)
            if tick.isMultiple(of: 30) {
                XCTAssertEqual(flow.volume + flow.drained, flow.supplied, accuracy: 0.00002)
                XCTAssertTrue(flow.falls.allSatisfy { $0.depth > 0 && (0...1.00001).contains($0.air) })
            }
            beads += flow.falls.filter { $0.form == .drop && $0.tick == tick }.count
        }
        XCTAssertGreaterThan(beads, 0)
        var loaded = BreakerFlow(bed: bed)
        loaded.advance(to: flow.tick, ocean: sea, strike: source.firstTick)
        XCTAssertEqual(loaded.falls.map(\.position), flow.falls.map(\.position))
        XCTAssertEqual(loaded.falls.map(\.form), flow.falls.map(\.form))
        XCTAssertEqual(loaded.volume, flow.volume, accuracy: 1e-9)
    }

    func testDetachedDropsDriftWithSustainedWind() throws {
        let bed = try XCTUnwrap(BreakerBed(wave: source, level: 0,
                                           obstacles: [terrace(0.71, from: -0.62, to: 1.12)]))
        var east = BreakerFlow(bed: bed), west = east
        let a = Ocean(height: 0, direction: V2(1,0), windSpeed: 12)
        let b = Ocean(height: 0, direction: V2(-1,0), windSpeed: 12)
        for tick in 1...190 {
            east.advance(to: tick, ocean: a, strike: source.firstTick)
            west.advance(to: tick, ocean: b, strike: source.firstTick)
            guard let r = east.falls.first(where: { $0.form == .drop && $0.tick + 6 == tick }),
                  let l = west.falls.first(where: { $0.form == .drop && $0.tick == r.tick && $0.cell == r.cell }) else { continue }
            XCTAssertGreaterThan(r.position.x, l.position.x)
            XCTAssertGreaterThan(r.velocity.x, l.velocity.x)
            XCTAssertEqual(r.depth, l.depth)
            return
        }
        XCTFail("Expected a drop airborne for six ticks")
    }

    func testMovingSurfaceSetsTheImpactClockAndRepeatedStrikeRebuilds() throws {
        let bed = try XCTUnwrap(BreakerBed(wave: source, level: 0,
                                           obstacles: [terrace(0.69, from: -0.64, to: 1.27)]))
        let sea = Ocean(height: 0.64, wavelength: 92, direction: V2(0, 1))
        // Pick the crest and trough of the same long swell near touchdown.
        let strikes = stride(from: 0, to: 840, by: 10).map { time in
            (time, WaveField(sea, anchor: .zero, seconds: Double(time + 58) / 60).height(V2(0, 1.4)))
        }
        let high = try XCTUnwrap(strikes.max { $0.1 < $1.1 }?.0)
        let low = try XCTUnwrap(strikes.min { $0.1 < $1.1 }?.0)
        func firstContact(strike: Int) -> Int {
            var flow = BreakerFlow(bed: bed)
            for tick in 1...100 {
                flow.advance(to: tick, ocean: sea, strike: strike)
                if flow.wake.active { return tick }
            }
            XCTFail("No return reached the open water")
            return 101
        }
        let crest = firstContact(strike: high)
        let trough = firstContact(strike: low)
        XCTAssertLessThan(crest + 4, trough)

        var repeated = BreakerFlow(bed: bed), fresh = repeated
        repeated.advance(to: 79, ocean: sea, strike: high)
        repeated.advance(to: 83, ocean: sea, strike: low)
        fresh.advance(to: 83, ocean: sea, strike: low)
        XCTAssertEqual(repeated.water, fresh.water)
        XCTAssertEqual(repeated.drained, fresh.drained)
        XCTAssertEqual(repeated.falls.map(\.position), fresh.falls.map(\.position))
        XCTAssertEqual(repeated.wake.at(V2(0, 1.4)), fresh.wake.at(V2(0, 1.4)))
    }

    func testRecedingWaveExposesABelowDatumLipAndTheNextCrestDrownsIt() throws {
        let shelf = terrace(-0.16,from:-0.64,to:0.94)
        let bed = try XCTUnwrap(BreakerBed(wave:source,level:0,obstacles:[shelf]))
        let lowEdge = bed.heights.indices.filter { bed.heights[$0] != BreakerBed.void && bed.drainage[$0] >= 0 }
        XCTAssertFalse(lowEdge.isEmpty)
        let sea = Ocean(height:1.32,wavelength:190,direction:V2(0,1))
        func height(_ strike: Int) -> Float {
            let f = WaveField(sea,anchor:.zero,seconds:Double(strike+74)/60)
            return f.height(V2(0,0.94))
        }
        let strikes = stride(from:0,to:1440,by:15)
        let low = try XCTUnwrap(strikes.min { height($0) < height($1) })
        let high = try XCTUnwrap(strikes.max { height($0) < height($1) })
        XCTAssertLessThan(height(low),-0.35)
        XCTAssertGreaterThan(height(high),0.1)
        var ebb = BreakerFlow(bed:bed), flood = ebb, flat = ebb
        for tick in [55,74,98,130,200] {
            ebb.advance(to:tick,ocean:sea,strike:low)
            flood.advance(to:tick,ocean:sea,strike:high)
            flat.advance(to:tick,ocean:Ocean(height:0),strike:0)
            if tick == 74 {
                XCTAssertFalse(ebb.falls.isEmpty)
                XCTAssertTrue(flood.falls.isEmpty)
                XCTAssertFalse(flood.wake.active)
            }
            XCTAssertTrue(flat.falls.isEmpty)
            XCTAssertFalse(flat.wake.active)
            for flow in [ebb,flood,flat] {
                XCTAssertEqual(flow.supplied,flow.volume+flow.drained,accuracy:0.00002)
            }
        }
        XCTAssertGreaterThan(ebb.drained,0.01)
        XCTAssertGreaterThan(flat.drained,0.01)
    }

    func testWakeStoresTheHalfSecondUsedByShorelineQueries() {
        var wake = BreakerWake()
        let p = V2(0.06, 0.04)
        wake.land(p, volume: 0.005, speed: 2.7)
        wake.step(wave: source, fade: 1)
        let first = wake.ripple(p)
        XCTAssertGreaterThan(first.height, 0)
        XCTAssertEqual(wake.ripple(p, history: 1.0 / 60).height, 0)
        let e = V2(0.0002, 0)
        let dx = (wake.ripple(p + e).height - wake.ripple(p - e).height) / (2 * e.x)
        XCTAssertEqual(dx, first.slope.x, accuracy: 0.001)
        for _ in 1...31 { wake.step(wave: source, fade: 1) }
        let earlier = wake.ripple(p, history: 0.51)
        XCTAssertEqual(first.height, earlier.height)
        XCTAssertEqual(first.slope, earlier.slope)
        wake.step(wave: source, fade: 0)
        XCTAssertEqual(wake.ripple(p).height, 0)
        XCTAssertEqual(wake.at(p), .zero)
    }

    func testAeratedReturnOutlastsTheImpactWithoutAddingWaterOrLift() {
        let p = V2(0.32, 1.47)
        var clear = BreakerWake(), frothy = BreakerWake()
        clear.land(p, volume: 0.013, speed: 0.42)
        frothy.land(p, volume: 0.013, speed: 0.42, aeration: 0.96)
        var peak: Float = 0
        for tick in 1...84 {
            clear.step(wave: source, fade: 1)
            frothy.step(wave: source, fade: 1)
            let q = p + V2(0.28,0.76) * (Float(tick)/60)
            let a = clear.coverage(at: q), b = frothy.coverage(at: q)
            XCTAssertEqual(clear.ripple(q).height, frothy.ripple(q).height, accuracy: 0.000001)
            XCTAssertEqual(clear.at(q).x, frothy.at(q).x, accuracy: 0.000001)
            XCTAssertEqual(a.y, b.y, accuracy: 0.000001)
            peak = max(peak, b.y)
            if tick == 84 {
                XCTAssertGreaterThan(peak, 0.5)
                XCTAssertLessThan(b.y, 0.001)
                XCTAssertGreaterThan(b.x, a.x * 2)
                XCTAssertGreaterThan(b.x, 0.05)
                let flow = frothy.wash(at:q)
                XCTAssertGreaterThan(flow.z, 0.1)
                XCTAssertGreaterThan(flow.w, 0.5)
            }
        }
    }

    func testTwoReturnsTogetherCanReachTheMiddleOfAWideSlab() throws {
        let bed = try XCTUnwrap(BreakerBed(wave: source, level: 0,
                                           obstacles: [terrace(0.64, from: -0.64, to: 1.27)]))
        let sea = Ocean(height: 0)
        var flow = BreakerFlow(bed: bed)
        flow.advance(to: 92, ocean: sea, strike: source.firstTick)
        let n = BreakerWake.side
        var peak: Float = 0, location = V2.zero
        for j in 1..<(n - 1) {
            for i in 1..<(n - 1) {
                let q = V2(Float(i - n/2), Float(j - n/2)) / BreakerWake.density
                let rise = flow.wake.ripple(q).height
                if rise > peak { peak = rise; location = q }
            }
        }
        XCTAssertGreaterThan(peak, 0.0001)
        let slab = terrace(1.4 * peak, from: location.y - 2.9, to: location.y + 2.9, x: location.x, halfWidth: 3.8)
        let solo = WaveField(sea, anchor: .zero, seconds: 3.05, returning: [0: flow])
        let twin = WaveField(sea, anchor: .zero, seconds: 3.05, returning: [0: flow, 1: flow])
        XCTAssertNil(OceanContact(field: solo, obstacles: [slab], tick: 183))
        XCTAssertNotNil(OceanContact(field: twin, obstacles: [slab], tick: 183))
    }

    func testCameraSnapMovesWashByExactlyOneTexelInBothAxes() throws {
        let bed = try XCTUnwrap(BreakerBed(wave: source, level: 0,
                                           obstacles: [terrace(0.58, from: -0.63, to: 1.09)]))
        let sea = Ocean(height: 0, breakers: [source])
        var flow = BreakerFlow(bed: bed)
        flow.advance(to: 114, ocean: sea, strike: source.firstTick)
        let pass = BreakerPass(states: [0:flow])
        func chart(_ eye: D3) throws -> [V4] {
            let texture = try XCTUnwrap(pass.washMap(ocean: sea, camera: Camera(position: eye), tick: source.firstTick + 114))
            XCTAssertEqual(texture.levels[0].width, OceanContact.side)
            return texture.levels[0].pixels
        }
        let before = try chart(D3(0.1249, 1.1, -0.0001))
        let after = try chart(D3(0.1251, 1.1, 0.0001))
        let n = OceanContact.side
        XCTAssertTrue(before.contains { $0.x > 0.1 && $0.z > 0 })
        for y in 12..<(n-12) {
            let i = y*n+12
            XCTAssertTrue(before[i..<(i+n-24)].elementsEqual(after[(i-n-1)..<(i-25)]))
        }
    }

    func testReturnAloneCanReachAnElevatedFittingBeforeTheFirstRender() throws {
        let game = Game(terrain: false)
        let sea = Ocean(height: 0, breakers: [source])
        game.environment.ocean = sea
        try game.upsert(Entity(id: "Ledge", position: D3(0, 0.49, 0.30), scale: V3(2.66, 0.24, 1.98)))
        game.step(ticks: source.firstTick + 110)
        let upper = try XCTUnwrap(game.runoff(near: .zero, in: sea)[0])
        let samples = (10...20).map { V2(0, Float($0) / 7) }
        let p = try XCTUnwrap(samples.max { upper.wake.ripple($0).height < upper.wake.ripple($1).height })
        let x = Double(p.x), z = Double(p.y)
        let lift = upper.wake.ripple(p).height
        XCTAssertGreaterThan(lift, 0.03)
        var fitting = Entity(id: "Iron", position: D3(x, Double(lift), z),
                             scale: V3(0.035, lift, 0.035), body: Body(kind: .dynamic))
        fitting.surface = .metal
        try game.upsert(fitting)
        // The fitting does not touch the datum. Only the returning water
        // reaches its faces and its moving body never enters the static bed.
        let snapshot = try game.save()
        let open = try XCTUnwrap(game.oceanSample(x: x, z: z))
        XCTAssertEqual(open.elevation, 0, accuracy: 1e-6)
        let probe = try XCTUnwrap(game.oceanSample(x: x, z: z, includeContact: true))
        let contact = try XCTUnwrap(probe.contact)
        XCTAssertEqual(contact.entity, "Iron")
        XCTAssertEqual(contact.surface, .metal)
        XCTAssertGreaterThan(contact.point.y, Double(lift) * 0.5)
        let runoff = try XCTUnwrap(probe.runoff?.first)
        XCTAssertEqual(runoff.breaker, 0)
        XCTAssertEqual(runoff.rise, lift, accuracy: 0.00001)
        XCTAssertNil(runoff.film)
        XCTAssertGreaterThan(runoff.foam, 0)
        let drift = try XCTUnwrap(runoff.foamVelocity)
        let wash = upper.wake.wash(at: p)
        XCTAssertEqual(drift, V2(wash.z,wash.w))
        XCTAssertEqual(snapshot, try game.save())
        let camera = Camera(position: D3(x, 0.95, z), pitch: -1.32)
        let scene = game.scene(from: camera)
        let ocean = try XCTUnwrap(scene.allDraws.first { $0.material.kind == .water })
        let center = ocean.mesh.vertices[0]
        XCTAssertEqual(Double(center.position.y), probe.elevation, accuracy: 0.00002)
        XCTAssertLessThan(length(center.normal - probe.normal), 0.0001)
        let again = try XCTUnwrap(game.oceanSample(x: x, z: z, includeContact: true))
        XCTAssertEqual(again.contact, probe.contact)
        XCTAssertEqual(again.elevation, probe.elevation, accuracy: 1e-6)
    }
}
