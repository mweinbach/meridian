import XCTest
@_spi(MeridianShaders) @testable import Meridian

final class OceanOcclusionTests: XCTestCase {
    let sea = Ocean(height:0,windSpeed:8)

    private func wall(_ z: Float, yaw: Float = 0, x: Float = 0, width: Float = 7,
                      height: Float = 0, speed: Float = 0, surface: FootstepSurface = .metal) -> OceanObstacle {
        let axis = V3(-sinf(yaw),0,cosf(yaw)), tangent = V3(cosf(yaw),0,sinf(yaw))
        let offset = axis*z + tangent*x + V3(0,height,0)
        let draw = Draw(mesh:Mesh.cube(),material:Material(),offset:offset,scale:V3(width,2.5,0.012),yaw:yaw)
        return OceanObstacle(draw:draw,surface:surface,id:speed == 0 ? "Barrier" : "Hull",velocity:axis*speed)
    }

    private func chart(_ walls:[OceanObstacle], _ parallel:Bool = false) throws -> OceanContact {
        let field = WaveField(sea,anchor:.zero,seconds:2)
        return try XCTUnwrap(OceanContact(field:field,obstacles:walls,concurrent:parallel))
    }

    private func read(_ c: OceanContact, _ p: V2) -> V4 {
        c.texture.sample((p+c.offset)/(2*OceanContact.reach)+0.5,lod:0)
    }

    func testThinAngledFacesStopBothContactPressureAndTheWiderReflectedFan() throws {
        for yaw:Float in [0,0.21,0.69,1.04,1.57,2.4,2.98] {
            let source = wall(0,yaw:yaw,speed:2,surface:.stone)
            let barrier = wall(0.19,yaw:yaw)
            let open = try chart([source]), sealed = try chart([source,barrier])
            let n = V2(-sinf(yaw),cosf(yaw))
            XCTAssertGreaterThan(read(sealed,n*0.065).y,0.4)
            for d: Float in [0.35,0.68,0.92] {
                XCTAssertGreaterThan(read(open,n*d).y,0.02)
                let p = read(sealed,n*d)
                XCTAssertEqual(p.x,0,accuracy:0.000001,"yaw \(yaw) d \(d)")
                XCTAssertEqual(p.y,0,accuracy:0.000001,"yaw \(yaw) d \(d)")
            }
        }
    }

    func testOpenLaneAndLiftedDeckDoNotAbsorbTheReflection() throws {
        let source = wall(0,speed:2,surface:.stone)
        let left = wall(0.22,x:-2,width:3), right = wall(0.22,x:2,width:3)
        let open = try chart([source])
        let lane = try chart([source,left,right])
        let deck = try chart([source,wall(0.22,height:2)])
        let p = V2(0.11,0.68)
        XCTAssertGreaterThan(read(lane,p).x,0.8*read(open,p).x)
        XCTAssertGreaterThan(read(lane,p).y,0.8*read(open,p).y)
        XCTAssertEqual(read(deck,p),read(open,p))
        for side: Float in [-1,1] {
            let q = V2(side*1.35,0.68)
            XCTAssertEqual(read(lane,q).x,0)
            XCTAssertEqual(read(lane,q).y,0)
        }
    }

    func testIntersectingWallsAndParallelAssemblyKeepTheSameVisibleRegions() throws {
        let source = wall(0,speed:2,surface:.stone)
        let b = wall(0.31,yaw:0.15,width:3), c = wall(0.31,yaw:-0.15,width:3)
        var walls = [source,b,c]
        for i in 0..<24 { walls.append(wall(-2-Float(i)*0.4,width:1)) }
        let serial = try chart(walls)
        let parallel = try chart(walls,true)
        XCTAssertTrue(serial.texture.levels[0].pixels == parallel.texture.levels[0].pixels)
        let reverse = try chart(walls.reversed(),true)
        for x:Float in [-0.7,0,0.7] {
            let p = V2(x,0.77)
            XCTAssertEqual(read(serial,p).x,0)
            XCTAssertEqual(read(serial,p).y,0)
            XCTAssertEqual(read(serial,p),read(reverse,p))
        }
    }

    func testSameTickBarrierEditsAffectTheWorldProbeAndRenderedChart() throws {
        let game = Game(terrain:false)
        game.environment.ocean = sea
        game.camera = Camera(position:D3(0,1,3),pitch:-0.3)
        try game.upsert(Entity(id:"Hull",position:.zero,scale:V3(7,2.5,0.1),
                               velocity:D3(0,0,2),body:Body(kind:.kinematic),surface:.stone))
        try game.upsert(Entity(id:"Barrier",position:D3(0,0,0.3),scale:V3(9,3.5,0.1),surface:.metal))
        func response() throws -> V4 {
            let frame = game.scene(indirect:false,aspect:16.0/9.0)
            let chart = try XCTUnwrap(frame.oceanContact)
            return chart.sample(V2(0.1875,0.6-3)/(2*OceanContact.reach)+0.5,lod:0)
        }
        func probe() throws -> Double {
            try XCTUnwrap(game.oceanSample(x:0.1875,z:0.6,includeContact:true)).elevation
        }
        XCTAssertEqual(try probe(),0)
        XCTAssertEqual(try response().x,0)
        XCTAssertEqual(try response().y,0)
        game.setVisibility("Barrier",hidden:true)
        XCTAssertGreaterThan(try response().x,0.01)
        XCTAssertGreaterThan(try probe(),0.01)
        game.setVisibility("Barrier",hidden:false)
        _ = game.scene(from:Camera(position:D3(40,1,42)),aspect:1)
        XCTAssertEqual(try probe(),0)
        XCTAssertEqual(try response().x,0)
        XCTAssertEqual(game.tick,0)
    }

    func testCurvedRockBlocksOnlyTheCoveredPartOfAFront() throws {
        let mover = wall(0,speed:2,surface:.stone)
        let body = Draw(mesh:.sphere(segments:46),material:Material(),offset:V3(0,-0.06,0.28),
                        scale:V3(1.05,0.42,0.105),yaw:0.14)
        let rock = OceanObstacle(draw:body,surface:.stone,id:"Rock")
        let result = try chart([mover,rock])
        XCTAssertEqual(read(result,V2(0,0.72)).x,0,accuracy:0.000001)
        XCTAssertEqual(read(result,V2(0,0.72)).y,0,accuracy:0.000001)
        XCTAssertGreaterThan(read(result,V2(1.5,0.72)).x,0.004)
        XCTAssertGreaterThan(read(result,V2(1.5,0.72)).y,0.04)
    }

    func testAProbeCannotReportADistantMoverThroughABlockedFace() throws {
        let game = Game(terrain:false)
        game.environment.ocean = sea
        try game.upsert(Entity(id:"Hull",position:.zero,scale:V3(4,2,0.06),
                               velocity:D3(0,0,2),body:Body(kind:.kinematic),surface:.stone))
        try game.upsert(Entity(id:"Screen",position:D3(0,0,0.125),scale:V3(6,2,0.01),surface:.metal))
        let blocked = try XCTUnwrap(game.oceanSample(x:0.125,z:0.3125,includeContact:true))
        XCTAssertNil(blocked.contact)
        XCTAssertEqual(blocked.elevation,0,accuracy:0.000001)
        game.setVisibility("Screen",hidden:true)
        let clear = try XCTUnwrap(game.oceanSample(x:0.125,z:0.3125,includeContact:true))
        XCTAssertEqual(clear.contact?.entity,"Hull")
        XCTAssertGreaterThan(clear.elevation,0.01)
    }

    func testCoincidentSourceDoesNotDoubleItsPressure() throws {
        let a = wall(0,yaw:0.69,speed:2,surface:.stone)
        let b = OceanObstacle(draw:a.draw,surface:a.surface,id:"Second instance",velocity:a.velocity)
        let single = try chart([a]), pair = try chart([a,b])
        XCTAssertTrue(single.texture.levels[0].pixels == pair.texture.levels[0].pixels)
    }
}
