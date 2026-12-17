import XCTest
@testable import Meridian

/// Bedding layers and fracture faces: closed solids whose shape follows the recipe.
final class FormStrataTests: XCTestCase {
    func testStrataStandOutByLayerAndPinchAtSeams() throws {
        let strata = FormStrata(child: FormBox(size: V3(2, 2, 2), round: 0), normal: V3(0, 1, 0), thickness: 0.25, amplitude: 0.05, seed: 3)
        // On the box's face: nothing at a seam, the layer's own amount through its middle.
        var middles: [Float] = []
        for k in -3...3 { middles.append(strata.offset(V3(0.3, Float(k) * 0.25 + 0.125, 1))) }
        XCTAssertTrue(middles.allSatisfy { $0 >= 0 && $0 <= 0.05 + 1e-6 })
        XCTAssertGreaterThan(middles.max()! - middles.min()!, 0.02, "hard and soft beds differ")
        // Pinched at every seam: within a layer the middle stands further out than near its edges.
        let field = strata.offset(V3(0.3, 0.125, 1)), edge = strata.offset(V3(0.3, 0.01, 1))
        XCTAssertLessThanOrEqual(edge, field + 1e-6)
        let (build, report) = try FormTesting.solid(#"{"detail":0.03,"form":{"kind":"strata","thickness":0.2,"amplitude":0.04,"angle":0.2,"children":[{"kind":"box","size":[1.6,1.2,0.8]}]}}"#)
        XCTAssertEqual(report.shells, 1)
        XCTAssertGreaterThan(build.upper.z, 0.4, "beds stand out of the face")
    }

    /// Vertices that stand up as the tip of a spike: the corners of the triangles round one add up to
    /// much less than a full turn. A flat, creased or folded surface gives a full turn; the corner of a box, three quarters.
    static func spikes(_ mesh: Mesh) -> Int {
        var turn: [SIMD3<UInt32>: Float] = [:]
        for t in stride(from: 0, to: mesh.indices.count, by: 3) {
            let p = (0..<3).map { mesh.vertices[Int(mesh.indices[t + $0])].position }
            for k in 0..<3 {
                let a = normalized(p[(k + 1) % 3] - p[k]), b = normalized(p[(k + 2) % 3] - p[k])
                turn[SIMD3(p[k].x.bitPattern, p[k].y.bitPattern, p[k].z.bitPattern), default: 0] += acosf(max(-1, min(1, dot(a, b))))
            }
        }
        return turn.values.filter { $0 < 2 * .pi * 0.6 }.count
    }

    /// The seams between beds are grooves the cells can hold, not cuts that mesh as rows of spikes.
    func testSeamsBetweenBedsHaveNoSpikes() throws {
        func cliff(_ extra: String) throws -> (Mesh, MeshRepairReport) {
            let (build, report) = try FormTesting.solid(#"{"detail":0.02,"form":{"kind":"strata","thickness":0.3,"amplitude":0.16,"angle":0.06,"seed":5\#(extra),"children":[{"kind":"box","size":[2.4,1.8,0.8]}]}}"#)
            return (try FormTesting.whole(build), report)
        }
        let (cut, _) = try cliff(#","blend":0"#), (round, report) = try cliff("")
        let before = Self.spikes(cut), after = Self.spikes(round)
        XCTAssertGreaterThan(before, 40, "the old seam no longer shows the fault")
        XCTAssertLessThan(after * 8, before)
        XCTAssertEqual(report.shells, 1)
        // The beds still stand out and the seams still pinch in: somewhere between two middles the face falls back to nothing.
        let strata = FormStrata(child: FormBox(size: V3(2, 2, 2), round: 0), normal: V3(0, 1, 0), thickness: 0.25, amplitude: 0.05, seed: 3, seam: 0.4)
        let across = (0...200).map { strata.offset(V3(0.3, 0.125 + Float($0) * 0.00125, 1)) }
        XCTAssertLessThan(across.min()!, 1e-5)
        XCTAssertGreaterThan(max(across.first!, across.last!), 0.005)
    }

    func testFractureCutsFlatFacesAndStaysClosed() throws {
        let (build, report) = try FormTesting.solid(#"{"detail":0.02,"sharpAngle":30,"form":{"kind":"fracture","count":6,"amplitude":0.15,"seed":4,"children":[{"kind":"sphere","radius":0.5}]}}"#)
        XCTAssertEqual(report.shells, 1)
        XCTAssertLessThan(report.volume, 4 / 3 * Double.pi * 0.125 * 0.97, "the cuts take stone off")
        // Every cut leaves a flat face, so many triangles share a few normals.
        var normals: [SIMD3<Int>: Int] = [:]
        let mesh = try FormTesting.whole(build)
        for t in stride(from: 0, to: mesh.indices.count, by: 3) {
            let p = (0..<3).map { mesh.vertices[Int(mesh.indices[t + $0])].position }
            let n = normalized(cross(p[1] - p[0], p[2] - p[0]))
            normals[SIMD3(Int((n.x * 20).rounded()), Int((n.y * 20).rounded()), Int((n.z * 20).rounded())), default: 0] += 1
        }
        let flat = normals.values.sorted(by: >).prefix(6).reduce(0, +)
        XCTAssertGreaterThan(Double(flat) / Double(mesh.indices.count / 3), 0.15)
        XCTAssertThrowsError(try FormTesting.recipe(#"{"form":{"kind":"fracture","count":0,"children":[{"kind":"sphere"}]}}"#).build(threads: 1))
        XCTAssertThrowsError(try FormTesting.recipe(#"{"form":{"kind":"strata","radius":1,"children":[{"kind":"sphere"}]}}"#))
    }
}
