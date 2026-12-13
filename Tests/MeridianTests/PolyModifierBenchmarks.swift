import XCTest
@testable import Meridian

/// Timings for dense polygon conversion and a boolean stack. Run in release with
/// `MERIDIAN_MESH_BENCHMARK=1 swift test -c release --filter PolyModifierBenchmarks`.
final class PolyModifierBenchmarks: XCTestCase {
    private func timed<T>(_ label: String, _ body: () throws -> T) rethrows -> T {
        let start = DispatchTime.now().uptimeNanoseconds
        let value = try body()
        print(String(format: "BENCH %@: %.3f s", label, Double(DispatchTime.now().uptimeNanoseconds - start) / 1e9))
        return value
    }

    override func setUpWithError() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["MERIDIAN_MESH_BENCHMARK"] == "1", "Set MERIDIAN_MESH_BENCHMARK=1")
    }

    func testDenseConversion() throws {
        for segments in [128, 256, 512] {
            let mesh = Mesh.sphere(segments: segments), count = mesh.indices.count / 3
            _ = try timed("PolyMesh(Mesh) without quads, sphere \(count) triangles") { try PolyMesh(mesh, recoverQuads: false) }
            let poly = try timed("PolyMesh(Mesh) sphere \(count) triangles") { try PolyMesh(mesh) }
            let back = try timed("PolyMesh.mesh() \(poly.faceCount) faces") { try poly.mesh() }
            XCTAssertEqual(back.indices.count / 3, poly.triangleCount)
            _ = try timed("PolyMesh.select(sharp) \(poly.edgeCount) edges") { try poly.select(PolySelector(kind: "sharp")) }
        }
    }

    func testBooleanStackOnDenseOperands() throws {
        PolyStackCache.shared.removeAll()
        let game = Game(terrain: false)
        let sphere = ShapeRecipe(kind: "sphere", radius: 1, height: 2, segments: 320)
        try timed("build operand shape") { try game.modelShape(sphere, as: "ball") }
        var cut = PolyEdit(kind: "boolean", offset: V3(0.9, 0.2, 0.1), mode: "difference")
        cut.modifier.operand = "ball"
        var block = sphere
        block.edits = [cut, PolyEdit(kind: "part", select: PolySelector(kind: "normal", direction: V3(0, 1, 0)), part: 1)]
        let a = try game.shapePolygons("ball")
        print("BENCH   operands \(a.triangleCount) + \(a.triangleCount) triangles")
        try timed("boolean stack, cold") { try game.modelShape(block, as: "carved") }
        let carved = try game.shapePolygons("carved")
        print("BENCH   result \(carved.faceCount) faces, \(carved.triangleCount) triangles, closed \(carved.isClosed)")
        XCTAssertTrue(carved.isClosed)
        block.edits![1].part = 2
        try timed("boolean stack, last entry changed (cached prefix)") { try game.modelShape(block, as: "carved") }
        try timed("boolean stack, unchanged rebuild") { try game.modelShape(block, as: "carved") }
        var moved = sphere
        moved.radius = 0.95
        try timed("operand changed: rebuild operand and reader") { try game.modelShape(moved, as: "ball") }
        PolyStackCache.shared.isEnabled = false
        defer { PolyStackCache.shared.isEnabled = true }
        try timed("boolean stack, cache disabled") { try game.modelShape(block, as: "carved") }
    }
}
