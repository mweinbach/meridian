import XCTest
@testable import Meridian

final class WaterlineFoamTests: XCTestCase {
    private func panel(_ material: FootstepSurface = .wood, speed: Float = 1, spin: Float = 0,
                       x: Float = 0, z: Float = -2) -> OceanObstacle {
        let vertices = [V3(-1,-1,0), V3(1,-1,0), V3(1,1,0), V3(-1,1,0)].map {
            Vertex(position: $0,normal: V3(0,0,1),uv: .zero)
        }
        let mesh = Mesh(vertices: vertices,indices: [0,1,2,0,2,3])
        return OceanObstacle(draw: Draw(mesh: mesh,material: Material(),offset: V3(x,0,z)),
                             surface: material,velocity: V3(0,0,speed),spin: V3(0,spin,0))
    }

    private func foam(_ walls: [OceanObstacle], amount: Float = 1, tick: Int = 0, swell: Float = 0,
                      anchor: SIMD2<Double> = .zero, concurrent: Bool = false) -> Draw? {
        let sea = Ocean(height: swell,foam: amount,windSpeed: 8)
        let waves = WaveField(sea,anchor: anchor,seconds: Double(tick)*Game.timeStep)
        return OceanContact(field: waves,obstacles: walls,tick: tick,view: V3(0,0,-1),
                            eyeHeight: 0.7,concurrent: concurrent)?.waterlineFoam
    }

    func testOnlyStruckFacesBreakIntoFoam() throws {
        XCTAssertNil(foam([panel(speed: 0)]))
        XCTAssertNil(foam([panel(speed: -1)]))
        XCTAssertNil(foam([panel(.sand)]))
        XCTAssertNil(foam([panel()],amount: 0))
        XCTAssertNil(foam([panel(z: -12)]))
        let edge = try XCTUnwrap(foam([panel(.metal)]))
        XCTAssertEqual(edge.material.kind,.whitewater)
        XCTAssertFalse(edge.material.kind.castsShadow)
        XCTAssertEqual(edge.offset,V3(0,-0.7,0))
        XCTAssertTrue(edge.mesh.vertices.allSatisfy {
            abs($0.position.z+2) < 0.045 && $0.position.y < 0.1 && (0...1).contains($0.uv.x)
        })
        let left = try XCTUnwrap(foam([panel(speed: 0,spin: 2)]))
        let right = try XCTUnwrap(foam([panel(speed: 0,spin: -2)]))
        // Individual bubbles can straddle the axis by their small radius.
        XCTAssertLessThan(left.mesh.bounds.high.x,0.018)
        XCTAssertGreaterThan(right.mesh.bounds.low.x,-0.018)
        XCTAssertLessThan(left.mesh.bounds.low.x,-0.5)
        XCTAssertGreaterThan(right.mesh.bounds.high.x,0.5)
    }

    func testCameraOriginSeekAndParallelAssembly() throws {
        let anchor = SIMD2<Double>(1e11,-1e11)
        let wall = panel()
        let before = try XCTUnwrap(foam([wall],anchor: anchor))
        let shifted = try XCTUnwrap(foam([panel(x: -0.25)],anchor: anchor+SIMD2(0.25,0)))
        XCTAssertEqual(before.mesh.indices,shifted.mesh.indices)
        for (a,b) in zip(before.mesh.vertices,shifted.mesh.vertices) {
            XCTAssertLessThan(length(a.position-b.position-V3(0.25,0,0)),0.0002)
        }
        let fixed = panel(speed: 0)
        let tick = try XCTUnwrap((0..<80).first { foam([fixed],tick: $0,swell: 0.84) != nil })
        let active = try XCTUnwrap(foam([fixed],tick: tick,swell: 0.84))
        let later = foam([fixed],tick: tick+29,swell: 0.84)
        XCTAssertNotEqual(active.mesh.vertices.map(\.position),later?.mesh.vertices.map(\.position))
        let again = try XCTUnwrap(foam([fixed],tick: tick,swell: 0.84))
        XCTAssertEqual(active.mesh.vertices.map(\.position),again.mesh.vertices.map(\.position))
        let crowded = (0..<31).map { panel(z: -1-Float($0)/10) }
        let serial = try XCTUnwrap(foam(crowded))
        let parallel = try XCTUnwrap(foam(crowded,concurrent: true))
        XCTAssertLessThanOrEqual(serial.mesh.vertices.count,4096)
        XCTAssertEqual(serial.mesh.vertices.map(\.position),parallel.mesh.vertices.map(\.position))
        XCTAssertEqual(serial.mesh.indices,parallel.mesh.indices)
    }

    func testGameSubmitsOnlyVisibleSolidWaterlines() throws {
        let game = Game(terrain: false)
        game.camera = Camera(position: D3(0,0.5,0))
        game.environment.ocean = Ocean(height: 0,foam: 1,windSpeed: 7)
        var hull = Entity(id: "Hull",position: D3(0,0,-2),velocity: D3(0,0,1),surface: .metal)
        try game.upsert(hull)
        func sheets() -> [Draw] { game.scene().allDraws.filter { $0.material.kind == .whitewater } }
        XCTAssertEqual(sheets().count,1)
        game.environment.ocean?.foam = 0
        XCTAssertTrue(sheets().isEmpty)
        game.environment.ocean?.foam = 1
        hull.shading = .glass
        try game.upsert(hull)
        XCTAssertTrue(sheets().isEmpty)
    }
}
