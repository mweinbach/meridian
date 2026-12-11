import XCTest
@testable import Meridian

final class HullNormalTests: XCTestCase {
    func testRolledTaperUsesTheFullProfileNormal() throws {
        let hull = RigidBody(Entity(id: "Float",position: D3(0,-0.2,0),scale: V3(1.35,0.9,0.8),
                                    velocity: D3(0,-1.6,0),pitch: 0.24,roll: 0.36,body: Body(buoyancy: 2)))
        let profile = [V2(0.5,-0.5),V2(0.5,0.04),V2(0.1,0.42)]
        let field = WaveField(Ocean(height: 0),anchor: .zero,seconds: 0)
        var hits = 0
        var worst: Float = 1
        for tick in stride(from: 2,through: 60,by: 2) {
            let event = try XCTUnwrap(HullSplash.launch(hull,rounded: true,field: field,tick: tick,
                                                       wind: .zero,profile: profile))
            let p = hull.basis.inverse(event.point-hull.position)/hull.half
            guard p.y > 2*Double(profile[1].y) else { continue }
            hits += 1
            // Independently transform the implicit surface gradient by the inverse scale.
            let d = profile[2]-profile[1], r = hypot(p.x,p.z)
            let gradient = D3(p.x/r,-Double(d.x)/Double(d.y),p.z/r)
            let n = hull.basis.rotate(gradient/hull.half)
            let outward = normalized(V3(Float(n.x),0,Float(n.z)))
            worst = min(worst,dot(outward,event.outward))
        }
        XCTAssertGreaterThan(hits,10)
        XCTAssertGreaterThan(worst,0.99999)
    }
}
