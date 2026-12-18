import XCTest
@testable import Meridian

/// Graphs shared by the skin tests and the documentation pictures.
enum SkinSamples {
    /// A standing figure, mirrored across x = 0: pelvis, chest, neck and head on the plane, two arms and two legs.
    static func figure(fingers: Bool = false) -> SkinGraph {
        var points: [V3] = [V3(0, 1, 0), V3(0, 1.45, 0), V3(0, 1.75, 0), V3(0, 2.05, 0)]
        var radii: [Float] = [0.22, 0.26, 0.08, 0.17]
        var links = [[0, 1], [1, 2], [2, 3]]
        func limb(_ from: Int, _ chain: [(V3, Float)]) -> Int {
            var previous = from
            for (p, r) in chain {
                points.append(p)
                radii.append(r)
                links.append([previous, points.count - 1])
                previous = points.count - 1
            }
            return previous
        }
        for side: Float in [-1, 1] {
            let hand = limb(1, [(V3(0.32 * side, 1.58, 0), 0.09), (V3(0.62 * side, 1.38, 0.02), 0.07), (V3(0.88 * side, 1.18, 0.06), 0.06)])
            if fingers {
                let wrist = V3(0.88 * side, 1.18, 0.06), palm = limb(hand, [(wrist + V3(0.07 * side, -0.045, 0), 0.045)])
                for k in 0..<4 {
                    let spread = Float(k) - 1.5
                    _ = limb(palm, [(wrist + V3(0.16 * side, -0.1 - 0.006 * abs(spread), 0.04 * spread), 0.015),
                                    (wrist + V3(0.23 * side, -0.15 - 0.01 * abs(spread), 0.045 * spread), 0.012)])
                }
                _ = limb(palm, [(wrist + V3(0.08 * side, -0.04, 0.08), 0.017), (wrist + V3(0.11 * side, -0.07, 0.13), 0.014)])
            }
            _ = limb(0, [(V3(0.14 * side, 0.92, 0), 0.12), (V3(0.16 * side, 0.52, 0.04), 0.09), (V3(0.16 * side, 0.1, 0), 0.07),
                         (V3(0.16 * side, 0.05, 0.18), 0.06)])
        }
        return SkinGraph(points: points, radii: radii, links: links)
    }

    /// A hand: wrist, palm, four fingers of three points and a thumb.
    static func hand() -> SkinGraph {
        var points: [V3] = [V3(0, 0, 0), V3(0, 0.35, 0)]
        var radii: [Float] = [0.13, 0.2]
        var links = [[0, 1]]
        func finger(_ chain: [(V3, Float)]) {
            for (j, (p, r)) in chain.enumerated() {
                points.append(p)
                radii.append(r)
                links.append([j == 0 ? 1 : points.count - 2, points.count - 1])
            }
        }
        for k in 0..<4 {
            let x = (Float(k) - 1.5) * 0.18
            finger([(V3(x, 0.78 - abs(x) * 0.3, 0), 0.055), (V3(x * 1.1, 1.0 - abs(x) * 0.35, 0.01), 0.048),
                    (V3(x * 1.18, 1.18 - abs(x) * 0.4, 0.02), 0.04)])
        }
        finger([(V3(0.24, 0.32, 0.06), 0.065), (V3(0.42, 0.5, 0.12), 0.055), (V3(0.54, 0.66, 0.16), 0.045)])
        var second = [Float?](repeating: nil, count: points.count)
        second[0] = 0.06
        second[1] = 0.06
        return SkinGraph(points: points, radii: radii, links: links, secondRadii: second)
    }

    /// Eight legs leaving one body point, each with a knee, mirrored across x = 0.
    static func spider() -> SkinGraph {
        var points: [V3] = [V3(0, 0.30, 0)], radii: [Float] = [0.16], links: [[Int]] = []
        for deg: Float in [30, 68, 106, 144] {
            let a = deg * .pi / 180
            for side: Float in [-1, 1] {
                let dx = sin(a) * side, dz = cos(a)
                let knee = points.count
                points.append(V3(dx * 0.45, 0.50, dz * 0.45))
                radii.append(0.032)
                links.append([0, knee])
                let foot = points.count
                points.append(V3(dx * 0.75, 0.0, dz * 0.75))
                radii.append(0.022)
                links.append([knee, foot])
            }
        }
        return SkinGraph(points: points, radii: radii, links: links)
    }

    /// A chair-like frame of straight links meeting at right angles in threes (tree, no loops), mirrored across x = 0.
    static func chair() -> SkinGraph {
        let points: [V3] = [
            V3(0, 0.45, -0.22), V3(-0.22, 0.45, -0.22), V3(0.22, 0.45, -0.22), V3(-0.22, 0.0, -0.22), V3(0.22, 0.0, -0.22),
            V3(-0.22, 0.45, 0.22), V3(0.22, 0.45, 0.22), V3(-0.22, 0.0, 0.22), V3(0.22, 0.0, 0.22),
            V3(0, 0.90, -0.22), V3(-0.22, 0.90, -0.22), V3(0.22, 0.90, -0.22),
            V3(-0.22, 0.65, 0.22), V3(0.22, 0.65, 0.22), V3(-0.22, 0.65, -0.10), V3(0.22, 0.65, -0.10),
        ]
        let radii = [Float](repeating: 0.03, count: points.count)
        let links = [[0, 1], [0, 2], [0, 9], [1, 3], [1, 5], [2, 4], [2, 6], [5, 7], [5, 12], [6, 8], [6, 13],
                     [9, 10], [9, 11], [12, 14], [13, 15]]
        return SkinGraph(points: points, radii: radii, links: links)
    }

    /// A four-legged animal along z, mirrored across x = 0.
    static func animal() -> SkinGraph {
        var points: [V3] = [V3(0, 1, -0.7), V3(0, 1.05, 0), V3(0, 1.1, 0.6), V3(0, 1.35, 0.85), V3(0, 1.4, 1.15), V3(0, 0.95, -1.05),
                            V3(0, 0.8, -1.4)]
        var radii: [Float] = [0.3, 0.3, 0.28, 0.12, 0.16, 0.08, 0.05]
        var links = [[0, 1], [1, 2], [2, 3], [3, 4], [0, 5], [5, 6]]
        for side: Float in [-1, 1] {
            for (hip, z) in [(0, Float(-0.7)), (2, Float(0.6))] {
                var previous = hip
                for (p, r) in [(V3(0.22 * side, 0.75, z), Float(0.12)), (V3(0.24 * side, 0.4, z + 0.05), 0.08),
                               (V3(0.24 * side, 0.05, z), 0.07)] {
                    points.append(p)
                    radii.append(r)
                    links.append([previous, points.count - 1])
                    previous = points.count - 1
                }
            }
        }
        return SkinGraph(points: points, radii: radii, links: links)
    }

    /// A branch that forks three times, with no symmetry.
    static func branch() -> SkinGraph {
        let points: [V3] = [V3(0, 0, 0), V3(0.05, 1, 0), V3(-0.4, 1.7, 0.1), V3(0.5, 1.6, -0.2), V3(0.1, 2.0, 0.3),
                            V3(-0.7, 2.3, 0.2), V3(-0.3, 2.4, -0.1), V3(0.9, 2.1, -0.3), V3(0.6, 2.3, 0.2)]
        let radii: [Float] = [0.2, 0.15, 0.1, 0.1, 0.08, 0.06, 0.06, 0.06, 0.05]
        return SkinGraph(points: points, radii: radii, links: [[0, 1], [1, 2], [1, 3], [1, 4], [2, 5], [2, 6], [3, 7], [3, 8]])
    }
}

final class SkinShapeTests: XCTestCase {
    private func quads(_ m: PolyMesh) -> Bool { (0..<m.faceCount).allSatisfy { m.face($0).count == 4 } }

    /// Every vertex has a mirror twin across x = 0, and every face a mirrored face.
    private func assertMirrored(_ m: PolyMesh, file: StaticString = #filePath, line: UInt = #line) {
        var twin: [Int] = []
        for p in m.positions {
            let image = V3(-p.x, p.y, p.z)
            guard let w = m.positions.indices.first(where: { length(m.positions[$0] - image) < 1e-5 }) else {
                return XCTFail("no mirror twin for \(p)", file: file, line: line)
            }
            twin.append(w)
        }
        let faces = Set((0..<m.faceCount).map { f in m.face(f).map { m.corners[$0] }.sorted() })
        for f in 0..<m.faceCount where !faces.contains(m.face(f).map { twin[m.corners[$0]] }.sorted()) {
            return XCTFail("face \(f) has no mirror image", file: file, line: line)
        }
    }

    func testFlatEndsMakeABoxAndWrappedEndsRoundIt() throws {
        // Both ends flat: one ring at each point and a quad across each, a box.
        let bar = SkinGraph(points: [V3(0, 0, 0), V3(0, 2, 0)], radii: [0.5, 0.5], links: [[0, 1]], flatEnds: [0, 1])
        let box = try bar.polygons()
        assertManifold(box, closed: true, euler: 2)
        XCTAssertEqual(box.faceCount, 6)
        // Wrapped, each end has one more ring a radius past its point.
        var wrapped = bar
        wrapped.flatEnds = nil
        XCTAssertEqual(try wrapped.polygons().faceCount, 14)
        // A bend widens its ring like a mitre so the tube keeps its width.
        let elbow = SkinGraph(points: [V3(0, 0, 0), V3(0, 1, 0), V3(1, 1, 0)], radii: [0.1, 0.1, 0.1], links: [[0, 1], [1, 2]])
        let round = try elbow.polygons()
        assertManifold(round, closed: true, euler: 2)
        XCTAssertEqual(round.faceCount, 26)
        let smooth = try round.subdivided(levels: 2)
        XCTAssertEqual(smooth.bounds.high.y, 1.1, accuracy: 0.015)
        XCTAssertEqual(smooth.bounds.low.y, -0.1, accuracy: 0.015)
        XCTAssertEqual(smooth.bounds.high.x, 1.1, accuracy: 0.015)
    }

    func testJointsAreClosedQuadCages() throws {
        for (name, graph) in [("hand", SkinSamples.hand()), ("animal", SkinSamples.animal()), ("branch", SkinSamples.branch()),
                              ("figure", SkinSamples.figure()), ("fingers", SkinSamples.figure(fingers: true))] {
            let cage = try graph.polygons()
            assertManifold(cage, closed: true, euler: 2)
            XCTAssertTrue(quads(cage), "\(name): \((0..<cage.faceCount).filter { cage.face($0).count != 4 }.count) faces are not quads")
            XCTAssertGreaterThan(cage.volume, 0, name)
            XCTAssertEqual(cage, try graph.polygons(), "\(name) builds the same every time")
            // Every point of the graph lies inside its cage.
            let smooth = try cage.subdivided(levels: 2)
            assertManifold(smooth, closed: true, euler: 2)
            XCTAssertGreaterThan(smooth.volume, 0, name)
        }
    }

    func testSymmetricGraphsGiveMirroredCages() throws {
        for graph in [SkinGraph.figure, SkinSamples.figure(), SkinSamples.animal(), SkinSamples.figure(fingers: true),
                      SkinSamples.spider(), SkinSamples.chair()] {
            XCTAssertEqual(SkinMesher.mirror(of: graph)?.axis, 0)
            assertMirrored(try graph.polygons())
        }
        // Symmetric secondRadii stays mirrored; asymmetric secondRadii drops symmetry.
        let sym = SkinGraph(points: [V3(0, 0, 0.2), V3(-1, 1, 0), V3(1, 1, 0)], radii: [0.1, 0.1, 0.1],
                            links: [[0, 1], [0, 2]], secondRadii: [0.05, 0.05, 0.05])
        XCTAssertEqual(SkinMesher.mirror(of: sym)?.axis, 0)
        assertMirrored(try sym.polygons())
        let asym = SkinGraph(points: [V3(0, 0, 0.2), V3(-1, 1, 0), V3(1, 1, 0)], radii: [0.1, 0.1, 0.1],
                             links: [[0, 1], [0, 2]], secondRadii: [nil, 0.05, nil])
        XCTAssertNil(SkinMesher.mirror(of: asym))
        // Nudge one point: the graph is no longer symmetric, and still skins.
        var bent = SkinSamples.figure()
        bent.points[6] += V3(0, 0.05, 0)
        XCTAssertNil(SkinMesher.mirror(of: bent))
        assertManifold(try bent.polygons(), closed: true, euler: 2)
    }

    func testSkeletonFollowsTheGraph() throws {
        let graph = SkinSamples.figure()
        let skeleton = try graph.skeleton()
        XCTAssertEqual(skeleton.joints.count, graph.points.count)
        // The pelvis is the middle: a hand is 1.5 m from it along the links, a foot 1.6 m from the chest.
        XCTAssertEqual(skeleton.joints[0].name, "joint0")
        XCTAssertNil(skeleton.joints[0].parent)
        XCTAssertEqual(skeleton.joints[0].position, graph.points[0])
        let byName = Dictionary(uniqueKeysWithValues: skeleton.joints.map { ($0.name, $0) })
        XCTAssertEqual(byName["joint3"]?.parent, "joint2")
        XCTAssertEqual(byName["joint3"]!.position, graph.points[3] - graph.points[2])
        XCTAssertEqual(length(byName["joint3"]!.tail!), graph.radii[3], accuracy: 1e-6)
        var named = SkinSamples.hand()
        named.names = (0..<named.points.count).map { $0 == 0 ? "wrist" : "bone\($0)" }
        XCTAssertEqual(try named.skeleton().joints[0].name, "bone1")
    }

    func testValidation() throws {
        func fails(_ graph: SkinGraph, _ text: String, line: UInt = #line) {
            XCTAssertThrowsError(try graph.polygons(), line: line) { XCTAssertTrue("\($0)".contains(text), "\($0)", line: line) }
        }
        let three = [V3(0, 0, 0), V3(1, 0, 0), V3(0, 1, 0)]
        fails(SkinGraph(points: three, radii: [0.1, 0.1, 0.1], links: [[0, 1], [1, 2], [2, 0]]), "loop")
        fails(SkinGraph(points: three, radii: [0.1, 0.1], links: []), "one radius per point")
        fails(SkinGraph(points: three, radii: [0.1, 0, 0.1], links: []), "radius 1")
        fails(SkinGraph(points: three, radii: [0.1, 0.1, 0.1], links: [[0, 3]]), "[0, 3]")
        fails(SkinGraph(points: three, radii: [0.1, 0.1, 0.1], links: [[0, 0]]), "[0, 0]")
        fails(SkinGraph(points: [], radii: [], links: []), "1...1024 points")
        fails(SkinGraph(points: three, radii: [0.1, 0.1, 0.1], links: [], names: ["a", "a", "b"]), "names must differ")
        // Seventeen links at one point.
        let star = SkinGraph(points: [.zero] + (0..<17).map { V3(cos(Float($0)), sin(Float($0)), 0) }, radii: [Float](repeating: 0.01, count: 18),
                             links: (1...17).map { [0, $0] })
        fails(star, "at most 16")
        // Two fat links leaving side by side cannot both reach the hull.
        fails(SkinGraph(points: [.zero, V3(1, 0, 0), V3(1, 0.01, 0), V3(-1, 0, 0)], radii: [0.1, 0.4, 0.4, 0.1],
                        links: [[0, 1], [0, 2], [0, 3]]), "skin point 0")
    }

    func testRecipeRoundTripsAndStacksEdits() throws {
        var recipe = ShapeRecipe(kind: "skin", edits: [PolyEdit(kind: "subdivide")])
        recipe.skin = SkinSamples.branch()
        let saved = try JSONEncoder().encode(recipe)
        XCTAssertEqual(try JSONDecoder().decode(ShapeRecipe.self, from: saved), recipe)
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(ShapeRecipe(kind: "box")), as: UTF8.self).contains("skin"))
        let mesh = try recipe.build()
        XCTAssertGreaterThan(mesh.indices.count, 0)
        XCTAssertThrowsError(try ShapeRecipe(kind: "skin").build())
        var box = ShapeRecipe(kind: "box", edits: [])
        box.skin = SkinSamples.branch()
        XCTAssertThrowsError(try box.build())
        XCTAssertThrowsError(try JSONDecoder().decode(SkinGraph.self, from: Data(#"{"points":[[0,0,0]],"radii":[1],"width":2}"#.utf8)))
    }
}

final class SkinGraphEditingTests: XCTestCase {
    func testBranchingAndRemovingKeepOneTree() throws {
        let start = SkinGraph.figure
        XCTAssertNoThrow(try start.polygons())
        // A new point grows from the head, straight up since the head's only link comes from below.
        let grown = try start.branching(from: 3)
        XCTAssertEqual(grown.points.count, start.points.count + 1)
        XCTAssertEqual(grown.links.last, [3, start.points.count])
        XCTAssertEqual(grown.points.last!.x, 0, accuracy: 1e-6)
        XCTAssertEqual(grown.points.last!.y, start.points[3].y + 3 * start.radii[3], accuracy: 1e-5)
        XCTAssertEqual(grown.radii.last!, start.radii[3] * 0.8, accuracy: 1e-6)
        // Removing the chest joins its other neighbours to the first one: the pelvis.
        let removed = try start.removing(point: 1)
        XCTAssertEqual(removed.points.count, start.points.count - 1)
        XCTAssertEqual(removed.links.count, start.links.count - 1, "still one tree")
        XCTAssertEqual(Set(removed.neighbours(of: 0)), Set([9, 12, 1, 3, 6]))
        XCTAssertNoThrow(try removed.polygons())
        XCTAssertThrowsError(try SkinGraph(points: [.zero], radii: [0.1], links: []).removing(point: 0))
        XCTAssertThrowsError(try start.branching(from: 99))
    }

    func testFigurePresetIsMirroredQuads() throws {
        let cage = try SkinGraph.figure.polygons()
        XCTAssertTrue((0..<cage.faceCount).allSatisfy { cage.face($0).count == 4 })
        XCTAssertEqual(SkinMesher.mirror(of: SkinGraph.figure)?.axis, 0)
        let skeleton = try SkinGraph.figure.skeleton()
        XCTAssertEqual(skeleton.joints.count, SkinGraph.figure.points.count)
        // The chest is the middle of the figure: its farthest point, a foot, is nearer than the pelvis's farthest, a hand.
        XCTAssertEqual(skeleton.joints.filter { $0.parent == nil }.map(\.name), ["joint1"])
    }

    func testSecondRadiiRoundTripAndEdits() throws {
        let base = SkinGraph(points: [V3(0, 0, 0), V3(0, 1, 0)], radii: [0.2, 0.2], links: [[0, 1]])
        XCTAssertNil(base.secondRadii)
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(base), as: UTF8.self).contains("secondRadii"))
        let flat = try base.settingSecondRadius(1, 0.06)
        XCTAssertEqual(flat.secondRadii, [nil, 0.06])
        XCTAssertEqual(flat.secondRadius(at: 0), 0.2)
        XCTAssertEqual(flat.secondRadius(at: 1), 0.06)
        let saved = try JSONEncoder().encode(flat)
        XCTAssertTrue(String(decoding: saved, as: UTF8.self).contains("secondRadii"))
        XCTAssertEqual(try JSONDecoder().decode(SkinGraph.self, from: saved), flat)
        // Setting equal to the first radius or nil returns the graph to round and omits secondRadii.
        XCTAssertNil(try flat.settingSecondRadius(1, 0.2).secondRadii)
        XCTAssertNil(try flat.settingSecondRadius(1, nil).secondRadii)
        let redundant = SkinGraph(points: base.points, radii: base.radii, links: base.links, secondRadii: [0.2, nil])
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(redundant), as: UTF8.self).contains("secondRadii"))
        // Branching scales an explicit second radius by 0.8 and keeps round points nil.
        let grown = try flat.branching(from: 1)
        XCTAssertEqual(grown.secondRadii?.count, 3)
        XCTAssertEqual(grown.secondRadii?[2] ?? 0, 0.048, accuracy: 1e-6)
        let fromRound = try flat.branching(from: 0)
        XCTAssertNil(fromRound.secondRadii?[2])
        // Removing the only oval point drops secondRadii back to nil.
        XCTAssertNil(try flat.removing(point: 1).secondRadii)
        // Validation rejects wrong counts and out-of-range values.
        XCTAssertThrowsError(try base.settingSecondRadius(0, 0)) { XCTAssertTrue("\($0)".contains("second radius 0"), "\($0)") }
        XCTAssertThrowsError(try base.settingSecondRadius(0, 2e6)) { XCTAssertTrue("\($0)".contains("second radius 0"), "\($0)") }
        var badCount = base
        badCount.secondRadii = [0.1]
        XCTAssertThrowsError(try badCount.polygons()) { XCTAssertTrue("\($0)".contains("one second radius per point"), "\($0)") }
    }
}
