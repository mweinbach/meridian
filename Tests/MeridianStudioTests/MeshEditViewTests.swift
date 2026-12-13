#if os(macOS)
import Meridian
import XCTest
@testable import MeridianStudio

private func alpha(_ pixel: UInt32) -> Int { Int(pixel >> 24) }

final class MeshEditViewTests: XCTestCase {
    func testGizmoHandlesAreAFixedSizeAndHitByAxis() throws {
        for depth in [3.0, 30.0] {
            let view = ViewRays(camera: Camera(position: .zero, yaw: 0, pitch: 0), size: V2(1200, 800))
            let gizmo = try XCTUnwrap(MeshGizmo(pivot: D3(0, 0, -depth), frame: .identity, view: view))
            XCTAssertEqual(gizmo.center, V2(600, 400))
            let x = try XCTUnwrap(gizmo.tips[0]), y = try XCTUnwrap(gizmo.tips[1])
            XCTAssertEqual(x.x - 600, MeshGizmo.reach, accuracy: 0.5, "the handle keeps its size at \(depth) m")
            XCTAssertEqual(400 - y.y, MeshGizmo.reach, accuracy: 0.5)
            XCTAssertEqual(gizmo.hit(V2(603, 398)), .free)
            XCTAssertEqual(gizmo.hit(V2(640, 404)), .axis(0))
            XCTAssertEqual(gizmo.hit(V2(596, 350)), .axis(1))
            XCTAssertNil(gizmo.hit(V2(640, 360)))
            XCTAssertNil(gizmo.hit(V2(600 + MeshGizmo.reach + 20, 400)), "past the tip")
        }
        let behind = ViewRays(camera: Camera(position: .zero, yaw: 0, pitch: 0), size: V2(1200, 800))
        XCTAssertNil(MeshGizmo(pivot: D3(0, 0, 5), frame: .identity, view: behind))
    }

    @MainActor func testGizmoFollowsThePivotAndTheOrientationSetting() throws {
        let editor = try meshEditor(yaw: 0.5)
        editor.enterMeshEdit()
        let view = meshRays(editor)
        editor.tool = .move
        XCTAssertNil(editor.meshGizmo(view: view), "nothing selected, nothing to hold")
        try selectFaces(editor, facing: V3(0, 1, 0))
        editor.orientation = .world
        let world = try XCTUnwrap(editor.meshGizmo(view: view))
        XCTAssertEqual(world.center, try XCTUnwrap(view.project(D3(0, 1.5, -5))))
        XCTAssertEqual(try XCTUnwrap(world.tips[0]).y, world.center.y, accuracy: 0.01, "world X runs level on screen")
        editor.orientation = .local
        let local = try XCTUnwrap(editor.meshGizmo(view: view))
        XCTAssertNotEqual(try XCTUnwrap(local.tips[0]).y, local.center.y, "the turned object's X does not")
        XCTAssertTrue(editor.beginMeshOperation(.move, at: V2(600, 400)))
        XCTAssertNil(editor.meshGizmo(view: view), "a running tool hides the handle")
    }

    func testOverlayTintsSelectedFacesAndHidesTheFarSide() throws {
        let (geometry, projection, _) = try meshView(ShapeRecipe(kind: "box", radius: 0.5, height: 1), size: V2(400, 300))
        let mesh = geometry.mesh, w = projection.width
        let facing = try XCTUnwrap((0..<mesh.faceCount).first { mesh.faceNormal($0).z > 0.9 })
        var mask = [Bool](repeating: false, count: mesh.faceCount)
        let none = MeshOverlay.pixels(geometry, projection, selection: PolySelection(.face, mask), active: nil, look: .init(element: .face))
        mask[facing] = true
        let chosen = MeshOverlay.pixels(geometry, projection, selection: PolySelection(.face, mask), active: nil, look: .init(element: .face))
        // A point inside the front face, clear of its centre dot and its edges.
        let inside = 130 * w + 180
        XCTAssertEqual(alpha(none[inside]), 0)
        XCTAssertGreaterThan(alpha(chosen[inside]), 40)
        XCTAssertGreaterThan(chosen[inside] & 0xff, (chosen[inside] >> 16) & 0xff, "the tint is warm: more red than blue")
        XCTAssertEqual(alpha(chosen[5 * w + 5]), 0, "nothing is drawn off the mesh")
        XCTAssertGreaterThan(alpha(none[150 * w + 200]), 200, "the face's centre dot")

        // From the front the far corners are hidden; x-ray draws them dimmed.
        let vertices = PolySelection(.vertex, [Bool](repeating: false, count: mesh.vertexCount))
        let solid = MeshOverlay.pixels(geometry, projection, selection: vertices, active: nil, look: .init(element: .vertex))
        let xray = MeshOverlay.pixels(geometry, projection, selection: vertices, active: nil, look: .init(element: .vertex, xray: true))
        let far = try XCTUnwrap((0..<mesh.vertexCount).first { mesh.positions[$0] == V3(0.5, 0.5, -0.5) })
        let at = try XCTUnwrap(projection.point(far)), i = Int(at.y) * w + Int(at.x)
        XCTAssertEqual(alpha(solid[i]), 0)
        XCTAssertGreaterThan(alpha(xray[i]), 0)
        let near = try XCTUnwrap((0..<mesh.vertexCount).first { mesh.positions[$0] == V3(0.5, 0.5, 0.5) })
        let front = try XCTUnwrap(projection.point(near))
        XCTAssertLessThan(alpha(xray[i]), alpha(xray[Int(front.y) * w + Int(front.x)]), "hidden elements show through fainter than visible ones")
        XCTAssertGreaterThan(xray.filter { $0 != 0 }.count, solid.filter { $0 != 0 }.count)

        let image = try XCTUnwrap(MeshOverlay.image(chosen, width: w, height: projection.height))
        XCTAssertEqual([image.width, image.height], [400, 300])
        XCTAssertNil(MeshOverlay.image(chosen, width: w + 1, height: projection.height))
    }

    func testSharpCreaseAndSelectedEdgesHaveTheirOwnColours() throws {
        let plain = try ShapeRecipe(kind: "box", radius: 0.5, height: 1).polygons()
        let top = PolySelector(kind: "nearest", element: .edge, point: V3(0, 0.5, 0.5))
        let mesh = try plain.applying([PolyEdit(kind: "sharp", select: PolySelector(kind: "all", element: .edge), mode: "clear"),
                                       PolyEdit(kind: "crease", select: top, amount: 1),
                                       PolyEdit(kind: "sharp", select: PolySelector(kind: "nearest", element: .edge, point: V3(0, -0.5, 0.5)), mode: "mark")])
        let geometry = MeshGeometry(mesh)
        let projection = MeshProjection(geometry, pose: Pose(position: .zero, rotation: .identity, scale: D3(repeating: 1)),
                                        camera: Camera(position: D3(0, 0, 4), yaw: 0, pitch: 0), size: V2(400, 300), scale: 1)
        var mask = [Bool](repeating: false, count: mesh.edgeCount)
        mask[try XCTUnwrap(mesh.select(PolySelector(kind: "nearest", element: .edge, point: V3(-0.5, 0, 0.5))).indices.first)] = true
        let pixels = MeshOverlay.pixels(geometry, projection, selection: PolySelection(.edge, mask), active: nil, look: .init(element: .edge))
        func colour(at local: V3) throws -> (r: UInt32, g: UInt32, b: UInt32) {
            let p = projection.project(V3(local.x, local.y, 4 - local.z))
            let pixel = pixels[Int(p.y) * projection.width + Int(p.x)]
            return (pixel & 0xff, (pixel >> 8) & 0xff, (pixel >> 16) & 0xff)
        }
        let crease = try colour(at: V3(0.2, 0.5, 0.5)), sharp = try colour(at: V3(0.2, -0.5, 0.5))
        let wire = try colour(at: V3(0.5, 0.2, 0.5)), chosen = try colour(at: V3(-0.5, 0.2, 0.5))
        XCTAssertTrue(crease.r > crease.g && crease.b > crease.g, "crease is pink: \(crease)")
        XCTAssertTrue(sharp.b > sharp.r && sharp.g > sharp.r, "sharp is cyan: \(sharp)")
        XCTAssertTrue(chosen.r > chosen.g && chosen.g > chosen.b, "selected is gold: \(chosen)")
        XCTAssertTrue(abs(Int(wire.r) - Int(wire.b)) < 40, "plain wire is neutral: \(wire)")
    }

    func testCrowdedWireThinsOutSoADenseMeshIsNotASolidSheet() throws {
        let camera = Camera(position: D3(0, 6, 0), yaw: 0, pitch: -.pi / 2 + 0.001)
        func coverage(_ segments: Int) throws -> Double {
            let (geometry, projection, _) = try meshView(ShapeRecipe(kind: "plane", radius: 2, height: 4, segments: segments), size: V2(400, 300), camera: camera)
            let none = PolySelection(.edge, [Bool](repeating: false, count: geometry.mesh.edgeCount))
            let pixels = MeshOverlay.pixels(geometry, projection, selection: none, active: nil, look: .init(element: .edge))
            let covered = (0..<pixels.count).filter { projection.faces[$0] >= 0 }
            XCTAssertGreaterThan(covered.count, 10_000, "the plane is in view")
            return covered.reduce(0.0) { $0 + Double(alpha(pixels[$1])) / 255 } / Double(covered.count)
        }
        let coarse = try coverage(8), dense = try coverage(200)
        XCTAssertGreaterThan(coarse, 0.01)
        XCTAssertLessThan(dense, 0.35, "edges about a pixel apart fade instead of filling the surface")
    }

    func testEveryEditKindDescribesItsValuesAndFieldsStayInRange() throws {
        let fieldless: Set<String> = ["delete", "dissolve", "fill", "split", "rip", "flip", "triangulate"]
        for kind in PolyEdit.kinds {
            let fields = PolyEdit(kind: kind).fields
            XCTAssertNotNil(PolyEdit.titles[kind], kind)
            // The modifier kinds are named in the stack but have no adjust fields in Studio yet.
            if PolyEdit.modifierKinds.contains(kind) { continue }
            XCTAssertEqual(fields.isEmpty, fieldless.contains(kind), kind)
            XCTAssertEqual(Set(fields.map(\.id)).count, fields.count, "\(kind) repeats a label")
        }
        func set(_ edit: inout PolyEdit, _ label: String, number: Double? = nil, whole: Int? = nil, choice: String? = nil) throws {
            let field = try XCTUnwrap(edit.fields.first { $0.id == label }, "\(edit.kind) has no \(label)")
            switch field.control {
            case .number(_, let write): write(&edit, try XCTUnwrap(number))
            case .integer(_, _, let write): write(&edit, try XCTUnwrap(whole))
            case .choice(let options, _, let write):
                XCTAssertTrue(options.contains(try XCTUnwrap(choice)))
                write(&edit, choice!)
            default: XCTFail("unexpected control")
            }
        }
        var bevel = PolyEdit(kind: "bevel")
        try set(&bevel, "Segments", whole: 40)
        try set(&bevel, "Profile", number: 3)
        try set(&bevel, "Width · m", number: -1)
        XCTAssertEqual([bevel.count, 16], [16, 16])
        XCTAssertEqual(bevel.profile, 1)
        XCTAssertEqual(bevel.amount, 0)
        XCTAssertNoThrow(try bevel.validate())
        var cut = PolyEdit(kind: "loopCut")
        try set(&cut, "Slide", number: 1)
        XCTAssertNoThrow(try cut.validate(), "the core wants a slide strictly inside −1…1")
        var smooth = PolyEdit(kind: "autoSmooth", angle: 0.5)
        try set(&smooth, "Angle · °", number: 45)
        XCTAssertEqual(try XCTUnwrap(smooth.angle), .pi / 4, accuracy: 1e-6)
        var move = PolyEdit(kind: "transform", offset: V3(1, 0, 0))
        XCTAssertFalse(move.fields.contains { $0.id == "Falloff" })
        try set(&move, "Falloff radius · m", number: 2)
        try set(&move, "Falloff", choice: "linear")
        XCTAssertEqual(move.radius, 2)
        try set(&move, "Falloff radius · m", number: 0)
        XCTAssertNil(move.radius)
        XCTAssertNil(move.falloff, "no radius, no falloff: the core rejects a zero radius")
        XCTAssertNoThrow(try move.validate())
        var merge = PolyEdit(kind: "merge", mode: "center")
        XCTAssertEqual(merge.fields.map(\.id), ["Weld"])
        try set(&merge, "Weld", choice: "distance")
        XCTAssertEqual(merge.fields.map(\.id), ["Weld", "Distance · m"])
    }
}
#endif
