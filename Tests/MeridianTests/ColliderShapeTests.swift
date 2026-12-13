import Foundation
import XCTest
@testable import Meridian

/// A square of `cells` × `cells` quads one unit across, two triangles each, facing up.
func gridMesh(cells: Int, height: (Double, Double) -> Double = { _, _ in 0 }) -> Mesh {
    var vertices = [Vertex](), indices = [UInt32]()
    for j in 0...cells {
        for i in 0...cells {
            let x = Double(i) / Double(cells) - 0.5, z = Double(j) / Double(cells) - 0.5
            vertices.append(Vertex(position: V3(Float(x), Float(height(x, z)), Float(z)), normal: V3(0, 1, 0), uv: .zero))
        }
    }
    for j in 0..<cells {
        for i in 0..<cells {
            let a = UInt32(j * (cells + 1) + i), b = a + 1, c = a + UInt32(cells + 1), d = c + 1
            indices += [a, c, b, b, c, d]
        }
    }
    return Mesh(vertices: vertices, indices: indices)
}

/// A closed prism: a simple polygon in the XY plane, counter-clockwise,
/// extruded from z = 0 to `depth`. Its caps are cut into triangles by
/// clipping ears, so the outline may be concave.
func prismMesh(_ outline: [(Double, Double)], depth: Double = 1) -> Mesh {
    var vertices = [Vertex](), indices = [UInt32]()
    func add(_ p: [D3]) {
        let base = UInt32(vertices.count)
        for q in p { vertices.append(Vertex(position: V3(q), normal: V3(0, 1, 0), uv: .zero)) }
        for i in 1..<(p.count - 1) { indices += [base, base + UInt32(i), base + UInt32(i + 1)] }
    }
    func cross(_ a: (Double, Double), _ b: (Double, Double), _ c: (Double, Double)) -> Double {
        (b.0 - a.0) * (c.1 - a.1) - (b.1 - a.1) * (c.0 - a.0)
    }
    var ring = Array(outline.indices)
    while ring.count >= 3 {
        let ear = ring.indices.first { i in
            let a = outline[ring[(i + ring.count - 1) % ring.count]], b = outline[ring[i]], c = outline[ring[(i + 1) % ring.count]]
            return cross(a, b, c) > 0 && !ring.contains { k in
                let p = outline[k]
                return p != a && p != b && p != c && cross(a, b, p) >= 0 && cross(b, c, p) >= 0 && cross(c, a, p) >= 0
            }
        } ?? 0
        let a = outline[ring[(ear + ring.count - 1) % ring.count]], b = outline[ring[ear]], c = outline[ring[(ear + 1) % ring.count]]
        add([D3(a.0, a.1, depth), D3(b.0, b.1, depth), D3(c.0, c.1, depth)])
        add([D3(c.0, c.1, 0), D3(b.0, b.1, 0), D3(a.0, a.1, 0)])
        ring.remove(at: ear)
    }
    for i in outline.indices {
        let a = outline[i], b = outline[(i + 1) % outline.count]
        add([D3(a.0, a.1, depth), D3(a.0, a.1, 0), D3(b.0, b.1, 0), D3(b.0, b.1, depth)])
    }
    return Mesh(vertices: vertices, indices: indices)
}

/// A rigid body with its real collider, as the step would build it.
func rigid(_ shape: Body.Shape, at p: D3, scale: V3 = V3(repeating: 1), axis: ColliderSettings.Axis? = nil,
           yaw: Float = 0, pitch: Float = 0, roll: Float = 0, kind: Body.Kind = .dynamic, mesh: Mesh? = nil,
           settings: ColliderSettings? = nil) -> RigidBody {
    let game = Game(terrain: false)
    if let mesh { game.register(mesh: mesh, as: "shape") }
    var e = Entity(id: "\(shape)", mesh: mesh == nil ? "cube" : "shape", position: p, scale: scale, yaw: yaw,
                   body: Body(kind: kind, shape: shape, collider: settings ?? axis.map { ColliderSettings(axis: $0) }))
    e.roll = roll
    e.pitch = pitch
    return game.rigidBody(e)
}

final class ColliderShapeTests: XCTestCase {
    let up = D3(0, 1, 0)
    let slab = rigid(.box, at: .zero, scale: V3(4, 1, 4))

    /// The contact points of a pair without the mean support row, sorted for comparison.
    func manifold(_ a: RigidBody, _ b: RigidBody) -> [PhysicsHit] {
        var patch = ContactPatch()
        patch.intersect(a, b)
        return patch.hits.filter { !$0.meanSupport }
    }

    func check(_ hits: [PhysicsHit], count: Int, normal: D3, depth: Double, accuracy: Double = 1e-6,
               file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(hits.count, count, file: file, line: line)
        for hit in hits {
            XCTAssertLessThan((hit.normal - normal).norm, 1e-6, "normal \(hit.normal)", file: file, line: line)
            XCTAssertEqual(hit.depth, depth, accuracy: accuracy, file: file, line: line)
        }
        XCTAssertEqual(Set(hits.map(\.feature)).count, hits.count, "feature ids repeat", file: file, line: line)
    }

    func testCapsuleAgainstBoxSphereAndCapsule() {
        // Upright: one point under the lower cap, halfway between the surfaces.
        var hits = manifold(rigid(.capsule, at: D3(0.2, 1.45, 0), scale: V3(0.6, 2, 0.6)), slab)
        check(hits, count: 1, normal: up, depth: 0.05)
        XCTAssertLessThan((hits[0].arm - D3(0, -0.975, 0)).norm, 1e-6)
        // Lying: the two ends of its core segment.
        hits = manifold(rigid(.capsule, at: D3(0.2, 0.79, 0), scale: V3(2, 0.6, 0.6), axis: .x), slab)
        check(hits, count: 2, normal: up, depth: 0.01)
        XCTAssertEqual(hits.map { $0.arm.x }.sorted()[0], -0.7, accuracy: 1e-6)
        XCTAssertEqual(hits.map { $0.arm.x }.sorted()[1], 0.7, accuracy: 1e-6)
        XCTAssertTrue(hits.allSatisfy { abs($0.arm.y + 0.295) < 1e-6 && abs($0.arm.z) < 1e-6 })
        // The same pair the other way round reports the opposite normal.
        hits = manifold(slab, rigid(.capsule, at: D3(0.2, 0.79, 0), scale: V3(2, 0.6, 0.6), axis: .x))
        check(hits, count: 2, normal: -up, depth: 0.01)
        XCTAssertEqual(hits.map { $0.arm.x }.sorted()[0], -0.5, accuracy: 1e-6)
        XCTAssertEqual(hits.map { $0.arm.x }.sorted()[1], 0.9, accuracy: 1e-6)
        // A sphere on its side, and one past its end against the cap.
        let lying = rigid(.capsule, at: .zero, scale: V3(2, 0.6, 0.6), axis: .x)
        check(manifold(rigid(.sphere, at: D3(0.3, 0.79, 0)), lying), count: 1, normal: up, depth: 0.01)
        let s = 0.5.squareRoot()
        hits = manifold(rigid(.sphere, at: D3(0.7 + 0.79 * s, 0.79 * s, 0)), lying)
        check(hits, count: 1, normal: D3(s, s, 0), depth: 0.01)
        // Crossed capsules touch at one point, parallel ones along a line.
        let along = rigid(.capsule, at: D3(0, 0.59, 0), scale: V3(2, 0.6, 0.6), axis: .x)
        hits = manifold(along, rigid(.capsule, at: .zero, scale: V3(0.6, 0.6, 2), axis: .z))
        check(hits, count: 1, normal: up, depth: 0.01)
        XCTAssertLessThan((hits[0].arm - D3(0, -0.295, 0)).norm, 1e-6)
        hits = manifold(rigid(.capsule, at: D3(0.3, 0.59, 0), scale: V3(2, 0.6, 0.6), axis: .x), lying)
        check(hits, count: 2, normal: up, depth: 0.01)
        XCTAssertEqual(hits.map { $0.arm.x }.sorted()[0], -0.7, accuracy: 1e-6)
        XCTAssertEqual(hits.map { $0.arm.x }.sorted()[1], 0.4, accuracy: 1e-6)
        // Apart by a hair: nothing.
        XCTAssertTrue(manifold(rigid(.capsule, at: D3(0, 0.61, 0), scale: V3(2, 0.6, 0.6), axis: .x), lying).isEmpty)
    }

    func testCylinderAgainstBoxSphereCapsuleAndCylinder() {
        // Standing: eight points round the flat of the lower cap, which ends a centimetre inside the rounded rim.
        var hits = manifold(rigid(.cylinder, at: D3(0.2, 1.49, 0), scale: V3(0.6, 2, 0.6)), slab)
        check(hits, count: 8, normal: up, depth: 0.01)
        for hit in hits {
            XCTAssertEqual(hit.arm.y, -0.995, accuracy: 1e-9)
            XCTAssertEqual((hit.arm.x * hit.arm.x + hit.arm.z * hit.arm.z).squareRoot(), 0.29, accuracy: 1e-6)
        }
        XCTAssertLessThan(hits.reduce(D3.zero) { $0 + $1.arm }.x.magnitude, 1e-6)
        // Lying: the two ends of the line it rests on.
        hits = manifold(rigid(.cylinder, at: D3(0.2, 0.79, 0), scale: V3(2, 0.6, 0.6), axis: .x), slab)
        check(hits, count: 2, normal: up, depth: 0.01)
        XCTAssertEqual(hits.map { $0.arm.x }.sorted()[0], -1, accuracy: 0.011)
        XCTAssertEqual(hits.map { $0.arm.x }.sorted()[1], 1, accuracy: 0.011)
        // A sphere on the flat cap, on the side, and off the rim.
        let post = rigid(.cylinder, at: .zero, scale: V3(1, 2, 1))
        check(manifold(rigid(.sphere, at: D3(0.2, 1.49, 0.1)), post), count: 1, normal: up, depth: 0.01)
        check(manifold(rigid(.sphere, at: D3(0.99, 0.3, 0)), post), count: 1, normal: D3(1, 0, 0), depth: 0.01)
        let s = 0.5.squareRoot()
        hits = manifold(rigid(.sphere, at: D3(0.5 + 0.49 * s, 1 + 0.49 * s, 0)), post)
        // The rim is eased by a centimetre, so the corner sits that much inside the sharp one.
        check(hits, count: 1, normal: D3(s, s, 0), depth: 0.01 - 0.01 * (2.0.squareRoot() - 1), accuracy: 1e-6)
        // Cap on cap: a patch. Side on side, parallel: a line.
        hits = manifold(rigid(.cylinder, at: D3(0.1, 1.99, 0)), rigid(.cylinder, at: .zero, scale: V3(1, 3, 1)))
        XCTAssertGreaterThanOrEqual(hits.count, 6)
        XCTAssertLessThanOrEqual(hits.count, 8)
        XCTAssertTrue(hits.allSatisfy { ($0.normal - self.up).norm < 1e-9 && abs($0.depth - 0.01) < 1e-9 })
        XCTAssertEqual(Set(hits.map(\.feature)).count, hits.count)
        // The overlap of the two discs is 0.9 wide and nearly as deep; the points go round it.
        let wide = hits.map { $0.arm.x }, deep = hits.map { $0.arm.z }
        XCTAssertGreaterThan(wide.max()! - wide.min()!, 0.85)
        XCTAssertGreaterThan(deep.max()! - deep.min()!, 0.85)
        hits = manifold(rigid(.cylinder, at: D3(0, 0.99, 0.2), scale: V3(1, 1, 2), axis: .z),
                        rigid(.cylinder, at: .zero, scale: V3(1, 1, 2), axis: .z))
        check(hits, count: 2, normal: up, depth: 0.01)
        XCTAssertEqual(hits.map { $0.arm.z }.sorted()[0], -1, accuracy: 0.011)
        XCTAssertEqual(hits.map { $0.arm.z }.sorted()[1], 0.8, accuracy: 0.011)
        // A capsule across a lying cylinder.
        hits = manifold(rigid(.capsule, at: D3(0, 0.79, 0), scale: V3(2, 0.6, 0.6), axis: .x),
                        rigid(.cylinder, at: .zero, scale: V3(1, 1, 2), axis: .z))
        check(hits, count: 1, normal: up, depth: 0.01)
    }

    func testHullAgainstBoxSphereCapsuleCylinderAndHull() {
        // A cube hull on a slab: its four lower corners.
        var hits = manifold(rigid(.hull, at: D3(0.2, 0.99, 0)), slab)
        check(hits, count: 4, normal: up, depth: 0.01)
        XCTAssertEqual(hits.map { $0.arm.x * 2 }.sorted().map { ($0 * 1e6).rounded() / 1e6 }, [-1, -1, 1, 1])
        XCTAssertTrue(hits.allSatisfy { abs($0.arm.y + 0.495) < 1e-9 })
        check(manifold(slab, rigid(.hull, at: D3(0.2, 0.99, 0))), count: 4, normal: -up, depth: 0.01)
        // Offset hull on hull: the overlap of the two faces, a 0.75 by 0.9 rectangle.
        hits = manifold(rigid(.hull, at: D3(0.25, 0.995, 0.1)), rigid(.hull, at: .zero))
        check(hits, count: 4, normal: up, depth: 0.005)
        XCTAssertEqual(hits.map { $0.arm.x }.min()!, -0.5, accuracy: 1e-9)
        XCTAssertEqual(hits.map { $0.arm.x }.max()!, 0.25, accuracy: 1e-9)
        XCTAssertEqual(hits.map { $0.arm.z }.min()!, -0.5, accuracy: 1e-9)
        XCTAssertEqual(hits.map { $0.arm.z }.max()!, 0.4, accuracy: 1e-9)
        // A corner pressed into a face: one point at the corner.
        let tilted = rigid(.hull, at: D3(0, 1.3, 0), pitch: 0.5, roll: 0.6)
        hits = manifold(tilted, slab)
        XCTAssertEqual(hits.count, 1)
        XCTAssertLessThan((hits[0].normal - up).norm, 1e-9)
        let corners = (0..<8).map { i in
            tilted.basis.rotate(D3(i & 1 == 0 ? -0.5 : 0.5, i & 2 == 0 ? -0.5 : 0.5, i & 4 == 0 ? -0.5 : 0.5))
        }
        let lowest = corners.min { $0.y < $1.y }!
        XCTAssertEqual(hits[0].depth, 0.5 - (1.3 + lowest.y), accuracy: 1e-9)
        XCTAssertLessThan((hits[0].arm - lowest - D3(0, hits[0].depth / 2, 0)).norm, 1e-9)
        // Round shapes on a hull's face, and a hull edge-on to a sphere.
        let block = rigid(.hull, at: .zero)
        check(manifold(rigid(.sphere, at: D3(0.2, 0.99, -0.1)), block), count: 1, normal: up, depth: 0.01)
        check(manifold(rigid(.capsule, at: D3(0, 0.79, 0), scale: V3(0.8, 0.6, 0.6), axis: .x), block), count: 2, normal: up, depth: 0.01)
        check(manifold(rigid(.cylinder, at: D3(0, 0.99, 0), scale: V3(0.6, 1, 0.6)), block), count: 8, normal: up, depth: 0.01)
        let s = 0.5.squareRoot()
        check(manifold(rigid(.sphere, at: D3(0.5 + 0.49 * s, 0.5 + 0.49 * s, 0)), block), count: 1, normal: D3(s, s, 0), depth: 0.01)
        // A hull agrees with the box it was built from.
        let boxHits = manifold(rigid(.box, at: D3(0.2, 0.99, 0)), slab)
        XCTAssertEqual(boxHits.count, 4)
        XCTAssertTrue(boxHits.allSatisfy { abs($0.depth - 0.01) < 1e-9 })
    }

    func testFeatureIdsSurviveSmallMotion() {
        // Resting contacts keep their names while the pair shifts and turns
        // a little, which is what lets the solver resume their loads.
        let cases: [(RigidBody, RigidBody)] = [
            (rigid(.cylinder, at: D3(0.2, 1.49, 0), scale: V3(0.6, 2, 0.6)), rigid(.cylinder, at: D3(0.203, 1.4895, 0.002), scale: V3(0.6, 2, 0.6), yaw: 0.01)),
            (rigid(.hull, at: D3(0.2, 0.99, 0)), rigid(.hull, at: D3(0.204, 0.9895, -0.003), yaw: 0.004)),
            (rigid(.capsule, at: D3(0.2, 0.79, 0), scale: V3(2, 0.6, 0.6), axis: .x), rigid(.capsule, at: D3(0.21, 0.789, 0.01), scale: V3(2, 0.6, 0.6), axis: .x, yaw: 0.02)),
            (rigid(.cylinder, at: D3(0.2, 0.79, 0), scale: V3(2, 0.6, 0.6), axis: .x), rigid(.cylinder, at: D3(0.21, 0.789, 0.01), scale: V3(2, 0.6, 0.6), axis: .x, yaw: 0.02)),
        ]
        for (before, after) in cases {
            let first = Set(manifold(before, slab).map(\.feature)), second = Set(manifold(after, slab).map(\.feature))
            XCTAssertFalse(first.isEmpty)
            XCTAssertEqual(first, second)
        }
    }

    func testCapsuleAndCylinderMassProperties() throws {
        // Slices of a solid of revolution, summed: an independent check of the closed forms.
        func revolved(_ radius: (Double) -> Double, half: Double) -> (volume: Double, along: Double, across: Double) {
            let n = 200_000, dy = 2 * half / Double(n)
            var v = 0.0, along = 0.0, across = 0.0
            for i in 0..<n {
                let y = -half + (Double(i) + 0.5) * dy, r2 = radius(y) * radius(y), slice = .pi * r2 * dy
                v += slice
                along += slice * r2 / 2
                across += slice * (r2 / 4 + y * y)
            }
            return (v, along / v, across / v)
        }
        let capsule = try XCTUnwrap(ColliderShape(primitive: Entity(id: "c", position: .zero, scale: V3(0.6, 2, 0.8), body: Body(shape: .capsule))))
        var expect = revolved({ y in abs(y) <= 0.7 ? 0.3 : (0.09 - (abs(y) - 0.7) * (abs(y) - 0.7)).squareRoot() }, half: 1)
        XCTAssertEqual(capsule.volume, expect.volume, accuracy: 1e-6)
        XCTAssertEqual(capsule.gyration.y, expect.along, accuracy: 1e-6)
        XCTAssertEqual(capsule.gyration.x, expect.across, accuracy: 1e-6)
        XCTAssertEqual(capsule.gyration.z, expect.across, accuracy: 1e-6)
        let cylinder = try XCTUnwrap(ColliderShape(primitive: Entity(id: "c", position: .zero, scale: V3(3, 0.8, 1), body: Body(shape: .cylinder, collider: ColliderSettings(axis: .x)))))
        expect = revolved({ _ in 0.4 }, half: 1.5)
        XCTAssertEqual(cylinder.volume, expect.volume, accuracy: 1e-6)
        XCTAssertEqual(cylinder.gyration.x, 0.08, accuracy: 1e-6)
        XCTAssertEqual(cylinder.gyration.y, expect.across, accuracy: 1e-6)
        XCTAssertEqual(cylinder.gyration.y, (3 * 0.16 + 9) / 12, accuracy: 1e-6)
        // The body the solver sees carries them, and the report says so.
        let game = Game(terrain: false)
        try game.upsert(Entity(id: "drum", position: .zero, scale: V3(3, 0.8, 1),
                               body: Body(mass: 4, gravity: 0, shape: .cylinder, collider: ColliderSettings(axis: .x))))
        let body = game.rigidBody(try XCTUnwrap(game.entities["drum"]))
        XCTAssertEqual(1 / body.inverseMoments.x, 4 * 0.08, accuracy: 1e-6)
        XCTAssertEqual(1 / body.inverseMoments.y, 4 * (3 * 0.16 + 9) / 12, accuracy: 1e-6)
        // A push off the axis spins it by torque over that inertia.
        try game.applyImpulse(D3(0, 2, 0), to: "drum", at: D3(0, 0, 0.4))
        let spin = try XCTUnwrap(game.entities["drum"]?.body?.angularVelocity)
        XCTAssertEqual(Double(spin.x), -0.8 / 0.32, accuracy: 1e-5)
        XCTAssertEqual(try XCTUnwrap(game.entities["drum"]).velocity.y, 0.5, accuracy: 1e-9)
    }
}
