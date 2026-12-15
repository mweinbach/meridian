import XCTest
@testable import Meridian

/// The charts a box projection gives a mesh: whole regions, not a patch for every triangle.
final class UVBoxChartTests: XCTestCase {
    /// The rock of `Examples/Models/RidgedBoulder.jsonl`, a little coarser.
    static let rock = #"{"resolution":72,"sharpAngle":60,"form":{"kind":"intersect","children":[{"kind":"displace","noise":"fbm","amplitude":0.015,"frequency":7,"octaves":3,"seed":9,"children":[{"kind":"displace","noise":"ridged","amplitude":0.14,"frequency":1.3,"octaves":3,"seed":4,"children":[{"kind":"union","blend":0.3,"children":[{"kind":"ellipsoid","radii":[0.85,0.55,0.7],"position":[0,0.4,0]},{"kind":"ellipsoid","radii":[0.5,0.45,0.5],"position":[0.5,0.32,0.3],"yaw":0.5}]}]}]},{"kind":"plane","normal":[0,-1,0],"offset":0}]}}"#

    /// The chart each triangle of a box-mapped mesh was given, read back from its coordinates.
    private func charts(of mesh: Mesh, scale: V3 = V3(repeating: 1), file: StaticString = #filePath, line: UInt = #line) -> [UInt8] {
        stride(from: 0, to: mesh.indices.count, by: 3).map { t in
            let corners = (0..<3).map { mesh.vertices[Int(mesh.indices[t + $0])] }
            let found = (0..<UInt8(6)).first { label in
                corners.allSatisfy { vertex in
                    let miss: V2 = BoxChart(label: label).project(vertex.position * scale) + V2(repeating: 0.5) - vertex.uv
                    return max(Swift.abs(miss.x), Swift.abs(miss.y)) < 1e-4
                }
            }
            XCTAssertNotNil(found, "a triangle lies on no chart", file: file, line: line)
            return found ?? 0
        }
    }

    /// Separate pieces the charts fall into, and the share of edges that have a different chart on each side.
    private func pieces(_ mesh: Mesh, _ labels: [UInt8]) -> (pieces: Int, small: Int, seams: Double) {
        var edges: [[Int32]: [Int]] = [:]
        func key(_ v: UInt32) -> [Int32] { let p = mesh.vertices[Int(v)].position; return [p.x, p.y, p.z].map { Int32(bitPattern: $0.bitPattern) } }
        for t in 0..<labels.count {
            for k in 0..<3 {
                let a = key(mesh.indices[t * 3 + k]), b = key(mesh.indices[t * 3 + (k + 1) % 3])
                edges[a.lexicographicallyPrecedes(b) ? a + b : b + a, default: []].append(t)
            }
        }
        var parent = Array(0..<labels.count)
        func root(_ i: Int) -> Int { var i = i; while parent[i] != i { parent[i] = parent[parent[i]]; i = parent[i] }; return i }
        var shared = 0, seams = 0
        for pair in edges.values where pair.count == 2 {
            shared += 1
            if labels[pair[0]] == labels[pair[1]] { parent[root(pair[0])] = root(pair[1]) } else { seams += 1 }
        }
        var sizes: [Int: Int] = [:]
        for t in 0..<labels.count { sizes[root(t), default: 0] += 1 }
        return (sizes.count, sizes.values.filter { $0 < 8 }.count, Double(seams) / Double(max(1, shared)))
    }

    func testARoughSurfaceTakesItsChartsInAFewPieces() throws {
        let source = try FormTesting.whole(try FormTesting.recipe(Self.rock).build(threads: 4))
        let mapped = source.mapped(UVMapping(projection: .box), scale: V3(repeating: 1))
        let labels = charts(of: mapped)
        // What choosing a chart for each triangle alone gives: the tatters this is here to prevent.
        let alone = stride(from: 0, to: mapped.indices.count, by: 3).map { t in
            BoxChart(mapped.vertices[Int(mapped.indices[t])].position, mapped.vertices[Int(mapped.indices[t + 1])].position,
                     mapped.vertices[Int(mapped.indices[t + 2])].position).label
        }
        let before = pieces(mapped, alone), after = pieces(mapped, labels)
        XCTAssertGreaterThan(before.pieces, 300, "the rock no longer shows the fault")
        XCTAssertLessThan(after.pieces * 5, before.pieces)
        XCTAssertLessThan(after.small * 6, before.small)
        XCTAssertLessThan(after.seams * 2.5, before.seams)
        // No triangle is laid on a chart it faces nearly square to, so the texture is never smeared along it.
        for t in 0..<labels.count {
            let p = (0..<3).map { mapped.vertices[Int(mapped.indices[t * 3 + $0])].position }
            let n = normalized(cross(p[1] - p[0], p[2] - p[0])), part = n[Int(labels[t] >> 1)]
            if n != .zero { XCTAssertGreaterThanOrEqual(labels[t] & 1 == 1 ? -part : part, BoxCharts.scrapLean - 1e-4) }
        }
        // Shading is the mesh's own: mapping moves no vertex and turns no normal.
        XCTAssertEqual(mapped.indices.count, source.indices.count)
        for (i, j) in zip(source.indices, mapped.indices) {
            XCTAssertEqual(source.vertices[Int(i)].position, mapped.vertices[Int(j)].position)
            XCTAssertEqual(source.vertices[Int(i)].normal, mapped.vertices[Int(j)].normal)
        }
    }

    /// Where no crease is asked for, a vertex of the rock shades the way its faces lie.
    func testTheRockShadesTheWayItsFacesLie() throws {
        let mesh = try FormTesting.whole(try FormTesting.recipe(Self.rock).build(threads: 4))
        var sum = [V3](repeating: .zero, count: mesh.vertices.count)
        for t in stride(from: 0, to: mesh.indices.count, by: 3) {
            let i = (0..<3).map { Int(mesh.indices[t + $0]) }
            let area = cross(mesh.vertices[i[1]].position - mesh.vertices[i[0]].position, mesh.vertices[i[2]].position - mesh.vertices[i[0]].position)
            for v in i { sum[v] += area }
        }
        var worst: Float = 1, over = 0
        for (v, vertex) in mesh.vertices.enumerated() where sum[v] != .zero {
            let agreement = dot(vertex.normal, normalized(sum[v]))
            worst = min(worst, agreement)
            if agreement < cosf(40 * .pi / 180) { over += 1 }
        }
        // The patches on the rock were never in its normals: none strays past the crease angle asked for.
        XCTAssertGreaterThan(worst, cosf(60.5 * .pi / 180))
        XCTAssertLessThan(over * 100, mesh.vertices.count)
    }

    /// A face lying on the side of the mesh's box is counted inside the box. The middle of
    /// three equal heights can round to just under them, which once read off the grid's end.
    func testAFaceOnTheSideOfTheBoxIsCountedInsideIt() throws {
        var found: Float?
        for i in 1...10_000 where found == nil {
            let y = Float(i) * 0.001, third: Float = (y + y + y) / 3
            if third < y { found = y }
        }
        let y = try XCTUnwrap(found)
        let positions = [V3(0, y, 0), V3(0.01, y, 0), V3(0, y, 0.01), V3(1, y + 1, 1), V3(0.5, y + 0.5, 1), V3(1, y + 0.5, 0.5)]
        let labels = BoxCharts.labels(positions, [0, 2, 1, 3, 4, 5])
        XCTAssertEqual(labels.count, 2)
        XCTAssertEqual(labels[0] >> 1, 1, "the floor lies on a chart along y")
    }

    /// A mesh of flat faces square to the axes keeps the chart each face had, and a round one nearly so.
    func testFlatFacesKeepTheirOwnCharts() throws {
        for kind in ["box", "cylinder", "sphere"] {
            let source = try ShapeRecipe(kind: kind).build()
            let mapped = source.mapped(UVMapping(projection: .box), scale: V3(1, 2, 1.5))
            let labels = charts(of: mapped, scale: V3(1, 2, 1.5))
            var moved = 0
            for t in 0..<labels.count {
                let p = (0..<3).map { mapped.vertices[Int(mapped.indices[t * 3 + $0])].position * V3(1, 2, 1.5) }
                if BoxChart(p[0], p[1], p[2]).label != labels[t] { moved += 1 }
            }
            if kind == "box" { XCTAssertEqual(moved, 0) }
            XCTAssertLessThanOrEqual(moved * 10, labels.count, kind)
        }
    }
}
