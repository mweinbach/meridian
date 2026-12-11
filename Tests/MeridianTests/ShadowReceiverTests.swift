#if canImport(MetalKit)
import XCTest
@testable import Meridian

final class ShadowReceiverTests: XCTestCase {
    private func plan(_ draws: [Draw], camera: Camera = Camera(fovY: 0.4, far: 90),
                      sun: V3 = V3(1,0,0), water: Double? = nil) -> MetalFrame {
        var scene = RenderScene(camera: camera, draws: draws, sunDirection: sun, waterLevel: water)
        scene.shadowRadius = 14
        scene.effects = SceneEffects(sunAngle: 0.39, farShadowRadius: 32)
        return MetalFrame(scene, width: 1920, height: 1080)
    }

    private func box(_ point: V3) -> Draw {
        Draw(mesh: .cube(), material: Material(), offset: point, scale: V3(repeating: 0.08))
    }

    func testOnlyCastersOutsideTheProjectedFrustumAreRemoved() {
        // The first box is outside the picture but on the sun ray through
        // its centre. The second lies behind the eye and can't cast onto it.
        let near = box(V3(8,0,-5)), behind = box(V3(0,0,5))
        let p = plan([near,behind])
        XCTAssertTrue(p.draws.isEmpty)
        XCTAssertEqual(p.casters.map(\.offset),[near.offset])
        XCTAssertEqual(p.distantCasters?.map(\.offset),[near.offset])
        let axial = plan([near,behind],sun:V3(0,0,-1))
        XCTAssertEqual(axial.casters.count,2)
        XCTAssertEqual(axial.distantCasters?.count,2)
    }

    func testMirrorKeepsItsOwnOffscreenCasterAtADistantWorldOrigin() {
        let camera = Camera(position:D3(1e12,3,-1e12),pitch:-0.72,fovY:0.4,far:90)
        let y = 7.5*tanf(0.72)-6
        let caster = box(V3(9,y,-7.5))
        let plain = plan([caster],camera:camera)
        XCTAssertTrue(plain.casters.isEmpty)
        XCTAssertTrue(plain.distantCasters?.isEmpty == true)
        let water = Draw(mesh:.cube(),material:Material(kind:.water),offset:V3(0,-3,-3.42))
        let mirrored = plan([caster,water],camera:camera,water:0)
        XCTAssertNotNil(mirrored.reflection)
        XCTAssertFalse(mirrored.reflectedDraws.contains { $0.mesh === caster.mesh })
        XCTAssertEqual(mirrored.casters.map(\.offset),[caster.offset])
        XCTAssertEqual(mirrored.distantCasters?.map(\.offset),[caster.offset])
    }

    func testSilhouettesOnObliqueSunRaysStayInBothCascades() {
        for i in 0..<24 {
            let t = Float(i)
            let camera = Camera(yaw:0.73*t,pitch:1.51*sinf(t),fovY:0.66,far:150)
            let sun = normalized(V3(sinf(1.3*t),0.31,cosf(1.3*t)))
            var casters = [Draw]()
            for x: Float in [0,1] {
                for y: Float in [0,1] {
                    let edge = camera.ray(through:V2(x,y),aspect:16.0/9.0)*5
                    casters.append(box(edge + sun*4))
                }
            }
            let p = plan(casters,camera:camera,sun:sun)
            XCTAssertEqual(p.casters.count,4)
            XCTAssertEqual(p.distantCasters?.count,4)
        }
    }

    func testFilterMarginAndRotatedBoundsExtendPastTheVisibleEdge() {
        let y = 5*tanf(0.2)
        let edge = box(V3(0,y+0.14,-5)), fringe = box(V3(0,y+0.43,-5))
        let rail = Draw(mesh:.cube(),material:Material(),offset:V3(1,0,1),
                        scale:V3(4,0.05,0.05),yaw:.pi/2)
        let p = plan([edge,fringe,rail])
        XCTAssertEqual(p.casters.map(\.offset),[edge.offset,fringe.offset,rail.offset])
        XCTAssertEqual(p.distantCasters?.map(\.offset),[edge.offset,rail.offset])
    }
}
#endif
