import XCTest
@testable import Meridian

/// Timings of the deforming and cleanup kinds and of skin cages. Run in release with
/// `MERIDIAN_MESH_BENCHMARK=1 swift test -c release --filter PolyDeformerBenchmarks`.
final class PolyDeformerBenchmarks: XCTestCase {
    private func timed<T>(_ label: String, _ body: () throws -> T) rethrows -> T {
        let start = DispatchTime.now().uptimeNanoseconds
        let value = try body()
        print(String(format: "BENCH %@: %.3f s", label, Double(DispatchTime.now().uptimeNanoseconds - start) / 1e9))
        return value
    }

    override func setUpWithError() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["MERIDIAN_MESH_BENCHMARK"] == "1", "Set MERIDIAN_MESH_BENCHMARK=1")
        PolyStackCache.shared.isEnabled = false
    }

    override func tearDown() {
        PolyStackCache.shared.isEnabled = true
    }

    private func edit(_ kind: String, _ configure: (inout PolyEdit) -> Void = { _ in }) -> PolyEdit {
        var edit = PolyEdit(kind: kind)
        configure(&edit)
        return edit
    }

    func testDeformersOnADenseSphere() throws {
        let sphere = try ShapeRecipe(kind: "sphere", radius: 1, height: 2, segments: 256).polygons()
        let target = try ShapeRecipe(kind: "box", radius: 0.9, height: 1.8, edits: [PolyEdit(kind: "subdivide", count: 5)]).polygons()
        let inputs = PolyModifierInputs(operands: [PolyModifierInputs.key("target", nil): target])
        print("BENCH   sphere \(sphere.faceCount) faces, \(sphere.vertexCount) vertices; target \(target.triangleCount) triangles")
        let path = [V3(-1, 0, 0), V3(-0.3, 0.6, 0), V3(0.3, 0.6, 0.2), V3(1, 0, 0)]
        let cases: [(String, PolyEdit)] = [
            ("shrinkwrap nearest", edit("shrinkwrap") { $0.modifier.operand = "target" }),
            ("shrinkwrap project", edit("shrinkwrap") { $0.modifier.operand = "target"; $0.mode = "project" }),
            ("shrinkwrap surface", edit("shrinkwrap") { $0.modifier.operand = "target"; $0.mode = "surface" }),
            ("smooth uniform ×10", edit("smooth") { $0.count = 10 }),
            ("smooth cotangent ×10, keeping volume", edit("smooth") { $0.count = 10; $0.mode = "cotangent"; $0.modifier.preserve = true }),
            ("lattice 4×4×4 bezier", edit("lattice") {
                $0.modifier.grid = [4, 4, 4]
                $0.modifier.offsets = (0..<64).map { V3(0, Float($0 % 5) * 0.05, 0) }
            }),
            ("lattice 4×4×4 bspline", edit("lattice") {
                $0.modifier.grid = [4, 4, 4]
                $0.mode = "bspline"
                $0.modifier.offsets = (0..<64).map { V3(0, Float($0 % 5) * 0.05, 0) }
            }),
            ("curveDeform", edit("curveDeform") { $0.modifier.path = path }),
            ("cast cylinder with a gradient", edit("cast") {
                $0.mode = "cylinder"
                $0.modifier.gradient = PolyGradient(from: V3(0, -1, 0), to: V3(0, 1, 0))
            }),
            ("weld 1 mm", edit("weld")),
            ("weightedNormals", edit("weightedNormals")),
            ("edgeSplit 10°", edit("edgeSplit") { $0.angle = 0.1745 }),
            ("mask half", edit("mask") { $0.select = PolySelector(kind: "box", element: .face, low: V3(-2, 0, -2), high: V3(2, 2, 2)) }),
            ("triangulate beauty", edit("triangulate") { $0.mode = "beauty" }),
            ("displace cell", edit("displace") { $0.mode = "cell"; $0.amount = 0.05; $0.modifier.size = 0.2 }),
            ("deform shear", edit("deform") { $0.mode = "shear"; $0.axis = "y"; $0.amount = 0.5 }),
        ]
        for (label, entry) in cases {
            let result = try timed(label) { try sphere.applying(entry, inputs: inputs) }
            XCTAssertGreaterThan(result.faceCount, 0, label)
        }
        let small = try ShapeRecipe(kind: "sphere", radius: 1, height: 2, segments: 64).polygons()
        _ = try timed("wireframe of \(small.faceCount) faces") { try small.applying(edit("wireframe") { $0.amount = 0.01 }) }
        let profile = try ShapeRecipe(kind: "plane", radius: 0.05, height: 0.05, segments: 16,
                                      edits: [PolyEdit(kind: "transform", offset: V3(0.3, 0, 0), rotation: V3(1.5708, 0, 0))]).polygons()
        _ = try timed("screw \(profile.faceCount) faces × 256 steps") {
            try profile.applying(edit("screw") { $0.count = 256; $0.amount = 0.2; $0.modifier.sweep = 8 * .pi })
        }
    }

    func testSkinCages() throws {
        for (label, graph) in [("page figure", SkinGraph.figure), ("figure with fingers", SkinSamples.figure(fingers: true)),
                               ("hand", SkinSamples.hand()), ("animal", SkinSamples.animal()), ("tree", SkinWallTests.tree()),
                               ("branch", SkinSamples.branch()), ("binary tree", tree(levels: 9))] {
            let cage = try timed("skin \(label), \(graph.points.count) points") { try graph.polygons() }
            print("BENCH   \(cage.faceCount) quads")
            let smooth = try timed("  subdivided twice") { try cage.subdivided(levels: 2) }
            print("BENCH   \(smooth.faceCount) faces")
        }
    }

    /// A binary tree: every branch splits in two, `levels` deep.
    private func tree(levels: Int) -> SkinGraph {
        var points = [V3(0, 0, 0), V3(0, 1, 0)], radii: [Float] = [0.12, 0.1], links = [[0, 1]]
        var tips = [(1, V3(0, 1, 0), Float(1))]
        for level in 0..<levels {
            var next: [(Int, V3, Float)] = []
            for (k, (tip, up, size)) in tips.enumerated() {
                let side = level % 2 == 0 ? V3(1, 0, 0) : V3(0, 0, 1), turn = Float(k % 3) * 0.1
                for sign: Float in [-1, 1] {
                    let direction = normalized(up + side * (0.8 * sign) + V3(turn, 0, -turn)), length = size * 0.7
                    points.append(points[tip] + direction * length)
                    radii.append(radii[tip] * 0.72)
                    links.append([tip, points.count - 1])
                    next.append((points.count - 1, direction, length))
                }
            }
            tips = next
        }
        return SkinGraph(points: points, radii: radii, links: links)
    }
}
