import XCTest
@testable import Meridian

/// Checks shared by every remesh: one closed, manifold skin of quads, wound
/// outward, with no repeated or zero-area faces.
func assertCleanSkin(_ mesh: PolyMesh, file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertTrue(mesh.isClosed, "skin is open", file: file, line: line)
    XCTAssertTrue((0..<mesh.faceCount).allSatisfy { mesh.face($0).count == 4 }, "skin has a face that is not a quad", file: file, line: line)
    XCTAssertGreaterThan(mesh.volume, 0, "skin is wound inward", file: file, line: line)
    var seen = Set<[Int]>()
    for f in 0..<mesh.faceCount {
        XCTAssertGreaterThan(mesh.faceArea(f), 0, "face \(f) has no area", file: file, line: line)
        XCTAssertTrue(seen.insert(mesh.faceVertices(f).sorted()).inserted, "face \(f) repeats another", file: file, line: line)
    }
    // Every vertex has one fan: walking its corners returns to the start having seen every face that uses it.
    var uses = [Int](repeating: 0, count: mesh.vertexCount)
    for v in mesh.corners { uses[v] += 1 }
    for v in 0..<mesh.vertexCount where mesh.outgoing(v).count != uses[v] {
        XCTFail("vertex \(v) joins separate fans", file: file, line: line)
        break
    }
}

final class VoxelRemeshTests: XCTestCase {
    func testSphereBecomesAnEvenClosedQuadSkin() throws {
        let sphere = try PolyMesh(Mesh.sphere(segments: 64))
        let result = try sphere.voxelRemeshed(VoxelRemeshOptions(resolution: 40, threads: 4))
        let mesh = result.mesh
        assertCleanSkin(mesh)
        XCTAssertEqual(mesh.eulerCharacteristic, 2)
        XCTAssertEqual(result.size, 2 / 40, accuracy: 1e-4)
        // Volume of the 64-segment sphere and every vertex near the unit sphere.
        XCTAssertEqual(mesh.volume, sphere.volume, accuracy: sphere.volume * 0.02)
        var worst: Float = 0
        for p in mesh.positions { worst = max(worst, abs(length(p) - 1)) }
        XCTAssertLessThan(worst, 0.25 * result.size)
        // Even: edges stay within a voxel or so.
        var longest: Float = 0, shortest = Float.infinity
        for e in 0..<mesh.edgeCount {
            longest = max(longest, mesh.edgeLength(e))
            shortest = min(shortest, mesh.edgeLength(e))
        }
        XCTAssertLessThan(longest, 1.8 * result.size)
        print("sphere faces \(mesh.faceCount) vertices \(mesh.vertexCount) worst \(worst / result.size) voxels, edges \(shortest / result.size)...\(longest / result.size)")
    }

    func testSameInputGivesSameBytesForAnyThreadCount() throws {
        let sphere = try PolyMesh(Mesh.sphere(segments: 48))
        let one = try sphere.voxelRemeshed(VoxelRemeshOptions(resolution: 24, threads: 1)).mesh
        let many = try sphere.voxelRemeshed(VoxelRemeshOptions(resolution: 24, threads: 7)).mesh
        XCTAssertEqual(one, many)
        XCTAssertEqual(one.positions.map { $0.x.bitPattern }, many.positions.map { $0.x.bitPattern })
    }

    func testSortedQuadIndexMatchesTheBuilder() throws {
        let mesh = try PolyMesh(Mesh.sphere(segments: 32)).voxelRemeshed(VoxelRemeshOptions(resolution: 20)).mesh
        var builder = PolyBuilder(positions: mesh.positions)
        for f in 0..<mesh.faceCount { builder.face(mesh.faceVertices(f), [V2](repeating: .zero, count: 4), part: 0) }
        XCTAssertEqual(try builder.build(keepingUnused: true), mesh)
        // A pair of quads sharing an edge the same way round is not manifold; the builder names it.
        XCTAssertThrowsError(try PolyMesh.closedQuads([V3(0, 0, 0), V3(1, 0, 0), V3(1, 1, 0), V3(0, 1, 0)], [SIMD4(0, 1, 2, 3), SIMD4(0, 1, 2, 3)]))
    }
}
