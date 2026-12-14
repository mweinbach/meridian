import XCTest
@testable import Meridian

/// Forms whose creases slant or wander come out with no needle triangles.
final class FormTidyTests: XCTestCase {
    static let creased = [
        ("ridged", #"{"detail":0.025,"form":{"kind":"displace","amplitude":0.1,"noise":"ridged","frequency":2,"seed":4,"children":[{"kind":"ellipsoid","radii":[0.6,0.4,0.5]}]}}"#),
        ("cellular", #"{"detail":0.025,"form":{"kind":"displace","amplitude":0.08,"noise":"cellular","frequency":3,"seed":2,"children":[{"kind":"ellipsoid","radii":[0.6,0.4,0.5]}]}}"#),
        ("tilted box", #"{"resolution":40,"form":{"kind":"box","size":[1,0.6,0.8],"yaw":0.3,"pitch":0.2,"roll":0.5}}"#),
    ]

    /// Shape of the worst triangle of a built form, measured on its meshes.
    static func worst(_ build: FormBuild) -> Float {
        var low: Float = 1
        for part in build.parts {
            let v = part.mesh.vertices, i = part.mesh.indices
            for t in stride(from: 0, to: i.count, by: 3) {
                low = min(low, FormTidy.quality(v[Int(i[t])].position, v[Int(i[t + 1])].position, v[Int(i[t + 2])].position))
            }
        }
        return low
    }

    func testCreasedFormsHaveNoNeedleTriangles() throws {
        for (name, json) in Self.creased {
            let (build, report) = try FormTesting.solid(json)
            XCTAssertEqual(report.shells, 1, name)
            // Half a square is 0.87 and an equilateral triangle 1; a needle is near 0.
            XCTAssertGreaterThanOrEqual(Self.worst(build), 0.1, name)
            XCTAssertEqual(build.minimumQuality, Self.worst(build), accuracy: 1e-6, name)
            // As first meshed, the same forms keep needles a hundred times thinner.
            var recipe = try FormTesting.recipe(json)
            recipe.tidy = false
            XCTAssertLessThan(Self.worst(try recipe.build(threads: 4)), 0.03, name)
        }
    }

    func testTheResultDoesNotDependOnThreads() throws {
        let one = try FormTesting.recipe(Self.creased[0].1).build(threads: 1)
        let many = try FormTesting.recipe(Self.creased[0].1).build(threads: 7)
        XCTAssertEqual(one.parts[0].mesh.indices, many.parts[0].mesh.indices)
        XCTAssertEqual(one.parts[0].mesh.vertices.map(\.position), many.parts[0].mesh.vertices.map(\.position))
    }

    func testATiltedBoxKeepsItsCornersAndFaces() throws {
        let (build, _) = try FormTesting.solid(Self.creased[2].1)
        var raw = try FormTesting.recipe(Self.creased[2].1)
        raw.tidy = false
        let before = try raw.build(threads: 4).parts[0].mesh.vertices.map(\.position)
        let turn = FormRotation(yaw: 0.3, pitch: 0.2, roll: 0.5), half = V3(0.5, 0.3, 0.4)
        let points = build.parts[0].mesh.vertices.map(\.position), placed = Set(before.map { [$0.x, $0.y, $0.z] })
        // A point is either where meshing put it, or was slid along a face and put back on it.
        for p in points where !placed.contains([p.x, p.y, p.z]) {
            XCTAssertLessThan(Swift.abs((abs(turn.inverse(p)) - half).max()), build.detail * 0.01)
        }
        // No corner lies further from the mesh than it did.
        for corner in 0..<8 {
            let c = turn.apply(V3(corner & 1 == 0 ? -0.5 : 0.5, corner & 2 == 0 ? -0.3 : 0.3, corner & 4 == 0 ? -0.4 : 0.4))
            XCTAssertLessThanOrEqual(points.map { length($0 - c) }.min()!, before.map { length($0 - c) }.min()! + 1e-6, "corner \(corner)")
        }
    }

    func testSmoothFormsAreLeftWellShaped() throws {
        let (build, _) = try FormTesting.solid(FormQualityTests.shapes[0].1)
        XCTAssertGreaterThanOrEqual(Self.worst(build), FormTidy.target)
    }

    /// A rock cut flat by a plane, where earlier edits once left a triangle
    /// listed twice round a point and a later fold opened a hole.
    func testARockCutByAPlaneStaysClosed() throws {
        let (build, report) = try FormTesting.solid(#"{"triangleBudget":75000,"form":{"kind":"intersect","children":[{"kind":"displace","noise":"ridged","amplitude":0.16,"frequency":1.6,"octaves":5,"seed":4,"children":[{"kind":"union","blend":0.3,"children":[{"kind":"ellipsoid","radii":[0.85,0.55,0.7],"position":[0,0.4,0]},{"kind":"ellipsoid","radii":[0.5,0.45,0.5],"position":[0.5,0.32,0.3],"yaw":0.5}]}]},{"kind":"plane","normal":[0,-1,0],"offset":0}]}}"#)
        XCTAssertEqual(report.boundaryEdges, 0)
        XCTAssertEqual(report.shells, 1)
        XCTAssertGreaterThan(build.minimumQuality, 0.03)
    }
}
