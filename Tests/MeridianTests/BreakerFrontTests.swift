import XCTest
@testable import Meridian

final class BreakerFrontTests: XCTestCase {
    let wave = Ocean.Breaker(center:.zero,direction:V2(0,1),width:2.74,height:0.557,firstTick:477,duration:1.19,interval:720,seed:7385)

    private func block(_ z: Float, top: Float, width: Float = 4, thickness: Float = 0.23) -> OceanObstacle {
        let offset=V3(0,top-thickness/2,z)
        let d=Draw(mesh:.cube(),material:Material(),offset:offset,scale:V3(width,thickness,0.25))
        return OceanObstacle(draw:d,surface:.stone,id:"Boundary")
    }

    private func front(at tick: Int = 465, wall: OceanObstacle? = nil, enabled: Bool = true,
                       foam: Float = 0.81, camera: Camera = Camera(), reverse: Bool = false, alternate: V3 = .zero) throws -> Draw? {
        var packet = wave
        if reverse { packet.direction = V2(0,-1) }
        var objects = [block(reverse ? -0.5 : 0.5, top:0.09)]
        if let wall { objects.append(wall) }
        let bed = try XCTUnwrap(BreakerBed(wave:packet,level:0,obstacles:objects))
        let water = Ocean(height:0,foam:foam,spray:0.61,breakers:enabled ? [packet] : nil)
        let field = WaveField(water,anchor:packet.center,seconds:Double(tick)/60,beds:[0:bed])
        return BreakerFront.draw(wave:packet,age:packet.age(at:tick),field:field,bed:bed,wind:alternate,camera:camera)
    }

    func testFrontRequiresIncomingEnergyAndDecaysAfterStrike() throws {
        XCTAssertNil(try front(at:400))
        XCTAssertNil(try front(enabled:false))
        XCTAssertNil(try front(foam:0))
        XCTAssertNotNil(try front())
        XCTAssertNil(try front(at:510))
    }

    func testWallAndBridgeHaveDistinctPressureResponses() throws {
        let open = try XCTUnwrap(try front())
        let deck = try XCTUnwrap(try front(wall:block(-0.76,top:2)))
        XCTAssertEqual(open.mesh.indices,deck.mesh.indices)
        XCTAssertEqual(open.mesh.vertices.map(\.position),deck.mesh.vertices.map(\.position))
        // At the strike the main crest has passed this upstream seawall.
        let wall=block(-0.78,top:1.6,thickness:3.2)
        XCTAssertNil(try front(at:477,wall:wall))
        XCTAssertNotNil(try front(at:477,wall:block(-0.78,top:1.6,width:0.29,thickness:3.2)))
    }

    func testRebaseAndSeekDoNotMoveDroplets() throws {
        let d = try XCTUnwrap(try front())
        _ = try front(at:472)
        let shifted = try XCTUnwrap(try front(at:465+720,camera:Camera(position:D3(3.2,1.7,-8.45),yaw:2.1,pitch:0.4)))
        XCTAssertEqual(d.mesh.indices,shifted.mesh.indices)
        XCTAssertEqual(d.mesh.vertices.map(\.position),shifted.mesh.vertices.map(\.position))
        XCTAssertEqual(d.mesh.vertices.map(\.uv),shifted.mesh.vertices.map(\.uv))
        XCTAssertNotEqual(d.offset,shifted.offset)
        XCTAssertEqual(d.material.kind,.whitewater)
        let other = try XCTUnwrap(try front(reverse:true))
        XCTAssertEqual(d.mesh.indices.count,other.mesh.indices.count)
        XCTAssertLessThan(d.mesh.bounds.high.z,0)
        XCTAssertGreaterThan(other.mesh.bounds.low.z,0)
        let windy = try XCTUnwrap(try front(alternate:V3(7,0,0)))
        XCTAssertNotEqual(windy.mesh.vertices.map(\.position),d.mesh.vertices.map(\.position))
    }

    func testBoundedTopologyAcrossApproachAndRoll() throws {
        var seen = 0
        for t in stride(from:437,through:493,by:2) {
            guard let mesh = try front(at:t)?.mesh else { continue }
            seen += 1
            XCTAssertLessThan(mesh.vertices.count,6000)
            XCTAssertLessThan(mesh.indices.count/3,10000)
            XCTAssertTrue(mesh.indices.allSatisfy { Int($0)<mesh.vertices.count })
            XCTAssertTrue(mesh.vertices.allSatisfy {
                $0.uv.min() >= 0 && $0.uv.max() <= 1 && length($0.position).isFinite && abs(length($0.normal)-1)<0.0001
            })
        }
        XCTAssertGreaterThan(seen,12)
    }
}
