import XCTest
@testable import Meridian

final class OceanPartitionTests: XCTestCase {
    /// A single sloped breakwater. Most of this dense scan lies
    /// above or below the water, even though the full draw intersects it.
    private func causeway(_ n: Int = 256) -> Mesh {
        var mesh = MeshBuilder(vertices: (n+1)*(n+1), triangles: 2*n*n)
        for row in 0...n {
            let z = Float(row-n/2)*0.25
            for column in 0...n {
                let x = Float(column-n/2)*0.02
                let position = V3(x,0.68*z+0.08*sinf(2*x),z)
                let normal = normalized(V3(-0.16*cosf(2*x),1,-0.68))
                mesh.vertices.append(Vertex(position:position,normal:normal,uv:.zero))
                if row > 0 && column > 0 {
                    let k = UInt32(mesh.vertices.count-1), p = k-UInt32(n+1)
                    mesh.quad(p-1,k-1,k,p)
                }
            }
        }
        return mesh.build()
    }

    func testDenseContactPreservesPixelsSprayAndAcousticsAcrossRotatedMirroredRanges() throws {
        let benchmark = ProcessInfo.processInfo.environment["MERIDIAN_VERIFY_DENSE_SHORE"] == "1"
        let source = causeway(benchmark ? 1024 : 256), prepared = source.preparingDetail()
        XCTAssertNotNil(prepared.rasterPartition)
        let ocean = Ocean(height:1.16,direction:V2(0,1),spray:1,windSpeed:8)
        let field = WaveField(ocean,anchor:.zero,seconds:3.75)
        func wall(_ mesh: Mesh) -> OceanObstacle {
            let draw = Draw(mesh:mesh,material:Material(),offset:V3(0,field.height(.zero)+0.002,0),
                            scale:V3(-7.5,1.1,0.75),yaw:0.49)
            return OceanObstacle(draw:draw,surface:.stone,id:"Seawall")
        }
        let full = wall(source), culled = wall(prepared)
        var vertices = 0, indices = 0
        culled.forEachShoreSpan(reach:OceanContact.reach,band:OceanContact.band(ocean)) { span in
            vertices += span.vertices.count
            indices += span.indices.count
        }
        XCTAssertGreaterThan(indices,0)
        XCTAssertLessThan(vertices,source.vertices.count/10)
        XCTAssertLessThan(indices,source.indices.count/10)
        func survey(_ obstacle: OceanObstacle, probe: V2?) throws -> OceanContact {
            try XCTUnwrap(OceanContact(field:field,obstacles:[obstacle],tick:225,
                probe:probe,view:V3(0,-1,0),eyeHeight:1))
        }
        let a = try survey(full,probe:nil), b = try survey(culled,probe:nil)
        XCTAssertTrue(a.texture.levels[0].pixels.elementsEqual(b.texture.levels[0].pixels))
        XCTAssertFalse(a.spray.isEmpty)
        XCTAssertEqual(a.spray,b.spray)
        XCTAssertEqual(a.waterlineFoam?.mesh.indices,b.waterlineFoam?.mesh.indices)
        let first = try XCTUnwrap(survey(full,probe:.zero).intersection)
        XCTAssertEqual(try survey(culled,probe:.zero).intersection,first)
        let sound = try XCTUnwrap(OceanContact.sound([full],field:field))
        let query = try XCTUnwrap(OceanContact.sound([culled],field:field))
        XCTAssertEqual(query.point,sound.point)
        XCTAssertEqual(query.pressure,sound.pressure)

        if benchmark {
            print("Shoreline source and selected triangle counts",source.indices.count/3,indices/3)
            print("Shoreline source and selected vertex counts",source.vertices.count,vertices)
            for obstacle in [full,culled] {
                var times = [Double]()
                for run in 0..<23 {
                    let start = ProcessInfo.processInfo.systemUptime
                    let contact = try survey(obstacle,probe:nil)
                    let elapsed = ProcessInfo.processInfo.systemUptime-start
                    if run >= 2 { times.append(elapsed*1000) }
                    XCTAssertEqual(contact.spray,a.spray)
                }
                times.sort()
                print("Shoreline survey median and p95 in ms",times[10],times[19])
            }
        }
    }

    func testShorelinePartitionPreservesTheWholeBedAndAllBlockedFaces() throws {
        let source = causeway(), prepared = source.preparingDetail()
        let packet = Ocean.Breaker(center:.zero,direction:V2(0,1),width:2.35,height:1.32,firstTick:0)
        func bed(_ mesh: Mesh) throws -> BreakerBed {
            let draw = Draw(mesh:mesh,material:Material(),offset:.zero,yaw:0.27)
            let wall = OceanObstacle(draw:draw,surface:.wood,id:"Ramp")
            return try XCTUnwrap(BreakerBed(wave:packet,level:0,obstacles:[wall]))
        }
        let a = try bed(source), b = try bed(prepared)
        XCTAssertFalse(a.deposits.isEmpty)
        XCTAssertTrue(a.heights.elementsEqual(b.heights))
        XCTAssertTrue(a.owner.elementsEqual(b.owner))
        XCTAssertTrue(a.drainage.elementsEqual(b.drainage))
        XCTAssertTrue(a.deposits.map(\.index).elementsEqual(b.deposits.map(\.index)))
        let n = BreakerWake.side
        var blocked = 0
        for y in 1..<(n-1) {
            for x in 1..<(n-1) {
                let cell = y*n+x, taps = a.boundary.neighbors(cell)
                if taps != SIMD4(cell-1,cell+1,cell-n,cell+n) { blocked += 1 }
                XCTAssertEqual(b.boundary.neighbors(cell),taps)
            }
        }
        XCTAssertGreaterThan(blocked,0)
    }
}
