import XCTest
@_spi(MeridianShaders) @testable import Meridian

final class TerrainShoreTests: XCTestCase {
    private let wave = Ocean.Breaker(center:.zero,direction:V2(0,1),width:3.1,height:1.6,
                                     firstTick:0,duration:1.48,seed:804)

    private func flat(_ y: Double) -> TerrainEdit {
        TerrainEdit(center:.zero,radius:25,mode:.flatten,value:y)
    }

    private func shelf(level: Double = 0) throws -> Game {
        let game = Game(terrain:true)
        game.environment.ocean = Ocean(level:level,height:0,breakers:[wave])
        game.camera = Camera(position:D3(0,level+1,4))
        try game.sculpt(flat(level+0.36))
        return game
    }

    func testGroundOvertoppingMatchesAnEquivalentRockBeneathADryDeck() throws {
        let game = try shelf(level:120)
        let rock = Game(terrain:false)
        rock.environment.ocean = game.environment.ocean
        try rock.upsert(Entity(id:"Stone",position:D3(0,120.26,0),scale:V3(12,0.2,12),surface:.stone))
        let expected = try XCTUnwrap(rock.breakerBeds[0])
        let open = try XCTUnwrap(game.breakerBeds[0])
        try game.upsert(Entity(id:"Deck",position:D3(0,122,0),scale:V3(2,0.2,3),surface:.wood))
        let bed = try XCTUnwrap(game.breakerBeds[0])
        let i = bed.index(at:.zero)
        XCTAssertGreaterThan(expected.deposits.count,500)
        XCTAssertTrue(expected.deposits.map(\.index) == open.deposits.map(\.index))
        XCTAssertTrue(expected.deposits.map(\.index) == bed.deposits.map(\.index))
        XCTAssertEqual(bed.heights[i],expected.heights[i],accuracy:0.00001)
        XCTAssertEqual(bed.friction[i],expected.friction[i])
        XCTAssertEqual(bed.surfaces[Int(bed.owner[i])].kind,.stone)
        for g in [game,rock] { g.step(ticks:75) }
        func film(_ g: Game) throws -> OceanRunoff.Film {
            try XCTUnwrap(g.oceanSample(x:0,z:0,includeContact:true)?.runoff?.first?.film)
        }
        let actual = try film(game), reference = try film(rock)
        XCTAssertGreaterThan(actual.depth,0.002)
        XCTAssertEqual(actual.depth,reference.depth,accuracy:0.00001)
        XCTAssertEqual(actual.surface,.stone)
        XCTAssertEqual(actual.isTerrain,true)
        XCTAssertEqual(actual.entity,"")
        XCTAssertTrue(String(decoding:try JSONEncoder().encode(actual),as:UTF8.self).contains(#""isTerrain":true"#))
        let json = try JSONEncoder().encode(reference)
        XCTAssertFalse(String(decoding:json,as:UTF8.self).contains("isTerrain"))
        XCTAssertEqual(try JSONDecoder().decode(OceanRunoff.Film.self,from:json),reference)
        XCTAssertEqual(reference.entity,"Stone")
        XCTAssertEqual(game.terrain?.residentCount,0)
    }

    func testGroundContactAndPressureUseTheNativeFooting() throws {
        let game = Game(terrain:true)
        var intensity = [FootstepSurface:Float]()
        for (level,kind) in [(0.0,FootstepSurface.sand),(25,.grass),(85,.gravel),(120,.stone),(180,.snow)] {
            let sea = Ocean(level:level,height:0.62,direction:V2(0,1),windSpeed:8)
            game.environment.ocean = sea
            try game.replaceTerrainEdits([flat(level)])
            let z = try XCTUnwrap((-180...180).map { Double($0)/20 }.first {
                let s = sea.sample(x:0,z:$0,seconds:0)
                return abs(s.elevation-level)<0.03 && s.velocity.y < -0.12
            })
            let sample = try XCTUnwrap(game.oceanSample(x:0,z:z,includeContact:true))
            let hit = try XCTUnwrap(sample.contact)
            XCTAssertEqual(hit.entity,"")
            XCTAssertEqual(hit.isTerrain,true)
            XCTAssertEqual(hit.surface,kind)
            XCTAssertEqual(hit.surface,game.terrain?.footing(at:hit.point))
            XCTAssertEqual(hit.point.y,level,accuracy:0.0001)
            XCTAssertEqual(hit.retention,kind.waterResponse.retention)
            XCTAssertGreaterThan(hit.runUp,0)
            XCTAssertGreaterThan(hit.aeration,0)
            intensity[kind] = hit.runUp
            let json = try JSONEncoder().encode(sample)
            XCTAssertTrue(String(decoding:json,as:UTF8.self).contains(#""isTerrain":true"#))
            XCTAssertEqual(try JSONDecoder().decode(OceanSample.self,from:json),sample)
        }
        XCTAssertGreaterThan(try XCTUnwrap(intensity[.stone]),try XCTUnwrap(intensity[.sand]))
        XCTAssertEqual(game.terrain?.sectorLoads,0)
    }

    func testEditingGroundInvalidatesShadowsAndUndoRestoresTheOriginalFilm() throws {
        let game = try shelf()
        let saved = try game.save()
        let original = try XCTUnwrap(game.breakerBeds[0])
        let terrain = try XCTUnwrap(game.terrain)
        let first = try XCTUnwrap(terrain.shoreTile(x:0,z:-1).meshes.first?.1)
        try game.sculpt(TerrainEdit(center:.zero,radius:3,mode:.clear,value:1))
        XCTAssertTrue(first === terrain.shoreTile(x:0,z:-1).meshes.first?.1)
        XCTAssertTrue(original.heights == game.breakerBeds[0]?.heights)
        try game.sculpt(flat(-2))
        XCTAssertNil(game.breakerBeds[0])
        XCTAssertNil(try game.fork().breakerBeds[0])
        try game.sculpt(flat(4))
        let cliff = try XCTUnwrap(game.breakerBeds[0])
        XCTAssertTrue(cliff.deposits.isEmpty)
        let shadow = try XCTUnwrap(cliff.shadow)
        XCTAssertLessThan(shadow.sample(across:0,along:0.25).gain,0.001)
        try game.replaceTerrainEdits([flat(0.36)])
        XCTAssertTrue(original.heights == game.breakerBeds[0]?.heights)
        try game.sculpt(flat(-3))
        XCTAssertNil(game.breakerBeds[0])
        try game.load(saved)
        XCTAssertTrue(original.heights == game.breakerBeds[0]?.heights)
    }

    func testPointQueriesDoNotPageTerrainOrPolluteEmitterOrClassicSurveys() throws {
        let game = try shelf()
        let sea = try XCTUnwrap(game.environment.ocean)
        try game.upsert(Entity(id:"Pier",position:.zero,scale:V3(0.2,2,0.2),surface:.wood))
        let walls = game.oceanObstacles(sea,eye:.zero,clock:game.poseClock,candidates:["Pier"])
        XCTAssertEqual(walls.map(\.id),["Pier"])
        XCTAssertTrue(game.oceanObstacles(Ocean(),eye:.zero,clock:game.poseClock).isEmpty)
        let initial = try XCTUnwrap(game.oceanSample(x:0.4,z:0.2,includeContact:true))
        for i in 1...20 {
            _ = game.oceanSample(x:Double(29*i),z:-80,includeContact:true)
        }
        XCTAssertEqual(initial,game.oceanSample(x:0.4,z:0.2,includeContact:true))
        XCTAssertEqual(game.terrain?.sectorLoads,0)
        XCTAssertEqual(game.terrain?.residentCount,0)
    }

    func testStreamingAndRepeatedScrubsMatchTheUnpagedGround() throws {
        let game = Game(terrain:true)
        let sea = Ocean(height:0.68,direction:V2(0,1),windSpeed:8)
        game.environment.ocean = sea
        game.camera = Camera(position:D3(0,2,-62),pitch:-0.25)
        let ground = try XCTUnwrap(game.terrain)
        let p = try XCTUnwrap((0...48).map { -69 + Double($0)*0.25 }.first {
            game.oceanSample(x:0,z:$0,includeContact:true)?.contact?.isTerrain == true
        })
        let hit = try XCTUnwrap(game.oceanSample(x:0,z:p,includeContact:true))
        XCTAssertEqual(ground.sectorLoads,0)
        // Full pressure and the culled point query must agree.
        let origin = D3(0,0,p)
        let field = WaveField(sea,anchor:SIMD2(0,p),seconds:0)
        let walls = game.oceanObstacles(sea,eye:origin,clock:game.poseClock)
        let chart = try XCTUnwrap(OceanContact(field:field,obstacles:walls))
        let expected = sea.sample(x:0,z:p,seconds:0).elevation+Double(chart.displacement(at:.zero).height)
        XCTAssertEqual(hit.elevation,expected,accuracy:0.000001)
        let original = try XCTUnwrap(game.scene().oceanContact)
        let streamed = try game.fork()
        XCTAssertEqual(streamed.oceanSample(x:0,z:p,includeContact:true),hit)
        _ = ground.draws(around:D3(500,10,-220))
        XCTAssertEqual(game.oceanSample(x:0,z:p,includeContact:true),hit)
        // Force an actual tile rebuild from the live field before undo.
        try game.sculpt(TerrainEdit(center:SIMD2(0,p),radius:7,mode:.flatten,value:-5))
        XCTAssertNil(game.oceanSample(x:0,z:p,includeContact:true)?.contact)
        _ = game.scene()
        try game.replaceTerrainEdits([])
        XCTAssertEqual(game.oceanSample(x:0,z:p,includeContact:true),hit)
        let restored = try XCTUnwrap(game.scene().oceanContact)
        XCTAssertTrue(original.levels[0].pixels == restored.levels[0].pixels)
    }
}
