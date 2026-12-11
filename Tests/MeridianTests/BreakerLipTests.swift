import XCTest
@testable import Meridian

final class BreakerLipTests: XCTestCase {
    func testOneMeshNeedsAContinuousLedgeToShareRetainedDrops() throws {
        let wave = Ocean.Breaker(center:.zero,direction:V2(0,1),width:2.35,height:1.52,
                                 firstTick:0,duration:1.1,seed:401)
        let dx: Float = 0.034
        func pool(_ bridge: Float?) throws -> (Int16,Int16) {
            var vertices = [Vertex](), indices = [UInt32]()
            func slab(_ x: Float,_ z: Float,_ width: Float,_ h: Float) {
                let k = UInt32(vertices.count)
                for p in [V2(x,z),V2(x,z+width),V2(x+width,z+width),V2(x+width,z)] {
                    vertices.append(Vertex(position:V3(p.x*dx,h,p.y*dx),normal:V3(0,1,0),uv:.zero))
                }
                indices += [k,k+1,k+2,k,k+2,k+3]
            }
            slab(-1.5,-1.5,2,0.68)
            slab(0.5,0.5,2,0.68)
            if let bridge { slab(0.5,-0.5,1,bridge) }
            let draw = Draw(mesh:Mesh(vertices:vertices,indices:indices),material:Material(),offset:.zero)
            let bed = try XCTUnwrap(BreakerBed(wave:wave,level:0,obstacles:[OceanObstacle(draw:draw,surface:.stone)]))
            let a = bed.index(at:.zero), b = bed.index(at:V2(dx,dx))
            XCTAssertEqual(bed.owner[a],bed.owner[b])
            XCTAssertGreaterThanOrEqual(bed.drainage[a],0)
            XCTAssertGreaterThanOrEqual(bed.drainage[b],0)
            return (bed.drainage[a],bed.drainage[b])
        }
        for bridge: Float? in [nil,0.30,1.25] {
            let (a,b) = try pool(bridge)
            XCTAssertNotEqual(a,b)
        }
        for bridge: Float in [0.68,0.60] {
            let (a,b) = try pool(bridge)
            XCTAssertEqual(a,b)
        }
    }
}
