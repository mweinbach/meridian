import XCTest
@testable import Meridian

/// How far the skin's surface lies from each point of its graph, against the
/// point's radius: on the cage, and after two Catmull-Clark subdivisions.
final class SkinWallTests: XCTestCase {
    /// A tree: a thick trunk, four thin branches from its top, each with a thinner twig.
    static func tree() -> SkinGraph {
        var points: [V3] = [V3(0, 0, 0), V3(0, 1.2, 0)]
        var radii: [Float] = [0.3, 0.22]
        var links = [[0, 1]]
        for k in 0..<4 {
            let a = Float(k) * .pi / 2 + 0.4
            let out = V3(cos(a), 0, sin(a))
            points.append(V3(0, 1.2, 0) + out * 0.55 + V3(0, 0.45, 0))
            radii.append(0.06)
            links.append([1, points.count - 1])
            points.append(points[points.count - 1] + out * 0.35 + V3(0, 0.4, 0))
            radii.append(0.04)
            links.append([points.count - 2, points.count - 1])
        }
        return SkinGraph(points: points, radii: radii, links: links)
    }

    /// Nearest distance from each point to `mesh`, over the point's radius.
    static func walls(_ graph: SkinGraph, _ mesh: PolyMesh) -> [Double] {
        let tree = SurfaceTree(mesh)
        return graph.points.indices.map { Double(tree.closest(to: graph.points[$0])!.distance / graph.radii[$0]) }
    }

    /// How far `mesh` reaches outside the round shape of the graph (a ball at
    /// every point, swept along every link), over the local radius, at worst.
    static func bulge(_ graph: SkinGraph, _ mesh: PolyMesh) -> Double {
        var worst = 0.0
        for q in mesh.positions {
            var best = Double.infinity
            for (i, p) in graph.points.enumerated() { best = min(best, Double((length(q - p) - graph.radii[i]) / graph.radii[i])) }
            for link in graph.links {
                let a = graph.points[link[0]], b = graph.points[link[1]], ra = graph.radii[link[0]], rb = graph.radii[link[1]]
                for k in 1..<32 {
                    let t = Float(k) / 32, r = ra + (rb - ra) * t
                    best = min(best, Double((length(q - (a + (b - a) * t)) - r) / r))
                }
            }
            worst = max(worst, best)
        }
        return worst
    }

    private func assertSound(_ m: PolyMesh, _ name: String, line: UInt = #line) {
        assertManifold(m, closed: true, euler: 2, line: line)
        XCTAssertTrue((0..<m.faceCount).allSatisfy { m.face($0).count == 4 }, "\(name): every face a quad", line: line)
        XCTAssertGreaterThan(m.volume, 0, name, line: line)
    }

    /// The table in Docs/Modifiers.md: faces, the nearest wall over the radius
    /// at every point, on the cage and subdivided twice, and how far the
    /// subdivided surface bulges past the round shape.
    func testSubdividedWallsLieOnTheRadii() throws {
        let graphs: [(String, SkinGraph, Int, Double)] = [("figure", SkinGraph.figure, 150, 0.4), ("hand", SkinSamples.hand(), 169, 0.25),
                                                          ("animal", SkinSamples.animal(), 196, 0.4), ("tree", Self.tree(), 107, 0.15)]
        for (name, graph, faces, most) in graphs {
            let cage = try graph.polygons(), smooth = try cage.subdivided(levels: 2)
            assertSound(cage, name)
            assertSound(smooth, name)
            XCTAssertEqual(cage.faceCount, faces, name)
            XCTAssertEqual(cage, try graph.polygons(), "\(name) builds the same every time")
            let before = Self.walls(graph, cage), after = Self.walls(graph, smooth), bulge = Self.bulge(graph, smooth)
            print("WALL \(name) faces \(cage.faceCount) cage \(String(format: "%.2f", before.min()!))...\(String(format: "%.2f", before.max()!))"
                  + " smooth \(String(format: "%.3f", after.min()!))...\(String(format: "%.3f", after.max()!))"
                  + " bulge \(String(format: "%.2f", bulge)) volume \(String(format: "%.3f", smooth.volume))")
            XCTAssertLessThan(bulge, most, "\(name) bulges past its round shape")
            for (i, wall) in after.enumerated() {
                XCTAssertTrue((0.85...1.15).contains(wall), "\(name) point \(i): the wall is \(wall) of its radius")
            }
        }
    }

    /// A free end wraps one radius past its point: a stick of radius 0.2
    /// from y = 0 to y = 1 spans y = -0.2 to 1.2, and the figure's head,
    /// radius 0.15 at y = 1.85, reaches y = 2 and is 0.3 across at its point.
    func testFreeEndsWrapARadiusPast() throws {
        let stick = try SkinGraph(points: [V3(0, 0, 0), V3(0, 1, 0)], radii: [0.2, 0.2], links: [[0, 1]]).polygons()
        assertSound(stick, "stick")
        XCTAssertEqual(stick.faceCount, 14)
        let round = try stick.subdivided(levels: 2)
        XCTAssertEqual(round.bounds.low.y, -0.2, accuracy: 0.02)
        XCTAssertEqual(round.bounds.high.y, 1.2, accuracy: 0.02)
        XCTAssertEqual(round.bounds.high.x, 0.2, accuracy: 0.03)

        let figure = try SkinGraph.figure.polygons().subdivided(levels: 2)
        XCTAssertEqual(SkinGraph.figure.points[3].y, 1.85)
        XCTAssertEqual(figure.bounds.high.y, 2.0, accuracy: 0.02)
        let head = figure.positions.filter { abs($0.y - 1.85) < 0.02 && abs($0.z) < 0.03 }.map(\.x)
        print("HEAD top \(figure.bounds.high.y) across \(head.max()! - head.min()!)")
        XCTAssertEqual(head.max()! - head.min()!, 0.3, accuracy: 0.045)

        // A point on its own is still a cube, its subdivided surface a radius from the point.
        let graph = SkinGraph(points: [V3(1, 1, 1)], radii: [0.25], links: [])
        let cube = try graph.polygons()
        XCTAssertEqual(cube.faceCount, 6)
        XCTAssertEqual(cube.vertexCount, 8)
        XCTAssertEqual(Self.walls(graph, try cube.subdivided(levels: 2))[0], 1, accuracy: 0.05)
    }

    func testFlatEndsCloseAtTheirPoint() throws {
        var graph = SkinGraph(points: [V3(0, 0, 0), V3(0, 1, 0)], radii: [0.2, 0.2], links: [[0, 1]])
        graph = try graph.settingFlatEnd(1, true)
        XCTAssertEqual(graph.flatEnds, [1])
        let cage = try graph.polygons()
        assertSound(cage, "flat")
        XCTAssertEqual(cage.faceCount, 10)
        let smooth = try cage.subdivided(levels: 2)
        print("FLAT \(smooth.bounds)")
        XCTAssertEqual(smooth.bounds.low.y, -0.2, accuracy: 0.02)
        XCTAssertLessThan(smooth.bounds.high.y, 1.0 + 1e-4, "the flat end stops at its point")
        XCTAssertGreaterThan(smooth.bounds.high.y, 0.9)

        // Saved only when used; refused on a point that is not a free end, or twice.
        XCTAssertTrue(String(decoding: try JSONEncoder().encode(graph), as: UTF8.self).contains("\"flatEnds\":[1]"))
        XCTAssertEqual(try JSONDecoder().decode(SkinGraph.self, from: JSONEncoder().encode(graph)), graph)
        let round = try graph.settingFlatEnd(1, false)
        XCTAssertNil(round.flatEnds)
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(round), as: UTF8.self).contains("flatEnds"))
        let elbow = SkinGraph(points: [V3(0, -1, 0), .zero, V3(1, 0, 0)], radii: [0.1, 0.1, 0.1], links: [[0, 1], [1, 2]])
        XCTAssertThrowsError(try elbow.settingFlatEnd(1, true)) { XCTAssertTrue("\($0)".contains("no free end"), "\($0)") }
        var twice = elbow
        twice.flatEnds = [0, 0]
        XCTAssertThrowsError(try twice.polygons()) { XCTAssertTrue("\($0)".contains("must differ"), "\($0)") }
        var middle = elbow
        middle.flatEnds = [1]
        XCTAssertThrowsError(try middle.polygons()) { XCTAssertTrue("\($0)".contains("exactly one link"), "\($0)") }
        // Growing from a flat end makes it a middle point, so it is no longer flat; the other ends keep theirs.
        let both = try elbow.settingFlatEnd(0, true).settingFlatEnd(2, true)
        XCTAssertEqual(try both.branching(from: 2).flatEnds, [0])
    }

    /// The middle of an elbow keeps the tube's width at 90 and 150 degrees.
    func testElbowsKeepTheirWidth() throws {
        for angle in [90.0, 150.0] {
            let a = Float(angle * .pi / 180)
            let graph = SkinGraph(points: [V3(0, -1, 0), .zero, V3(sin(a), -cos(a), 0)], radii: [0.1, 0.1, 0.1], links: [[0, 1], [1, 2]])
            let cage = try graph.polygons(), smooth = try cage.subdivided(levels: 2)
            assertSound(cage, "elbow \(angle)")
            let walls = Self.walls(graph, smooth)
            print("ELBOW \(angle) \(walls) bulge \(Self.bulge(graph, smooth))")
            XCTAssertLessThan(Self.bulge(graph, smooth), 0.12, "elbow \(angle)")
            for (i, wall) in walls.enumerated() {
                XCTAssertTrue((0.85...1.15).contains(wall), "elbow \(angle) point \(i): \(wall)")
            }
        }
    }

    /// 120 random trees of 2 to 15 points: none comes out open, folded or with
    /// a face that is not a quad, and no more are refused than before the
    /// walls were fitted (12).
    func testRandomTreesStaySound() throws {
        var state: UInt64 = 0x9E3779B97F4A7C15
        func next() -> Float {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Float(state >> 40) / Float(1 << 24)
        }
        var built = 0, refused = 0
        for trial in 0..<120 {
            let count = 2 + Int(next() * 14)
            var points: [V3] = [V3(0, 0, 0)], links: [[Int]] = [], radii: [Float] = [0.05 + next() * 0.1]
            for i in 1..<count {
                let parent = Int(next() * Float(i))
                var direction = V3(next() * 2 - 1, next() * 2 - 1, next() * 2 - 1)
                if length(direction) < 0.1 { direction = V3(0, 1, 0) }
                points.append(points[parent] + normalized(direction) * (0.3 + next() * 0.5))
                radii.append(0.03 + next() * 0.1)
                links.append([parent, i])
            }
            guard let cage = try? SkinGraph(points: points, radii: radii, links: links).polygons() else {
                refused += 1
                continue
            }
            assertSound(cage, "tree \(trial)")
            built += 1
        }
        print("TREES built \(built) refused \(refused)")
        XCTAssertEqual(built + refused, 120)
        XCTAssertLessThanOrEqual(refused, 12)
    }
}
