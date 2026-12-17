#if os(macOS)
import Meridian
import XCTest
@testable import MeridianStudio

final class SnappingTests: XCTestCase {
    private let view = ViewRays(camera: Camera(position: D3(0, 0, 10)), size: V2(1000, 1000))

    /// A unit cube centered at the origin, in world space.
    private var cube: SnapScene.Shape {
        let mesh = try! ShapeRecipe(kind: "box", radius: 0.5, height: 1).build()
        return SnapScene.Shape(id: "box", points: mesh.vertices.map { D3($0.position) }, triangles: mesh.indices,
                               low: D3(repeating: -0.5), high: D3(repeating: 0.5))
    }

    func testIncrementsRoundInTheTransformFrame() {
        XCTAssertEqual(Increment.round(0.62, step: 0.25), 0.5)
        XCTAssertEqual(Increment.round(-0.12, step: 0.25), 0, accuracy: 1e-12)
        XCTAssertEqual(Increment.round(0.62, step: 0), 0.62)
        let turned = Mat3(pitch: 0, yaw: .pi / 2, roll: 0)
        let offset = Increment.round(turned(D3(0.6, 0, 1.4)), step: 0.5, frame: turned)
        let local = turned.transposed(offset)
        XCTAssertEqual(local.x, 0.5, accuracy: 1e-9)
        XCTAssertEqual(local.z, 1.5, accuracy: 1e-9)
        XCTAssertEqual(SnapScene.grid(D3(1.26, -0.74, 3.5), step: 0.5), D3(1.5, -0.5, 3.5))
        XCTAssertEqual(SnapScene.boundsPoints(low: .zero, high: D3(2, 2, 2)).count, 15)
    }

    func testVertexEdgeAndBoundsWinInsideTheRadius() throws {
        let scene = SnapScene(shapes: [cube])
        var settings = SnapSettings()
        let corner = try XCTUnwrap(view.project(D3(0.5, 0.5, 0.5)))
        settings.targets = [.vertex]
        XCTAssertEqual(scene.query(corner + V2(3, -2), view: view, settings: settings, plane: (.zero, D3(0, 1, 0))),
                       SnapHit(kind: .vertex, point: D3(0.5, 0.5, 0.5)))
        settings.targets = [.edge]
        let middle = try XCTUnwrap(view.project(D3(0.5, 0, 0.5)))
        let edge = try XCTUnwrap(scene.query(middle, view: view, settings: settings, plane: (.zero, D3(0, 1, 0))))
        XCTAssertEqual(edge.kind, .edge)
        XCTAssertEqual(edge.point.x, 0.5, accuracy: 1e-6)
        settings.targets = [.bounds]
        let face = try XCTUnwrap(view.project(D3(0, 0.5, 0.5)))
        XCTAssertEqual(scene.query(face, view: view, settings: settings, plane: (.zero, D3(0, 1, 0)))?.point, D3(0, 0.5, 0),
                       "The nearest of the corners, face centers and center")
        settings.targets = [.vertex]
        XCTAssertNil(scene.query(V2(10, 10), view: view, settings: settings, plane: (.zero, D3(0, 1, 0))))
    }

    func testFacesTerrainAndGridAreFallbacks() throws {
        var scene = SnapScene(shapes: [cube], terrain: { _ in D3(7, -1, 0) })
        var settings = SnapSettings()
        settings.targets = [.face, .terrain, .grid]
        let hit = try XCTUnwrap(scene.query(V2(510, 500), view: view, settings: settings, plane: (.zero, D3(0, 1, 0))))
        XCTAssertEqual(hit.kind, .face)
        XCTAssertEqual(hit.point.z, 0.5, accuracy: 1e-9)
        XCTAssertEqual(hit.normal, D3(0, 0, 1))
        XCTAssertEqual(scene.query(V2(50, 900), view: view, settings: settings, plane: (.zero, D3(0, 0, 1)))?.kind, .terrain)
        scene.terrain = nil
        settings.grid = 1
        let grid = try XCTUnwrap(scene.query(V2(800, 900), view: view, settings: settings, plane: (.zero, D3(0, 0, 1))))
        XCTAssertEqual(grid.kind, .grid)
        XCTAssertEqual(grid.point, SnapScene.grid(grid.point, step: 1))
        let below = try XCTUnwrap(scene.raycast(D3(0, -1, 0), from: D3(0.1, 5, 0.1)))
        XCTAssertEqual(below.point.y, 0.5, accuracy: 1e-9)
        XCTAssertEqual(below.normal, D3(0, 1, 0))
    }

    func testAlignToNormalTurnsLocalUpOntoTheSurface() {
        let pose = Pose(position: .zero, rotation: Mat3(pitch: 0, yaw: 0.6, roll: 0), scale: D3(repeating: 1))
        let normal = D3(1, 1, 0) / 2.squareRoot()
        let aligned = pose.aligned(to: normal)
        XCTAssertLessThan(((aligned.rotation.y - normal) * (aligned.rotation.y - normal)).sum(), 1e-12)
        let flipped = pose.aligned(to: D3(0, -1, 0)).rotation.y
        XCTAssertEqual(flipped.y, -1, accuracy: 1e-9)
    }

    @MainActor func testMoveSnapsToAnotherObjectsVertexAndAlignsToFaces() throws {
        let editor = try stagedEditor()
        editor.game.camera = Camera(position: D3(0, 1, 5))
        let view = ViewRays(camera: editor.game.camera, size: V2(800, 600))
        editor.setSelection([.entity("b")])
        editor.snapping.targets = [.vertex]
        XCTAssertTrue(editor.beginTransform(.move))
        let corner = D3(2.5, 1.5, -4.5)
        let target = try XCTUnwrap(view.project(corner))
        let start = try XCTUnwrap(view.project(D3(0, 1, -5)))
        editor.drive(from: start, to: target + V2(2, 1), view: view)
        XCTAssertEqual(editor.snapIndicator?.kind, .vertex)
        XCTAssertEqual(editor.game.entities["b"]?.position, corner, "c's corner, never b's own geometry")
        editor.transformKey("x", shift: false)
        editor.drive(from: start, to: target + V2(2, 1), view: view)
        XCTAssertEqual(editor.game.entities["b"]?.position, D3(2.5, 1, -5))
        editor.confirmTransform()
        XCTAssertNil(editor.snapIndicator)
        editor.snapping.targets = [.face]
        editor.snapping.alignToNormal = true
        editor.setSelection([.entity("a")])
        XCTAssertTrue(editor.beginTransform(.move))
        let front = try XCTUnwrap(view.project(D3(2, 1.2, -4.5)))
        editor.drive(from: start, to: front, view: view)
        XCTAssertEqual(editor.snapIndicator?.kind, .face)
        let placed = try XCTUnwrap(editor.game.entities["a"])
        XCTAssertEqual(placed.position.z, -4.5, accuracy: 1e-6)
        XCTAssertEqual(placed.pitch ?? 0, .pi / 2, accuracy: 1e-4, "+Y now faces the camera along +Z")
        editor.cancelTransform()
    }
}
#endif
