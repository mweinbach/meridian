import XCTest
@testable import Meridian
#if canImport(MetalKit)
import MetalKit
#endif

enum LiveFixtures {
    /// A square sheet of `side` × `side` vertices in the XY plane, one unit across, facing +Z.
    static func sheet(_ side: Int, height: (Float, Float) -> Float = { _, _ in 0 }) -> (vertices: [Vertex], indices: [UInt32]) {
        var vertices = [Vertex](), indices = [UInt32]()
        vertices.reserveCapacity(side * side)
        indices.reserveCapacity((side - 1) * (side - 1) * 6)
        for y in 0..<side {
            for x in 0..<side {
                let u = Float(x) / Float(side - 1), v = Float(y) / Float(side - 1)
                vertices.append(Vertex(position: V3(u - 0.5, v - 0.5, height(u, v)), normal: V3(0, 0, 1), uv: V2(u, v)))
            }
        }
        for y in 0..<(side - 1) {
            for x in 0..<(side - 1) {
                let a = UInt32(y * side + x), b = a + 1, c = a + UInt32(side), d = c + 1
                indices += [a, b, d, a, d, c]
            }
        }
        return (vertices, indices)
    }

    /// A repeatable stream of numbers in 0..<1.
    struct Sequence {
        var state: UInt64
        mutating func next() -> Float {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Float(state >> 40) / Float(1 << 24)
        }
    }

    static func bytes(_ vertices: [Vertex]) -> [UInt8] {
        // Padding inside a vertex is not part of its value.
        vertices.flatMap { v in
            [v.position.x, v.position.y, v.position.z, v.normal.x, v.normal.y, v.normal.z, v.uv.x, v.uv.y]
                .flatMap { withUnsafeBytes(of: $0.bitPattern) { Array($0) } }
        }
    }
}

final class LiveMeshTests: XCTestCase {
    private func same(_ a: Mesh, _ b: Mesh, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(LiveFixtures.bytes(a.vertices), LiveFixtures.bytes(b.vertices), file: file, line: line)
        XCTAssertEqual(a.indices, b.indices, file: file, line: line)
        XCTAssertEqual(a.radius, b.radius, file: file, line: line)
        XCTAssertEqual(a.bounds.low, b.bounds.low, file: file, line: line)
        XCTAssertEqual(a.bounds.high, b.bounds.high, file: file, line: line)
        XCTAssertEqual(a.vertexCount, b.vertexCount, file: file, line: line)
        XCTAssertEqual(a.indexCount, b.indexCount, file: file, line: line)
    }

    func testSnapshotIsTheSourceMeshWithoutGatheringIt() throws {
        for source in [Mesh.cube(), Mesh.sphere(segments: 48)] {
            let live = try LiveMesh(source)
            let mesh = live.mesh
            XCTAssertTrue(mesh.isLive)
            XCTAssertTrue(live.mesh === mesh, "an unchanged live mesh keeps one snapshot")
            XCTAssertEqual(mesh.vertexCount, source.vertices.count)
            XCTAssertEqual(mesh.indexCount, source.indices.count)
            XCTAssertEqual(mesh.radius, source.radius)
            XCTAssertEqual(mesh.bounds.low, source.bounds.low)
            XCTAssertEqual(mesh.bounds.high, source.bounds.high)
            same(mesh, source)
            XCTAssertTrue(mesh.detailLevels.isEmpty)
            XCTAssertTrue(mesh.preparingDetail() === mesh, "no detail level is ever built from a live mesh")
        }
    }

    func testPageBoundariesAndEmptyInput() throws {
        let empty = try LiveMesh(vertices: [], indices: [])
        XCTAssertEqual(empty.vertexCount, 0)
        XCTAssertEqual(empty.mesh.radius, 0)
        XCTAssertEqual(empty.mesh.bounds.low, .zero)
        XCTAssertEqual(empty.mesh.vertices.count, 0)
        XCTAssertEqual(empty.mesh.indices.count, 0)
        var none = empty
        try none.update([], with: [])
        XCTAssertTrue(none.mesh === empty.mesh, "an update of nothing changes nothing")

        for count in [1, 255, 256, 257, 512, 513] {
            let vertices = (0..<count).map { Vertex(position: V3(Float($0), 1, -2), normal: V3(0, 1, 0), uv: .zero) }
            let triangles = (0..<(count * 2)).flatMap { _ in [UInt32(0), UInt32(count - 1), UInt32(count / 2)] }
            let live = try LiveMesh(vertices: vertices, indices: triangles)
            same(live.mesh, Mesh(vertices: vertices, indices: triangles))
            XCTAssertEqual(live.mesh.live?.points.count, (count + 255) / 256)
            XCTAssertEqual(live.vertex(count - 1).position.x, Float(count - 1))
            XCTAssertEqual(live.vertices((count / 2)..<count).count, count - count / 2)
            XCTAssertEqual(live.triangle(count * 2 - 1), SIMD3(0, UInt32(count - 1), UInt32(count / 2)))
        }
    }

    func testAnUpdateTouchesOnlyThePagesOfItsRanges() throws {
        let sheet = LiveFixtures.sheet(64)
        var live = try LiveMesh(vertices: sheet.vertices, indices: sheet.indices)
        let before = live.mesh, old = try XCTUnwrap(before.live)
        // Two ranges: one inside page 1, one crossing from page 3 into page 4.
        let ranges = [300..<310, 1000..<1030]
        var moved = live.vertices(ranges[0]) + live.vertices(ranges[1])
        for i in moved.indices { moved[i].position.z = 5 + Float(i) }
        try live.update(ranges, with: moved)
        let after = live.mesh, new = try XCTUnwrap(after.live)
        XCTAssertFalse(after === before)
        let changed = Set(new.versions.indices.filter { new.versions[$0] != old.versions[$0] })
        XCTAssertEqual(changed, [1, 3, 4])
        XCTAssertEqual(Set(changed.map { new.versions[$0] }).count, 1, "one update stamps its pages with one version")
        XCTAssertTrue(new.versions[1] > old.versions.max()!)
        XCTAssertTrue(new.faces === old.faces, "triangles are shared while only vertices change")
        XCTAssertTrue(after.topology === before.topology)

        var expected = sheet.vertices
        for (k, i) in (Array(ranges[0]) + Array(ranges[1])).enumerated() { expected[i] = moved[k] }
        let plain = Mesh(vertices: expected, indices: sheet.indices)
        same(after, plain)
        XCTAssertEqual(after.bounds.high.z, 5 + Float(moved.count - 1))
        // The snapshot taken before still reads as it did.
        same(before, Mesh(vertices: sheet.vertices, indices: sheet.indices))
    }

    func testACopyKeptBeforeAStrokeIsItsUndoAndVersionsNeverRepeat() throws {
        let sheet = LiveFixtures.sheet(40)
        var live = try LiveMesh(vertices: sheet.vertices, indices: sheet.indices)
        let undo = live
        var raised = live.vertices(0..<50)
        for i in raised.indices { raised[i].position.z = 1 }
        try live.update(0..<50, with: raised)
        var other = undo
        var lowered = raised
        for i in lowered.indices { lowered[i].position.z = -1 }
        try other.update(0..<50, with: lowered)
        let a = try XCTUnwrap(live.mesh.live), b = try XCTUnwrap(other.mesh.live), rest = try XCTUnwrap(undo.mesh.live)
        XCTAssertTrue(a.identity === b.identity)
        XCTAssertNotEqual(a.versions[0], b.versions[0], "two copies that went different ways never share a version")
        XCTAssertNotEqual(a.versions[0], rest.versions[0])
        XCTAssertEqual(a.versions[5], rest.versions[5])
        XCTAssertEqual(undo.vertex(10).position.z, 0)
        XCTAssertEqual(live.vertex(10).position.z, 1)
        XCTAssertEqual(other.vertex(10).position.z, -1)
        same(undo.mesh, Mesh(vertices: sheet.vertices, indices: sheet.indices))
    }

    func testAFailedChangeLeavesTheMeshAsItWas() throws {
        let sheet = LiveFixtures.sheet(20)
        var live = try LiveMesh(vertices: sheet.vertices, indices: sheet.indices)
        let before = live.mesh
        let one = [Vertex(position: V3(1, 2, 3), normal: V3(0, 1, 0), uv: .zero)]
        func message(_ body: () throws -> Void) -> String {
            do { try body(); return "" } catch { return "\(error)" }
        }
        XCTAssertTrue(message { try live.update(399..<401, with: one + one) }.contains("0..<400"))
        XCTAssertTrue(message { try live.update(-1..<0, with: one) }.contains("0..<400"))
        XCTAssertTrue(message { try live.update(0..<2, with: one) }.contains("2 vertices but 1"))
        var bad = one[0]
        bad.position.y = .nan
        XCTAssertTrue(message { try live.update(7..<9, with: one + [bad]) }.contains("vertex 8"))
        bad.position.y = 2_000_000
        XCTAssertTrue(message { try live.update(7..<8, with: [bad]) }.contains("±1000000"))
        XCTAssertTrue(message { try live.updateTriangles([0..<1], with: [0, 1, 400]) }.contains("vertex 400 of 400"))
        XCTAssertTrue(message { try live.updateTriangles([0..<1], with: [0, 1]) }.contains("not 3"))
        XCTAssertTrue(message { try live.updateTriangles([0..<1], with: [0, 1, 2], polygonEdges: [7, 7]) }.contains("one byte"))
        XCTAssertTrue(message { try live.updateTriangles([721..<723], with: [0, 1, 2, 0, 1, 2]) }.contains("0..<722"))
        XCTAssertTrue(message { try live.resize(vertices: 399) }.contains("would not include"))
        XCTAssertTrue(message { try live.resize(vertices: LiveMesh.maximumVertices + 1) }.contains("0...16777216"))
        XCTAssertTrue(message { try live.resize(triangles: -1) }.contains("triangles"))
        XCTAssertTrue(message { try live.tint([0..<2], with: [.none]) }.contains("1 tints"))
        XCTAssertTrue(live.mesh === before, "nothing changed, so the snapshot is the same object")
        XCTAssertFalse(live.hasTints)

        XCTAssertThrowsError(try LiveMesh(vertices: one, indices: [0, 0, 1]))
        XCTAssertThrowsError(try LiveMesh(vertices: one, indices: [0, 0]))
        XCTAssertThrowsError(try LiveMesh(vertices: [bad], indices: []))
        var hair = [Vertex](repeating: one[0], count: 4)
        hair[1].position.x = 2
        XCTAssertThrowsError(try LiveMesh(Mesh(vertices: hair, indices: [0, 1, 2, 1, 3, 2], strandColumns: 2)))
    }

    func testTrianglesChangeAndTheMeshGrowsAndShrinks() throws {
        let sheet = LiveFixtures.sheet(24)
        var live = try LiveMesh(vertices: sheet.vertices, indices: sheet.indices)
        let first = live.mesh
        let count = live.triangleCount, vertices = live.vertexCount
        // Dynamic topology: two more vertices and three more triangles, two of them still unused.
        try live.resize(vertices: vertices + 2, triangles: count + 3)
        XCTAssertEqual(live.vertex(vertices + 1).position, .zero)
        XCTAssertEqual(live.triangle(count + 2), SIMD3(0, 0, 0))
        var added = [live.vertex(0), live.vertex(1)]
        added[0].position = V3(0.25, 0.75, 2)
        added[1].position = V3(-0.25, 0.75, 2)
        try live.update((vertices)..<(vertices + 2), with: added)
        try live.updateTriangles([count..<(count + 1)], with: [0, UInt32(vertices), UInt32(vertices + 1)])
        let grown = live.mesh
        XCTAssertFalse(grown.topology === first.topology)
        var expected = sheet.vertices + added
        var indices = sheet.indices + [0, UInt32(vertices), UInt32(vertices + 1), 0, 0, 0, 0, 0, 0]
        same(grown, Mesh(vertices: expected, indices: indices))
        XCTAssertEqual(grown.bounds.high.z, 2)
        same(first, Mesh(vertices: sheet.vertices, indices: sheet.indices))

        // Rewrite triangles across a page boundary.
        let replaced: [UInt32] = (250..<262).flatMap { _ in [UInt32(5), 6, 7] }
        try live.updateTriangles([250..<262], with: replaced)
        indices.replaceSubrange((250 * 3)..<(262 * 3), with: replaced)
        same(live.mesh, Mesh(vertices: expected, indices: indices))

        // Shrinking refuses to strand a triangle, then succeeds once it is gone.
        XCTAssertThrowsError(try live.resize(vertices: vertices))
        try live.resize(vertices: vertices, triangles: count)
        expected.removeLast(2)
        indices.removeLast(9)
        same(live.mesh, Mesh(vertices: expected, indices: indices))
        XCTAssertEqual(live.mesh.bounds.high.z, 0)
        try live.resize(vertices: 3, triangles: 0)
        XCTAssertEqual(live.mesh.indexCount, 0)
        XCTAssertEqual(live.mesh.vertexCount, 3)
        try live.resize(vertices: 0)
        XCTAssertEqual(live.mesh.radius, 0)
        XCTAssertThrowsError(try live.resize(triangles: 1), "a triangle needs a vertex to name")
    }

    func testPageBoundsHoldEveryTriangleAndFollowMovingVertices() throws {
        var random = LiveFixtures.Sequence(state: 7)
        // An orderly sheet, and the same sheet with its triangles shuffled so
        // that most pages of triangles reach across the whole surface.
        let sheet = LiveFixtures.sheet(96) { u, v in 0.1 * sinf(9 * u) * cosf(7 * v) }
        var shuffled = sheet.indices
        for t in stride(from: shuffled.count / 3 - 1, to: 0, by: -1) {
            let other = Int(random.next() * Float(t + 1))
            for k in 0..<3 { shuffled.swapAt(t * 3 + k, other * 3 + k) }
        }
        for indices in [sheet.indices, shuffled] {
            var live = try LiveMesh(vertices: sheet.vertices, indices: indices)
            for round in 0..<3 {
                let mesh = live.mesh, partition = try XCTUnwrap(mesh.rasterPartition)
                for _ in 0..<60 {
                    let t = Int(random.next() * Float(live.triangleCount))
                    let corners = live.triangle(t)
                    let p = live.vertex(Int(corners.x)).position
                    var spans = [RasterSpan]()
                    partition.select(mesh, into: &spans) { box in
                        box.low.x <= p.x && p.x <= box.high.x && box.low.y <= p.y && p.y <= box.high.y
                            && box.low.z <= p.z && p.z <= box.high.z
                    }
                    XCTAssertTrue(spans.contains { $0.indices.contains(t * 3) }, "round \(round), triangle \(t)")
                    XCTAssertTrue(spans.contains { $0.vertices.contains(Int(corners.x)) })
                }
                // Move a patch far away: its pages' bounds must follow at once.
                let start = Int(random.next() * 8000)
                var patch = live.vertices(start..<(start + 300))
                for i in patch.indices { patch[i].position += V3(3, -2, Float(round)) }
                try live.update(start..<(start + 300), with: patch)
            }
        }
        // The orderly sheet is cut finely: a small box selects a small part.
        let live = try LiveMesh(vertices: sheet.vertices, indices: sheet.indices)
        var spans = [RasterSpan]()
        try XCTUnwrap(live.mesh.rasterPartition).select(live.mesh, into: &spans) { box in
            box.low.y <= -0.45 && box.low.x <= -0.45
        }
        XCTAssertLessThan(spans.reduce(0) { $0 + $1.indices.count }, live.mesh.indexCount / 8)
    }

    func testTintsAndPolygonEdgesTravelWithTheirPages() throws {
        let sheet = LiveFixtures.sheet(20)
        var live = try LiveMesh(vertices: sheet.vertices, indices: sheet.indices)
        XCTAssertFalse(live.hasTints)
        XCTAssertFalse(live.hasPolygonEdges)
        XCTAssertEqual(live.tint(3), .none)
        let red = VertexTint(color: V3(1, 0, 0), strength: 0.5)
        try live.tint([250..<260], with: Array(repeating: red, count: 10))
        XCTAssertTrue(live.hasTints)
        XCTAssertEqual(live.tint(255), red)
        XCTAssertEqual(live.tint(260), .none)
        XCTAssertEqual(red, VertexTint(red: 255, green: 0, blue: 0, strength: 128))
        let tinted = try XCTUnwrap(live.mesh.live)
        XCTAssertEqual(tinted.tints.count, 2)
        XCTAssertEqual(tinted.tints[1].count, 400 - 256)
        try live.resize(vertices: 600)
        XCTAssertEqual(live.tint(599), .none)
        XCTAssertEqual(live.tint(255), red)
        live.clearTints()
        XCTAssertFalse(live.hasTints)

        try live.updateTriangles([1..<2], with: [0, 1, 2], polygonEdges: [3])
        XCTAssertTrue(live.hasPolygonEdges)
        let faces = try XCTUnwrap(live.mesh.live?.faces)
        XCTAssertEqual(faces.edges[0][0], 7)
        XCTAssertEqual(faces.edges[0][1], 3)
        XCTAssertEqual(faces.resolved.polygonEdges?.count, live.triangleCount)
        try live.updateTriangles([1..<2], with: [0, 1, 2])
        XCTAssertEqual(live.mesh.live?.faces.edges[0][1], 7, "a triangle replaced without edges has all three")

        XCTAssertEqual(VertexTint.mask(1).strength, 153)
        XCTAssertEqual(VertexTint.mask(0).strength, 0)
        XCTAssertGreaterThan(VertexTint.weight(0).blue, VertexTint.weight(0).red)
        XCTAssertGreaterThan(VertexTint.weight(1).red, VertexTint.weight(1).blue)
    }

    func testFaceGroupsThatTouchGetDifferentColours() throws {
        // A 6 × 6 board of quads, each its own group: every group touches eight others.
        let sheet = LiveFixtures.sheet(7)
        let groups = (0..<72).map { $0 / 2 }
        let slots = try FaceGroupColors.slots(groups: groups, indices: sheet.indices, vertexCount: 49)
        XCTAssertEqual(slots.count, 36)
        for a in 0..<36 {
            for b in 0..<36 where a != b && abs(a / 6 - b / 6) <= 1 && abs(a % 6 - b % 6) <= 1 {
                XCTAssertNotEqual(slots[a], slots[b], "groups \(a) and \(b) touch")
                XCTAssertNotEqual(VertexTint.group(slots[a]), VertexTint.group(slots[b]))
            }
        }
        XCTAssertLessThanOrEqual(slots.max()!, 8)
        XCTAssertEqual(slots, try FaceGroupColors.slots(groups: groups, indices: sheet.indices, vertexCount: 49))
        XCTAssertEqual(try FaceGroupColors.slots(groups: [], indices: [], vertexCount: 0), [])
        XCTAssertThrowsError(try FaceGroupColors.slots(groups: [0], indices: sheet.indices, vertexCount: 49))
        XCTAssertThrowsError(try FaceGroupColors.slots(groups: [-1], indices: [0, 1, 2], vertexCount: 49))
    }

    func testTheSameChangesGiveTheSameBytes() throws {
        func run() throws -> ([UInt8], [UInt32]) {
            var random = LiveFixtures.Sequence(state: 99)
            let sheet = LiveFixtures.sheet(50)
            var live = try LiveMesh(vertices: sheet.vertices, indices: sheet.indices)
            for _ in 0..<40 {
                let start = Int(random.next() * 2300), count = 1 + Int(random.next() * 190)
                var patch = live.vertices(start..<(start + count))
                for i in patch.indices { patch[i].position.z += random.next() - 0.5 }
                try live.update(start..<(start + count), with: patch)
                _ = live.mesh.radius
            }
            return (LiveFixtures.bytes(live.mesh.vertices), live.mesh.indices)
        }
        let a = try run(), b = try run()
        XCTAssertEqual(a.0, b.0)
        XCTAssertEqual(a.1, b.1)
    }

    func testSlowPreparationKeepsToTheLastSettledMesh() throws {
        let source = Mesh.sphere(segments: 24)
        var live = try LiveMesh(source)
        XCTAssertTrue(live.mesh.settled === source, "until the first stroke ends, the source stands in")
        var patch = live.vertices(0..<40)
        for i in patch.indices { patch[i].position *= 1.5 }
        try live.update(0..<40, with: patch)
        let during = live.mesh
        XCTAssertTrue(during.settled === source)
        let draw = Draw(mesh: during, material: Material(), offset: .zero)
        XCTAssertTrue(draw.settled.mesh === source)
        live.settle()
        let ended = live.mesh
        XCTAssertFalse(ended.settled === source)
        XCTAssertFalse(ended.settled.isLive)
        same(ended.settled, ended)
        for i in patch.indices { patch[i].position *= 1.5 }
        try live.update(0..<40, with: patch)
        XCTAssertTrue(live.mesh.settled === ended.settled, "the next stroke keeps what the last one left")
        XCTAssertEqual(live.mesh.settled.vertices[0].position, ended.vertices[0].position)
        XCTAssertNotEqual(live.mesh.vertices[0].position, ended.vertices[0].position)
    }

    private func scene(_ mesh: Mesh, eye: D3 = D3(0, 0, 2.2)) -> RenderScene {
        let draw = Draw(mesh: mesh, material: Material(color: V3(0.8, 0.5, 0.3), roughness: 0.5), offset: V3(D3.zero - eye))
        var scene = RenderScene(camera: Camera(position: eye, fovY: 0.7), draws: [draw], fogDensity: 0)
        scene.shadowRadius = 4
        return scene
    }

    func testTheSoftwareRendererAndThePathTracerDrawALiveMeshAsThePlainOne() throws {
        let sheet = LiveFixtures.sheet(40) { u, v in 0.15 * sinf(11 * u) * sinf(9 * v) }
        let flat = LiveFixtures.sheet(40)
        var live = try LiveMesh(vertices: flat.vertices, indices: flat.indices)
        // Reach the displaced sheet through updates, a few rows at a time.
        for start in stride(from: 0, to: 1600, by: 130) {
            let range = start..<min(1600, start + 130)
            try live.update(range, with: Array(sheet.vertices[range]))
        }
        let plain = Mesh(vertices: sheet.vertices, indices: sheet.indices)
        let settings = try RenderSettings(width: 96, height: 72)
        let software = SoftwareRenderer()
        let a = software.render(scene(plain), settings: settings), b = software.render(scene(live.mesh), settings: settings)
        XCTAssertEqual(a.pixels, b.pixels)
        XCTAssertGreaterThan(a.pixels.filter { $0.x > $0.z * 1.2 }.count, 1000, "the sheet covers much of the picture")

        let tracer = RayRenderer()
        let c = try tracer.render(scene(plain), settings: settings, samples: 2, bounces: 2)
        let d = try RayRenderer().render(scene(live.mesh), settings: settings, samples: 2, bounces: 2)
        XCTAssertEqual(c.pixels, d.pixels)
        #if os(macOS)
        if let device = MTLCreateSystemDefaultDevice(), device.supportsRaytracing,
           device.argumentBuffersSupport == .tier2, device.readWriteTextureSupport == .tier2 {
            let e = try MetalRayRenderer().render(scene(plain), settings: settings, samples: 2, bounces: 2)
            let gpu = try MetalRayRenderer()
            let f = try gpu.render(scene(live.mesh), settings: settings, samples: 2, bounces: 2)
            XCTAssertEqual(e.pixels, f.pixels)
            XCTAssertGreaterThan(e.pixels.filter { $0.x > $0.z * 1.2 }.count, 200)
            // The next snapshot replaces the last one in the same renderer.
            var raised = live
            var patch = raised.vertices(0..<1600)
            for i in patch.indices { patch[i].position.z += 0.4 }
            try raised.update(0..<1600, with: patch)
            var moved = sheet.vertices
            for i in moved.indices { moved[i].position.z += 0.4 }
            let g = try gpu.render(scene(raised.mesh), settings: settings, samples: 2, bounces: 2)
            let h = try MetalRayRenderer().render(scene(Mesh(vertices: moved, indices: sheet.indices)), settings: settings,
                                                  samples: 2, bounces: 2)
            XCTAssertEqual(g.pixels, h.pixels)
            XCTAssertNotEqual(g.pixels, f.pixels)
        }
        #endif
    }

    func testATiltedEntityPosesOnlyThePagesThatChanged() throws {
        let game = Game(terrain: false)
        let sheet = LiveFixtures.sheet(40) { u, v in 0.1 * u * v }
        game.register(mesh: Mesh(vertices: sheet.vertices, indices: sheet.indices), as: "slab")
        try game.upsert(Entity(id: "Slab", mesh: "slab", position: D3(0, 1, -3), scale: V3(2, 1, 1.5), pitch: 0.4, roll: -0.3))
        try game.upsert(Entity(id: "Level", mesh: "slab", position: D3(3, 1, -3), scale: V3(2, 1, 1.5)))
        var live = try LiveMesh(vertices: sheet.vertices, indices: sheet.indices)
        game.present(live.mesh, for: "Slab")
        game.present(live.mesh, for: "Level")
        var display = ModelingDisplay(ModelingView(shading: .clay))
        display.rings = [BrushRing(point: V3(0.1, 0.2, 0), normal: V3(0, 0, 1), radius: 0.3)]
        game.display(display, for: "Slab")
        func draw(_ id: String) throws -> Draw { try XCTUnwrap(game.draws(for: XCTUnwrap(game.entities[id])).first) }
        let first = try draw("Slab")
        XCTAssertTrue(first.mesh.isLive)
        XCTAssertEqual(first.scale, V3(repeating: 1))
        let baked = live.mesh.resolved.applyingTransform(scale: V3(2, 1, 1.5), pitch: 0.4, roll: -0.3)
        XCTAssertEqual(LiveFixtures.bytes(first.mesh.vertices), LiveFixtures.bytes(baked.vertices))
        XCTAssertEqual(first.mesh.radius, baked.radius)
        let ring = try XCTUnwrap(first.display?.rings.first)
        let expected = baked.vertices[0].position - baked.vertices[1].position
        XCTAssertEqual((expected * expected).sum().squareRoot(), 2 / 39, accuracy: 1e-5)
        XCTAssertEqual(ring.radius, 0.3)
        XCTAssertEqual((ring.normal * normalized(baked.vertices[0].normal)).sum(), 1, accuracy: 1e-5)
        XCTAssertTrue(try draw("Slab").mesh === first.mesh, "an unchanged mesh is not posed again")

        let level = try draw("Level")
        XCTAssertTrue(level.mesh === live.mesh)
        XCTAssertNil(level.display)
        XCTAssertEqual(level.scale, V3(2, 1, 1.5))

        var patch = live.vertices(700..<720)
        for i in patch.indices { patch[i].position.z += 0.5 }
        try live.update(700..<720, with: patch)
        game.present(live.mesh, for: "Slab")
        let second = try draw("Slab")
        let old = try XCTUnwrap(first.mesh.live), new = try XCTUnwrap(second.mesh.live)
        XCTAssertTrue(old.identity === new.identity)
        for page in new.points.indices {
            let shared = new.points[page].withUnsafeBufferPointer { a in old.points[page].withUnsafeBufferPointer { b in a.baseAddress == b.baseAddress } }
            XCTAssertEqual(shared, page != 2, "page \(page)")
        }
        let again = live.mesh.resolved.applyingTransform(scale: V3(2, 1, 1.5), pitch: 0.4, roll: -0.3)
        XCTAssertEqual(LiveFixtures.bytes(second.mesh.vertices), LiveFixtures.bytes(again.vertices))
        XCTAssertTrue(second.mesh.settled === first.mesh.settled, "the posed stand-in for slow work waits for the stroke to end")

        game.present(nil, for: "Slab")
        let plain = try draw("Slab")
        XCTAssertFalse(plain.mesh.isLive)
        XCTAssertNotNil(plain.display)
        game.clearModelingStage()
        let cleared = try draw("Slab"), other = try draw("Level")
        XCTAssertNil(cleared.display)
        XCTAssertFalse(other.mesh.isLive)
    }

    func testALiveMeshPartlyOutOfViewIsDrawnInRuns() throws {
        let sheet = LiveFixtures.sheet(200)
        let live = try LiveMesh(vertices: sheet.vertices, indices: sheet.indices)
        // Close to the sheet and off to one side: most of it is outside the view.
        let eye = D3(0.3, 0.3, 0.25)
        let draw = Draw(mesh: live.mesh, material: Material(), offset: V3(D3.zero - eye))
        let scene = RenderScene(camera: Camera(position: eye, fovY: 0.6), draws: [draw], fogDensity: 0)
        let visible: Draw = try XCTUnwrap(scene.visibleDraws(aspect: 1.5, height: 400).first)
        let spans: [Range<Int>] = try XCTUnwrap(visible.spans)
        XCTAssertLessThanOrEqual(spans.count, Draw.mostSpans)
        let drawn = spans.reduce(0) { $0 + $1.count }
        XCTAssertLessThan(drawn, live.mesh.indexCount / 2)
        XCTAssertGreaterThan(drawn, 0)
        for (a, b) in zip(spans, spans.dropFirst()) { XCTAssertLessThan(a.upperBound, b.lowerBound) }
        for span in spans {
            XCTAssertEqual(span.lowerBound % 3, 0)
            XCTAssertEqual(span.upperBound % 3, 0)
        }
        // Every triangle with a corner well inside the view is in a run.
        let camera = scene.camera
        for t in stride(from: 0, to: live.triangleCount, by: 37) {
            let p = draw.transform(live.vertex(Int(live.triangle(t).x)).position)
            let z = (p * camera.forward).sum(), x = (p * camera.right).sum(), y = (p * camera.up).sum()
            guard z > camera.near, abs(x) < 0.3 * z, abs(y) < 0.2 * z else { continue }
            XCTAssertTrue(spans.contains { $0.contains(t * 3) }, "triangle \(t)")
        }
        // Seen whole, there is nothing to cut.
        let far = D3(0, 0, 4)
        let whole = RenderScene(camera: Camera(position: far, fovY: 0.6),
                                draws: [Draw(mesh: live.mesh, material: Material(), offset: V3(D3.zero - far))])
        let seen: Draw = try XCTUnwrap(whole.visibleDraws(aspect: 1.5, height: 400).first)
        XCTAssertNil(seen.spans)
        XCTAssertNil(whole.visibleDraws(aspect: 1.5).first?.spans)
    }

    #if canImport(MetalKit)
    @MainActor private func pixels(_ targets: [any MTLTexture], at points: [(x: Int, y: Int)], device: any MTLDevice) throws -> [[SIMD3<UInt8>]] {
        let queue = try XCTUnwrap(device.makeCommandQueue()), command = try XCTUnwrap(queue.makeCommandBuffer())
        let count = targets.count * points.count
        let readback = try XCTUnwrap(device.makeBuffer(length: count * 256, options: .storageModeShared))
        let copy = try XCTUnwrap(command.makeBlitCommandEncoder())
        for (i, target) in targets.enumerated() {
            for (j, point) in points.enumerated() {
                copy.copy(from: target, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: point.x, y: point.y, z: 0),
                          sourceSize: MTLSize(width: 1, height: 1, depth: 1), to: readback,
                          destinationOffset: (i * points.count + j) * 256, destinationBytesPerRow: 256,
                          destinationBytesPerImage: 256)
            }
        }
        copy.endEncoding()
        command.commit()
        command.waitUntilCompleted()
        XCTAssertNil(command.error)
        return targets.indices.map { i in
            points.indices.map { j in
                let p = readback.contents().advanced(by: (i * points.count + j) * 256).assumingMemoryBound(to: UInt8.self)
                return SIMD3(p[2], p[1], p[0]) // BGRA
            }
        }
    }

    /// A glowing sheet facing the camera, filling the middle of the picture.
    private func glowing(_ mesh: Mesh) -> RenderScene {
        let draw = Draw(mesh: mesh, material: Material(color: .zero, emission: V3(0, 3, 0)), offset: V3(0, 0, -2))
        return RenderScene(camera: Camera(fovY: 0.9), draws: [draw], sunColor: .zero, fogDensity: 0)
    }

    /// Four separate strips, 1024 vertices (four pages) each, stacked up the picture.
    private func strips() -> (vertices: [Vertex], indices: [UInt32]) {
        var vertices = [Vertex](), indices = [UInt32]()
        for strip in 0..<4 {
            let sheet = LiveFixtures.sheet(32)
            let base = UInt32(vertices.count)
            for var vertex in sheet.vertices {
                vertex.position.y = vertex.position.y * 0.3 - 0.6 + 0.4 * Float(strip)
                vertices.append(vertex)
            }
            indices += sheet.indices.map { $0 + base }
        }
        return (vertices, indices)
    }

    private func lit(_ pixel: SIMD3<UInt8>) -> Bool { pixel.y > 150 && pixel.x < 100 }

    @MainActor func testEverySubmissionInFlightDrawsItsOwnStateAndUploadsOnlyWhatChanged() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Metal unavailable") }
        let source = strips()
        let page = 256 * MemoryLayout<Vertex>.stride
        let whole = source.vertices.count * MemoryLayout<Vertex>.stride + source.indices.count * 4
        // The middle of each strip, lowest first, and the gap between the two middle strips.
        let probes = [(x: 48, y: 52), (x: 48, y: 39), (x: 48, y: 25), (x: 48, y: 12)]
        for backend in [AppleRenderer.Backend.classic, .automatic] {
            let renderer = try AppleRenderer(backend: backend)
            let settings = try RenderSettings(width: 96, height: 64)
            let targets = try (0..<3).map { _ in
                try metalTarget(.bgra8Unorm_srgb, width: 96, height: 64, device: renderer.device, usage: [])
            }
            var live = try LiveMesh(vertices: source.vertices, indices: source.indices)
            let rest = live
            // Three frames in flight at once. Before each, one more strip is pushed behind the
            // camera, so each target must show exactly its own number of strips.
            var waits = [MetalCompletion](), uploads = [Int]()
            for (index, target) in targets.enumerated() {
                let range = (index * 1024)..<((index + 1) * 1024)
                var gone = live.vertices(range)
                for i in gone.indices { gone[i].position.z = 50 }
                try live.update(range, with: gone)
                waits.append(try XCTUnwrap(renderer.submit(glowing(live.mesh), settings: settings, to: .offscreen(target))))
                uploads.append(renderer.liveUploadBytes)
            }
            for wait in waits { try wait() }
            let seen = try pixels(targets, at: probes, device: renderer.device)
            for frame in 0..<3 {
                for strip in 0..<4 {
                    XCTAssertEqual(lit(seen[frame][strip]), strip > frame,
                                   "\(renderer.name): frame \(frame), strip \(strip): \(seen[frame][strip])")
                }
            }
            // Each slot met the mesh for the first time and took all of it.
            XCTAssertEqual(uploads, [whole, whole, whole], renderer.name)

            // Steady state: each slot takes the pages that changed since it last drew the mesh.
            // The first slot last saw one strip gone, the second two, the third all three.
            var patch = live.vertices(3100..<3110)
            for i in patch.indices { patch[i].position.z = 0.01 }
            try live.update(3100..<3110, with: patch)
            uploads = []
            for index in 0..<4 {
                let wait = try XCTUnwrap(renderer.submit(glowing(live.mesh), settings: settings, to: .offscreen(targets[index % 3])))
                uploads.append(renderer.liveUploadBytes)
                try wait()
            }
            XCTAssertEqual(uploads, [9 * page, 5 * page, page, 0], renderer.name)

            // Undo to the mesh before any stroke: every slot shows all four strips again.
            waits = []
            for target in targets {
                waits.append(try XCTUnwrap(renderer.submit(glowing(rest.mesh), settings: settings, to: .offscreen(target))))
            }
            for wait in waits { try wait() }
            for frame in try pixels(targets, at: probes, device: renderer.device) {
                XCTAssertTrue(frame.allSatisfy(lit), "\(renderer.name): \(frame)")
            }

            // A stroke beside its undo in one frame: each draw keeps its own copy.
            let glow = Material(color: .zero, emission: V3(0, 3, 0))
            let both = RenderScene(camera: Camera(fovY: 0.9), draws: [
                Draw(mesh: rest.mesh, material: glow, offset: V3(-0.55, 0, -2)),
                Draw(mesh: live.mesh, material: glow, offset: V3(0.55, 0, -2)),
            ], sunColor: .zero, fogDensity: 0)
            try XCTUnwrap(renderer.submit(both, settings: settings, to: .offscreen(targets[0])))()
            let pair = try pixels([targets[0]], at: [(x: 30, y: 52), (x: 66, y: 52), (x: 66, y: 12)], device: renderer.device)[0]
            XCTAssertEqual(pair.map(lit), [true, false, true], "\(renderer.name): \(pair)")

            // Growth past the buffer's spare room, and a capture between presentations.
            XCTAssertFalse(lit(try pixels([targets[1]], at: [(x: 48, y: 32)], device: renderer.device)[0][0]))
            var grown = rest
            try grown.resize(vertices: 9000, triangles: rest.triangleCount + 2)
            var corner = [grown.vertex(0), grown.vertex(0), grown.vertex(0)]
            corner[0].position = V3(-0.5, -0.5, 0.5)
            corner[1].position = V3(0.5, -0.5, 0.5)
            corner[2].position = V3(0, 0.5, 0.5)
            try grown.update(8997..<9000, with: corner)
            try grown.updateTriangles([rest.triangleCount..<(rest.triangleCount + 1)], with: [8997, 8998, 8999])
            let frame = try renderer.render(glowing(grown.mesh), settings: settings)
            let middle = frame.pixels[32 * 96 + 48]
            XCTAssertGreaterThan(middle.y, 4 * middle.x, renderer.name)
            XCTAssertGreaterThan(middle.y, 1, renderer.name)
            try XCTUnwrap(renderer.submit(glowing(grown.mesh), settings: settings, to: .offscreen(targets[1])))()
            XCTAssertTrue(lit(try pixels([targets[1]], at: [(x: 48, y: 32)], device: renderer.device)[0][0]), renderer.name)
        }
    }

    @MainActor func testMetalDrawsACulledLiveMeshAsThePlainOne() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Metal unavailable") }
        let sheet = LiveFixtures.sheet(160) { u, v in 0.03 * sinf(30 * u) * sinf(26 * v) }
        let live = try LiveMesh(vertices: sheet.vertices, indices: sheet.indices)
        let plain = Mesh(vertices: sheet.vertices, indices: sheet.indices)
        let eye = D3(0.3, 0.28, 0.3)
        func scene(_ mesh: Mesh) -> RenderScene {
            let draw = Draw(mesh: mesh, material: Material(color: V3(0.7, 0.6, 0.5)), offset: V3(D3.zero - eye))
            return RenderScene(camera: Camera(position: eye, yaw: 0.2, pitch: -0.2, fovY: 0.7), draws: [draw], fogDensity: 0)
        }
        XCTAssertNotNil(scene(live.mesh).visibleDraws(aspect: 1.5, height: 120).first?.spans)
        let settings = try RenderSettings(width: 180, height: 120)
        for backend in [AppleRenderer.Backend.classic, .automatic] {
            let renderer = try AppleRenderer(backend: backend)
            let a = try renderer.render(scene(plain), settings: settings), b = try renderer.render(scene(live.mesh), settings: settings)
            var worst: Float = 0
            for (p, q) in zip(a.pixels, b.pixels) { worst = max(worst, (p - q).max(), (q - p).max()) }
            XCTAssertLessThan(worst, 1e-3, renderer.name)
            XCTAssertGreaterThan(a.pixels.filter { $0.x > 0.05 }.count, 2000)
        }
    }
    #endif
}
