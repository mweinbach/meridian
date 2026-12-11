import XCTest
@_spi(MeridianShaders) @testable import Meridian

final class OceanContactTests: XCTestCase {
    private let sea = Ocean(height: 0.85, direction: V2(1,0), spray: 0.8, windSpeed: 9)
    private func wall(_ surface: FootstepSurface, x: Float = 0, z: Float = 0,
                      lift: Float = 0, velocity: V3 = .zero) -> OceanObstacle {
        let verts = [V3(0,-1.7,-2.4), V3(0,1.7,-2.4), V3(0,1.7,2.4), V3(0,-1.7,2.4)]
        let vertices = verts.map { Vertex(position: $0, normal: V3(-1,0,0), uv: .zero) }
        let mesh = Mesh(vertices: vertices, indices: [0,2,1,2,0,3])
        let draw = Draw(mesh: mesh, material: Material(), offset: V3(x,lift,z))
        return OceanObstacle(draw: draw, surface: surface, id: "Pier", velocity: velocity)
    }
    private func chart(_ walls: [OceanObstacle], _ tick: Int = 90, _ eye: SIMD2<Double> = .zero) -> OceanContact? {
        let waves = WaveField(sea, anchor: eye, seconds: Double(tick)*Game.timeStep)
        return OceanContact(field: waves, obstacles: walls, tick: tick)
    }
    private func at(_ xy: V2, _ chart: OceanContact) -> V4 {
        chart.texture.sample((xy + chart.offset) / (2 * OceanContact.reach) + 0.5, lod: 0)
    }

    func testFoamAnchorIncludesMovingWallPressureAtTheActualMesh() throws {
        let calm = Ocean(height:0,windSpeed:8)
        let water = OceanSurface(calm,eye:D3(0,1,0),tick:120,obstacles:[wall(.stone,velocity:V3(-2,0,0))])
        let p = V2(-0.12,0.015)
        let height = try XCTUnwrap(water.renderedHeight(at:p))
        XCTAssertGreaterThan(height,0.025)
        let world = RayCache().world([water.draw(eye:D3(0,1,0))])
        let hit = try XCTUnwrap(world.hit(origin:V3(p.x,0,p.y),direction:V3(0,-1,0),minimum:0,maximum:2))
        XCTAssertEqual(height,1-hit.distance,accuracy:0.00001)
    }

    func testEntrainedFoamTravelsBackFromTheStruckSideOnly() throws {
        let field = WaveField(Ocean(height: 0, windSpeed: 8), anchor: .zero, seconds: 2)
        func response(_ surface: FootstepSurface, _ speed: Float) throws -> OceanContact {
            try XCTUnwrap(OceanContact(field: field, obstacles: [wall(surface, velocity: V3(-speed,0,0))]))
        }
        let stone = try response(.stone, 1.55)
        let sand = try response(.sand, 1.55)
        let idle = try response(.stone, 0)
        let outside = V2(-0.59,0.21)
        XCTAssertGreaterThan(at(outside,stone).y, 0.13)
        XCTAssertGreaterThan(at(outside,stone).y, at(outside,sand).y)
        XCTAssertEqual(at(outside,stone).w, 0)
        XCTAssertEqual(at(outside,idle).y, 0)
        XCTAssertEqual(at(V2(0.59,0.21),stone).y, 0)
        XCTAssertEqual(at(V2(-1.53,0.21),stone).y, 0)
    }

    func testGeometryOwnsContactNotTheObjectBoundsOrTheCamera() throws {
        XCTAssertNil(chart([wall(.stone, lift: 4)]))
        XCTAssertNil(chart([wall(.stone, lift: -4)]))
        XCTAssertNil(chart([wall(.water)]))
        let near = try XCTUnwrap(chart([wall(.wood,x:-1.5),wall(.wood,x:1.5)]))
        let p = V2(1.5,0)
        XCTAssertEqual(at(.zero,near), .zero)
        XCTAssertGreaterThan(at(p,near).w, 0.6)
        let shifted = try XCTUnwrap(chart([wall(.wood,x:-3.75,z:1),wall(.wood,x:-0.75,z:1)],90,SIMD2(2.25,-1)))
        let a = at(p, near), b = at(V2(-0.75,1),shifted)
        for i in 0..<4 { XCTAssertEqual(a[i], b[i], accuracy: 0.0001) }
    }

    func testSweptBoundsKeepWavesAndSprayHistoryAcrossTheWorldOrigin() {
        let field = WaveField(sea,anchor:SIMD2(4095.95,-23014.68),seconds:7.6)
        for i in 0..<120 {
            let center = V2(sinf(Float(i)*1.79),cosf(Float(i)*0.18))*15
            let radius = Float(i%9)*0.12
            for lag: Float in [0,0.04,0.2,0.38,0.5] {
                let p = center+V2(cosf(13*lag),sinf(13*lag))*radius
                let y = field.height(p,history:lag)
                XCTAssertTrue(field.canReach(center,radius:radius,low:y-0.0001,high:y+0.0001))
            }
        }
        XCTAssertFalse(field.canReach(.zero,radius:0.2,low:2,high:3))
    }

    func testViewCullingDoesNotLimitAnOffscreenContactQuery() throws {
        let game = Game(terrain:false)
        game.camera = Camera(position:D3(0,1,0),fovY:0.62)
        game.environment.ocean = sea
        try game.upsert(Entity(id:"Arm",position:D3(6,0,-4),scale:V3(0.4,3,0.4),surface:.wood))
        XCTAssertNil(game.scene(aspect:0.6).oceanContact)
        XCTAssertEqual(game.oceanSample(x:5.8,z:-4,includeContact:true)?.contact?.entity,"Arm")
        XCTAssertNotNil(game.scene(aspect:5).oceanContact)
    }

    func testIncomingWaterRespondsToMaterialAndRelativeVelocity() throws {
        let into = V3(-1.85,0,0), away = V3(1.85,0,0)
        func read(_ material: FootstepSurface, _ v: V3) throws -> V4 {
            at(.zero, try XCTUnwrap(chart([wall(material, velocity: v)])))
        }
        let hard = try read(.stone,into), sand = try read(.sand,into), retreat = try read(.stone,away)
        XCTAssertGreaterThan(hard.x, sand.x)
        XCTAssertGreaterThan(hard.y, sand.y)
        XCTAssertGreaterThan(hard.y, retreat.y)
        XCTAssertGreaterThan(try read(.wood,into).w, try read(.metal,into).w)
        XCTAssertLessThanOrEqual(hard.x, 0.1461)
    }

    func testIncomingFlowReflectsFromTheWetFaceAndDecaysWithDistance() throws {
        let stone = try XCTUnwrap(chart([wall(.stone,velocity:V3(-1.7,0,0))]))
        let soft = try XCTUnwrap(chart([wall(.sand,velocity:V3(-1.7,0,0))]))
        let head = at(V2(-0.65,0),stone)
        XCTAssertGreaterThan(head.x, 0.006)
        XCTAssertGreaterThan(head.x, at(V2(-0.65,0),soft).x)
        XCTAssertEqual(at(V2(0.75,0),stone).x, 0, accuracy: 1e-6)
        XCTAssertEqual(at(V2(-1.6,0),stone).x, 0, accuracy: 1e-6)
        XCTAssertEqual(head.w, 0, accuracy: 1e-6)
    }

    func testStationarySprayAndFilmCanBeReconstructedAfterASeek() throws {
        let walls = [wall(.stone)]
        let first = try (60...130).first { t in
            let state = try XCTUnwrap(chart(walls,t))
            return !state.spray.isEmpty
        }
        let tick = try XCTUnwrap(first)
        let active = try XCTUnwrap(chart(walls,tick))
        XCTAssertTrue(active.spray.allSatisfy { $0.valid(at: tick) && $0.point.x == 0 })
        let later = try XCTUnwrap(chart(walls,tick+29))
        XCTAssertNotEqual(active.texture.levels[0].pixels, later.texture.levels[0].pixels)
        let again = try XCTUnwrap(chart(walls,tick))
        XCTAssertEqual(active.spray,again.spray)
        XCTAssertEqual(active.texture.levels[0].pixels,again.texture.levels[0].pixels)
    }

    func testSprayCapacityIsSpatialAndIndependentOfTriangleSubmissionOrder() throws {
        let walls = (-16...16).map { i in
            let panel = wall(.stone,x:Float(i)*0.54)
            return OceanObstacle(draw:panel.draw,surface:.stone,id:"Wall \(i)")
        }
        let a = try XCTUnwrap(chart(walls,401))
        let waves = WaveField(sea,anchor:.zero,seconds:401*Game.timeStep)
        let parallel = try XCTUnwrap(OceanContact(field:waves,obstacles:walls,tick:401,concurrent:true))
        XCTAssertEqual(a.spray,parallel.spray)
        XCTAssertEqual(a.texture.levels[0].pixels,parallel.texture.levels[0].pixels)
        let b = try XCTUnwrap(chart(walls.reversed(),401))
        XCTAssertGreaterThan(a.spray.count, 8)
        XCTAssertLessThanOrEqual(a.spray.count,72)
        XCTAssertEqual(a.spray,b.spray)
        let patches = Set(a.spray.map { SIMD2(Int(floor($0.point.x*3)),Int(floor($0.point.z*3))) })
        XCTAssertEqual(patches.count,a.spray.count)
    }

    func testMovingAndRemovingThePierRefreshesThePausedScene() throws {
        let game = Game(terrain:false)
        game.environment.ocean = sea
        game.camera = Camera(position:D3(0,1,2))
        let pier = Entity(id:"Pile",position:.zero,scale:V3(0.4,3,0.4),surface:.wood)
        try game.upsert(pier)
        let first = try XCTUnwrap(game.scene().oceanContact)
        XCTAssertTrue(game.scene().oceanContact === first)
        var moved = pier
        moved.position.x += 3
        try game.upsert(moved)
        let second = try XCTUnwrap(game.scene().oceanContact)
        XCTAssertFalse(first === second)
        XCTAssertNotEqual(first.levels[0].pixels,second.levels[0].pixels)
        XCTAssertTrue(game.remove("Pile"))
        XCTAssertNil(game.scene().oceanContact)
    }

    func testFenderUsesTheCarriersVelocityAndCanBeHiddenWithIt() throws {
        let game = Game(terrain:false)
        var buoy = Entity(id:"Float",position:.zero,velocity:D3(0.42,0,-0.17),spin:0.75,surface:.metal)
        try game.upsert(buoy)
        let ring = Entity(id:"Tyre",position:D3(0.8,0,0),parent:"Float",surface:.rubber)
        try game.upsert(ring)
        let items = game.oceanObstacles(sea,eye:.zero,clock:game.poseClock)
        let fender = try XCTUnwrap(items.first { $0.id == "Tyre" })
        let parent = try XCTUnwrap(items.first { $0.id == "Float" })
        XCTAssertEqual(fender.spin, V3(0,-0.75,0))
        XCTAssertEqual(fender.velocity.x, 0.42, accuracy: 1e-6)
        XCTAssertEqual(fender.velocity.z, 0.43, accuracy: 1e-6)
        XCTAssertLessThan(fender.response.breakage,parent.response.breakage)
        buoy.hidden = true
        try game.upsert(buoy)
        XCTAssertTrue(game.oceanObstacles(sea,eye:.zero,clock:game.poseClock).isEmpty)
    }

    func testHistoryUsesAnalyticPhaseNotCapturedFrames() {
        let anchor = SIMD2(1e11,-1e11)
        let a = WaveField(sea, anchor: anchor, seconds: 1_001.25)
        let b = WaveField(sea, anchor: anchor, seconds: 1_001)
        for i in -6...6 {
            let u = V2(Float(i)*0.18,0.19)
            let previous = a.sample(u,history:0.25)
            XCTAssertEqual(previous.elevation, b.sample(u).elevation, accuracy: 0.00001)
            XCTAssertLessThan(length(previous.velocity - b.sample(u).velocity), 0.00001)
            XCTAssertEqual(a.height(u,history:0.25), Float(previous.elevation-sea.level), accuracy: 0.00001)
        }
    }
}
