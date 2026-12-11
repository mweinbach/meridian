import XCTest
@testable import Meridian

final class BreakerBoundaryTests: XCTestCase {
    private let wave = Ocean.Breaker(center:.zero,direction:V2(0,1),width:3.1,height:1.6,
                                     firstTick:0,duration:1.48,seed:804)

    private func wall(x: Float = 0, width: Float = 18, y: Float = 0, yaw: Float = 0,
                      z: Float = 0.017, thickness: Float = 0.24) -> OceanObstacle {
        let d = Draw(mesh:.cube(),material:Material(),offset:V3(x,y,z),
                     scale:V3(width,2.4,thickness),yaw:yaw)
        return OceanObstacle(draw:d,surface:.metal,id:"Seawall")
    }

    func testSpreadingFoamCannotCrossAThinWallAtTheWaterline() throws {
        let shelf = Draw(mesh:.cube(),material:Material(),offset:V3(0,0.52,0.05),scale:V3(2.66,0.24,1.62))
        let bed = try XCTUnwrap(BreakerBed(wave:wave,level:0,
                                           obstacles:[OceanObstacle(draw:shelf,surface:.stone)]))
        var flow = BreakerFlow(bed:bed)
        let sea = Ocean(height:0,spray:0,windSpeed:6)
        flow.advance(to:105,ocean:sea,strike:0)
        let camera = Camera(position:D3(0,1,2))
        let forward = try XCTUnwrap(flow.impacts.filter(\.water).map { $0.point.z }.max())
        let plane = forward+0.014
        let barrier = wall(z:plane+0.004-Float(camera.position.z),thickness:0.008)
        func farthest(_ obstacles: [OceanObstacle]) throws -> Float {
            let grid = OceanSurface(sea,eye:camera.position,tick:105,obstacles:obstacles)
            let layer = try XCTUnwrap(flow.impactDraw(on:grid,camera:camera))
            return layer.mesh.bounds.high.z
        }
        XCTAssertGreaterThan(try farthest([]),plane+0.01)
        XCTAssertLessThanOrEqual(try farthest([barrier]),plane+0.0001)
    }

    func testOnlyConnectedWaterTransmitsPressureAndFoam() {
        let closed = BreakerBoundary([wall()])
        let channel = BreakerBoundary([wall(x:-4.7,width:8.6),wall(x:4.7,width:8.6)])
        let raised = BreakerBoundary([wall(y:2)])
        func response(_ coast: BreakerBoundary) -> (Float,Float,Float) {
            var wake = BreakerWake(boundary:coast)
            wake.land(V2(0,-0.34),volume:0.021,speed:3.2)
            var near:Float = 0, far:Float = 0, head:Float = 0
            for _ in 1...96 {
                wake.step(wave:wave,fade:1)
                near = max(near,wake.coverage(at:V2(0,-0.18)).x)
                far = max(far,wake.coverage(at:V2(0,0.29)).x)
                head = max(head,abs(wake.ripple(V2(0,0.29)).height))
            }
            return (near,far,head)
        }
        let sealed = response(closed), gap = response(channel)
        XCTAssertGreaterThan(sealed.0,0.2)
        XCTAssertEqual(sealed.1,0)
        XCTAssertEqual(sealed.2,0)
        XCTAssertGreaterThan(gap.1,0.005)
        XCTAssertGreaterThan(gap.2,0.001)
        let open = response(BreakerBoundary()), overhead = response(raised)
        XCTAssertGreaterThan(gap.1,0.5*open.1)
        XCTAssertEqual(open.1,overhead.1)
        XCTAssertEqual(open.2,overhead.2)
    }

    func testThinObliqueBarrierSeparatesBothSidesOfASingleBilinearFootprint() {
        for yaw: Float in [0,0.23,0.76,1.05,1.57,2.83] {
            let obstacle = wall(yaw:yaw,z:0.041,thickness:0.013)
            let axis = obstacle.draw.transformNormal(V3(0,0,1))
            let n = V2(axis.x,axis.z)
            let base = V2(0,0.041)
            for side: Float in [-1,1] {
                var wake = BreakerWake(boundary:BreakerBoundary([obstacle]))
                let src = base+n*(0.034*side)
                let dst = base-n*(0.034*side)
                wake.land(src,volume:0.004,speed:2.7)
                wake.step(wave:wave,fade:1)
                XCTAssertGreaterThan(wake.at(src).x,0.0001)
                XCTAssertEqual(wake.at(dst),.zero,"yaw \(yaw), side \(side)")
                XCTAssertEqual(wake.ripple(dst).height,0,"yaw \(yaw), side \(side)")
                for _ in 1...95 { wake.step(wave:wave,fade:1) }
                XCTAssertEqual(wake.at(dst),.zero,"yaw \(yaw), side \(side)")
                XCTAssertEqual(wake.wash(at:dst),.zero,"yaw \(yaw), side \(side)")
                XCTAssertEqual(wake.ripple(dst).height,0,"yaw \(yaw), side \(side)")
            }
        }
    }

    func testActualRunoffCannotPassASeawallAndReactsToVisibilityEdits() throws {
        let game = Game(terrain:false)
        game.environment.ocean = Ocean(height:0,breakers:[wave])
        try game.upsert(Entity(id:"Shelf",position:D3(0,0.52,0.05),scale:V3(2.66,0.24,1.62),surface:.stone))
        try game.upsert(Entity(id:"Wall",position:D3(0,0.9,1.32),scale:V3(18,4.3,0.24),surface:.metal))
        game.step(ticks:150)
        func probe(_ z: Double) throws -> OceanRunoff? {
            try XCTUnwrap(game.oceanSample(x:0.125,z:z,includeContact:true)).runoff?.first
        }
        let breaking = try XCTUnwrap(try probe(1.08))
        XCTAssertGreaterThan(breaking.foam,0.15)
        XCTAssertNil(try probe(1.56))
        game.setVisibility("Wall",hidden:true)
        let clear = try XCTUnwrap(try probe(1.56))
        XCTAssertGreaterThan(clear.foam,0.1)
        XCTAssertGreaterThan(abs(clear.rise),0.001)
        game.setVisibility("Wall",hidden:false)
        XCTAssertNil(try probe(1.56))
        XCTAssertEqual(try probe(1.08),breaking)
    }

    func testDriftingReturnDoesNotCreateWaterAtTheImpactOrARetainingFace() {
        let n = BreakerWake.side, density = BreakerWake.density
        let volume:Float = 0.01
        for coast in [BreakerBoundary(),BreakerBoundary([wall()])] {
            for y: Float in [-0.18,0.45] {
                var wake = BreakerWake(boundary:coast)
                wake.land(V2(0,y),volume:volume,speed:2)
                for _ in 1...60 { wake.step(wave:wave,fade:1) }
                var sum:Float = 0
                for j in 1..<(n-1) {
                    for i in 1..<(n-1) {
                        sum += wake.at(V2(Float(i-n/2),Float(j-n/2))/density).x
                    }
                }
                // The pulse is still clear of the open edge. Only the
                // per-tick mixing loss may remove any of its volume.
                XCTAssertEqual(sum/(density*density),volume*powf(0.991,60),accuracy:0.00001)
            }
        }
    }
}
