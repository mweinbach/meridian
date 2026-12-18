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

    /// Nearest distance from each point to `mesh`, over the point's smaller radius
    /// (its single radius when round, or `min(radius, secondRadius)` when oval).
    static func walls(_ graph: SkinGraph, _ mesh: PolyMesh) -> [Double] {
        let tree = SurfaceTree(mesh)
        return graph.points.indices.map {
            Double(tree.closest(to: graph.points[$0])!.distance / min(graph.radii[$0], graph.secondRadius(at: $0)))
        }
    }

    /// Maximum dihedral angle in degrees between adjacent faces of `mesh` whose
    /// shared edge midpoint lies within `radius` of `graph.points[point]` (or anywhere
    /// when `point` is nil), skipping edges near flat ends.
    static func maxDihedral(_ graph: SkinGraph, _ mesh: PolyMesh, near point: Int? = nil, within radius: Float = .infinity) -> Double {
        let normals = (0..<mesh.faceCount).map { mesh.faceNormal($0) }
        let flats = graph.flatEnds ?? []
        var worst = 0.0
        for e in 0..<mesh.edgeCount {
            let ef = mesh.edgeFaces(e)
            guard ef.count == 2 else { continue }
            let (a, b) = mesh.edgeVertices(e)
            let mid = (mesh.positions[a] + mesh.positions[b]) * 0.5
            if let point, length(mid - graph.points[point]) > radius { continue }
            if flats.contains(where: { length(mid - graph.points[$0]) <= max(graph.radii[$0], graph.secondRadius(at: $0)) * 1.25 }) {
                continue
            }
            let d = max(-1.0, min(1.0, Double(dot(normals[ef[0]], normals[ef[1]]))))
            worst = max(worst, acos(d) * 180.0 / .pi)
        }
        return worst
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
        let graphs: [(String, SkinGraph, Int, Double)] = [("figure", SkinGraph.figure, 142, 0.4), ("hand", SkinSamples.hand(), 146, 0.25),
                                                          ("animal", SkinSamples.animal(), 188, 0.4), ("tree", Self.tree(), 106, 0.15)]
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

    /// The middle of an elbow keeps the tube's width at 15, 30, 45, 90 and 150 degrees.
    func testElbowsKeepTheirWidth() throws {
        for angle in [15.0, 30.0, 45.0, 90.0, 150.0] {
            let a = Float(angle * .pi / 180)
            let graph = SkinGraph(points: [V3(0, -1, 0), .zero, V3(sin(a), -cos(a), 0)], radii: [0.1, 0.1, 0.1], links: [[0, 1], [1, 2]])
            let cage = try graph.polygons(), smooth = try cage.subdivided(levels: 2)
            assertSound(cage, "elbow \(angle)")
            let walls = Self.walls(graph, smooth), bulge = Self.bulge(graph, smooth)
            print("ELBOW \(angle) faces \(cage.faceCount) \(walls) bulge \(bulge)")
            XCTAssertLessThan(bulge, 0.12, "elbow \(angle)")
            for (i, wall) in walls.enumerated() {
                XCTAssertTrue((0.85...1.15).contains(wall), "elbow \(angle) point \(i): \(wall)")
            }
        }
    }

    /// Graphs outside the original four: figure-with-fingers, eight-legged spider, and chair frame.
    func testUnseenGraphsKeepTheirWalls() throws {
        let graphs: [(String, SkinGraph, Double)] = [
            ("figureFingers", SkinSamples.figure(fingers: true), 0.4),
            ("spider", SkinSamples.spider(), 0.4),
            ("chair", SkinSamples.chair(), 0.4),
        ]
        for (name, graph, most) in graphs {
            let cage = try graph.polygons(), smooth = try cage.subdivided(levels: 2)
            assertSound(cage, name)
            assertSound(smooth, name)
            XCTAssertEqual(cage, try graph.polygons(), "\(name) deterministic")
            let after = Self.walls(graph, smooth), bulge = Self.bulge(graph, smooth)
            print("UNSEEN \(name) faces \(cage.faceCount) smooth \(String(format: "%.3f", after.min()!))...\(String(format: "%.3f", after.max()!))"
                  + " bulge \(String(format: "%.3f", bulge))")
            XCTAssertLessThan(bulge, most, "\(name) bulge")
            for (i, wall) in after.enumerated() {
                XCTAssertTrue((0.85...1.15).contains(wall), "\(name) point \(i): wall is \(wall)")
            }
        }
    }

    /// Maximum adjacent-face dihedral angle on the twice-subdivided surface is at most half the
    /// prior baseline at the figure's shoulders (73.5 deg), animal's hips (161.9 deg) and palm (136.9 deg).
    func testCreasesHalvedAtShouldersHipsAndPalm() throws {
        let checks: [(String, SkinGraph, Int, Float, Double)] = [
            ("figure.shoulders", SkinGraph.figure, 1, 0.42, 73.5 / 2.0),
            ("animal.hips", SkinSamples.animal(), 0, 0.48, 161.9 / 2.0),
            ("hand.palm", SkinSamples.hand(), 1, 0.32, 136.9 / 2.0),
        ]
        for (label, graph, pt, rad, limit) in checks {
            let smooth = try graph.polygons().subdivided(levels: 2)
            let angle = Self.maxDihedral(graph, smooth, near: pt, within: rad)
            print("CREASE \(label) \(String(format: "%.1f", angle)) deg (limit \(String(format: "%.1f", limit)))")
            XCTAssertLessThanOrEqual(angle, limit, "\(label): \(angle) deg exceeds half-baseline \(limit)")
        }
    }

    /// Second radius flattens the hand palm and stays predictable on Y-tubes, Z-tubes (fallback Y) and cubes.
    func testSecondRadiusShapesTubesAndPalm() throws {
        let yTube = try SkinGraph(points: [V3(0, 0, 0), V3(0, 2, 0)], radii: [0.2, 0.2], links: [[0, 1]],
                                  secondRadii: [0.06, 0.06]).polygons().subdivided(levels: 2)
        let yMid = yTube.positions.filter { abs($0.y - 1) < 0.05 }
        XCTAssertEqual(yMid.map(\.x).max()! - yMid.map(\.x).min()!, 0.40, accuracy: 0.03)
        XCTAssertEqual(yMid.map(\.z).max()! - yMid.map(\.z).min()!, 0.12, accuracy: 0.02)

        let zTube = try SkinGraph(points: [V3(0, 0, 0), V3(0, 0, 2)], radii: [0.2, 0.2], links: [[0, 1]],
                                  secondRadii: [0.06, 0.06]).polygons().subdivided(levels: 2)
        let zMid = zTube.positions.filter { abs($0.z - 1) < 0.05 }
        XCTAssertEqual(zMid.map(\.x).max()! - zMid.map(\.x).min()!, 0.40, accuracy: 0.03)
        XCTAssertEqual(zMid.map(\.y).max()! - zMid.map(\.y).min()!, 0.12, accuracy: 0.02)

        let cube = try SkinGraph(points: [.zero], radii: [0.3], links: [], secondRadii: [0.1]).polygons().subdivided(levels: 2)
        XCTAssertEqual(cube.bounds.high.x - cube.bounds.low.x, 0.60, accuracy: 0.04)
        XCTAssertEqual(cube.bounds.high.y - cube.bounds.low.y, 0.60, accuracy: 0.04)
        XCTAssertEqual(cube.bounds.high.z - cube.bounds.low.z, 0.20, accuracy: 0.03)

        // Flat hand palm: about 0.4 wide (left edge ~ -0.20) and ~0.12 thick at the palm center (back ~ -0.06).
        let hand = SkinSamples.hand()
        let handSmooth = try hand.polygons().subdivided(levels: 2)
        let slice = handSmooth.positions.filter { abs($0.y - 0.35) < 0.03 }
        let leftReach = -slice.map(\.x).min()!
        let center = slice.filter { abs($0.x) < 0.05 }
        let backZ = -center.map(\.z).min()!
        let thick = center.map(\.z).max()! - center.map(\.z).min()!
        print("PALM leftReach=\(String(format: "%.3f", leftReach)) backZ=\(String(format: "%.3f", backZ)) thick=\(String(format: "%.3f", thick))")
        XCTAssertEqual(leftReach, 0.20, accuracy: 0.03)
        XCTAssertEqual(backZ, 0.06, accuracy: 0.02)
        XCTAssertLessThan(thick, 0.18, "palm must stay flat, not a 0.43 wedge")
    }

    /// Tiny/huge scales, multiple disconnected shells, and determinism of local subdivision evaluation.
    func testHardCasesAndLocalSubdivAccuracy() throws {
        let tiny = try SkinGraph(points: [.zero, V3(0, 0.001, 0)], radii: [0.0001, 0.0001], links: [[0, 1]]).polygons()
        assertSound(tiny, "tiny")
        let huge = try SkinGraph(points: [.zero, V3(0, 10000, 0)], radii: [1000, 1000], links: [[0, 1]]).polygons()
        assertSound(huge, "huge")
        let two = try SkinGraph(points: [V3(-2, 0, 0), V3(-2, 1, 0), V3(2, 0, 0), V3(2, 1, 0)],
                                radii: [0.1, 0.1, 0.1, 0.1], links: [[0, 1], [2, 3]]).polygons()
        assertManifold(two, closed: true, euler: 4)
        XCTAssertEqual(two.faceCount, 28)

        // Exact local 2-level Catmull-Clark matches full PolyMesh.subdivided(levels: 2) quads.
        // Because SurfaceTree triangulates each non-planar subquad via ear-clipping (either diagonal),
        // bracket dLocal between the minimum and maximum of both diagonals on every subdivided quad.
        for graph in [SkinGraph.figure, SkinSamples.animal(), SkinSamples.chair(), SkinSamples.spider()] {
            let cage = try graph.polygons(), smooth = try cage.subdivided(levels: 2)
            let faces = (0..<cage.faceCount).map { cage.faceVertices($0) }
            let topo = SkinTopo(vertexCount: cage.vertexCount, faces: faces)
            var local = SkinLocalSubdiv(topo: topo)
            local.beginRound()
            let pos = cage.positions.map(D3.init)
            let allFaces = Array(0..<cage.faceCount)
            for pt in graph.points {
                let q = D3(pt)
                let dLocal = local.closest(to: q, faces: allFaces, positions: pos)!.distance
                var loSq = Double.infinity, hiSq = Double.infinity
                for f in 0..<smooth.faceCount {
                    let fv = smooth.faceVertices(f)
                    let a = D3(smooth.positions[fv[0]]), b = D3(smooth.positions[fv[1]])
                    let c = D3(smooth.positions[fv[2]]), d = D3(smooth.positions[fv[3]])
                    let ac = min(SkinLocalSubdiv.closestTriSq(q, a, b, c).1, SkinLocalSubdiv.closestTriSq(q, a, c, d).1)
                    let bd = min(SkinLocalSubdiv.closestTriSq(q, a, b, d).1, SkinLocalSubdiv.closestTriSq(q, b, c, d).1)
                    loSq = min(loSq, min(ac, bd))
                    hiSq = min(hiSq, max(ac, bd))
                }
                XCTAssertGreaterThanOrEqual(dLocal, loSq.squareRoot() - 1e-5)
                XCTAssertLessThanOrEqual(dLocal, hiSq.squareRoot() + 1e-5)
            }
        }

        // Closed-form SkinShape.span matches dense sampling on spheres, cylinders, and tapered frustums.
        var rng: UInt64 = 0xD1B54A32D192ED03
        func rand() -> Double {
            rng = rng &* 6364136223846793005 &+ 1442695040888963407
            return Double(rng >> 11) / Double(1 << 53)
        }
        let shapes = [
            SkinShape(.zero, 0.5, .zero, 0.5),
            SkinShape(D3(0, -1, 0), 0.3, D3(0, 1, 0), 0.3),
            SkinShape(D3(0, 0, 0), 0.5, D3(0, 2, 0), 0.1),
            SkinShape(D3(-0.3, 0.2, 0.4), 0.08, D3(0.7, 1.1, -0.5), 0.42),
        ]
        for shape in shapes {
            let axis = shape.b - shape.a, len = (axis * axis).sum().squareRoot()
            let u = len > 1e-12 ? axis / len : .zero
            func inside(_ x: D3) -> Bool {
                if len < 1e-12 { let d = x - shape.a; return (d * d).sum() <= shape.ra * shape.ra }
                let s = SkinMesher.dot(x - shape.a, u)
                guard s >= 0 && s <= len else { return false }
                let r = shape.ra + (shape.rb - shape.ra) * (s / len)
                let p = (x - shape.a) - u * s
                return (p * p).sum() <= r * r
            }
            for _ in 0..<50 {
                let o = D3(rand() * 2 - 1, rand() * 3 - 1, rand() * 2 - 1)
                let raw = D3(rand() * 2 - 1, rand() * 2 - 1, rand() * 2 - 1)
                let d = SkinMesher.unit(raw)
                guard d != .zero else { continue }
                let span = shape.span(from: o, along: d)
                if let (t0, t1) = span {
                    XCTAssertGreaterThanOrEqual(t0, -1e-12)
                    XCTAssertLessThanOrEqual(t0, t1 + 1e-12)
                    if t1 - t0 > 1e-4 {
                        XCTAssertTrue(inside(o + d * ((t0 + t1) * 0.5)))
                        XCTAssertFalse(inside(o + d * (t1 + 1e-3)))
                        if t0 > 1e-3 { XCTAssertFalse(inside(o + d * (t0 - 1e-3))) }
                    }
                } else {
                    for k in 0...40 {
                        XCTAssertFalse(inside(o + d * (Double(k) * 0.1)))
                    }
                }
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
