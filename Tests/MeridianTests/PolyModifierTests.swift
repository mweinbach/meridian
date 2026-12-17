import XCTest
@testable import Meridian

final class PolyModifierTests: XCTestCase {
    private let cube = try! ShapeRecipe(kind: "box", radius: 0.5, height: 1).polygons()

    private func edit(_ kind: String, _ configure: (inout PolyEdit) -> Void) -> PolyEdit {
        var edit = PolyEdit(kind: kind)
        configure(&edit)
        return edit
    }

    func testDecimateKeepsPartsAndRecoversFlatPolygons() throws {
        let sphere = try ShapeRecipe(kind: "sphere", radius: 1, segments: 48).polygons()
        let halves = try sphere.applying(PolyEdit(kind: "part", select: PolySelector(kind: "box", element: .face, low: V3(0, -2, -2), high: V3(2, 2, 2)), part: 2))
        let reduced = try halves.applying(edit("decimate") { $0.modifier.ratio = 0.25 })
        assertManifold(reduced, closed: true, euler: 2)
        XCTAssertLessThanOrEqual(reduced.triangleCount, halves.triangleCount / 4 + 8)
        XCTAssertEqual(Set(reduced.parts), [0, 2])
        XCTAssertEqual(reduced.volume, halves.volume, accuracy: 0.05)
        // A box cannot lose a triangle, and comes back as six quads.
        let box = try cube.applying(edit("decimate") { $0.count = 4 })
        XCTAssertEqual(box.faceCount, 6)
        XCTAssertEqual(box.volume, 1, accuracy: 1e-6)
        XCTAssertThrowsError(try cube.applying(edit("decimate") { _ in }))
        XCTAssertThrowsError(try cube.applying(edit("decimate") { $0.modifier.ratio = 1.5 }))
    }

    func testRepairWeldsFillsAndMendsASourceFirst() throws {
        let open = try cube.applying(PolyEdit(kind: "delete", select: .faces(facing: V3(0, 1, 0))))
        XCTAssertFalse(open.isClosed)
        let closed = try open.applying(PolyEdit(kind: "repair"))
        assertManifold(closed, closed: true, euler: 2)
        XCTAssertEqual(closed.volume, 1, accuracy: 1e-6)
        XCTAssertFalse(try open.applying(edit("repair") { $0.count = 3 }).isClosed, "a square hole has four edges")
        // A tetrahedron with a missing, a flipped and a repeated face welds only after repair.
        let p: [V3] = [V3(0, 0, 0), V3(1, 0, 0), V3(0, 1, 0), V3(0, 0, 1)]
        let soup = Mesh(vertices: p.map { Vertex(position: $0, normal: V3(0, 1, 0), uv: .zero) }, indices: [0, 2, 1, 0, 3, 1, 0, 3, 2, 0, 2, 1])
        XCTAssertThrowsError(try ShapeRecipe(kind: "mesh", source: "scan").polygons(source: soup))
        let mended = try ShapeRecipe(kind: "mesh", edits: [PolyEdit(kind: "repair")], source: "scan").polygons(source: soup)
        assertManifold(mended, closed: true, euler: 2)
        XCTAssertEqual(mended.volume, 1.0 / 6, accuracy: 1e-6)
    }

    func testUnwrapWithSeamSelectionKeepsPolygons() throws {
        let seams = PolySelector(kind: "union", of: [
            PolySelector(kind: "box", element: .edge, low: V3(-1, 0.49, -1), high: V3(1, 0.51, 1)),
            PolySelector(kind: "box", element: .edge, low: V3(-0.51, -1, -0.51), high: V3(-0.49, 1, -0.49)),
        ])
        let laid = try cube.applying(edit("unwrap") { $0.mode = "seams"; $0.select = seams })
        XCTAssertEqual(laid.faceCount, 6, "every quad stays a quad")
        XCTAssertEqual(laid.positions, cube.positions)
        XCTAssertTrue(laid.uvs.allSatisfy { (0...1).contains($0.x) && (0...1).contains($0.y) })
        let mesh = try laid.mesh()
        let metrics = try mesh.unwrapMetrics(resolution: 1024)
        XCTAssertEqual(metrics.overlap, 0, accuracy: 1e-6)
        let pairs = try cube.applying(edit("unwrap") { $0.mode = "seams"; $0.modifier.seams = [[0, 1]] })
        XCTAssertEqual(pairs.positions, cube.positions)
        XCTAssertThrowsError(try cube.applying(edit("unwrap") { $0.modifier.seams = [[0, 99]] }))
        XCTAssertThrowsError(try cube.applying(edit("unwrap") { $0.modifier.resolution = 8 }))
    }

    func testLimitedDissolveMergesCoplanarFacesAndStraightPoints() throws {
        let grid = try ShapeRecipe(kind: "plane", radius: 1, height: 2, segments: 4).polygons()
        let merged = try grid.applying(PolyEdit(kind: "limitedDissolve"))
        XCTAssertEqual(merged.faceCount, 1)
        XCTAssertEqual(merged.vertexCount, 4)
        let beveled = try cube.applying(PolyEdit(kind: "subdivideEdges", count: 2)).applying(PolyEdit(kind: "triangulate"))
        let clean = try beveled.applying(PolyEdit(kind: "limitedDissolve"))
        XCTAssertEqual(clean.faceCount, 6)
        XCTAssertEqual(clean.vertexCount, 8)
        let sphere = try ShapeRecipe(kind: "sphere", radius: 1, segments: 16).polygons()
        XCTAssertEqual(try sphere.applying(PolyEdit(kind: "limitedDissolve")).faceCount, sphere.faceCount, "curved faces stay apart")
    }

    func testSpinAndExtrudeAlongPath() throws {
        // A square profile off the axis spun a full turn is a closed square torus.
        let profile = try PolyMesh(positions: [V3(1, 0, 0), V3(1.5, 0, 0), V3(1.5, 0.5, 0), V3(1, 0.5, 0)], faces: [[0, 1, 2, 3]])
        let ring = try profile.applying(edit("spin") { $0.count = 32 })
        assertManifold(ring, closed: true, euler: 0)
        XCTAssertEqual(ring.faceCount, 128)
        // Every wall is a flat quad, so the volume is the 32-gon annulus times the profile height.
        XCTAssertEqual(ring.volume, 16 * sinf(2 * .pi / 32) * (1.5 * 1.5 - 1) * 0.5, accuracy: 1e-4)
        XCTAssertEqual(ring, try profile.applying(edit("spin") { $0.count = 32 }))
        // Half a turn of a cube's top face is a bent handle with its cap at the far end.
        let handle = try cube.applying(edit("spin") { $0.select = .faces(facing: V3(0, 1, 0)); $0.pivot = V3(1, 0.5, 0); $0.normal = V3(0, 0, 1); $0.count = 8; $0.modifier.sweep = -.pi })
        assertManifold(handle, closed: true, euler: 2)
        XCTAssertEqual(handle.faceCount, 6 + 8 * 4)
        XCTAssertEqual(handle.bounds.low.y, -0.5, accuracy: 1e-5)
        XCTAssertEqual(handle.bounds.high.x, 2.5, accuracy: 1e-4)
        XCTAssertEqual(handle.bounds.high.y, 2, accuracy: 1e-4)
        XCTAssertGreaterThan(handle.volume, 1)
        // Open edges spun about an axis through two of their points make a surface of revolution.
        let strip = try PolyMesh(positions: [V3(0, 0, 0), V3(1, 0, 0), V3(1, 0, 1), V3(0, 0, 1)], faces: [[0, 1, 2, 3]])
        let swept = try strip.applying(edit("spin") { $0.select = PolySelector(kind: "box", element: .edge, low: V3(0.9, -1, -1), high: V3(1.1, 1, 2)); $0.normal = V3(0, 0, 1); $0.count = 4; $0.modifier.sweep = .pi / 2 })
        assertManifold(swept, closed: false)
        XCTAssertEqual(swept.faceCount, 5)
        XCTAssertThrowsError(try cube.applying(edit("spin") { $0.select = .faces(facing: V3(0, 1, 0)) })) { error in
            XCTAssertTrue("\(error)".contains("full spin"), "\(error)")
        }
        // A pipe: extrude the top face along an L-shaped path with a quarter twist and a taper.
        let path = [V3(0, 0, 0), V3(0, 1, 0), V3(0, 2, 0), V3(1, 3, 0), V3(2, 3, 0)]
        let pipe = try cube.applying(edit("extrudeAlong") { $0.select = .faces(facing: V3(0, 1, 0)); $0.modifier.path = path; $0.amount = 0.5 })
        assertManifold(pipe, closed: true, euler: 2)
        XCTAssertEqual(pipe.faceCount, 6 + 4 * 4)
        let cap = try XCTUnwrap(pipe.select(.faces(facing: V3(1, 0, 0))).indices.max { pipe.faceCenter($0).x < pipe.faceCenter($1).x })
        XCTAssertEqual(pipe.faceCenter(cap).x, 2, accuracy: 1e-4)
        XCTAssertEqual(pipe.faceCenter(cap).y, 3.5, accuracy: 1e-4)
        XCTAssertEqual(pipe.faceArea(cap), 0.25, accuracy: 1e-4, "half the width each way")
        XCTAssertThrowsError(try cube.applying(edit("extrudeAlong") { $0.modifier.path = [.zero, .zero] }))
    }

    func testDeformBendTwistTaper() throws {
        let bar = try ShapeRecipe(kind: "box", radius: 0.1, height: 2, edits: [PolyEdit(kind: "loopCut", select: .nearest(.edge, to: V3(0.1, 0, 0.1)), count: 15)]).polygons()
        let bent = try bar.applying(edit("deform") { $0.mode = "bend"; $0.axis = "y"; $0.normal = V3(1, 0, 0); $0.modifier.sweep = .pi; $0.pivot = .zero })
        assertManifold(bent, closed: true, euler: 2)
        // Half a circle of length 2 has diameter 4/π, so the far end comes back down beside the start.
        XCTAssertEqual(bent.bounds.high.x, 4 / .pi + 0.1, accuracy: 0.01)
        XCTAssertEqual(bent.volume, bar.volume, accuracy: 0.002)
        let twisted = try bar.applying(edit("deform") { $0.mode = "twist"; $0.axis = "y"; $0.modifier.sweep = .pi / 2 })
        // Each twisted side quad bulges out along its diagonal: about 3% over 16 rings of 5.6°.
        XCTAssertEqual(twisted.volume, bar.volume * 1.031, accuracy: 0.0005)
        let top = twisted.positions.filter { $0.y > 0.999 }
        XCTAssertTrue(top.allSatisfy { abs(abs($0.x) - 0.1) < 1e-5 && abs(abs($0.z) - 0.1) < 1e-5 })
        let tapered = try bar.applying(edit("deform") { $0.mode = "taper"; $0.axis = "y"; $0.amount = 0.5 })
        XCTAssertEqual(tapered.positions.filter { $0.y > 0.999 }.map { abs($0.x) }.max()!, 0.05, accuracy: 1e-6)
        XCTAssertThrowsError(try bar.applying(edit("deform") { $0.mode = "bend"; $0.axis = "y" }))
        XCTAssertThrowsError(try bar.applying(edit("deform") { $0.mode = "squash"; $0.axis = "y"; $0.modifier.sweep = 1 }))
    }

    func testDisplaceByNoiseAndTexture() throws {
        let sphere = try ShapeRecipe(kind: "sphere", radius: 1, segments: 32).polygons()
        let rough = try sphere.applying(edit("displace") { $0.mode = "noise"; $0.amount = 0.1; $0.modifier.size = 0.3; $0.modifier.seed = 7 })
        XCTAssertEqual(rough.faceCount, sphere.faceCount)
        let radii = rough.positions.map(length)
        XCTAssertGreaterThan(radii.max()! - radii.min()!, 0.02)
        XCTAssertLessThanOrEqual(radii.max()!, 1.1 + 1e-5)
        XCTAssertEqual(rough, try sphere.applying(edit("displace") { $0.mode = "noise"; $0.amount = 0.1; $0.modifier.size = 0.3; $0.modifier.seed = 7 }))
        XCTAssertNotEqual(rough, try sphere.applying(edit("displace") { $0.mode = "noise"; $0.amount = 0.1; $0.modifier.size = 0.3; $0.modifier.seed = 8 }))
        // A white map lifts every vertex by half the amount; black lowers it.
        let white = try Texture2D(width: 2, height: 2, pixels: [V4](repeating: V4(1, 1, 1, 1), count: 4))
        let plane = try ShapeRecipe(kind: "plane", radius: 1, height: 2, segments: 4).polygons()
        var lift = edit("displace") { $0.mode = "texture"; $0.amount = 0.2 }
        lift.modifier.texture = "white"
        let raised = try plane.applying(lift, inputs: PolyModifierInputs(textures: ["white": white]))
        XCTAssertTrue(raised.positions.allSatisfy { abs($0.y - 0.1) < 1e-6 })
        XCTAssertThrowsError(try plane.applying(lift)) { XCTAssertTrue("\($0)".contains("white"), "\($0)") }
        XCTAssertThrowsError(try plane.applying(edit("displace") { $0.mode = "texture"; $0.amount = 1 }))
    }

    func testMirrorClipArrayStepsAndSolidifyOptions() throws {
        // The cube straddles x = 0.2: clipping cuts it there, and the mirror welds on the plane.
        let clipped = try cube.applying(edit("mirror") { $0.axis = "x"; $0.point = V3(0.2, 0, 0); $0.modifier.clip = true })
        assertManifold(clipped, closed: true, euler: 2)
        XCTAssertEqual(clipped.volume, 0.7 * 2, accuracy: 1e-5)
        XCTAssertEqual(clipped.bounds.high.x, 0.9, accuracy: 1e-5)
        let wheel = try cube.applying(edit("array") { $0.mode = "radial"; $0.count = 6; $0.pivot = V3(3, 0, 0) })
        XCTAssertEqual(wheel.faceCount, 36)
        XCTAssertEqual(wheel.bounds.high.x, 6.5, accuracy: 1e-4)
        let shrinking = try cube.applying(edit("array") { $0.count = 3; $0.offset = V3(1.5, 0, 0); $0.scale = V3(repeating: 0.5) })
        XCTAssertEqual(shrinking.volume, 1 + 0.125 + 0.125 * 0.125, accuracy: 1e-5)
        XCTAssertThrowsError(try cube.applying(edit("array") { $0.count = 3; $0.scale = V3(0, 1, 1) }))
        let sheet = try ShapeRecipe(kind: "plane", radius: 1, height: 2, segments: 4).polygons()
        let outward = try sheet.applying(edit("solidify") { $0.amount = 0.2; $0.modifier.side = 1 })
        XCTAssertEqual(outward.bounds.high.y, 0.2, accuracy: 1e-6)
        XCTAssertEqual(outward.bounds.low.y, 0, accuracy: 1e-6)
        let centered = try sheet.applying(edit("solidify") { $0.amount = 0.2; $0.modifier.side = 0 })
        XCTAssertEqual(centered.bounds.low.y, -0.1, accuracy: 1e-6)
        let shells = try sheet.applying(edit("solidify") { $0.amount = 0.2; $0.modifier.rim = false })
        XCTAssertEqual(Set(shells.shells()).count, 2)
        let even = try cube.applying(edit("solidify") { $0.amount = 0.1; $0.modifier.even = true })
        XCTAssertEqual(even.bounds.low.x, -0.5, accuracy: 1e-6)
        let corner = even.positions.filter { $0.x > 0.3 && $0.y > 0.3 && $0.z > 0.3 && $0.x < 0.45 }
        XCTAssertEqual(corner.first?.x ?? 0, 0.4, accuracy: 1e-5, "each face plane moves the full thickness")
        XCTAssertThrowsError(try cube.applying(edit("bevel") { $0.modifier.clip = true })) { XCTAssertTrue("\($0)".contains("clip"), "\($0)") }
    }

    func testEditsRoundTripAndStayAbsentWhenUnused() throws {
        var boolean = PolyEdit(kind: "boolean", offset: V3(0, 1, 0), mode: "union")
        boolean.modifier.operand = "Cutter"
        boolean.modifier.operandPart = .name("Brass")
        let edits = [boolean, edit("array") { $0.mode = "radial"; $0.count = 4 }, PolyEdit(kind: "bevel", amount: 0.1)]
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let data = try encoder.encode(edits)
        XCTAssertEqual(try JSONDecoder().decode([PolyEdit].self, from: data), edits)
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(text.contains(#""operandPart":"Brass""#), text)
        XCTAssertTrue(text.hasSuffix(#"{"amount":0.1,"kind":"bevel"}]"#), text)
        XCTAssertThrowsError(try JSONDecoder().decode(PolyEdit.self, from: Data(#"{"kind":"boolean","operant":"x"}"#.utf8)))
        let recipe = ShapeRecipe(kind: "box")
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(recipe), as: UTF8.self).contains("sourcePart"))
    }
}
