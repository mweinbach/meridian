import XCTest
@testable import Meridian

final class OceanCrestBoundsTests: XCTestCase {
    func testCrestBoundIncludesInteriorAndSprayHistory() throws {
        let anchor = SIMD2<Double>(4095.93,-23142.28)
        for i in 0..<128 {
            let heading = Float(i)*0.88
            let event = Ocean.Breaker(center:anchor,direction:V2(cosf(heading),sinf(heading)),
                                      width:0.4+Float(i%6),height:Float(i%5)*0.8+0.2,
                                      firstTick:135,duration:0.25+Float(i%14)*0.1)
            let age = Float(i%23)/9-0.95
            let packet = try XCTUnwrap(BreakerWave(event,anchor:anchor,seconds:2.25+Double(age)))
            let p = V3(-1.6,1,-0.7), q = V3(0.6,1,2.2), r = V3(2.2,1,-1.7)
            for shift in [V3.zero,V3(1.9,0,0),V3(0,0,2.0),V3(3.8,0,-1.2)] {
                let bound = packet.crestBound(p+shift,q+shift,r+shift)
                for j in 0...4 {
                    for k in 0...4-j {
                        let s = p + (q-p)*(Float(j)/4) + (r-p)*(Float(k)/4) + shift
                        let xz = V2(s.x,s.z)
                        for t: Float in [0,0.08,0.19,0.36,0.5] {
                            let actual = packet.evaluate(xz,history:t).h
                            XCTAssertLessThanOrEqual(actual,bound + 0.0001)
                        }
                    }
                }
            }
        }
    }

    func testDryCornersMustNotHideAContactInsideABroadDeck() throws {
        let wave = Ocean.Breaker(center:.zero,direction:V2(0,1),width:1.6,height:1.8,firstTick:120)
        var sea = Ocean(height:0)
        sea.breakers = [wave]
        let field = WaveField(sea,anchor:.zero,seconds:2)
        let points = [V3(-2,0.2,-2),V3(0,0.2,2),V3(2,0.2,-2)]
        XCTAssertTrue(points.allSatisfy { field.height(V2($0.x,$0.z)) < $0.y })
        XCTAssertGreaterThan(field.height(.zero),0.2)
        let vertices = points.map { Vertex(position:$0,normal:V3(0,1,0),uv:.zero) }
        let mesh = Mesh(vertices:vertices,indices:[0,1,2])
        let dry = OceanObstacle(draw:Draw(mesh:mesh,material:Material(),offset:V3(7,0,0)),surface:.wood)
        let hit = OceanObstacle(draw:Draw(mesh:mesh,material:Material(),offset:.zero),surface:.wood)
        XCTAssertNil(OceanContact(field:field,obstacles:[dry],tick:120))
        XCTAssertNotNil(OceanContact(field:field,obstacles:[hit],tick:120))
    }
}
