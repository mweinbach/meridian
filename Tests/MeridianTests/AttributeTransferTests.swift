import XCTest
@testable import Meridian

final class AttributeTransferTests: XCTestCase {
    /// A box with each side its own part: -x, +x, -y, +y, -z, +z are parts 0...5.
    private func partedBox(_ size: V3) throws -> PolyMesh {
        let h = size * 0.5
        var builder = PolyBuilder(positions: (0..<8).map { V3($0 & 1 == 0 ? -h.x : h.x, $0 & 2 == 0 ? -h.y : h.y, $0 & 4 == 0 ? -h.z : h.z) })
        let uv = [V2](repeating: .zero, count: 4)
        builder.face([0, 4, 6, 2], uv, part: 0)
        builder.face([1, 3, 7, 5], uv, part: 1)
        builder.face([0, 1, 5, 4], uv, part: 2)
        builder.face([2, 6, 7, 3], uv, part: 3)
        builder.face([0, 2, 3, 1], uv, part: 4)
        builder.face([4, 5, 7, 6], uv, part: 5)
        return try builder.build()
    }

    func testUVsFollowTheSphereAndNoFaceSpansTheSeam() throws {
        let sphere = try PolyMesh(Mesh.sphere(segments: 64))
        let skin = try sphere.voxelRemeshed(VoxelRemeshOptions(resolution: 40)).mesh
        let result = try skin.transferringAttributes(from: sphere, AttributeTransferOptions(threads: 3))
        let mesh = result.mesh
        XCTAssertEqual(result.unmatched, 0)
        var worst: Float = 0
        for f in 0..<mesh.faceCount {
            let us = mesh.face(f).map { mesh.uvs[$0].x }
            XCTAssertLessThan(us.max()! - us.min()!, 0.2, "face \(f) spans the seam")
            for h in mesh.face(f) {
                let p = normalized(mesh.positions[mesh.corners[h]])
                // Away from the poles and the seam at -z, UVs match the sphere's own.
                guard abs(p.y) < 0.8, !(p.z < 0 && abs(p.x) < 0.1) else { continue }
                let u = atan2f(p.x, p.z) / (2 * .pi) + 0.5, v = acosf(p.y) / .pi
                let d = mesh.uvs[h] - V2(u, v)
                worst = max(worst, (d.x * d.x + d.y * d.y).squareRoot())
            }
        }
        XCTAssertLessThan(worst, 0.01)
        // The same with one thread.
        XCTAssertEqual(try skin.transferringAttributes(from: sphere).mesh, mesh)
    }

    func testThinPlateTakesItsOwnSideNotTheFarOne() throws {
        let plate = try partedBox(V3(2, 0.01, 2))
        // The same plate lowered by 0.007: its top is nearer the source's bottom than its top.
        let lowered = try plate.moving(plate.positions.map { $0 - V3(0, 0.007, 0) })
        let result = try lowered.transferringAttributes(from: plate)
        XCTAssertEqual(result.mesh.parts, [0, 1, 2, 3, 4, 5])
        XCTAssertEqual(result.unfacing, 0)
        // Ignoring which way faces turn, the top takes the bottom.
        let blind = try lowered.transferringAttributes(from: plate, AttributeTransferOptions(normalAngle: .pi))
        XCTAssertEqual(blind.mesh.parts[3], 2)
    }

    func testValuesBlendAcrossTheTriangleUnderEachVertex() throws {
        let sphere = try PolyMesh(Mesh.sphere(segments: 48))
        let skin = try sphere.voxelRemeshed(VoxelRemeshOptions(resolution: 32)).mesh
        let height = sphere.positions.map(\.y), mask = sphere.positions.map { $0.x > 0 ? Float(1) : 0 }
        let result = try skin.transferringAttributes(from: sphere, values: [height, mask])
        XCTAssertEqual(result.values.count, 2)
        XCTAssertEqual(result.values[0].count, skin.vertexCount)
        for (v, p) in skin.positions.enumerated() {
            XCTAssertEqual(result.values[0][v], p.y, accuracy: 0.03)
            if abs(p.x) > 0.2, abs(p.y) < 0.9 { XCTAssertEqual(result.values[1][v], p.x > 0 ? 1 : 0, accuracy: 1e-5) }
        }
    }

    func testSharpEdgesAndCreasesCarryWhereEdgesLineUp() throws {
        var box = try PolyMesh(Mesh.cube().transformed(scale: V3(repeating: 2)))
        XCTAssertEqual(box.sharp.filter { $0 }.count, 12)
        box = PolyMesh(positions: box.positions, faceStart: box.faceStart, corners: box.corners, uvs: box.uvs, parts: box.parts,
                       creases: box.sharp.map { $0 ? 0.7 : 0 }, sharp: box.sharp, seams: box.sharp, twins: box.twins, cornerFaces: box.cornerFaces,
                       edges: box.edges, edgeCorners: box.edgeCorners, vertexCorners: box.vertexCorners)
        let skin = try box.voxelRemeshed(VoxelRemeshOptions(resolution: 16, sharpAngle: 0.5)).mesh
        let plain = PolyMesh(positions: skin.positions, faceStart: skin.faceStart, corners: skin.corners, uvs: skin.uvs, parts: skin.parts,
                             creases: skin.creases, sharp: skin.sharp.map { _ in false }, seams: skin.seams, twins: skin.twins, cornerFaces: skin.cornerFaces,
                             edges: skin.edges, edgeCorners: skin.edgeCorners, vertexCorners: skin.vertexCorners)
        let result = try plain.transferringAttributes(from: box)
        let mesh = result.mesh
        XCTAssertGreaterThanOrEqual(result.sharpEdges, 12 * 14)
        // Texture seams marked on the same edges carry the same way.
        XCTAssertEqual(mesh.seams.filter { $0 }.count, result.sharpEdges)
        XCTAssertEqual(result.sharpEdges, result.creasedEdges)
        for e in 0..<mesh.edgeCount where mesh.sharp[e] {
            XCTAssertEqual(mesh.creases[e], 0.7)
            let (a, b) = mesh.edgeVertices(e)
            for p in [mesh.positions[a], mesh.positions[b]] {
                XCTAssertGreaterThanOrEqual([p.x, p.y, p.z].filter { abs(abs($0) - 1) < 1e-3 }.count, 2, "sharp edge off the box's edges at \(p)")
            }
        }
        // Without edges, nothing is marked.
        XCTAssertEqual(try plain.transferringAttributes(from: box, AttributeTransferOptions(edges: false)).sharpEdges, 0)
    }

    func testPartsFollowTheSourceFaces() throws {
        let box = try partedBox(V3(2, 1, 1.5))
        let skin = try box.voxelRemeshed(VoxelRemeshOptions(resolution: 24, sharpAngle: 0.5)).mesh
        let mesh = try skin.transferringAttributes(from: box).mesh
        for f in 0..<mesh.faceCount {
            let n = mesh.faceNormal(f)
            let axis = abs(n.x) > 0.9 ? 0 : abs(n.y) > 0.9 ? 1 : abs(n.z) > 0.9 ? 2 : -1
            guard axis >= 0 else { continue }
            XCTAssertEqual(mesh.parts[f], 2 * axis + (n[axis] > 0 ? 1 : 0), "face \(f)")
        }
    }

    func testDistanceLimitAndBadInputs() throws {
        let box = try partedBox(V3(1, 1, 1))
        let far = try box.moving(box.positions.map { $0 + V3(10, 0, 0) })
        let result = try far.transferringAttributes(from: box, values: [[Float](repeating: 1, count: 8)], AttributeTransferOptions(distance: 1))
        XCTAssertEqual(result.mesh, far)
        XCTAssertEqual(result.unmatched, 8 + 6)
        XCTAssertEqual(result.values[0], [Float](repeating: 0, count: 8))
        XCTAssertThrowsError(try box.transferringAttributes(from: box, values: [[1, 2]]))
        XCTAssertThrowsError(try box.transferringAttributes(from: box, values: [[Float](repeating: .nan, count: 8)]))
        XCTAssertThrowsError(try box.transferringAttributes(from: box, AttributeTransferOptions(distance: 0)))
        XCTAssertThrowsError(try box.transferringAttributes(from: box, AttributeTransferOptions(normalAngle: 4)))
        XCTAssertThrowsError(try box.transferringAttributes(from: box, AttributeTransferOptions(threads: 0)))
    }
}
