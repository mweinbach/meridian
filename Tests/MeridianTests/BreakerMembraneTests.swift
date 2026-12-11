import XCTest
@testable import Meridian

final class BreakerMembraneTests: XCTestCase {
    private let source = Ocean.Breaker(center: .zero, direction: V2(0,1), width: 2.35, height: 1.3, firstTick: 0)
    private typealias Spill = BreakerFlow.Spill

    private func rock(x: Float = 0, width: Float = 2.5, surface: FootstepSurface = .stone) -> OceanObstacle {
        let shape = Draw(mesh: .cube(), material: Material(), offset: V3(x,0.33,0.22), scale: V3(width,0.44,1.7))
        return OceanObstacle(draw: shape, surface: surface)
    }

    /// Three successive releases. The middle pair can carry a visible
    /// membrane only if both sides have a continuous history and future.
    private func pair(_ bed: BreakerBed, width: Float = 1, speed: Float = 1.8,
                      depth: Float = 0.018) -> [Spill] {
        var result = [Spill]()
        for t in 1...3 {
            for side in 0...1 {
                let position = V3(Float(side)*width*bed.cell, Float(t)*speed/60, 0.6)
                result.append(Spill(tick: t, cell: bed.index(side,0), position: position,
                                    velocity: V3(0,-speed,0), depth: depth, air: 0.82, form: .sheet))
            }
        }
        return result
    }

    private func form(_ bed: BreakerBed, _ spills: [Spill]) -> (used: [Float], mesh: MeshBuilder) {
        var mesh = MeshBuilder(vertices: 24, triangles: 12)
        let used = bed.membranes(spills, into: &mesh)
        return (used,mesh)
    }

    func testPairingPrecedesBrightnessCullingAndIgnoresWithinTickReleaseOrder() throws {
        let bed = try XCTUnwrap(BreakerBed(wave: source, level: 0, obstacles: [rock()]))
        let releases = pair(bed)
        let a = form(bed,releases)
        var reordered = releases
        reordered.swapAt(2,3)
        let b = form(bed,reordered)
        XCTAssertFalse(a.mesh.indices.isEmpty)
        XCTAssertEqual(a.mesh.indices,b.mesh.indices)
        XCTAssertEqual(a.mesh.vertices.map(\.position),b.mesh.vertices.map(\.position))
        XCTAssertEqual(a.mesh.vertices.map(\.uv),b.mesh.vertices.map(\.uv))
        let visible = a.mesh.vertices.filter { $0.uv.x > 0 }
        XCTAssertEqual(visible.count,1)
        XCTAssertEqual(visible.first?.position.x,bed.cell/2)
        XCTAssertTrue(a.mesh.vertices.allSatisfy { $0.position.x == bed.cell/2 || $0.uv.x == 0 })
        for i in releases.indices {
            XCTAssertEqual(a.used[i], i == 2 || i == 3 ? releases[i].depth/8 : 0, accuracy: 1e-7)
        }
        let v = a.mesh.indices.prefix(3).map { a.mesh.vertices[Int($0)] }
        let n = normalized(cross(v[1].position-v[0].position,v[2].position-v[0].position))
        XCTAssertGreaterThan(dot(n,v[0].normal),0.99)
    }

    func testThinningAndTearsFollowTheGeometryOfBothJets() throws {
        let bed = try XCTUnwrap(BreakerBed(wave: source, level: 0, obstacles: [rock()]))
        func opacity(_ releases: [Spill]) -> Float {
            form(bed,releases).mesh.vertices.map(\.uv.x).max() ?? 0
        }
        let connected = opacity(pair(bed))
        XCTAssertGreaterThan(connected,0.1)
        XCTAssertLessThan(opacity(pair(bed,width:2)),connected)
        XCTAssertLessThan(opacity(pair(bed,speed:3)),connected)
        XCTAssertLessThan(opacity(pair(bed,depth:0.003)),connected)
        XCTAssertEqual(opacity(pair(bed,width:4)),0)
        for side in 0...1 {
            var discontinuous = pair(bed)
            discontinuous[2+side].position.z += 0.085
            XCTAssertEqual(opacity(discontinuous),0)
            XCTAssertTrue(form(bed,discontinuous).used.allSatisfy { $0 == 0 })
        }
    }

    func testIrregularDischargeHasSoftSidesAndNoBridgeAcrossMissingReleases() throws {
        let bed = try XCTUnwrap(BreakerBed(wave:source,level:0,obstacles:[rock()]))
        var samples = [Spill]()
        for tick in 1...7 {
            for side in 0...1 {
                if side == 0 && tick == 4 { continue }
                let depth: Float = side == 0 ? 0.024 : 0.008
                let p = V3(Float(side)*bed.cell,Float(tick)*0.03,0.6)
                samples.append(Spill(tick:tick,cell:bed.index(side,0),position:p,
                                     velocity:V3(0,-1.8,0),depth:depth,air:0.7,form:.sheet))
            }
        }
        let result = form(bed,samples), mesh = result.mesh
        let visible = mesh.vertices.filter { $0.uv.x > 0 }
        XCTAssertEqual(visible.count,2)
        // The ridge favours the deeper left stream. No bright vertex
        // reaches either side of the sheet, or an unsupported end row.
        XCTAssertTrue(visible.allSatisfy { $0.position.x > 0 && $0.position.x < bed.cell*0.5 })
        XCTAssertTrue(visible.allSatisfy { abs($0.position.y-0.06) < 1e-6 || abs($0.position.y-0.18) < 1e-6 })
        for face in stride(from:0,to:mesh.indices.count,by:3) {
            let a = mesh.vertices[Int(mesh.indices[face])].position.y
            let b = mesh.vertices[Int(mesh.indices[face+1])].position.y
            let c = mesh.vertices[Int(mesh.indices[face+2])].position.y
            XCTAssertLessThanOrEqual(max(a,b,c)-min(a,b,c),0.030001)
        }
        XCTAssertTrue(samples.indices.allSatisfy { result.used[$0] <= samples[$0].depth })
    }

    func testNeighbouringMaterialsAndDryDiagonalGapsDoNotGrowSheets() throws {
        let materials = [rock(x:-0.5,width:1),rock(x:0.52,width:1,surface:.wood)]
        let separate = try XCTUnwrap(BreakerBed(wave: source, level:0, obstacles:materials))
        XCTAssertNotEqual(separate.owner[separate.index(0,0)],separate.owner[separate.index(1,0)])
        XCTAssertTrue(form(separate,pair(separate)).mesh.indices.isEmpty)

        // Two halves of one mesh touch only at a grid corner. Even equal
        // ownership cannot connect dry cardinal neighbours.
        let dx = separate.cell
        let square = [V3(-0.4,0,-0.4),V3(-0.4,0,0.4),V3(0.4,0,0.4),V3(0.4,0,-0.4)]
        let points = (square + square.map { $0 + V3(1,0,1) }).map {
            Vertex(position: $0*dx + V3(0,0.34,0), normal: V3(0,1,0), uv: .zero)
        }
        let tile = Mesh(vertices: points, indices: [0,1,2,0,2,3,4,5,6,4,6,7])
        let wall = OceanObstacle(draw: Draw(mesh: tile,material: Material(),offset: .zero),surface: .stone)
        let corner = try XCTUnwrap(BreakerBed(wave:source,level:0,obstacles:[wall]))
        XCTAssertEqual(corner.owner[corner.index(1,1)],0)
        XCTAssertEqual(corner.owner[corner.index(0,0)],0)
        var samples = pair(corner)
        for i in [1,3,5] {
            let v = samples[i]
            samples[i] = Spill(tick:v.tick,cell:corner.index(1,1),position:v.position,
                               velocity:v.velocity,depth:v.depth,air:v.air,form:v.form)
        }
        XCTAssertTrue(form(corner,samples).mesh.indices.isEmpty)
    }

    func testCrownCanFlowAroundAPoreButLosesUnsupportedIslands() {
        let opening: [Float] = [
            1,    1,    1, -1, -1,
            0.2, -1,  0.7, -1,  1,
            1,    1,    1, -1,  1,
           -1,   -1,   -1, -1, -1,
            1,    1,    1,  1,  1
        ]
        let support = BreakerSpray.necks(opening,pitch:5)
        XCTAssertEqual(support[10],0.7)
        XCTAssertEqual(support[12],0.7)
        XCTAssertLessThanOrEqual(support[9],0)
        XCTAssertLessThanOrEqual(support[14],0)
        XCTAssertTrue(support.suffix(5).allSatisfy { $0 <= 0 })
    }

    func testCrownDensityChangesDetachedSprayWithoutMovingTheParentSheet() throws {
        func spray(_ amount: Float, _ density: Float) throws -> Mesh {
            try XCTUnwrap(BreakerSpray.draw(impact:.zero,travel:V2(0,1),span:3.45,height:1.8,
                         age:0.53,wind:.zero,seed:63874,camera:Camera(),spray:amount,waterDensity:density)).mesh
        }
        let sheet = try spray(0,1000)
        XCTAssertTrue(try sheet.vertices.map(\.position).elementsEqual(spray(0,250).vertices.map(\.position)))
        let wet = try spray(1,1000)
        XCTAssertFalse(try wet.vertices.map(\.position).elementsEqual(spray(1,250).vertices.map(\.position)))
        XCTAssertGreaterThan(wet.vertices.count,sheet.vertices.count)
        XCTAssertLessThan(wet.vertices.count,45_000)
        XCTAssertLessThan(wet.indices.count/3,60_000)
        // A hole has a real transparent contour even with mist disabled.
        let open = sheet.vertices.filter { $0.uv.y == 0.98 }
        XCTAssertGreaterThan(open.count,20)
        XCTAssertTrue(open.allSatisfy { $0.uv.x == 0 })
    }

    func testAirDragBendsThinStreamsMoreAndCannotReverseTheirFall() {
        func bend(_ depth: Float, density: Float = 1000, wind: Float = 8) -> V3 {
            var sample = Spill(tick:0,cell:0,position:.zero,velocity:V3(0,-2,0),
                               depth:depth,air:0.7,form:.sheet)
            sample.applyDrag(wind:V3(wind,0,0),density:density,cellWidth:0.034,now:2)
            return sample.velocity
        }
        let thin = bend(0.003), heavy = bend(0.04)
        XCTAssertGreaterThan(thin.x,heavy.x)
        XCTAssertGreaterThan(heavy.x,0)
        XCTAssertLessThan(bend(0.003,density:2000).x,thin.x)
        XCTAssertEqual(bend(0.003,wind:-8).x,-thin.x)
        XCTAssertEqual(bend(0.003,wind:0),V3(0,-2,0))
        let spray = bend(0.000001,density:1,wind:40)
        XCTAssertLessThan(spray.x,40)
        XCTAssertLessThan(spray.y,0)
    }

    func testReleaseCanSlideAlongALipWithoutChangingItsOpenCell() throws {
        let bed = try XCTUnwrap(BreakerBed(wave:source,level:0,obstacles:[rock()]))
        let ocean = Ocean(height:0,windSpeed:8)
        var flow = BreakerFlow(bed:bed)
        var shifted = 0, wrongFace = 0
        for t in 1...90 {
            flow.advance(to:t,ocean:ocean,strike:0)
            for f in flow.falls.reversed() {
                guard f.tick == t else { break }
                guard f.form == .sheet else { continue }
                let p = V2(f.position.x,f.position.z), j = bed.index(at:p)
                let direction = bed.xz(j)-bed.xz(f.cell)
                let start = p-bed.xz(f.cell)
                if bed.heights[f.cell]-bed.heights[j] <= BreakerBed.stepHeight { wrongFace += 1 }
                let bias = start-direction*0.62
                if (bias*bias).sum() > 0.001*bed.cell*bed.cell { shifted += 1 }
            }
        }
        XCTAssertEqual(wrongFace,0)
        XCTAssertGreaterThan(shifted,10)
        XCTAssertEqual(flow.volume+flow.drained,flow.supplied,accuracy:0.000002)
    }
}
