import XCTest
@testable import Meridian

final class BreakerFlightTests: XCTestCase {
    private let wave = Ocean.Breaker(center:.zero,direction:V2(0,1),width:2.35,height:1.52,
                                     firstTick:0,duration:1.1,seed:401)

    func testWindDrivenDropsAndAngledSheetsStayOnTheApproachSide() throws {
        let shelf = Draw(mesh:.cube(),material:Material(),offset:V3(0,0.525,0.03),scale:V3(2.20,0.35,1.31))
        for (yaw,wind,row) in [(Float.zero,Float(40),31),(Float.pi/4,0,30),(-Float.pi/4,8,30)] {
            let z = Float(row)*0.034
            let guardRail = Draw(mesh:.cube(),material:Material(),offset:V3(0,0.835,z),
                                 scale:V3(12,2.13,0.026),yaw:yaw)
            let bed = try XCTUnwrap(BreakerBed(wave:wave,level:0,obstacles:[
                OceanObstacle(draw:shelf,surface:.stone,id:"Shelf"),
                OceanObstacle(draw:guardRail,surface:.metal,id:"Guard")]))
            let normal = V2(-sinf(yaw),cosf(yaw))
            let sea = Ocean(height:0,direction:V2(0,1),windSpeed:wind)
            var flow = BreakerFlow(bed:bed)
            var near = 0, beyond = 0, impacts = 0
            for tick in 1...128 {
                flow.advance(to:tick,ocean:sea,strike:0)
                for f in flow.falls {
                    let d = (V2(f.position.x,f.position.z-z)*normal).sum()
                    if d > bed.cell*0.5 { beyond += 1 }
                    if d < 0 && d > -bed.cell*2 { near += 1 }
                }
                for hit in flow.impacts where hit.tick == tick {
                    if (V2(hit.point.x,hit.point.z-z)*normal).sum() > bed.cell*0.5 { impacts += 1 }
                }
                if tick.isMultiple(of:16) {
                    XCTAssertEqual(flow.volume+flow.drained,flow.supplied,accuracy:0.000002)
                }
            }
            XCTAssertGreaterThan(near,0)
            XCTAssertEqual(beyond,0)
            XCTAssertEqual(impacts,0)
            XCTAssertFalse(flow.wet.indices.contains { flow.wet[$0] >= 0 && bed.owner[$0] == 1 })
        }
    }

    func testTheFirstCrossedTopReceivesTheParcelEvenWhenItLeavesTheCell() throws {
        let tile = Draw(mesh:.cube(),material:Material(),offset:V3(0,0.225,0),scale:V3(0.028,0.45,0.028))
        let bed = try XCTUnwrap(BreakerBed(wave:wave,level:0,obstacles:[OceanObstacle(draw:tile,surface:.wood)]))
        let flow = BreakerFlow(bed:bed)
        func sweep(_ a: V3, _ b: V3) -> (Int,BreakerFlow.Spill) {
            var vel = (b-a)*60
            vel.y -= 4.903325/60
            var f = BreakerFlow.Spill(tick:0,cell:0,position:b,velocity:vel,depth:0.03,air:0.7,form:.sheet)
            let cell = flow.sweptCell(from:a,to:&f)
            return (cell,f)
        }
        for (a,b) in [(V3(0,0.49,-0.026),V3(0,0.407,0.032)),
                      (V3(0,0.462,0.006),V3(0,0.421,0.024))] {
            let (i,f) = sweep(a,b)
            XCTAssertEqual(i,bed.index(at:.zero))
            XCTAssertEqual(f.position.y,0.45,accuracy:0.000001)
            XCTAssertLessThan(abs(f.position.z),bed.cell/2)
            XCTAssertEqual(f.velocity.z,(b.z-a.z)*60,accuracy:0.000001)
        }
        let open = sweep(V3(0,0.6,-0.04),V3(0,0.53,0.04))
        XCTAssertEqual(open.1.position,V3(0,0.53,0.04))
    }
}
