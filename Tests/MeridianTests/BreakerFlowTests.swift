import XCTest
@_spi(MeridianShaders) @testable import Meridian

final class BreakerFlowTests: XCTestCase {
    private let source = Ocean.Breaker(center:.zero,direction:V2(0,1),width:2.35,height:1.32,
                                      firstTick:391,duration:0.91,interval:720,seed:401)

    private func rock(_ y: Float) -> OceanObstacle {
        let p = [V3(-1.35,y,-0.6),V3(-1.35,y,1.16),V3(1.35,y,1.16),V3(1.35,y,-0.6)]
        let vertices = p.map { Vertex(position:$0,normal:V3(0,1,0),uv:.zero) }
        let draw = Draw(mesh:Mesh(vertices:vertices,indices:[0,1,2,0,2,3]),material:Material(),offset:.zero)
        return OceanObstacle(draw:draw,surface:.stone,id:"Shelf")
    }

    func testPacketIsLocalAndItsDerivativeMatchesTheSurface() throws {
        XCTAssertEqual(source.age(at:source.firstTick),0)
        XCTAssertEqual(source.age(at:source.firstTick+source.interval-30),-0.5)
        let sea = Ocean(height:0,breakers:[source])
        let t = Double(source.firstTick)/60
        let center = sea.sample(x:0,z:0,seconds:t)
        XCTAssertGreaterThan(center.elevation,0.6)
        XCTAssertEqual(sea.sample(x:4,z:0,seconds:t).elevation,0)
        XCTAssertEqual(sea.sample(x:0,z:0,seconds:t+3).elevation,0)
        XCTAssertEqual(sea.sample(x:0,z:0,seconds:t+12).elevation,center.elevation,accuracy:1e-5)
        let e = 0.0005
        let s = sea.sample(x:0.3,z:-0.3,seconds:t)
        let dx = sea.sample(x:0.3+e,z:-0.3,seconds:t).elevation-sea.sample(x:0.3-e,z:-0.3,seconds:t).elevation
        let dt = sea.sample(x:0.3,z:-0.3,seconds:t+e).elevation-sea.sample(x:0.3,z:-0.3,seconds:t-e).elevation
        XCTAssertEqual(-s.normal.x/s.normal.y,Float(dx/(2*e)),accuracy:0.001)
        XCTAssertEqual(s.velocity.y,Float(dt/(2*e)),accuracy:0.001)
    }

    func testBedRequiresActualReachableGeometryAndConservesSuppliedVolume() throws {
        XCTAssertNil(BreakerBed(wave:source,level:0,obstacles:[]))
        XCTAssertNil(BreakerBed(wave:source,level:0,obstacles:[rock(2.94)]))
        let bed = try XCTUnwrap(BreakerBed(wave:source,level:0,obstacles:[rock(0.65)]))
        var flow = BreakerFlow(bed:bed)
        let sea = Ocean(height:0)
        flow.advance(to:20,ocean:sea,strike:source.firstTick)
        XCTAssertEqual(flow.volume,0)
        flow.advance(to:90,ocean:sea,strike:source.firstTick)
        XCTAssertGreaterThan(flow.volume,0.01)
        XCTAssertFalse(flow.falls.isEmpty)
        XCTAssertEqual(flow.supplied,flow.volume+flow.drained,accuracy:0.00001)
        XCTAssertTrue(flow.water.allSatisfy { $0.min().isFinite && $0.max().isFinite && $0.x >= 0 && $0.w <= $0.x+1e-6 })
        let atCrest = flow.water
        let initial = flow.volume
        flow.advance(to:240,ocean:sea,strike:source.firstTick)
        XCTAssertLessThan(flow.volume,initial*0.25)
        XCTAssertEqual(flow.supplied,flow.volume+flow.drained,accuracy:0.00002)
        flow.advance(to:90,ocean:sea,strike:source.firstTick)
        XCTAssertEqual(flow.water,atCrest)
    }

    func testInvalidProfilesAndLegacySceneRoundTrip() throws {
        var malformed = source
        malformed.direction = .zero
        XCTAssertFalse(Ocean(breakers:[malformed]).isValid)
        malformed = source
        malformed.interval = 120
        XCTAssertFalse(malformed.isValid)
        XCTAssertFalse(Ocean(breakers:Array(repeating:source,count:9)).isValid)
        let encoded = try JSONEncoder().encode(Ocean(breakers:[source]))
        XCTAssertEqual(try JSONDecoder().decode(Ocean.self,from:encoded).breakers,[source])
        XCTAssertNil(try JSONDecoder().decode(Ocean.self,from:Data("{}".utf8)).breakers)
    }

    func testLowLongSwellKeepsItsLiftWithoutTheSameWhitecapAsASteepLip() {
        var steep = source
        steep.height = 0.55
        steep.duration = 0.42
        var long = steep
        long.duration = 1.78
        func crest(_ wave: Ocean.Breaker) -> OceanSample {
            Ocean(height:0,breakers:[wave]).sample(x:wave.center.x,z:wave.center.y,
                                                     seconds:Double(wave.firstTick)/60)
        }
        let a = crest(steep), b = crest(long)
        XCTAssertEqual(a.elevation,b.elevation,accuracy:0.00001)
        XCTAssertEqual(a.velocity,b.velocity)
        XCTAssertGreaterThan(a.crest,0.8)
        XCTAssertLessThan(b.crest,a.crest*0.4)
    }

    func testApproachingPacketAndQueryUseTheSameVerticalVelocity() {
        let sea = Ocean(height:0,breakers:[source])
        let time = Double(source.firstTick)/60 - 1.725
        let z = -1.725 * Double(source.speed)
        let center = sea.sample(x:0,z:z,seconds:time)
        let dy = sea.sample(x:0,z:z,seconds:time+0.0005).elevation - sea.sample(x:0,z:z,seconds:time-0.0005).elevation
        XCTAssertGreaterThan(center.velocity.y,0.8)
        XCTAssertEqual(center.velocity.y,Float(dy*1000),accuracy:0.001)
    }

    func testLocalFormationChangesOnlyTheApproachAndRepeatsWithItsDerivative() throws {
        var local = source
        for invalid: Float in [0,0.24,2.251,.infinity] {
            local.formation = invalid
            XCTAssertFalse(local.isValid)
        }
        let original = Ocean(height:0,breakers:[source])
        for seconds: Float in [0.25,0.6,2.25] {
            local.formation = seconds
            let sea = Ocean(height:0,breakers:[local])
            XCTAssertTrue(sea.isValid)
            XCTAssertEqual(try JSONDecoder().decode(Ocean.self,from:JSONEncoder().encode(sea)),sea)
            for strike in [source.firstTick,source.firstTick+source.interval] {
                let impact = Double(strike)/60
                let t = impact-Double(seconds)/2, z = -Double(seconds*source.speed)/2
                let prior = sea.sample(x:0,z:2*z,seconds:impact-Double(seconds)-0.001)
                XCTAssertEqual(prior.elevation,0)
                XCTAssertEqual(prior.velocity,.zero)
                let half = sea.sample(x:0,z:z,seconds:t)
                let change = sea.sample(x:0,z:z,seconds:t+0.0005).elevation -
                    sea.sample(x:0,z:z,seconds:t-0.0005).elevation
                XCTAssertEqual(half.elevation,Double(source.rise)/2,accuracy:0.00001)
                XCTAssertEqual(half.velocity.y,Float(change*1000),accuracy:0.001)
                for time in [impact,impact+0.15,impact+0.91] {
                    XCTAssertEqual(sea.sample(x:0,z:0,seconds:time),original.sample(x:0,z:0,seconds:time))
                }
            }
        }
    }

    func testZeroWindBreakerOvertopsAnElevatedShelfButLeavesATallBoxDry() throws {
        let game = Game(terrain:false)
        game.environment.ocean = Ocean(height:0,breakers:[source])
        let water = try XCTUnwrap(game.environment.ocean)
        XCTAssertEqual(water.shaderControls.x,2)
        XCTAssertEqual(water.reach(at:SIMD2(100,100),radius:1,seconds:Double(source.firstTick)/60),0.02)
        try game.upsert(Entity(id:"Shelf",position:D3(0,0.45,0.5),scale:V3(2.5,0.25,2)))
        game.camera = Camera(position:D3(0,1.4,4),pitch:-0.25)
        game.step(ticks:source.firstTick+90)
        let still = game.scene()
        let film = try XCTUnwrap(still.allDraws.first { $0.material.kind == .whitewater })
        let same = game.scene()
        XCTAssertTrue(same.allDraws.contains { $0.mesh === film.mesh })
        let flow = try XCTUnwrap(game.breakerStates[0])
        XCTAssertLessThan(flow.bed.crest, 0.60)
        XCTAssertGreaterThan(flow.volume,0.001)
        let saved = try game.save()
        game.setVisibility("Shelf",hidden:true)
        XCTAssertFalse(game.scene().allDraws.contains { $0.material.kind == .whitewater })
        try game.load(saved)
        let restored = game.scene()
        XCTAssertTrue(restored.allDraws.contains { $0.material.kind == .whitewater })
        XCTAssertEqual(game.breakerStates[0]?.water,flow.water)
        try game.upsert(Entity(id:"Shelf",position:D3(0,1.05,0.5),scale:V3(2.5,2.3,2)))
        XCTAssertFalse(game.scene().allDraws.contains { $0.material.kind == .whitewater })
    }

    func testDistantAndOverheadRevealsKeepRunoffButAChangedShelfRebuildsIt() throws {
        let game = Game(terrain: false)
        game.environment.ocean = Ocean(height: 0, breakers: [source])
        game.camera = Camera(position: D3(0,1.4,4), pitch: -0.25)
        try game.upsert(Entity(id: "Light", position: D3(0,4,0), hidden: true))
        try game.upsert(Entity(id: "Marker", position: D3(0,0,100), hidden: true))
        // The parent is outside the grid. Only its child crosses the tide.
        try game.upsert(Entity(id: "Pier", position: D3(20,0,0)))
        try game.upsert(Entity(id: "Ledge", position: D3(-20,0.45,0.5),
                               scale: V3(2.5,0.25,2), parent: "Pier"))
        game.step(ticks: source.firstTick+90)
        _ = game.scene()
        let prior = try XCTUnwrap(game.breakerStates[0])
        XCTAssertGreaterThan(prior.volume, 0)
        game.setVisibility("Light", hidden: false)
        game.setVisibility("Marker", hidden: false)
        XCTAssertNotNil(game.cachedBreakerBeds)
        XCTAssertEqual(game.breakerStates[0]?.water, prior.water)
        XCTAssertNil(game.breakerFrame)
        game.setVisibility("Pier", hidden: true)
        XCTAssertNil(game.cachedBreakerBeds)
        XCTAssertNil(game.breakerStates[0])
        _ = game.scene()
        XCTAssertNil(game.breakerStates[0])
        game.setVisibility("Pier", hidden: nil)
        _ = game.scene()
        XCTAssertEqual(game.breakerStates[0]?.water, prior.water)
    }

    func testWideImportedTriangleIsBoundedBeforeRasterIndexing() throws {
        let verts = [V3(-1e11,0.2,-1),V3(1e11,0.2,-1),V3(0,0.2,2)]
        let mesh = Mesh(vertices:verts.map { Vertex(position:$0,normal:V3(0,1,0),uv:.zero) },indices:[0,2,1])
        let d = Draw(mesh:mesh,material:Material(),offset:.zero,scale:V3(1e7,1,1))
        let solid = OceanObstacle(draw:d,surface:.stone)
        let bed = try XCTUnwrap(BreakerBed(wave:source,level:0,obstacles:[solid]))
        XCTAssertEqual(bed.crest,0.2,accuracy:0.001)
        let field = WaveField(Ocean(windSpeed:9),anchor:.zero,seconds:1.3)
        _ = OceanContact(field:field,obstacles:[solid])
    }
}
