import XCTest
@testable import Meridian

final class PolyEditTests: XCTestCase {
    private let cube = try! PolyMesh(Mesh.cube())
    private let plane = try! PolyMesh(try! ShapeRecipe(kind: "plane", radius: 1, height: 2, segments: 4).build())
    private let top = PolySelector.faces(facing: V3(0, 1, 0))

    /// Closed, consistently wound and renderable with the expected volume.
    private func assertSolid(_ mesh: PolyMesh, volume: Float? = nil, euler: Int = 2, accuracy: Float = 1e-4,
                             rendering: Float = 2e-3, file: StaticString = #filePath, line: UInt = #line) throws {
        assertManifold(mesh, closed: true, euler: euler, file: file, line: line)
        if let volume { XCTAssertEqual(mesh.volume, volume, accuracy: accuracy, file: file, line: line) }
        let rendered = try mesh.mesh()
        assertRenderable(rendered, file: file, line: line)
        XCTAssertEqual(renderedVolume(rendered), mesh.volume, accuracy: max(1e-5, abs(mesh.volume) * rendering), file: file, line: line)
    }

    func testTransformWithFalloffAndReflection() throws {
        let raised = try cube.applying(PolyEdit(kind: "transform", select: top, offset: V3(0, 1, 0)))
        try assertSolid(raised, volume: 2)
        let scaled = try cube.applying(PolyEdit(kind: "transform", select: top, scale: V3(0.5, 1, 0.5)))
        try assertSolid(scaled, volume: 7 / 12)
        let turned = try cube.applying(PolyEdit(kind: "transform", rotation: V3(0, .pi / 4, 0)))
        XCTAssertEqual(turned.bounds.high.x, 0.5 * Float(2).squareRoot(), accuracy: 1e-5)
        let mirrored = try cube.applying(PolyEdit(kind: "transform", scale: V3(-1, 1, 1)))
        try assertSolid(mirrored, volume: 1)
        let bump = try plane.applying(PolyEdit(kind: "transform", select: .nearest(.vertex, to: .zero),
                                               offset: V3(0, 1, 0), radius: 1, falloff: "linear"))
        let heights = bump.positions.map(\.y)
        XCTAssertEqual(heights.max(), 1)
        XCTAssertEqual(heights.filter { $0 == 0.5 }.count, 4)
        XCTAssertEqual(heights.filter { $0 == 0 }.count, 25 - 5 - 4 + 0 * 1, "only vertices within 1 m move")
    }

    func testExtrudeRegionIndividualAndEdges() throws {
        let tall = try cube.applying(PolyEdit(kind: "extrude", select: top, amount: 1))
        try assertSolid(tall, volume: 2)
        XCTAssertEqual(tall.faceCount, 10)
        XCTAssertEqual(tall.bounds.high.y, 1.5)
        let sides = PolySelector(kind: "subtract", of: [.all(.face), top, .faces(facing: V3(0, -1, 0))])
        let region = try cube.applying(PolyEdit(kind: "extrude", select: sides, amount: 0.5))
        try assertSolid(region)
        let single = try cube.applying(PolyEdit(kind: "extrude", select: sides, amount: 0.5, mode: "individual"))
        try assertSolid(single, volume: 3)
        XCTAssertEqual(single.faceCount, 6 + 16)
        let lip = try plane.applying(PolyEdit(kind: "extrude", select: PolySelector(kind: "boundary"), offset: V3(0, -0.2, 0)))
        assertManifold(lip, closed: false, euler: 1)
        XCTAssertEqual(lip.faceCount, 16 + 16)
        XCTAssertThrowsError(try cube.applying(PolyEdit(kind: "extrude", select: .all(.edge), amount: 1)))
    }

    func testInsetKeepsVolumeAndCarvesWithDepth() throws {
        let inset = try cube.applying(PolyEdit(kind: "inset", select: top, amount: 0.1))
        try assertSolid(inset, volume: 1)
        XCTAssertEqual(inset.faceCount, 10)
        let inner = try inset.select(PolySelector(kind: "box", element: .face, low: V3(-0.3, 0.49, -0.3), high: V3(0.3, 0.51, 0.3)))
        XCTAssertEqual(inner.count, 1)
        XCTAssertEqual(inset.faceArea(inner.indices[0]), 0.64, accuracy: 1e-5)
        let uv = inner.indices[0]
        let uvs = inset.face(uv).map { inset.uvs[$0] }
        XCTAssertEqual(Set(uvs.map { ($0 * 10).rounded(.toNearestOrEven) }), Set([V2(1, 1), V2(9, 1), V2(9, 9), V2(1, 9)]))
        let pocket = try cube.applying(PolyEdit(kind: "inset", select: top, amount: 0.1, depth: -0.3))
        try assertSolid(pocket, volume: 1 - 0.3 * (0.64 + 1 + 0.8) / 3, accuracy: 1e-3)
        let both = PolySelector(kind: "union", of: [top, .faces(facing: V3(1, 0, 0))])
        try assertSolid(try cube.applying(PolyEdit(kind: "inset", select: both, amount: 0.1)), volume: 1)
        try assertSolid(try cube.applying(PolyEdit(kind: "inset", select: both, amount: 0.1, mode: "individual")), volume: 1)
    }

    func testBevelEdgesAndVertices() throws {
        let chamfer = try cube.applying(PolyEdit(kind: "bevel", select: .all(.edge), amount: 0.1))
        // Each corner box loses all but the tetrahedron beyond the cap plane x + y + z = 2d.
        try assertSolid(chamfer, volume: 1 - 12 * 0.005 * 0.8 - 8 * 0.001 * 5 / 6)
        XCTAssertEqual(chamfer.faceCount, 26)
        XCTAssertEqual(chamfer.vertexCount, 24)
        let rounded = try cube.applying(PolyEdit(kind: "bevel", select: .all(.edge), amount: 0.1, count: 4))
        try assertSolid(rounded)
        XCTAssertGreaterThan(rounded.volume, chamfer.volume)
        XCTAssertLessThan(rounded.volume, 1)
        let one = try cube.applying(PolyEdit(kind: "bevel", select: .nearest(.edge, to: V3(0.5, 0.5, 0)), amount: 0.2, count: 3))
        try assertSolid(one, volume: 1 - (0.04 - .pi * 0.01), accuracy: 2e-3)
        XCTAssertEqual(one.faceCount, 6 + 3 + 2, "two flat end caps close the fillet")
        XCTAssertThrowsError(try cube.applying(PolyEdit(kind: "bevel", select: .all(.edge), amount: 0.6))) {
            XCTAssertTrue("\($0)".contains("at most 0.5 m"), "\($0)")
        }
        let corner = try cube.applying(PolyEdit(kind: "bevel", select: .nearest(.vertex, to: V3(1, 1, 1)), amount: 0.3))
        try assertSolid(corner, volume: 1 - 0.027 / 6)
        XCTAssertEqual(corner.faceCount, 7)
        let roundCorner = try plane.applying(PolyEdit(kind: "bevel", select: .nearest(.vertex, to: V3(1, 0, 1)), amount: 0.2, count: 4))
        assertManifold(roundCorner, closed: false, euler: 1)
        XCTAssertEqual(roundCorner.vertexCount, 25 + 4)
        XCTAssertThrowsError(try plane.applying(PolyEdit(kind: "bevel", select: PolySelector(kind: "boundary"), amount: 0.1)))
    }

    func testLoopCutSlideAndEdgeSplits() throws {
        let seed = PolySelector.nearest(.edge, to: V3(0.5, 0, 0.5))
        let cut = try cube.applying(PolyEdit(kind: "loopCut", select: seed, count: 2))
        try assertSolid(cut, volume: 1)
        XCTAssertEqual(cut.faceCount, 6 + 8)
        XCTAssertEqual(Set(cut.positions.map { ($0.y * 300).rounded() }), Set([-150, -50, 50, 150]))
        let slid = try cube.applying(PolyEdit(kind: "loopCut", select: seed, amount: 0.5))
        XCTAssertEqual(Set(slid.positions.map(\.y)).count, 3)
        let loop = PolySelector(kind: "loop", of: [.nearest(.edge, to: V3(0, 0, 0.5))])
        let middle = try cube.applying(PolyEdit(kind: "loopCut", select: seed))
        let moved = try middle.applying(PolyEdit(kind: "edgeSlide", select: loop, amount: 0.5))
        try assertSolid(moved, volume: 1)
        XCTAssertEqual(Set(moved.positions.map { ($0.y * 100).rounded() }).count, 3)
        XCTAssertFalse(moved.positions.contains { $0.y == 0 })
        let split = try cube.applying(PolyEdit(kind: "subdivideEdges", select: .nearest(.edge, to: V3(0.5, 0.5, 0)), count: 3))
        try assertSolid(split, volume: 1)
        XCTAssertEqual(split.vertexCount, 11)
        XCTAssertEqual(split.faceCount, 6)
    }

    func testBisectKnifeAndFill() throws {
        let halves = try cube.applying(PolyEdit(kind: "bisect", normal: V3(0, 1, 0)))
        try assertSolid(halves, volume: 1)
        XCTAssertEqual(halves.faceCount, 10)
        let lower = try cube.applying(PolyEdit(kind: "bisect", point: V3(0, 0.25, 0), normal: V3(0, 1, 0), mode: "below", fill: true))
        try assertSolid(lower, volume: 0.75)
        let open = try cube.applying(PolyEdit(kind: "bisect", normal: V3(1, 1, 0), mode: "above"))
        assertManifold(open, closed: false, euler: 1)
        let knife = try cube.applying(PolyEdit(kind: "knife", select: top, normal: V3(1, 0, 0)))
        try assertSolid(knife, volume: 1)
        XCTAssertEqual(knife.faceCount, 7)
        let sphere = try PolyMesh(try ShapeRecipe(kind: "sphere", segments: 16).build())
        let dome = try sphere.applying(PolyEdit(kind: "bisect", normal: V3(0, 1, 0), mode: "above", fill: true))
        try assertSolid(dome)
        XCTAssertEqual(dome.volume, sphere.volume / 2, accuracy: 1e-4)
    }

    func testDeleteDissolveFillAndGridFill() throws {
        let box = try cube.applying(PolyEdit(kind: "delete", select: top))
        assertManifold(box, closed: false, euler: 1)
        try assertSolid(try box.applying(PolyEdit(kind: "fill")), volume: 1)
        let wedge = try cube.applying(PolyEdit(kind: "delete", select: .nearest(.vertex, to: V3(1, 1, 1))))
        assertManifold(wedge, closed: false)
        XCTAssertEqual(wedge.faceCount, 3)
        let merged = try plane.applying(PolyEdit(kind: "dissolve", select: .all(.face)))
        assertManifold(merged, closed: false, euler: 1)
        XCTAssertEqual(merged.faceCount, 1)
        XCTAssertEqual(merged.faceArea(0), 4, accuracy: 1e-5)
        let middle = try plane.applying(PolyEdit(kind: "dissolve", select: .nearest(.vertex, to: .zero)))
        XCTAssertEqual(middle.faceCount, 13)
        XCTAssertEqual(middle.vertexCount, 24)
        let edge = try plane.applying(PolyEdit(kind: "dissolve", select: .nearest(.edge, to: V3(0.25, 0, 0))))
        XCTAssertEqual(edge.faceCount, 15)
        let seam = try plane.applying(PolyEdit(kind: "dissolve", select: .nearest(.vertex, to: V3(1, 0, 0))))
        XCTAssertEqual(seam.vertexCount, 24)
        XCTAssertEqual(seam.faceCount, 15)
        let column = try plane.applying(PolyEdit(kind: "dissolve", select: PolySelector(kind: "box", element: .edge,
            low: V3(-0.1, -1, -1.1), high: V3(0.1, 1, 1.1))))
        XCTAssertEqual(column.faceCount, 12)
        let pierced = PolySelector(kind: "invert", of: [.nearest(.face, to: V3(0.25, 0, 0.25))])
        XCTAssertThrowsError(try plane.applying(PolyEdit(kind: "dissolve", select: pierced))) {
            XCTAssertTrue("\($0)".contains("hole"), "\($0)")
        }
    }

    func testGridFillAndBridge() throws {
        let window = try plane.applying(PolyEdit(kind: "delete", select: PolySelector(kind: "box", element: .face,
            low: V3(-0.6, -1, -0.6), high: V3(0.6, 1, 0.6))))
        let inner = PolySelector(kind: "box", element: .edge, low: V3(-0.6, -1, -0.6), high: V3(0.6, 1, 0.6))
        let patched = try window.applying(PolyEdit(kind: "gridFill", select: inner))
        assertManifold(patched, closed: false, euler: 1)
        XCTAssertEqual(patched.faceCount, 16)
        XCTAssertTrue(patched.positions.contains(.zero))
        let caps = try cube.applying(PolyEdit(kind: "delete", select: PolySelector(kind: "invert",
            of: [PolySelector(kind: "union", of: [top, .faces(facing: V3(0, -1, 0))])])))
        let bridged = try caps.applying(PolyEdit(kind: "bridge", select: PolySelector(kind: "boundary")))
        try assertSolid(bridged, volume: 1)
        XCTAssertEqual(bridged.faceCount, 6)
        let rows = try caps.applying(PolyEdit(kind: "bridge", select: PolySelector(kind: "boundary"), count: 3))
        try assertSolid(rows, volume: 1)
        XCTAssertEqual(rows.faceCount, 2 + 12)
        XCTAssertThrowsError(try cube.applying(PolyEdit(kind: "bridge", select: .all(.edge))))
    }

    func testMergeSplitRipAndFlip() throws {
        let pyramid = try cube.applying(PolyEdit(kind: "merge", select: top, mode: "center"))
        try assertSolid(pyramid, volume: 1 / 3)
        XCTAssertEqual(pyramid.faceCount, 5)
        let collapsed = try plane.applying(PolyEdit(kind: "merge", select: .nearest(.face, to: .zero), mode: "collapse"))
        assertManifold(collapsed, closed: false, euler: 1)
        XCTAssertEqual(collapsed.faceCount, 15)
        let lid = try cube.applying(PolyEdit(kind: "split", select: top))
        assertManifold(lid, closed: false, euler: 2)
        XCTAssertEqual(Set(lid.shells()).count, 2)
        let torn = try plane.applying(PolyEdit(kind: "rip", select: PolySelector(kind: "loop", of: [.nearest(.edge, to: V3(0.25, 0, 0))])))
        assertManifold(torn, closed: false)
        XCTAssertEqual(Set(torn.shells()).count, 2)
        let welded = try torn.applying(PolyEdit(kind: "merge", select: .all(.vertex)))
        XCTAssertEqual(welded.vertexCount, plane.vertexCount)
        let inside = try cube.applying(PolyEdit(kind: "flip"))
        XCTAssertEqual(inside.volume, -1, accuracy: 1e-5)
        try assertSolid(try inside.applying(PolyEdit(kind: "recalculateNormals")), volume: 1)
        XCTAssertEqual(try cube.applying(PolyEdit(kind: "recalculateNormals", mode: "inside")).volume, -1, accuracy: 1e-5)
        let one = try cube.applying(PolyEdit(kind: "flip", select: top))
        assertManifold(one, closed: false)
        XCTAssertEqual(try one.applying(PolyEdit(kind: "recalculateNormals")).volume, 1, accuracy: 1e-5)
    }

    func testTriangulateAndRecoverQuads() throws {
        let triangles = try cube.applying(PolyEdit(kind: "triangulate"))
        try assertSolid(triangles, volume: 1)
        XCTAssertEqual(triangles.faceCount, 12)
        let quads = try triangles.applying(PolyEdit(kind: "trisToQuads"))
        XCTAssertEqual(quads.faceCount, 6)
        try assertSolid(quads, volume: 1)
        let ngon = try plane.applying(PolyEdit(kind: "dissolve", select: .all(.face))).applying(PolyEdit(kind: "triangulate"))
        XCTAssertEqual(ngon.faceCount, 14)
    }

    func testMirrorArrayAndSolidify() throws {
        let half = try cube.applying(PolyEdit(kind: "bisect", normal: V3(1, 0, 0), mode: "above"))
        let whole = try half.applying(PolyEdit(kind: "mirror", axis: "x"))
        try assertSolid(whole, volume: 1)
        XCTAssertEqual(whole.vertexCount, 12)
        let strip = try plane.applying(PolyEdit(kind: "array", amount: 1e-4, count: 3, offset: V3(2, 0, 0)))
        assertManifold(strip, closed: false, euler: 1)
        XCTAssertEqual(strip.vertexCount, 25 * 3 - 10)
        let loose = try cube.applying(PolyEdit(kind: "array", count: 4, offset: V3(0, 2, 0)))
        try assertSolid(loose, volume: 4, euler: 8)
        let fan = try cube.applying(PolyEdit(kind: "array", count: 6, rotation: V3(0, .pi / 3, 0), pivot: V3(3, 0, 0)))
        XCTAssertEqual(Set(fan.shells()).count, 6)
        let slab = try plane.applying(PolyEdit(kind: "solidify", amount: 0.1))
        try assertSolid(slab, volume: 0.4)
        let shell = try cube.applying(PolyEdit(kind: "solidify", amount: 0.1))
        assertManifold(shell, closed: true, euler: 4)
        XCTAssertLessThan(shell.volume, 1)
    }

    func testAttributesAndStackErrors() throws {
        let creased = try cube.applying(PolyEdit(kind: "crease", select: .all(.edge), amount: 1))
        XCTAssertTrue(creased.creases.allSatisfy { $0 == 1 })
        let parted = try cube.applying(PolyEdit(kind: "part", select: top, part: 3))
        XCTAssertEqual(parted.parts.filter { $0 == 3 }.count, 1)
        let bevelled = try parted.applying(PolyEdit(kind: "bevel", select: .all(.edge), amount: 0.05))
        XCTAssertTrue(bevelled.parts.contains(3))
        XCTAssertThrowsError(try cube.applying([PolyEdit(kind: "extrude", select: top, amount: 1), PolyEdit(kind: "mirror")])) {
            XCTAssertTrue("\($0)".hasPrefix("Edit 1 (mirror)"), "\($0)")
        }
        for bad in [PolyEdit(kind: "explode"), PolyEdit(kind: "bevel", count: 99), PolyEdit(kind: "crease", amount: 2),
                    PolyEdit(kind: "merge", mode: "nearest"), PolyEdit(kind: "loopCut", amount: 1),
                    PolyEdit(kind: "transform", offset: V3(.infinity, 0, 0)), PolyEdit(kind: "bisect")] {
            XCTAssertThrowsError(try cube.applying(bad), bad.kind)
        }
        XCTAssertThrowsError(try JSONDecoder().decode(PolyEdit.self, from: Data(#"{"kind":"bevel","width":1}"#.utf8)))
        let edit = PolyEdit(kind: "bevel", select: .all(.edge), amount: 0.1, count: 2, profile: 0.7)
        XCTAssertEqual(try JSONDecoder().decode(PolyEdit.self, from: JSONEncoder().encode(edit)), edit)
    }

    func testEditsAreDeterministic() throws {
        let stack = [PolyEdit(kind: "inset", select: top, amount: 0.1), PolyEdit(kind: "extrude", select: top, amount: 0.3),
                     PolyEdit(kind: "bevel", select: PolySelector(kind: "sharp"), amount: 0.02, count: 2),
                     PolyEdit(kind: "subdivide", count: 1)]
        let a = try cube.applying(stack), b = try cube.applying(stack)
        XCTAssertEqual(a, b)
        XCTAssertEqual(try a.mesh().vertices.map(\.position), try b.mesh().vertices.map(\.position))
        // Coarse subdivided quads are far from planar, so either diagonal moves the volume a little.
        try assertSolid(a, rendering: 1e-2)
    }
}
