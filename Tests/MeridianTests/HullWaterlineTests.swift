import XCTest
@testable import Meridian

final class HullWaterlineTests: XCTestCase {
    func testWaveAndPosedHullAgreeAtLaunch() throws {
        let sea = Ocean(height: 1.2,wavelength: 4.8,chop: 0.915,direction: V2(-0.801,0.61),windSpeed: 8.4)
        let contour = [V2(0.31,-0.49),V2(0.5,-0.2),V2(0.5,0.17),V2(0.28,0.39)]
        for kind in ["sphere","box","lathe"] {
            let hull = RigidBody(Entity(id: "Buoy",position: .zero,scale: V3(1.21,0.852,1.21),
                                        velocity: D3(1.2,0,0),pitch: 0.35,roll: 0.30,
                                        body: Body(shape: kind == "sphere" ? .sphere : .box,buoyancy: 2)))
            var count = 0
            for tick in stride(from: 0,through: 240,by: 4) {
                let field = WaveField(sea,anchor: .zero,seconds: Double(tick)*Game.timeStep)
                guard let splash = HullSplash.launch(hull,rounded: kind == "lathe",field: field,
                                                    tick: tick,wind: .zero,profile: contour) else { continue }
                count += 1
                let arm = splash.point-hull.position
                let local = hull.basis.inverse(arm)
                let wave = field.sample(V2(Float(arm.x),Float(arm.z)))
                XCTAssertEqual(splash.point.y,wave.elevation,accuracy: 0.00002)
                if kind == "sphere" {
                    XCTAssertEqual(local.norm,hull.radius,accuracy: 1e-6)
                } else if kind == "box" {
                    XCTAssertEqual((local.absolute-hull.half).max(),0,accuracy: 1e-6)
                } else {
                    let y = Float(local.y/(2*hull.half.y))
                    XCTAssertGreaterThanOrEqual(y,contour[0].y)
                    let i = try XCTUnwrap(contour.indices.dropFirst().first { contour[$0].y >= y })
                    let a = contour[i-1], b = contour[i]
                    let radius = a.x+(b.x-a.x)*(y-a.y)/(b.y-a.y)
                    XCTAssertEqual(hypot(local.x,local.z),Double(radius)*2*hull.half.x,accuracy:1e-6)
                }
            }
            XCTAssertGreaterThan(count,20)
        }
    }
}
