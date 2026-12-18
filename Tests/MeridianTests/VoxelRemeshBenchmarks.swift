import XCTest
@testable import Meridian

/// Timings on a realistic size. Run in release with
/// `MERIDIAN_MESH_BENCHMARK=1 swift test -c release --filter VoxelRemeshBenchmarks`.
final class VoxelRemeshBenchmarks: XCTestCase {
    private func timed<T>(_ label: String, _ body: () throws -> T) rethrows -> T {
        let start = DispatchTime.now().uptimeNanoseconds
        let value = try body()
        print(String(format: "BENCH %@: %.3f s", label, Double(DispatchTime.now().uptimeNanoseconds - start) / 1e9))
        return value
    }

    /// Four overlapping spheres of a quarter million triangles each, fused into about half a million quads.
    func testMillionTriangles() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["MERIDIAN_MESH_BENCHMARK"] == "1", "Set MERIDIAN_MESH_BENCHMARK=1")
        let ball = Mesh.sphere(segments: 500)
        let placed = try [V3(0, 0, 0), V3(0.9, 0.3, 0), V3(-0.4, 0.8, 0.5), V3(0.2, -0.6, -0.7)].map {
            try ball.transformed(translation: $0)
        }
        let triangles = placed.reduce(0) { $0 + $1.indices.count / 3 }
        let threads = ProcessInfo.processInfo.activeProcessorCount
        for (label, options) in [("smooth", VoxelRemeshOptions(faces: 500_000, threads: threads)),
                                 ("sharp", VoxelRemeshOptions(faces: 500_000, sharpAngle: 0.6, threads: threads))] {
            let result = try timed("voxel remesh \(label) \(triangles) triangles on \(threads) threads") {
                try PolyMesh.voxelRemeshed(placed, options)
            }
            print("BENCH   \(result.mesh.faceCount) quads, voxel \(result.size), cells \(result.cells), filled \(result.filledPoints), held \(result.heldVertices)")
            XCTAssertTrue(result.mesh.isClosed)
        }
        // Carrying parts and UVs back onto the half million quads.
        let source = PolyMesh.gathering(try placed.map { try PolyMesh($0, recoverQuads: false) })
        let target = try PolyMesh.voxelRemeshed(placed, VoxelRemeshOptions(faces: 500_000, threads: threads)).mesh
        _ = try timed("attribute transfer onto \(target.faceCount) quads from \(source.faceCount) faces") {
            try target.transferringAttributes(from: source, AttributeTransferOptions(threads: threads))
        }
        // Stage by stage.
        let soup = try timed("  soup") { try VoxelSoup(placed.map(VoxelSoup.triangles)) }
        let remesher = try timed("  trees") { try VoxelRemesher(soup, VoxelRemeshOptions(faces: 500_000, threads: threads)) }
        let size = try timed("  size") { try remesher.size() }
        let field = try timed("  field") { try remesher.field(cell: size, repair: false) }
        var repaired = field
        timed("  repair") { repaired.repair() }
        let skin = timed("  extract") { repaired.extract(sharp: nil, tree: remesher.tree) }
        let finish = VoxelFinish(tree: remesher.tree, cell: size, axis: nil, lattice: field.field.lattice, threads: threads, flipped: false)
        var unfolded = skin
        unfolded.fitted = skin.positions
        _ = timed("  unfold") { finish.unfold(&unfolded) }
        _ = try timed("  polygons") { try finish.polygons(unfolded, sharpAngle: nil) }
        guard ProcessInfo.processInfo.environment["MERIDIAN_MESH_BENCHMARK_ONE"] == "1" else { return }
        let one = try timed("voxel remesh on 1 thread") { try PolyMesh.voxelRemeshed(placed, VoxelRemeshOptions(faces: 500_000, threads: 1)) }
        let all = try PolyMesh.voxelRemeshed(placed, VoxelRemeshOptions(faces: 500_000, threads: threads))
        XCTAssertEqual(one.mesh, all.mesh)
    }
}
