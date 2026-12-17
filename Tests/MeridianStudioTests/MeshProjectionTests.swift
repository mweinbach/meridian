#if os(macOS)
import Meridian
import XCTest
@testable import MeridianStudio

/// A camera on +Z looking at the origin down -Z, and a mesh posed at the origin.
func meshView(_ recipe: ShapeRecipe, distance: Double = 4, size: V2 = V2(400, 300), scale: Float = 1,
              pose: Pose = Pose(position: .zero, rotation: .identity, scale: D3(repeating: 1)),
              camera: Camera? = nil) throws -> (MeshGeometry, MeshProjection, Camera) {
    let geometry = MeshGeometry(try recipe.polygons())
    let camera = camera ?? Camera(position: D3(0, 0, distance), yaw: 0, pitch: 0)
    return (geometry, MeshProjection(geometry, pose: pose, camera: camera, size: size, scale: scale), camera)
}

final class MeshProjectionTests: XCTestCase {
    func testBufferAgreesWithRayCastingAcrossTheView() throws {
        var camera = Camera(position: D3(2.2, 1.6, 3.1), yaw: -0.62, pitch: -0.38)
        camera.fovY = 0.9
        var pose = Pose(position: D3(0.2, -0.1, 0.3), rotation: Mat3(pitch: 0.3, yaw: 0.5, roll: -0.2), scale: D3(1.4, 0.8, 1.1))
        for kind in ["box", "torus", "cylinder"] {
            let (geometry, projection, _) = try meshView(ShapeRecipe(kind: kind, segments: 16), size: V2(320, 240), pose: pose, camera: camera)
            let rays = ViewRays(camera: camera, size: V2(320, 240))
            var compared = 0, differed = 0
            for y in stride(from: 6, to: 240, by: 9) {
                for x in stride(from: 5, to: 320, by: 11) {
                    let p = V2(Float(x) + 0.5, Float(y) + 0.5)
                    // The same ray in the mesh's own space.
                    let direction = pose.rotation.transposed(rays.ray(p)) / pose.scale
                    let origin = pose.rotation.transposed(camera.position - pose.position) / pose.scale
                    let exact = geometry.mesh.pick(from: V3(origin), along: V3(direction), in: geometry.triangles)?.face
                    compared += 1
                    if projection.face(at: p) != exact { differed += 1 }
                }
            }
            // Only pixels that straddle a silhouette or a shared edge may disagree.
            XCTAssertLessThan(differed * 25, compared, "\(kind): \(differed) of \(compared) pixels differ")
            pose.position.x -= 0.1
        }
    }

    func testOcclusionHidesTheFarSideUnlessXRay() throws {
        let (geometry, projection, _) = try meshView(ShapeRecipe(kind: "box"))
        let mesh = geometry.mesh
        // Looking down -Z from +Z: the four +Z corners show, the four -Z corners sit behind the front face.
        for v in 0..<mesh.vertexCount { XCTAssertEqual(projection.vertexVisible(v), mesh.positions[v].z > 0, "vertex \(v)") }
        let center = V2(200, 150)
        let front = try XCTUnwrap(projection.nearest(.face, to: center, in: geometry))
        XCTAssertEqual(mesh.faceNormal(front).z, 1, accuracy: 1e-5)
        // The projected back corner lies inside the front face: an occluded pick finds nothing there.
        let back = try XCTUnwrap(mesh.positions.firstIndex(of: V3(0.5, 0.5, -0.5)))
        let at = try XCTUnwrap(projection.point(back))
        XCTAssertNil(projection.nearest(.vertex, to: at, in: geometry, radius: 4))
        XCTAssertEqual(projection.nearest(.vertex, to: at, in: geometry, radius: 4, xray: true), back)
        let frontCorner = try XCTUnwrap(mesh.positions.firstIndex(of: V3(0.5, 0.5, 0.5)))
        XCTAssertEqual(projection.nearest(.vertex, to: try XCTUnwrap(projection.point(frontCorner)) + V2(2, 1), in: geometry), frontCorner)
        XCTAssertNil(projection.nearest(.vertex, to: V2(5, 5), in: geometry), "nothing within reach")
        // The top front edge is drawn; the top back edge is hidden behind the face.
        let edge = try XCTUnwrap(projection.nearest(.edge, to: V2(200, at.y + 0.5), in: geometry, radius: 3, xray: true))
        XCTAssertEqual(mesh.edgeMidpoint(edge), V3(0, 0.5, -0.5))
        XCTAssertNil(projection.nearest(.edge, to: V2(200, at.y + 0.5), in: geometry, radius: 3))
        let near = try XCTUnwrap(projection.point(frontCorner))
        XCTAssertEqual(mesh.edgeMidpoint(try XCTUnwrap(projection.nearest(.edge, to: V2(200, near.y + 2), in: geometry))), V3(0, 0.5, 0.5))
    }

    func testBoxAndLassoSelectVisibleElements() throws {
        let (geometry, projection, _) = try meshView(ShapeRecipe(kind: "plane", radius: 1, height: 2, segments: 4),
                                                     camera: Camera(position: D3(0, 4, 0), yaw: 0, pitch: -.pi / 2))
        let mesh = geometry.mesh
        let whole = ScreenRegion.box(V2(0, 0), V2(400, 300))
        XCTAssertEqual(projection.elements(.vertex, in: whole, of: geometry).count, 25)
        XCTAssertEqual(projection.elements(.edge, in: whole, of: geometry).count, mesh.edgeCount)
        XCTAssertEqual(projection.elements(.face, in: whole, of: geometry).count, 16)
        // The left half of the view: x < 0 in the world.
        let left = ScreenRegion.box(V2(0, 0), V2(199, 300))
        let vertices = projection.elements(.vertex, in: left, of: geometry)
        XCTAssertEqual(vertices.count, 10)
        XCTAssertTrue(vertices.allSatisfy { mesh.positions[$0].x < 0 })
        let edges = projection.elements(.edge, in: left, of: geometry)
        XCTAssertTrue(edges.allSatisfy { mesh.edgeMidpoint($0).x < 0 }, "edges that only cross the box are left out")
        XCTAssertEqual(edges.count, 13)
        XCTAssertEqual(projection.elements(.face, in: left, of: geometry).count, 8)
        // A triangle around one vertex picks just that vertex; its box would take more.
        let corner = try XCTUnwrap(projection.point(try XCTUnwrap(mesh.positions.firstIndex(of: V3(-0.5, 0, 0.5)))))
        let lasso = ScreenRegion.lasso([corner + V2(-30, -6), corner + V2(8, -6), corner + V2(8, 34)])
        XCTAssertEqual(projection.elements(.vertex, in: lasso, of: geometry).map { mesh.positions[$0] }, [V3(-0.5, 0, 0.5)])
        XCTAssertTrue(lasso.contains(corner))
        XCTAssertFalse(lasso.contains(corner + V2(-20, 20)), "inside the bounds but outside the outline")
        // A thin box across one row of edges selects the edges it crosses when none fit inside.
        let sliver = ScreenRegion.box(corner + V2(-4, 10), corner + V2(4, 14))
        XCTAssertEqual(projection.elements(.edge, in: sliver, of: geometry).count, 1)
        XCTAssertEqual(projection.elements(.face, in: sliver, of: geometry).count, 2)
    }

    func testRegionSelectionRespectsOcclusion() throws {
        let (geometry, projection, _) = try meshView(ShapeRecipe(kind: "box"))
        let whole = ScreenRegion.box(V2(0, 0), V2(400, 300))
        XCTAssertEqual(projection.elements(.vertex, in: whole, of: geometry).count, 4)
        XCTAssertEqual(projection.elements(.vertex, in: whole, of: geometry, xray: true).count, 8)
        XCTAssertEqual(projection.elements(.face, in: whole, of: geometry).count, 1)
        XCTAssertEqual(projection.elements(.face, in: whole, of: geometry, xray: true).count, 6)
        XCTAssertEqual(projection.elements(.edge, in: whole, of: geometry).count, 4)
        XCTAssertEqual(projection.elements(.edge, in: whole, of: geometry, xray: true).count, 12)
    }

    func testGeometryBehindTheCameraIsClippedNotWrapped() throws {
        // The camera sits inside a long box: half of it is behind the eye.
        let (geometry, projection, _) = try meshView(ShapeRecipe(kind: "box", radius: 0.5, height: 1), distance: 0,
                                                     pose: Pose(position: .zero, rotation: .identity, scale: D3(1, 1, 8)))
        let mesh = geometry.mesh
        let seen = try XCTUnwrap(projection.face(at: V2(200, 150)))
        XCTAssertEqual(mesh.faceNormal(seen).z, -1, accuracy: 1e-5, "the far cap, seen from inside")
        XCTAssertNotNil(projection.face(at: V2(10, 150)), "a side wall fills the edge of the view")
        for v in 0..<mesh.vertexCount where mesh.positions[v].z > 0 {
            XCTAssertNil(projection.point(v))
            XCTAssertFalse(projection.vertexVisible(v))
        }
        XCTAssertEqual(projection.elements(.vertex, in: .box(V2(0, 0), V2(400, 300)), of: geometry, xray: true).count, 4)
    }

    func testRetinaBufferPicksTheSamePoints() throws {
        let (geometry, coarse, _) = try meshView(ShapeRecipe(kind: "sphere", segments: 24))
        let (_, fine, _) = try meshView(ShapeRecipe(kind: "sphere", segments: 24), scale: 2)
        XCTAssertEqual(fine.width, 800)
        for p in [V2(200, 150), V2(170, 120), V2(230, 190)] {
            XCTAssertEqual(coarse.face(at: p), fine.face(at: p))
            XCTAssertEqual(coarse.nearest(.vertex, to: p, in: geometry), fine.nearest(.vertex, to: p, in: geometry))
        }
    }
}
#endif
