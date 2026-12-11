import XCTest
@testable import Meridian

final class BreakerCornerTests: XCTestCase {
    func testARealEdgeIsNeededToPassSheetWaterToADiagonalShelf() throws {
        let wave = Ocean.Breaker(center:.zero,direction:V2(0,1),width:2.35,height:1.52,
                                 firstTick:0,duration:1.1,seed:401)
        let dx: Float = 0.034
        func block(_ x0: Int,_ x1: Int,_ z0: Int,_ z1: Int,_ h: Float,_ kind: FootstepSurface) -> OceanObstacle {
            let center = V3(Float(x0+x1)*dx/2,h/2,Float(z0+z1)*dx/2)
            let size = V3((Float(x1-x0)+0.77)*dx,h,(Float(z1-z0)+0.77)*dx)
            return OceanObstacle(draw:Draw(mesh:.cube(),material:Material(),offset:center,scale:size),surface:kind)
        }
        // The timber begins past the incoming packet. The two 34 mm
        // cells between its corner and the stone are the only connection.
        let stone = block(-21,0,-17,47,0.68,.stone)
        let timber = block(1,9,48,62,0.68,.wood)
        for height: Float in [0,0.68,2.1] {
            var solids = [stone,timber]
            if height > 0 {
                solids.append(block(1,9,-17,47,height,.metal))
                solids.append(block(-21,0,48,62,height,.metal))
            }
            let bed = try XCTUnwrap(BreakerBed(wave:wave,level:0,obstacles:solids))
            XCTAssertFalse(bed.deposits.contains { bed.owner[$0.index] == 1 })
            var flow = BreakerFlow(bed:bed)
            let target = bed.index(at:V2(dx,48*dx))
            XCTAssertEqual(bed.owner[target],1)
            var peak: Float = 0
            for tick in 1...100 {
                flow.advance(to:tick,ocean:Ocean(height:0),strike:0)
                peak = max(peak,flow.water[target].x)
            }
            XCTAssertGreaterThan(flow.supplied,0)
            XCTAssertEqual(flow.volume+flow.drained,flow.supplied,accuracy:0.000002)
            if height == 0.68 { XCTAssertGreaterThan(peak,0.002) }
            else { XCTAssertEqual(peak,0) }
        }
    }
}
