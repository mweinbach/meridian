import XCTest
@_spi(MeridianShaders) @testable import Meridian

final class OceanGravityTests: XCTestCase {
    private let g = WorldPhysics.standardGravity
    private let packet = Ocean.Breaker(center: .zero, direction: V2(0, 1), width: 2.35,
                                       height: 1.32, firstTick: 60, duration: 0.91, seed: 401)

    func testQuarterGravityDoublesThePeriodAndHalvesOrbitalVelocity() throws {
        let earth = Ocean(level: -2.4, height: 0.91, wavelength: 14, windSpeed: 7.5)
        let slow = WorldPhysics(gravity: g / 4).binding(earth)
        let main = try XCTUnwrap(WaveField(slow, anchor: .zero, seconds: 0).waves.first)
        XCTAssertEqual(main.omega * main.omega, Float(g / 4) * 2 * .pi / earth.wavelength, accuracy: 0.000001)
        for time in [0.25, 15.125, 64, 2_500.5] {
            let a = earth.sample(x: 4096.5, z: -17.625, seconds: time)
            let b = slow.sample(x: 4096.5, z: -17.625, seconds: 2*time)
            XCTAssertEqual(a.elevation, b.elevation, accuracy: 0.000001)
            XCTAssertLessThan(length(a.normal - b.normal), 0.000001)
            XCTAssertLessThan(length(a.velocity - 2*b.velocity), 0.000001)
        }
    }

    func testWorldSettingsSurvivePresetRestoreAndClearPreparedBreakers() throws {
        let game = Game(terrain: false)
        game.camera = Camera(position: D3(0, 1.6, 3), pitch: -0.3)
        game.environment.ocean = Ocean(height: 0.2, windSpeed: 6, breakers: [packet])
        try game.storeEnvironment(as: "Storm")
        try game.upsert(Entity(id: "Shelf", position: D3(0, 0.45, 0.5), scale: V3(2.5, 0.25, 2)))
        game.step(ticks: packet.firstTick + 80)
        _ = game.scene()
        XCTAssertGreaterThan(try XCTUnwrap(game.breakerStates[0]).supplied, 0)
        game.physics = WorldPhysics(gravity: 0, waterDensity: 1027)
        try game.applyEnvironment(named: "Storm")
        XCTAssertTrue(game.breakerBeds.isEmpty)
        XCTAssertTrue(game.breakerStates.isEmpty)
        let still = game.scene()
        XCTAssertEqual(still.waterTime, 0)
        XCTAssertFalse(still.allDraws.contains { $0.material.kind == .whitewater })
        XCTAssertEqual(SoundScene(game).oceanControl?.impact ?? .zero, V2.zero)
        let sample = try XCTUnwrap(game.oceanSample(x: 0, z: 0, includeContact: true))
        XCTAssertEqual(sample.elevation, 0)
        XCTAssertEqual(sample.normal, V3(0, 1, 0))
        XCTAssertEqual(sample.velocity, .zero)
        XCTAssertNil(sample.runoff)

        // Do not bake a world's physics into an ocean or a lighting preset.
        let sea = try XCTUnwrap(still.ocean)
        let encoded = try JSONEncoder().encode(sea)
        let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        XCTAssertNil(fields["gravity"])
        XCTAssertNil(fields["waterDensity"])
        let copy = Game(terrain: false)
        try copy.load(game.save())
        XCTAssertEqual(copy.currentPreset, "Storm")
        XCTAssertEqual(copy.environment.ocean, sea)
        XCTAssertEqual(copy.oceanSample(x: 0, z: 0, includeContact: true), sample)
        copy.physics.gravity = g / 4
        let frame = copy.scene()
        XCTAssertEqual(frame.waterTime, frame.time / 2)
        XCTAssertEqual(try XCTUnwrap(frame.reflection()).waterTime, frame.waterTime)
        XCTAssertEqual(try XCTUnwrap(copy.breakerBeds[0]).waveRate, 0.5)
    }

    func testWindMapsStillCarryCapillaryRipplesWithoutGravity() throws {
        // In zero g the frequency of each optical mode varies as ρ^(-1/2).
        let t = 2.125
        let start = WindSea.slopes(seconds: 0, gravity: 0).levels[0].pixels
        let light = WindSea.slopes(seconds: t, gravity: 0).levels[0].pixels
        let heavy = WindSea.slopes(seconds: 2*t, gravity: 0, waterDensity: 4000).levels[0].pixels
        XCTAssertTrue(light.elementsEqual(heavy))
        XCTAssertFalse(light.elementsEqual(start))
        let sea = WorldPhysics(gravity: 0, waterDensity: 4000).binding(Ocean(windSpeed: 8))
        let water = OceanSurface(sea, eye: D3(0, 1, 0), tick: 255)
        let normal = try XCTUnwrap(water.draw(eye: .zero).material.normalMap)
        XCTAssertTrue(normal.levels[0].pixels.elementsEqual(heavy))
        XCTAssertTrue(water.mesh.vertices.allSatisfy { $0.position.y == 0 && $0.normal == V3(0, 1, 0) })
    }

    func testRunUpUsesKineticHeadAtAnActualMovingFace() throws {
        let points = [V3(0,-1,-1), V3(0,1,-1), V3(0,1,1), V3(0,-1,1)]
        let vertices = points.map { Vertex(position: $0, normal: V3(-1,0,0), uv: .zero) }
        let wall = Draw(mesh: Mesh(vertices: vertices, indices: [0,2,1,2,0,3]), material: Material(), offset: .zero)
        func rise(_ gravity: Double, _ material: FootstepSurface) throws -> Float {
            let sea = WorldPhysics(gravity: gravity).binding(Ocean(height: 0, windSpeed: 4))
            let field = WaveField(sea, anchor: .zero, seconds: 0)
            let obstacle = OceanObstacle(draw: wall, surface: material, velocity: V3(-0.5, 0, 0))
            let contact = try XCTUnwrap(OceanContact(field: field, obstacles: [obstacle], probe: .zero))
            return try XCTUnwrap(contact.intersection).runUp
        }
        let earth = try rise(g, .stone)
        XCTAssertEqual(earth, 0.25 / Float(2*g), accuracy: 0.000001)
        XCTAssertEqual(try rise(g/4, .stone), 4*earth, accuracy: 0.000001)
        XCTAssertLessThan(try rise(g/4, .rubber), 4*earth)
        XCTAssertEqual(try rise(0, .stone), 0)
    }

    func testGravitySetsCrestSpeedAndShoreArrivalWithoutLosingVolume() throws {
        let face = Draw(mesh: .cube(), material: Material(), offset: V3(0, 0.5, 0.3), scale: V3(2.7, 0.3, 1.8))
        let stone = OceanObstacle(draw: face, surface: .stone)
        func solve(_ gravity: Double) throws -> (Float, Float) {
            let ocean = WorldPhysics(gravity: gravity).binding(Ocean(height: 0, breakers: [packet]))
            let crest = try XCTUnwrap(WaveField(ocean, anchor: .zero, seconds: 1).breakers.first)
            let bed = try XCTUnwrap(BreakerBed(wave: packet, level: 0, obstacles: [stone], gravity: ocean.gravity))
            let start = try XCTUnwrap(bed.deposits.map(\.delay).min())
            var flow = BreakerFlow(bed: bed)
            flow.advance(to: 98, ocean: ocean, strike: packet.firstTick)
            XCTAssertGreaterThan(flow.supplied, 0)
            XCTAssertEqual(flow.volume + flow.drained, flow.supplied, accuracy: 0.00002)
            XCTAssertTrue(flow.water.allSatisfy { $0.x >= 0 && $0.min().isFinite && $0.max().isFinite })
            XCTAssertTrue(flow.wake.ripple(.zero).height.isFinite)
            return (crest.speed, start)
        }
        let earth = try solve(g), low = try solve(g/4), high = try solve(100)
        XCTAssertEqual(low.0, earth.0 / 2, accuracy: 0.000001)
        XCTAssertGreaterThan(low.1, earth.1)
        XCTAssertLessThan(high.1, earth.1)
    }

    func testSlowCrestRetiresWithAContinuousVerticalVelocity() {
        let ocean = WorldPhysics(gravity:0.001).binding(Ocean(height:0,breakers:[packet]))
        let end = Double(packet.firstTick)/60 + Double(packet.duration) + 3.58
        func sample(_ time: Double) -> OceanSample { ocean.sample(x:0,z:0,seconds:time) }
        let t = end-0.25
        let dy = (sample(t+0.001).elevation-sample(t-0.001).elevation)/0.002
        XCTAssertGreaterThan(sample(t).elevation,0.1)
        XCTAssertEqual(Double(sample(t).velocity.y),dy,accuracy:0.001)
        XCTAssertEqual(sample(end-0.0001).elevation,0,accuracy:0.000001)
        XCTAssertEqual(sample(end+0.0001).velocity,.zero)
    }

    func testSprayFlightUsesWorldAccelerationAndDensitySensitiveRainPreservesWind() throws {
        let splash = HullSplash(tick: 0, seed: 2, point: .zero, outward: V3(1, 0, 0),
                                drift: .zero, wind: V3(1, 0, 0), speed: 1, width: 0.12)
        let earth = splash.flight(.zero, drag: 1, time: 0.3)
        let low = splash.flight(.zero, drag: 1, time: 0.3, gravity: Float(g/4))
        XCTAssertEqual(earth.position.y, 4*low.position.y, accuracy: 0.000001)
        XCTAssertEqual(earth.velocity.x, low.velocity.x)
        XCTAssertEqual(splash.flight(.zero, drag: 1, time: 0.3, gravity: 0).velocity.y, 0)
        let game = Game(terrain: false)
        game.environment.weather = Weather(wind: V3(2, 0, 0), rain: 1)
        game.step()
        let displacement = game.rainPhase
        game.physics.gravity = g/4
        game.step()
        XCTAssertEqual(game.rainPhase.y, displacement.y * 1.5, accuracy: 0.000001)
        XCTAssertEqual(game.rainPhase.x, displacement.x * 2, accuracy: 0.000001)
        game.physics.waterDensity = 4000
        game.step()
        let air = game.physics.airDensity
        let denseScale = sqrt(0.25 * (4000 - air) / (1000 - air))
        XCTAssertEqual(game.rainPhase.y, displacement.y * (1.5 + denseScale), accuracy: 0.000001)
        XCTAssertNotNil(game.rainDraw(camera: game.camera, weather: game.environment.weather))
        game.environment.weather?.wind = .zero
        game.physics.gravity = 0
        XCTAssertNil(game.rainDraw(camera: game.camera, weather: game.environment.weather))
    }
}
