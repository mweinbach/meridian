import XCTest
@_spi(MeridianShaders) @testable import Meridian

final class BasinFilmTests: XCTestCase {
    private let wood = V3(1,0.36,0), metal = V3(0.45,0,0)

    private func pool(_ settings: BasinSettings = BasinSettings(columns:4,rows:4,cellSize:0.25)) throws -> Game {
        let game = Game(terrain:false)
        game.camera = Camera(position:.zero)
        var tank = Entity(id:"Pool",position:.zero)
        tank.basin = settings
        try game.upsert(tank)
        return game
    }

    func testCapillaryBandAndHighWaterMarkDryByMaterialAndSurviveSave() throws {
        let game = try pool()
        let before = try XCTUnwrap(game.scene().basinFilm)
        let wick = V3(0,0.523,0)
        XCTAssertGreaterThan(before.sample(at:wick,normal:V3(1,0,0),response:wood).x,0.1)
        XCTAssertEqual(before.sample(at:wick,normal:V3(1,0,0),response:metal),.zero)
        XCTAssertNil(game.basinState("Pool")?.watermarks)
        XCTAssertEqual(try game.adjustBasin("Pool",at:.zero,radius:3,volume:-2),-0.5,accuracy:0.000001)
        let point = V3(0,0.39,0)
        func film(_ game: Game, _ response: V3) throws -> V2 {
            let field = try XCTUnwrap(game.scene().basinFilm)
            return field.sample(at:point,normal:V3(1,0,0),response:response)
        }
        let fresh = try film(game,wood)
        XCTAssertGreaterThan(fresh.x,0.4)
        game.step(ticks:120)
        let damp = try film(game,wood)
        XCTAssertLessThan(damp.x,fresh.x)
        XCTAssertGreaterThan(damp.x,try film(game,metal).x*2)
        XCTAssertEqual(game.basinReport("Pool")?.volume,0)
        let copy = Game(terrain:false)
        try copy.load(game.save())
        game.step(ticks:47)
        copy.step(ticks:47)
        XCTAssertEqual(try film(game,wood),try film(copy,wood))
        XCTAssertEqual(try game.save(),try copy.save())
        game.step(ticks:960)
        XCTAssertEqual(try film(game,wood),.zero)
        XCTAssertNil(game.basinState("Pool")?.watermarks)
    }

    func testOppositeFacesDoNotShareHighWaterThroughARaisedBank() throws {
        let wall = BasinPatch(center:.zero,size:V2(0.5,1),height:2.5)
        let game = try pool(BasinSettings(columns:5,rows:2,cellSize:0.5,level:0.6,
                                           fillMax:V2(0.4,1),patches:[wall]))
        try game.adjustBasin("Pool",at:SIMD2(0.5,0.25),radius:0.03,volume:0.0375)
        try game.adjustBasin("Pool",at:SIMD2(0,0.25),radius:0.03,volume:0.0025)
        let film = try XCTUnwrap(game.scene().basinFilm)
        let left = film.sample(at:V3(-0.25,0.50,0.25),normal:V3(-1,0,0),response:wood)
        let right = film.sample(at:V3(0.25,0.50,0.25),normal:V3(1,0,0),response:wood)
        XCTAssertEqual(left.y,1)
        XCTAssertEqual(right,.zero)
        XCTAssertEqual(film.sample(at:V3(0,0.50,0.25),normal:V3(0,1,0),response:wood),.zero)
        XCTAssertEqual(film.sample(at:V3(0,2.505,0.25),normal:V3(0,1,0),response:wood).y,1)
    }

    func testBuoyAndChildCarryTheImmersionPlaneWhenLiftedAndRolled() throws {
        let game = try pool()
        var hull = Entity(id:"Hull",position:D3(0,0.5,0),scale:V3(repeating:0.6),
                          body:Body(gravity:0),surface:.metal)
        try game.upsert(hull)
        try game.upsert(Entity(id:"Collar",position:.zero,parent:"Hull",surface:.wood))
        game.step()
        hull.position = D3(3,1.25,0)
        hull.roll = .pi/2
        try game.upsert(hull)
        game.step(ticks:4)
        let frame = game.scene(), film = try XCTUnwrap(frame.basinFilm)
        let solids = frame.allDraws.filter { $0.material.kind == .standard }
        XCTAssertEqual(solids.count,2)
        for draw in solids {
            let response = draw.material.basinResponse
            XCTAssertGreaterThan(response.z,0)
            XCTAssertGreaterThan(film.sample(at:V3(3.2,1.25,0),normal:.zero,response:response).x,0.2)
            XCTAssertEqual(film.sample(at:V3(2.8,1.25,0),normal:.zero,response:response),.zero)
        }
        let saved = try game.save()
        let restored = Game(terrain:false)
        try restored.load(saved)
        XCTAssertEqual(game.basinState("Pool")?.hullMarks,restored.basinState("Pool")?.hullMarks)
        XCTAssertTrue(restored.remove("Hull"))
        XCTAssertNil(restored.basinState("Pool")?.hullMarks)
    }

    func testFirstTickDrainPreservesTheWetCarrierButDoesNotStainANewArrival() throws {
        let game = try pool()
        let hull = Entity(id:"Float",position:D3(0,0.5,0),body:Body(gravity:0),surface:.metal)
        try game.upsert(hull)
        let start = game.scene()
        try game.adjustBasin("Pool",at:.zero,radius:3,volume:-2)
        let after = game.scene(), film = try XCTUnwrap(after.basinFilm)
        XCTAssertEqual(game.tick,0)
        XCTAssertFalse(BasinFilm.matches(start.basinFilm,film))
        XCTAssertTrue(BasinFilm.matches(after.basinFilm,game.scene().basinFilm))
        let response = try XCTUnwrap(after.allDraws.first { $0.material.kind == .standard }).material.basinResponse
        XCTAssertGreaterThan(response.z,0)
        XCTAssertGreaterThan(film.sample(at:V3(0,0.31,0),normal:.zero,response:response).x,0.2)
        try game.upsert(Entity(id:"Incoming",position:.zero,body:Body(gravity:0),surface:.metal))
        let fresh = game.scene()
        let newResponse = try XCTUnwrap(fresh.allDraws.first { $0.offset == .zero }).material.basinResponse
        XCTAssertLessThan(newResponse.z,0)
        XCTAssertEqual(fresh.basinFilm?.sample(at:V3(0,0.31,0),normal:.zero,response:newResponse),V2.zero)
    }

    func testRotatedDomainFollowsWorldMetresAtLargeCoordinates() throws {
        let game = Game(terrain:false)
        game.camera.position = D3(1e12,100,-1e12)
        var tank = Entity(id:"Canal",position:game.camera.position+D3(0.125,0.25,0.625),yaw:.pi/2)
        tank.basin = BasinSettings(columns:4,rows:2,cellSize:0.25,fillMax:V2(0.5,1))
        try game.upsert(tank)
        let field = try XCTUnwrap(game.scene().basinFilm)
        func coat(localX: Double) -> V2 {
            let point = tank.position+Basis(tank).rotate(D3(localX,0.3,0.125))
            return field.sample(at:V3(point-game.camera.position),normal:V3(0,1,0),response:wood)
        }
        XCTAssertEqual(coat(localX:-0.125).y,1)
        XCTAssertEqual(coat(localX:0.125),.zero)
    }

    func testNamedSubstanceOverridesTheTextureBinding() throws {
        let game = try pool()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:folder) }
        try Data("P3\n1 1\n255\n100 100 100\n".utf8).write(to:folder.appendingPathComponent("oak.ppm"))
        var oak = PhysicalMaterial.preset(.wood)
        oak.porosity = 0.68
        try game.setPhysicalMaterial(oak,named:"Open grain")
        let asset = SceneAsset(kind:"texture",path:"oak.ppm",surface:.wood,physicalMaterial:"Open grain")
        try game.register(asset,as:"Oak",assetRoot:folder)
        var post = Entity(id:"Post",position:.zero,texture:"Oak")
        try game.upsert(post)
        func coating() throws -> V3 {
            try XCTUnwrap(game.scene().allDraws.first { $0.material.kind == .standard }).material.basinResponse
        }
        XCTAssertEqual(try coating().y,0.68)
        post.physicalMaterial = "metal"
        try game.upsert(post)
        XCTAssertEqual(try coating().y,0)
    }

    func testOceanAtlasAndCutTableRemainIntactUnderTheBasinDirectory() throws {
        let game = Game(terrain:false)
        game.camera = Camera(position:D3(0,1,2),pitch:-0.28)
        game.environment.ocean = Ocean(level:-0.25,height:0.1,windSpeed:3)
        try game.upsert(Entity(id:"Pier",position:.zero,scale:V3(0.4,3,0.4),surface:.wood))
        let old = game.scene()
        let atlas = try XCTUnwrap(old.shorelineAtlas)
        XCTAssertEqual(old.basinControls,.zero)
        var tank = Entity(id:"Raised",position:D3(0,2,0),yaw:0.6)
        tank.basin = BasinSettings(columns:6,rows:4,cellSize:0.25)
        try game.upsert(tank)
        let frame = game.scene(), merged = try XCTUnwrap(frame.shorelineAtlas)
        XCTAssertTrue(merged.levels[0].pixels.prefix(atlas.levels[0].count).elementsEqual(atlas.levels[0].pixels))
        XCTAssertEqual(frame.basinControls.x,Float(atlas.levels[0].height))
        let reflected = try XCTUnwrap(frame.reflection())
        let film = try XCTUnwrap(frame.basinFilm), world = D3(0,2.25,0)
        let a = film.sample(at:V3(world-frame.camera.position),normal:.zero,response:wood)
        let b = film.sample(at:V3(world-reflected.camera.position),normal:.zero,response:wood,eyeShift:reflected.basinControls.w)
        XCTAssertEqual(a.y,1)
        XCTAssertEqual(a,b)
    }

    func testInvalidDepthAgeAndContactPlaneAreRejectedOnLoad() throws {
        let game = try pool()
        try game.adjustBasin("Pool",at:.zero,radius:3,volume:-2)
        let data = try game.save()
        for pair in [[-0.003,0.0],[7e6,0],[0.5,-1],[0.5,120]] {
            var doc = try XCTUnwrap(JSONSerialization.jsonObject(with:data) as? [String:Any])
            var pools = try XCTUnwrap(doc["basinStates"] as? [String:[String:Any]])
            var history = try XCTUnwrap(pools["Pool"]?["watermarks"] as? [[Double]])
            history[0] = pair
            pools["Pool"]?["watermarks"] = history
            doc["basinStates"] = pools
            XCTAssertThrowsError(try game.load(JSONSerialization.data(withJSONObject:doc)))
            XCTAssertEqual(try game.save(),data)
        }
        var state = try XCTUnwrap(game.basinState("Pool"))
        let settings = try XCTUnwrap(game.entities["Pool"]?.basin)
        state.hullMarks = ["Hull":BasinHullMark(up:.zero,lower:0,upper:0.5,age:0)]
        XCTAssertFalse(state.valid(for:settings))
        state.hullMarks = ["Hull":BasinHullMark(up:V3(0,1,0),lower:1,upper:0.5,age:0)]
        XCTAssertFalse(state.valid(for:settings))
    }
}
