import XCTest
@testable import Meridian

final class SculptTests: XCTestCase {
    private let front = V3(0, 0, 1), up = V3(0, 1, 0), right = V3(1, 0, 0)

    // MARK: Building

    func testBallBecomesASculptAndComesBack() throws {
        let mesh = try SculptFixtures.ball(16)
        let (sculpt, source) = try Sculpt.build(mesh)
        XCTAssertEqual(sculpt.vertexCount, mesh.vertexCount)
        XCTAssertEqual(sculpt.faceCount, mesh.faceCount)
        XCTAssertEqual(sculpt.triangleCount, 2 * mesh.faceCount)
        XCTAssertEqual(Set(source).count, mesh.vertexCount)
        for v in 0..<sculpt.vertexCount {
            XCTAssertEqual(sculpt.position(v), mesh.positions[source[v]])
            XCTAssertEqual(length(sculpt.normal(v)), 1, accuracy: 1e-5)
            XCTAssertGreaterThan(dot(sculpt.normal(v), sculpt.position(v)), 0.99)
            XCTAssertFalse(sculpt.isBorder(v))
            XCTAssertEqual(sculpt.neighbors(v).count, sculpt.faces(around: v).count)
        }
        XCTAssertEqual(sculpt.volume, 4.0 / 3.0 * .pi, accuracy: 0.03)
        XCTAssertEqual(sculpt.bounds.low.x, -1, accuracy: 1e-6)
        XCTAssertEqual(sculpt.bounds.high.y, 1, accuracy: 1e-6)

        let back = try sculpt.polyMesh()
        XCTAssertEqual(back.vertexCount, mesh.vertexCount)
        XCTAssertEqual(back.faceCount, mesh.faceCount)
        XCTAssertEqual(back.positions, sculpt.positions)
        for f in 0..<back.faceCount { XCTAssertEqual(back.faceVertices(f), sculpt.corners(f)) }
        // Going round again changes nothing: the sculpt's order is its own.
        let again = try Sculpt(back)
        XCTAssertEqual(again, sculpt)

        let drawn = sculpt.mesh()
        XCTAssertEqual(drawn.vertices.count, sculpt.vertexCount)
        XCTAssertEqual(drawn.indices.count, 3 * sculpt.triangleCount)
        for (v, vertex) in drawn.vertices.enumerated() {
            XCTAssertEqual(vertex.position, sculpt.position(v))
            XCTAssertEqual(vertex.normal, sculpt.normal(v))
        }
    }

    func testNeighborsWalkCounterclockwise() throws {
        let sculpt = try Sculpt(SculptFixtures.ball(6))
        for v in 0..<sculpt.vertexCount {
            let ring = sculpt.neighbors(v), p = sculpt.position(v), n = sculpt.normal(v)
            XCTAssertGreaterThanOrEqual(ring.count, 3)
            for (i, a) in ring.enumerated() {
                let b = ring[(i + 1) % ring.count]
                XCTAssertGreaterThan(dot(cross(sculpt.position(a) - p, sculpt.position(b) - p), n), 0)
            }
        }
    }

    func testPolygonsTrianglesSeamsAndPartsSurvive() throws {
        // A box with two five sided faces that meet at a peak, its own UVs on every face, and three parts.
        let positions = [V3(-1, 0, -1), V3(1, 0, -1), V3(1, 0, 1), V3(-1, 0, 1), V3(-1, 2, -1), V3(1, 2, -1), V3(1, 2, 1), V3(-1, 2, 1), V3(0, 2.5, 1.5)]
        let faces = [[0, 1, 2, 3], [4, 5, 1, 0], [5, 6, 2, 1], [6, 8, 7, 3, 2], [7, 4, 0, 3], [7, 8, 6, 5, 4]]
        let square = [V2(0, 0), V2(1, 0), V2(1, 1), V2(0, 1)]
        let uvs = faces.map { $0.count == 4 ? square : [V2(0, 0), V2(1, 0), V2(1, 1), V2(0.5, 1.5), V2(0, 1)] }
        let mesh = try PolyMesh(positions: positions, faces: faces, uvs: uvs, parts: [0, 1, 1, 1, 1, 2])
        let sculpt = try Sculpt(mesh)
        XCTAssertEqual(sculpt.vertexCount, 9)
        XCTAssertEqual(sculpt.faceCount, 4 + 3 + 3)
        XCTAssertEqual(sculpt.triangleCount, 2 * 4 + 3 + 3)
        XCTAssertTrue(sculpt.hasUVs)
        XCTAssertEqual(Set((0..<sculpt.faceCount).map(sculpt.part)), [0, 1, 2])
        XCTAssertEqual(sculpt.volume, 8.6, accuracy: 0.4)
        SculptFixtures.assertSound(sculpt)

        // Every corner is a seam here, so the drawn mesh has a vertex per face corner, with the right UV.
        let drawn = sculpt.mesh()
        XCTAssertGreaterThan(drawn.vertices.count, sculpt.vertexCount)
        let found = Set(drawn.vertices.map { [$0.uv.x, $0.uv.y] })
        XCTAssertEqual(found, [[0, 0], [1, 0], [1, 1], [0, 1], [0.5, 1.5]])
        for i in stride(from: 0, to: drawn.indices.count, by: 3) {
            let a = drawn.vertices[Int(drawn.indices[i])], b = drawn.vertices[Int(drawn.indices[i + 1])], c = drawn.vertices[Int(drawn.indices[i + 2])]
            XCTAssertGreaterThan(length(cross(b.position - a.position, c.position - a.position)), 0.1)
            XCTAssertEqual(length(a.normal), 1, accuracy: 1e-4)
        }
        // The polygons come back with their UVs and parts.
        let back = try sculpt.polyMesh()
        XCTAssertEqual(back.faceCount, 10)
        XCTAssertEqual(Set(back.parts), [0, 1, 2])
        XCTAssertEqual(Set(back.uvs.map { [$0.x, $0.y] }), found)
    }

    func testRenderMeshWeldsAndKeepsOpenBorders() throws {
        let sheet = try SculptFixtures.sheet(8).mesh()
        // Unshared vertices, as an importer would deliver them.
        var loose: [Vertex] = [], indices: [UInt32] = []
        for i in sheet.indices {
            indices.append(UInt32(loose.count))
            loose.append(sheet.vertices[Int(i)])
        }
        let sculpt = try Sculpt(Mesh(vertices: loose, indices: indices))
        XCTAssertEqual(sculpt.vertexCount, 81)
        XCTAssertEqual(sculpt.faceCount, 128)
        XCTAssertEqual((0..<81).filter(sculpt.isBorder).count, 32)
        for v in 0..<81 { XCTAssertEqual(sculpt.normal(v).y, 1, accuracy: 1e-6) }
        // Two sheets are two shells, and stay two.
        var far = sheet.vertices
        for i in far.indices { far[i].position.y += 3 }
        let pair = try Sculpt.build([(sheet, 0), (Mesh(vertices: far, indices: sheet.indices), 1)])
        XCTAssertEqual(pair.vertexCount, 162)
        XCTAssertEqual(Set(pair.topology.shells).count, 2)
        XCTAssertEqual(Set((0..<pair.faceCount).map(pair.part)), [0, 1])
    }

    func testBadSurfacesAreRefusedWithAReason() throws {
        // Three faces on one edge.
        // Two tetrahedra that share one edge: four faces meet there.
        let points = [V3(0, 0, 0), V3(0, 1, 0), V3(1, 0, 0), V3(0.5, 0, 1), V3(-1, 0, 0), V3(-0.5, 0, -1)]
        let tetrahedra: [UInt32] = [0, 1, 2, 0, 3, 1, 1, 3, 2, 0, 2, 3, 0, 4, 1, 0, 1, 5, 1, 4, 5, 0, 5, 4]
        let touching = Mesh(vertices: points.map { Vertex(position: $0, normal: V3(0, 1, 0), uv: .zero) }, indices: tetrahedra)
        XCTAssertThrowsError(try Sculpt(touching)) { XCTAssertTrue("\($0)".contains("not a clean skin at"), "\($0)") }
        // A stray triangle hung on an edge of a sheet is cut loose, not refused.
        let corners = [V3(0, 0, 0), V3(1, 0, 0), V3(0, 1, 0), V3(0, -1, 0), V3(0, 0, 1)]
        let fin = try Sculpt(Mesh(vertices: corners.map { Vertex(position: $0, normal: V3(0, 0, 1), uv: .zero) }, indices: [0, 1, 2, 1, 0, 3, 0, 1, 4]))
        XCTAssertEqual(fin.faceCount, 3)
        XCTAssertEqual(Set(fin.topology.shells).count, 2)
        SculptFixtures.assertSound(fin)
        XCTAssertThrowsError(try Sculpt(Mesh(vertices: [], indices: []))) { XCTAssertTrue("\($0)".contains("at least one face"), "\($0)") }
    }

    // MARK: Queries

    func testQueriesMatchABruteSearchAndFollowTheSurface() throws {
        var sculpt = try Sculpt(SculptFixtures.ball(24))
        let hit = try XCTUnwrap(sculpt.raycast(from: V3(0.2, 0.1, 5), direction: V3(0, 0, -1)))
        XCTAssertEqual(hit.position.x, 0.2, accuracy: 1e-5)
        XCTAssertEqual(hit.position.y, 0.1, accuracy: 1e-5)
        XCTAssertEqual(length(hit.position), 1, accuracy: 3e-3)
        XCTAssertEqual(hit.distance, 5 - hit.position.z, accuracy: 1e-5)
        XCTAssertGreaterThan(dot(hit.normal, normalized(hit.position)), 0.999)
        XCTAssertEqual(hit.weights.x + hit.weights.y + hit.weights.z, 1, accuracy: 1e-5)
        XCTAssertNil(sculpt.raycast(from: V3(3, 0, 5), direction: V3(0, 0, -1)))
        XCTAssertNil(sculpt.raycast(from: V3(0, 0, 5), direction: V3(0, 0, -1), within: 3))
        // From inside, only a ray allowed to hit back faces finds the wall.
        XCTAssertNotNil(sculpt.raycast(from: .zero, direction: right))
        XCTAssertNil(sculpt.raycast(from: .zero, direction: right, frontOnly: true))

        let near = try XCTUnwrap(sculpt.closest(to: V3(0, 2, 0)))
        XCTAssertEqual(near.distance, 1, accuracy: 1e-5)
        XCTAssertEqual(near.position.y, 1, accuracy: 1e-5)
        XCTAssertNil(sculpt.closest(to: V3(0, 2, 0), within: 0.5))

        let center = normalized(V3(0.3, 0.5, 0.8))
        let brute = (0..<sculpt.vertexCount).filter { length(sculpt.position($0) - center) <= 0.4 }
        XCTAssertEqual(sculpt.vertices(within: 0.4, of: center), brute)
        XCTAssertFalse(brute.isEmpty)

        // After a stroke the same questions see the new surface, with nothing rebuilt.
        let stroke = SculptStroke(.draw, BrushStroke(samples: SculptFixtures.arc(front, up, from: -0.3, to: 0.3), radius: 0.3, strength: 1))
        try sculpt.apply(stroke)
        let raised = try XCTUnwrap(sculpt.raycast(from: V3(0, 0, 5), direction: V3(0, 0, -1)))
        XCTAssertEqual(raised.position.z, 1.15, accuracy: 0.015)
        XCTAssertEqual(try XCTUnwrap(sculpt.closest(to: V3(0, 0, 2))).distance, 2 - raised.position.z, accuracy: 0.01)
        let moved = (0..<sculpt.vertexCount).filter { length(sculpt.position($0) - V3(0, 0, 1.15)) <= 0.1 }
        XCTAssertEqual(sculpt.vertices(within: 0.1, of: V3(0, 0, 1.15)), moved)
        XCTAssertFalse(moved.isEmpty)
    }

    func testPathsLandOnTheSculptAsItIsNow() throws {
        var sculpt = try Sculpt(SculptFixtures.ball(48, radius: 0.5))
        let view = InspectionView(framing: V3(repeating: -0.5), V3(repeating: 0.5), yaw: 0, pitch: 0)
        let path = BrushPath(pixels: [V2(0.4, 0.5), V2(0.5, 0.45), V2(0.6, 0.5)], view: view, curved: true)
        let before = try path.samples(on: sculpt, step: 0.01)
        XCTAssertEqual(before.count, 1)
        XCTAssertTrue(before[0].allSatisfy { abs(length($0.position) - 0.5) < 2e-3 && dot($0.normal ?? .zero, normalized($0.position)) > 0.99 })
        // The same picture path after a stroke lies on the raised surface: nothing is rebuilt in between.
        try sculpt.apply(SculptStroke(.draw, BrushStroke(samples: before[0], radius: 0.1, strength: 1)))
        let after = try path.samples(on: sculpt, step: 0.01)
        XCTAssertEqual(after[0].count, before[0].count, accuracy: 2)
        let middle = after[0][after[0].count / 2]
        XCTAssertEqual(length(middle.position), 0.55, accuracy: 0.006)
        // Points go to the nearest place of the surface, and a path that misses in the picture is refused.
        let near = try BrushPath(points: [V3(0, 0, 2)]).samples(on: sculpt, step: 0.05)
        XCTAssertEqual(near[0][0].position.z, try XCTUnwrap(sculpt.closest(to: V3(0, 0, 2))).position.z)
        XCTAssertThrowsError(try BrushPath(pixels: [V2(0, 0)], view: view).samples(on: sculpt, step: 0.02))
    }

    // MARK: Strokes

    private func height(_ sculpt: Sculpt, _ direction: V3) throws -> Float {
        let n = normalized(direction)
        return try XCTUnwrap(sculpt.raycast(from: n * 5, direction: -n)).position.z / n.z
    }

    func testDrawRaisesItsDepthWhateverTheSpacing() throws {
        let ball = try Sculpt(SculptFixtures.ball(48))
        var peaks: [Float] = []
        for spacing in [Float(0.05), 0.1, 0.2, 0.4] {
            var sculpt = ball
            let path = SculptFixtures.arc(front, up, from: -0.6, to: 0.6, count: 13)
            try sculpt.apply(SculptStroke(.draw, BrushStroke(samples: path, radius: 0.25, strength: 0.8, spacing: spacing)))
            // Depth 0.5 of the radius at strength 0.8.
            let peak = try XCTUnwrap(sculpt.raycast(from: V3(0, 0, 5), direction: V3(0, 0, -1))).position.z - 1
            peaks.append(peak)
            XCTAssertEqual(peak, 0.1, accuracy: 0.008, "spacing \(spacing)")
            // Nothing outside the brush moved, and the far side is untouched.
            for v in 0..<sculpt.vertexCount where abs(ball.position(v).x) > 0.26 || ball.position(v).z < 0.5 {
                XCTAssertEqual(sculpt.position(v), ball.position(v))
            }
            XCTAssertGreaterThan(sculpt.volume, ball.volume + 0.02)
        }
        XCTAssertLessThan(peaks.max()! - peaks.min()!, 0.006)

        // Going over the same ground again adds nothing unless the stroke accumulates.
        var twice = ball, building = ball
        let there = SculptFixtures.arc(front, up, from: -0.6, to: 0.6, count: 13)
        let back = there + there.reversed() + there
        try twice.apply(SculptStroke(.draw, BrushStroke(samples: back, radius: 0.25, strength: 0.8)))
        try building.apply(SculptStroke(.draw, BrushStroke(samples: back, radius: 0.25, strength: 0.8), accumulate: true))
        XCTAssertEqual(try XCTUnwrap(twice.raycast(from: V3(0, 0, 5), direction: V3(0, 0, -1))).position.z - 1, 0.1, accuracy: 0.008)
        // Each pass rides on the last, a little farther out, so its dabs are a little farther apart.
        XCTAssertEqual(try XCTUnwrap(building.raycast(from: V3(0, 0, 5), direction: V3(0, 0, -1))).position.z - 1, 0.27, accuracy: 0.03)

        // Inverted, the same stroke cuts as deep as it raised.
        var cut = ball
        try cut.apply(SculptStroke(.draw, BrushStroke(samples: there, radius: 0.25, strength: 0.8), invert: true))
        XCTAssertEqual(try XCTUnwrap(cut.raycast(from: V3(0, 0, 5), direction: V3(0, 0, -1))).position.z - 1, -0.1, accuracy: 0.008)
    }

    private func everyBrush(mirror: Bool = false) -> [SculptStroke] {
        let symmetry = BrushSymmetry(mirror: mirror ? ["x"] : [])
        return SculptBrush.allCases.filter { $0 != .simplify }.enumerated().map { i, brush in
            let t = Float(i) * 0.37
            let a = normalized(V3(sinf(t) * 0.5, cosf(t * 1.7) * 0.4, 1)), b = normalized(cross(a, V3(cosf(t), sinf(t), 0.2)))
            var stroke = SculptStroke(brush, BrushStroke(samples: SculptFixtures.arc(a, b, from: -0.35, to: 0.4, count: 7, pressure: 0.9),
                                                         radius: 0.22 + 0.01 * Float(i % 5), strength: 0.7, spacing: 0.25, symmetry: symmetry))
            stroke.autosmooth = i % 4 == 1 ? 0.3 : 0
            stroke.frontOnly = i % 3 == 0
            stroke.connected = i % 5 == 2
            return stroke
        }
    }

    func testLiveStrokesEqualFinishedOnesOnAnyNumberOfThreads() throws {
        var whole = try Sculpt(SculptFixtures.ball(40))
        try whole.setMasks((0..<whole.vertexCount).map { whole.position($0).y > 0.7 ? 1 : 0 })
        var live = whole, single = whole, again = whole
        var keys: [String] = []
        for stroke in everyBrush() {
            let before = whole
            let change = try whole.apply(stroke)
            XCTAssertFalse(change.isEmpty, "\(stroke.brush) did nothing")
            XCTAssertNotEqual(whole, before, "\(stroke.brush)")
            keys.append(whole.contentKey())

            // Fed a few samples at a time, with the surface read in between.
            var empty = stroke
            empty.stroke.samples = []
            let session = try SculptSession(live, stroke: empty)
            var update = SculptUpdate()
            for sample in stroke.stroke.samples {
                update.join(try session.add(sample))
                XCTAssertNotNil(session.sculpt.closest(to: sample.position))
            }
            XCTAssertEqual(session.stroke.stroke.samples, stroke.stroke.samples)
            // Lifting the pointer works the stretch past the last dab.
            update.join(session.end())
            XCTAssertTrue(session.end().isEmpty)
            XCTAssertEqual(session.finish().update.vertexPages, change.update.vertexPages, "\(stroke.brush)")
            XCTAssertEqual(Set(update.vertexPages).isSuperset(of: change.update.vertexPages), true, "\(stroke.brush)")
            live = session.sculpt
            XCTAssertEqual(live, whole, "\(stroke.brush) drawn live differs from the finished stroke")

            try SculptThreads.$limit.withValue(1) { _ = try single.apply(stroke) }
            XCTAssertEqual(single, whole, "\(stroke.brush) depends on the number of threads")
            try again.apply(stroke)
            SculptFixtures.assertSound(whole, "\(stroke.brush)")
            XCTAssertEqual(again.contentKey(), keys.last, "\(stroke.brush) is not repeatable")
        }
        XCTAssertEqual(Set(keys).count, keys.count)
        // The mask held what it covered through every brush but the mask brush itself.
        var held = try Sculpt(SculptFixtures.ball(40))
        try held.setMasks((0..<held.vertexCount).map { held.position($0).y > 0.2 ? 1 : 0 })
        let start = held
        try held.apply(everyBrush().filter { !$0.brush.isPainting })
        for v in 0..<held.vertexCount where start.mask(v) == 1 { XCTAssertEqual(held.position(v), start.position(v)) }
        XCTAssertGreaterThan(SculptFixtures.largestMove(held, start), 0.01)
    }

    func testMirroredStrokesAreExactAndNoDeeperOnThePlane() throws {
        let ball = try Sculpt(SculptFixtures.ball(40))
        let pairs = SculptFixtures.mirrorPairs(ball)
        XCTAssertFalse(pairs.contains(-1))
        func assertSymmetric(_ s: Sculpt, _ what: String) {
            var worst: Float = 0
            for v in 0..<s.vertexCount {
                let p = s.position(v), q = s.position(pairs[v])
                worst = max(worst, abs(p.x + q.x), abs(p.y - q.y), abs(p.z - q.z), abs(s.mask(v) - s.mask(pairs[v])))
                let n = s.normal(v), m = s.normal(pairs[v])
                worst = max(worst, abs(n.x + m.x), abs(n.y - m.y), abs(n.z - m.z))
            }
            XCTAssertEqual(worst, 0, "\(what) is not an exact mirror image")
            SculptFixtures.assertSound(s, what)
        }
        assertSymmetric(ball, "the ball")

        // Along the mirror plane: symmetric to the bit, and as deep as without the mirror.
        let along = SculptFixtures.arc(front, up, from: -0.5, to: 0.5, count: 11)
        for brush in [SculptBrush.draw, .clay, .inflate, .crease, .layer, .flatten, .smooth, .pinch, .mask] {
            var plain = ball, mirrored = ball
            if brush == .flatten || brush == .smooth || brush == .pinch {
                let bump = SculptStroke(.draw, BrushStroke(samples: along, radius: 0.2, strength: 1, symmetry: BrushSymmetry(mirror: ["x"])))
                try plain.apply(bump)
                mirrored = plain
            }
            let base = plain
            try plain.apply(SculptStroke(brush, BrushStroke(samples: along, radius: 0.3, strength: 0.8)))
            try mirrored.apply(SculptStroke(brush, BrushStroke(samples: along, radius: 0.3, strength: 0.8, symmetry: BrushSymmetry(mirror: ["x"]))))
            assertSymmetric(mirrored, "\(brush) along the plane")
            let moved = SculptFixtures.largestMove(plain, base)
            if brush != .mask {
                XCTAssertGreaterThan(moved, 0.01, "\(brush)")
                XCTAssertLessThan(SculptFixtures.largestMove(plain, mirrored), 0.04 * moved, "\(brush) goes deeper with the mirror on")
            } else {
                XCTAssertEqual(mirrored.masks.max() ?? 0, plain.masks.max() ?? 0, accuracy: 0.03)
                XCTAssertGreaterThan(mirrored.masks.max() ?? 0, 0.7)
            }
        }

        // Off the plane, and crossing it: still exact, for every brush.
        var sculpt = ball
        for stroke in everyBrush(mirror: true) {
            try sculpt.apply(stroke)
            assertSymmetric(sculpt, "\(stroke.brush)")
        }
        XCTAssertGreaterThan(SculptFixtures.largestMove(sculpt, ball), 0.05)
    }

    func testRadialSymmetryRepeatsAroundTheAxis() throws {
        var sculpt = try Sculpt(SculptFixtures.ball(40))
        let path = SculptFixtures.arc(normalized(V3(0, 0.3, 1)), right, from: -0.3, to: 0.3, count: 5)
        try sculpt.apply(SculptStroke(.draw, BrushStroke(samples: path, radius: 0.2, strength: 1, symmetry: BrushSymmetry(radial: 6, axis: "y"))))
        var heights: [Float] = []
        for k in 0..<6 {
            let angle = Float(k) * .pi / 3, d = normalized(V3(sinf(angle), 0.3, cosf(angle)))
            heights.append(length(try XCTUnwrap(sculpt.raycast(from: d * 5, direction: -d)).position) - 1)
        }
        for h in heights { XCTAssertEqual(h, 0.1, accuracy: 0.012) }
        let between = normalized(V3(sinf(.pi / 6), 0.3, cosf(.pi / 6)))
        XCTAssertEqual(length(try XCTUnwrap(sculpt.raycast(from: between * 5, direction: -between)).position) - 1, 0, accuracy: 0.01)
    }

    // MARK: Undo

    func testAStrokeCostsItsPagesAndUndoesExactly() throws {
        var sculpt = try Sculpt(SculptFixtures.ball(64))
        let start = sculpt
        let stroke = SculptStroke(.draw, BrushStroke(samples: SculptFixtures.arc(front, up, from: -0.1, to: 0.1, count: 3), radius: 0.12, strength: 1))
        let change = try sculpt.apply(stroke)
        XCTAssertNotEqual(sculpt, start)
        // Only pages near the stroke are new; the rest are shared with the state before.
        let replaced = sculpt.vertices.replaced(since: start.vertices)
        XCTAssertEqual(replaced, change.update.vertexPages.filter(replaced.contains))
        XCTAssertFalse(replaced.isEmpty)
        XCTAssertLessThan(replaced.count, sculpt.pageCount / 4)
        XCTAssertTrue(change.update.moved)
        let bounds = try XCTUnwrap(change.update.bounds)
        for v in 0..<sculpt.vertexCount where sculpt.position(v) != start.position(v) {
            let p = sculpt.position(v)
            XCTAssertTrue(p.x >= bounds.low.x && p.y >= bounds.low.y && p.z >= bounds.low.z && p.x <= bounds.high.x && p.y <= bounds.high.y && p.z <= bounds.high.z)
            XCTAssertTrue(change.update.vertexRanges(in: sculpt).contains { $0.contains(v) })
        }
        let after = sculpt
        try sculpt.undo(change)
        XCTAssertEqual(sculpt, start)
        XCTAssertEqual(sculpt.positions, start.positions)
        XCTAssertEqual((0..<sculpt.vertexCount).map(sculpt.normal), (0..<start.vertexCount).map(start.normal))
        XCTAssertEqual(try XCTUnwrap(sculpt.raycast(from: V3(0, 0, 5), direction: V3(0, 0, -1))).position.z, 1, accuracy: 2e-3)
        try sculpt.redo(change)
        XCTAssertEqual(sculpt, after)
        // An edit that does not fit the surface is refused and leaves it alone.
        XCTAssertThrowsError(try sculpt.redo(change)) { XCTAssertTrue("\($0)".contains("changed since"), "\($0)") }
        XCTAssertEqual(sculpt, after)
    }

    // MARK: Stroke files

    func testStrokesAreStrictAndRoundTrip() throws {
        var stroke = SculptStroke(.crease, BrushStroke(samples: [BrushSample(V3(0, 0, 1), normal: V3(0, 0, 1), pressure: 0.5)], radius: 0.2,
                                                       symmetry: BrushSymmetry(mirror: ["x"])), invert: true, depth: 0.3, pinch: 0.8)
        stroke.alpha = SculptAlpha(texture: "scales", rotation: .random, seed: 7, tile: 0.25, middle: 0.5)
        stroke.holdBorders = true
        let data = try JSONEncoder().encode(stroke)
        XCTAssertEqual(try JSONDecoder().decode(SculptStroke.self, from: data), stroke)
        // Defaults are not written.
        let plain = String(decoding: try JSONEncoder().encode(SculptStroke(.draw, BrushStroke(radius: 1))), as: UTF8.self)
        for key in ["invert", "depth", "autosmooth", "accumulate", "frontOnly", "alpha", "sameGroup"] { XCTAssertFalse(plain.contains(key), key) }

        func decode(_ json: String) throws -> SculptStroke { try JSONDecoder().decode(SculptStroke.self, from: Data(json.utf8)) }
        XCTAssertEqual(try decode(#"{"brush":"clay","stroke":{"radius":0.5}}"#).brush, .clay)
        XCTAssertThrowsError(try decode(#"{"brush":"clay","stroke":{"radius":0.5},"depht":1}"#)) { XCTAssertTrue("\($0)".contains("depht"), "\($0)") }
        XCTAssertThrowsError(try decode(#"{"brush":"clay","stroke":{"radius":0.5},"alpha":{"texture":"a","spin":1}}"#))
        XCTAssertThrowsError(try decode(#"{"brush":"mud","stroke":{"radius":0.5}}"#))

        var sculpt = try Sculpt(SculptFixtures.ball(8))
        let before = sculpt
        func refuse(_ message: String, _ edit: (inout SculptStroke) -> Void) {
            var bad = SculptStroke(.draw, BrushStroke(samples: [BrushSample(V3(0, 0, 1))], radius: 0.3))
            edit(&bad)
            XCTAssertThrowsError(try sculpt.apply(bad)) { XCTAssertTrue("\($0)".contains(message), "\($0)") }
            XCTAssertEqual(sculpt, before)
        }
        refuse("depth must be 0...2") { $0.depth = 3 }
        refuse("pinch must be 0...1") { $0.pinch = -0.1 }
        refuse("volume must be 0...1") { $0.volume = 2 }
        refuse("turn must be within") { $0.turn = 10 }
        refuse("autosmooth must be 0...1") { $0.autosmooth = 1.5 }
        refuse("group must be 0 or more") { $0.group = -1 }
        refuse("radius must be") { $0.stroke.radius = 0 }
        refuse("strength must be 0...1") { $0.stroke.strength = 2 }
        refuse("finite position") { $0.stroke.samples = [BrushSample(V3(.nan, 0, 0))] }
        refuse("No texture named moss") { $0.alpha = SculptAlpha(texture: "moss") }
        refuse("alpha middle must be") { $0.alpha = SculptAlpha(texture: "moss", middle: 1) }
        // A list of strokes is all or nothing, and names the one at fault.
        let good = SculptStroke(.draw, BrushStroke(samples: [BrushSample(V3(0, 0, 1))], radius: 0.3))
        var bad = good
        bad.depth = 9
        XCTAssertThrowsError(try sculpt.apply([good, bad])) { XCTAssertTrue("\($0)".contains("Stroke 1 (draw)"), "\($0)") }
        XCTAssertEqual(sculpt, before)
        // A stroke that misses the surface changes nothing and is not an error.
        let miss = SculptStroke(.draw, BrushStroke(samples: [BrushSample(V3(0, 0, 9))], radius: 0.3))
        XCTAssertTrue(try sculpt.apply(miss).isEmpty)
        XCTAssertEqual(sculpt, before)
    }
}
