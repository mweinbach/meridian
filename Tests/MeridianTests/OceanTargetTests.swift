import XCTest
@testable import Meridian

final class OceanTargetTests: XCTestCase {
    func testImpactHeightMatchesDisplacedTrianglesAcrossRadialSeams() throws {
        let eye = D3(1e12,5,-1e12)
        for ocean in [Ocean(level:2), Ocean(level:2,windSpeed:9)] {
            let water = OceanSurface(ocean,eye:eye,tick:114)
            let world = RayCache().world([water.draw(eye:eye)])
            let slices = water.rings?.slices ?? 176
            let vertices = water.mesh.vertices
            for i in 0..<slices {
                let k = 1+(i%94)*slices
                let a = vertices[k+i].position
                let b = vertices[k+(i+1)%slices].position
                let mid = (a+b)*0.5
                for p in [a,mid,mid*1.00002,mid*0.996] {
                    let ref = try XCTUnwrap(world.hit(origin:V3(p.x,4,p.z),direction:V3(0,-1,0),
                                                      minimum:0,maximum:16))
                    let height = try XCTUnwrap(water.renderedHeight(at:V2(p.x,p.z)))
                    XCTAssertEqual(height,7-ref.distance,accuracy:0.00001)
                }
            }
            XCTAssertEqual(try XCTUnwrap(water.renderedHeight(at:.zero)),vertices[0].position.y,accuracy:0.000001)
            XCTAssertNil(water.renderedHeight(at:V2(1000,1000)))
        }
    }

    func testRingWalkMatchesAllTrianglesAcrossSeamsCrestsAndClippingPlanes() throws {
        let group = Ocean.Breaker(center:SIMD2(0,-3),direction:V2(0,1),width:4,height:1.6,firstTick:90)
        for ocean in [Ocean(),Ocean(windSpeed:8,breakers:[group])] {
            let eye = D3(0,1.2,0)
            let water = OceanSurface(ocean,eye:eye,tick:87)
            let world = RayCache().world([water.draw(eye:eye)])
            let slices = water.rings?.slices ?? 176
            for i in 0..<slices {
                let a = 2*Float.pi*Float(i)/Float(slices)
                for j in 0..<3 {
                    let phase = a + [Float.zero,0.000001,0.009][j]
                    let pitch = [Float(-0.24),-0.001,-1.49][j]
                    let ray = normalized(V3(sinf(phase),pitch,cosf(phase)))
                    let near: Float = i%3 == 0 ? 2 : 0.02
                    let far: Float = i%7 == 0 ? 3 : 630
                    let reference = world.hit(origin:.zero,direction:ray,minimum:near,maximum:far)
                    let along = water.distance(along:ray,minimum:near,maximum:far)
                    XCTAssertEqual(along ?? -1,reference?.distance ?? -1,accuracy:0.0001)
                }
            }
            XCTAssertEqual(try XCTUnwrap(water.distance(along:V3(0,-1,0),minimum:0.02,maximum:20)),
                           Float(eye.y)-water.mesh.vertices[0].position.y,accuracy:0.0001)
        }
    }

    func testProbeHitsDisplacedSeaAndHonorsOccludersAtLargeCoordinates() throws {
        let game = Game(terrain:false)
        let at = V2(repeating:0.5), x = 1e12+0.25
        game.camera = Camera(position:D3(x,2,0),pitch:-.pi/2)
        XCTAssertNil(game.oceanTarget(uv:at,aspect:1))
        game.environment.ocean = Ocean(height:0.76,windSpeed:8)
        let base = try XCTUnwrap(game.oceanTarget(uv:at,aspect:1,displaced:false))
        XCTAssertEqual(base.kind,.ocean)
        XCTAssertEqual(base.point.y,0,accuracy:0.00001)
        try game.upsert(Entity(id:"Bed",position:D3(x,-2,0),scale:V3(3,1,3)))
        let before = try game.save()
        let pick = try XCTUnwrap(game.oceanTarget(uv:at,aspect:1))
        XCTAssertEqual(pick.kind,.ocean)
        let water = try XCTUnwrap(game.oceanSample(x:pick.point.x,z:pick.point.z,includeContact:true))
        XCTAssertEqual(pick.point.y,water.elevation,accuracy:0.00001)
        XCTAssertGreaterThan(abs(pick.point.y),0.001)
        XCTAssertEqual(try game.save(),before)
        try game.upsert(Entity(id:"Deck",position:D3(x,1.1,0),scale:V3(2,0.2,2),surface:.wood))
        let deck = try XCTUnwrap(game.oceanTarget(uv:at,aspect:1))
        XCTAssertEqual(deck.mesh?.id,"Deck")
        XCTAssertEqual(deck.mesh?.surface,.wood)
        game.camera.pitch = .pi/2
        XCTAssertNil(game.oceanTarget(uv:at,aspect:1))
        XCTAssertNil(game.oceanTarget(uv:V2(-1,2),aspect:1))
    }
}
