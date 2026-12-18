import XCTest
@testable import Meridian

/// What sculpt mode needs of the engine beyond the brushes: a drawn falloff
/// curve, strokes kept to the groups in view, the lasso mask, what a viewer
/// uploads, symmetrize and the remesh that keeps mask and groups.
final class SculptViewingTests: XCTestCase {
    /// A ball whose upper half is group 1 and whose lower half is group 0.
    private func halves(_ n: Int = 24) throws -> Sculpt {
        var sculpt = try Sculpt(SculptFixtures.ball(n))
        try sculpt.apply(SculptMask(.normal, direction: V3(0, 1, 0)))
        try sculpt.apply(SculptGroups(.mask, group: 1))
        try sculpt.apply(SculptMask(.clear))
        return sculpt
    }

    private func encoded<T: Encodable>(_ value: T) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }

    // MARK: Falloff curve

    func testADrawnCurveShapesTheBrush() throws {
        let ball = try Sculpt(SculptFixtures.ball(32)), top = [BrushSample(V3(0, 1, 0), normal: V3(0, 1, 0))]
        func raised(_ curve: [Float]?, falloff: BrushFalloff = .smooth) throws -> Sculpt {
            var sculpt = ball
            try sculpt.apply(SculptStroke(.draw, BrushStroke(samples: top, radius: 0.4, strength: 1, falloff: falloff, curve: curve)))
            return sculpt
        }
        // Two values from one to nothing are the linear falloff.
        let straight = try raised([1, 0]), linear = try raised(nil, falloff: .linear)
        XCTAssertLessThan(SculptFixtures.largestMove(straight, linear), 1e-6)
        // A flat curve lifts everything under the brush alike; the smooth falloff tapers.
        let flat = try raised([1, 1]), smooth = try raised(nil)
        let center = (0..<ball.vertexCount).min { length(ball.position($0) - V3(0, 1, 0)) < length(ball.position($1) - V3(0, 1, 0)) }!
        let middle = length(flat.position(center)) - 1
        XCTAssertGreaterThan(middle, 0.01)
        // A stroke is as deep whatever its falloff, so the wider profile has the lower middle.
        let peak = length(smooth.position(center)) - 1
        XCTAssertGreaterThan(peak, 1.5 * middle)
        var outer = 0
        for v in 0..<ball.vertexCount {
            let d = length(ball.position(v) - V3(0, 1, 0))
            guard d > 0.3, d < 0.37 else { continue }
            let high = length(flat.position(v)) - 1, low = length(smooth.position(v)) - 1
            XCTAssertGreaterThan(high, 0.6 * middle)
            XCTAssertLessThan(low, 0.25 * peak)
            outer += 1
        }
        XCTAssertGreaterThan(outer, 20)
        // A ring: nothing in the middle, most halfway out.
        let ring = try raised([0, 1, 0])
        XCTAssertLessThan(length(ring.position(center)) - 1, 0.002)
        let rim = (0..<ball.vertexCount).filter { abs(length(ball.position($0) - V3(0, 1, 0)) - 0.2) < 0.02 }
        XCTAssertFalse(rim.isEmpty)
        for v in rim { XCTAssertGreaterThan(length(ring.position(v)) - 1, 0.6 * middle) }
        // The curve is saved with the stroke, and only when it is used.
        let stroke = BrushStroke(samples: top, radius: 0.4, curve: [1, 0.5, 0])
        let text = try encoded(stroke)
        XCTAssertTrue(text.contains("\"curve\":[1,0.5,0]"))
        XCTAssertEqual(try JSONDecoder().decode(BrushStroke.self, from: Data(text.utf8)), stroke)
        XCTAssertFalse(try encoded(BrushStroke(samples: top, radius: 0.4)).contains("curve"))
        XCTAssertEqual(try raised([1, 0.5, 0]), try raised([1, 0.5, 0]))
    }

    func testACurveOutOfRangeIsRefused() throws {
        var ball = try Sculpt(SculptFixtures.ball(8))
        let before = ball, top = [BrushSample(V3(0, 1, 0))]
        for curve: [Float] in [[1], [1, 2], [0.5, -0.1], [1, .nan], Array(repeating: 1, count: 66)] {
            XCTAssertThrowsError(try ball.apply(SculptStroke(.draw, BrushStroke(samples: top, radius: 0.4, curve: curve)))) { error in
                XCTAssertEqual("\(error)", "brush curve takes 2...65 weights of 0...1, from the center to the rim")
            }
        }
        XCTAssertEqual(ball, before)
    }

    // MARK: Groups in view

    func testAStrokeKeepsToTheGroupsItNames() throws {
        let ball = try halves()
        // A stroke along the equator, where both groups lie under the brush.
        let samples = SculptFixtures.arc(V3(1, 0, 0), V3(0, 0, 1), from: 0, to: 1.2, count: 12)
        var all = ball, upper = ball
        try all.apply(SculptStroke(.draw, BrushStroke(samples: samples, radius: 0.3, strength: 1)))
        var stroke = SculptStroke(.draw, BrushStroke(samples: samples, radius: 0.3, strength: 1))
        stroke.groups = [1]
        let change = try upper.apply(stroke)
        var movedAbove = 0, movedBelowFreely = 0
        for v in 0..<ball.vertexCount {
            let inUpper = ball.faces(around: v).allSatisfy { ball.group($0) == 1 }
            if upper.position(v) != ball.position(v) {
                XCTAssertTrue(inUpper, "a vertex of a face outside the named group moved")
                movedAbove += 1
            }
            if !inUpper, all.position(v) != ball.position(v) { movedBelowFreely += 1 }
        }
        XCTAssertGreaterThan(movedAbove, 30)
        XCTAssertGreaterThan(movedBelowFreely, 30)
        // The smooth brush and the group brush keep to them too.
        var rough = all, painted = ball
        var calm = SculptStroke(.smooth, BrushStroke(samples: samples, radius: 0.3, strength: 1))
        calm.groups = [0]
        try rough.apply(calm)
        for v in 0..<ball.vertexCount where rough.position(v) != all.position(v) {
            XCTAssertTrue(ball.faces(around: v).allSatisfy { ball.group($0) == 0 })
        }
        XCTAssertNotEqual(rough, all)
        var paint = SculptStroke(.group, BrushStroke(samples: samples, radius: 0.3), group: 7)
        paint.groups = [1]
        try painted.apply(paint)
        var repainted = 0
        for f in 0..<ball.faceCount where painted.group(f) != ball.group(f) {
            XCTAssertEqual(ball.group(f), 1)
            XCTAssertEqual(painted.group(f), 7)
            repainted += 1
        }
        XCTAssertGreaterThan(repainted, 10)
        // Saved with the stroke only when used; replays to the same bytes; undo takes it back.
        let text = try encoded(stroke)
        XCTAssertTrue(text.contains("\"groups\":[1]"))
        var again = ball
        try again.apply(try JSONDecoder().decode(SculptStroke.self, from: Data(text.utf8)))
        XCTAssertEqual(again, upper)
        XCTAssertEqual(again.key, upper.key)
        XCTAssertFalse(try encoded(SculptStroke(.draw, BrushStroke(samples: samples, radius: 0.3))).contains("groups"))
        try upper.undo(change)
        XCTAssertEqual(upper, ball)
        stroke.groups = []
        XCTAssertThrowsError(try upper.apply(stroke)) { XCTAssertEqual("\($0)", "groups must name at least one group, each 0...1048575") }
        stroke.groups = [-1]
        XCTAssertThrowsError(try upper.apply(stroke))
        XCTAssertEqual(upper, ball)
    }

    func testATransformKeepsToTheGroupsItNames() throws {
        var ball = try halves()
        let before = ball
        try ball.apply(SculptTransform(move: V3(0, 0.5, 0), groups: [1]))
        var moved = 0
        for v in 0..<ball.vertexCount {
            let inUpper = before.faces(around: v).allSatisfy { before.group($0) == 1 }
            XCTAssertEqual(ball.position(v), before.position(v) + (inUpper ? V3(0, 0.5, 0) : .zero))
            if inUpper { moved += 1 }
        }
        XCTAssertGreaterThan(moved, 100)
        XCTAssertThrowsError(try ball.apply(SculptTransform(move: V3(0, 1, 0), groups: []))) {
            XCTAssertEqual("\($0)", "transform groups must name at least one group, each 0 or more")
        }
        XCTAssertFalse(try encoded(SculptTransform(move: V3(0, 1, 0))).contains("groups\":["))
    }

    // MARK: Lasso

    private let front = SculptLens(eye: V3(0, 0, 4), forward: V3(0, 0, -1), fovY: 0.6, aspect: 1.5)

    func testALensProjectsLikeACamera() throws {
        try front.validate()
        XCTAssertEqual(front.project(V3(0, 0, 0)), V2(0.5, 0.5))
        // Up in the world is up in the picture, which is a smaller y; +x is to the right when looking down -z.
        let high = try XCTUnwrap(front.project(V3(0, 0.5, 0))), right = try XCTUnwrap(front.project(V3(0.5, 0, 0)))
        XCTAssertLessThan(high.y, 0.5)
        XCTAssertEqual(high.x, 0.5, accuracy: 1e-6)
        XCTAssertGreaterThan(right.x, 0.5)
        // The top edge of the picture is the half angle above the axis.
        let edge = try XCTUnwrap(front.project(V3(0, 4 * tanf(0.3), 0)))
        XCTAssertEqual(edge.y, 0, accuracy: 1e-5)
        let side = try XCTUnwrap(front.project(V3(4 * tanf(0.3) * 1.5, 0, 0)))
        XCTAssertEqual(side.x, 1, accuracy: 1e-5)
        XCTAssertNil(front.project(V3(0, 0, 5)))
        // The camera of a preview picture gives the same lens as its numbers.
        let view = InspectionView(yaw: 0.6, pitch: -0.3, target: V3(0, 0.5, 0), size: 2.4, zoom: 1.5, width: 800, height: 640)
        let lens = SculptLens(view)
        try lens.validate()
        for p in [V3(0.3, 0.1, 0.2), V3(-0.8, 1.2, -0.4), V3(0, 0.5, 0)] {
            let seen = try XCTUnwrap(lens.project(p)), there = try XCTUnwrap(view.project(p)).uv
            XCTAssertEqual(seen.x, there.x, accuracy: 1e-4)
            XCTAssertEqual(seen.y, there.y, accuracy: 1e-4)
        }
        for bad in [SculptLens(eye: .zero, forward: .zero, fovY: 1, aspect: 1), SculptLens(eye: .zero, forward: V3(0, 1, 0), fovY: 1, aspect: 1),
                    SculptLens(eye: .zero, forward: V3(0, 0, -1), fovY: 4, aspect: 1), SculptLens(eye: .zero, forward: V3(0, 0, -1), fovY: 1, aspect: 0)] {
            XCTAssertThrowsError(try bad.validate())
        }
    }

    func testALassoMasksWhatLiesInsideItsOutline() throws {
        var ball = try Sculpt(SculptFixtures.ball(32))
        let plain = ball
        // A box over the upper right quarter of the picture's middle.
        let box = [V2(0.5, 0.2), V2(0.8, 0.2), V2(0.8, 0.5), V2(0.5, 0.5)]
        let change = try ball.apply(SculptMask(.lasso, outline: box, lens: front))
        var held = 0
        for v in 0..<ball.vertexCount {
            let at = try XCTUnwrap(front.project(ball.position(v)))
            let inside = at.x > 0.5 && at.x < 0.8 && at.y > 0.2 && at.y < 0.5
            guard abs(at.x - 0.5) > 1e-4, abs(at.y - 0.5) > 1e-4 else { continue }
            XCTAssertEqual(ball.mask(v), inside ? 1 : 0, "vertex \(v) at \(at)")
            XCTAssertEqual(ball.position(v), plain.position(v))
            if inside { held += 1 }
        }
        // It goes through to the far side unless told to keep to what faces the eye.
        XCTAssertGreaterThan(held, 200)
        XCTAssertTrue((0..<ball.vertexCount).contains { ball.mask($0) == 1 && ball.position($0).z < -0.5 })
        var facing = plain
        try facing.apply(SculptMask(.lasso, outline: box, lens: front, frontOnly: true))
        for v in 0..<facing.vertexCount where facing.mask(v) == 1 {
            XCTAssertGreaterThan(dot(facing.normal(v), front.eye - facing.position(v)), 0)
            XCTAssertEqual(ball.mask(v), 1)
        }
        XCTAssertLessThan(facing.masks.filter { $0 == 1 }.count, held)
        XCTAssertGreaterThan(facing.masks.filter { $0 == 1 }.count, held / 3)
        // A triangle with a notch: the even-odd rule leaves the notch out.
        var notched = plain
        let outline = [V2(0.3, 0.3), V2(0.7, 0.3), V2(0.7, 0.7), V2(0.5, 0.4), V2(0.3, 0.7)]
        try notched.apply(SculptMask(.lasso, outline: outline, lens: front, frontOnly: true))
        let below = try XCTUnwrap(notched.raycast(from: V3(0, -0.25, 4), direction: V3(0, 0, -1)))
        let above = try XCTUnwrap(notched.raycast(from: V3(0, 0.3, 4), direction: V3(0, 0, -1)))
        XCTAssertEqual(notched.mask(Int(below.vertices.x)), 0)
        XCTAssertEqual(notched.mask(Int(above.vertices.x)), 1)
        // Adding to a mask keeps what was there; subtracting cuts the box out of it.
        var more = ball
        try more.apply(SculptMask(.lasso, combine: .add, outline: [V2(0.2, 0.5), V2(0.5, 0.5), V2(0.5, 0.8), V2(0.2, 0.8)], lens: front))
        XCTAssertGreaterThan(more.masks.filter { $0 == 1 }.count, held + 200)
        for v in 0..<ball.vertexCount where ball.mask(v) == 1 { XCTAssertEqual(more.mask(v), 1) }
        try more.apply(SculptMask(.lasso, combine: .subtract, outline: box, lens: front))
        for v in 0..<ball.vertexCount where ball.mask(v) == 1 { XCTAssertEqual(more.mask(v), 0) }
        // The same bytes on one thread and from the saved form; undo takes it back.
        let mask = SculptMask(.lasso, outline: box, lens: front)
        var single = plain, replayed = plain
        try SculptThreads.$limit.withValue(1) { _ = try single.apply(mask) }
        try replayed.apply(try JSONDecoder().decode(SculptMask.self, from: Data(try encoded(mask).utf8)))
        XCTAssertEqual(single, ball)
        XCTAssertEqual(replayed.key, ball.key)
        try ball.undo(change)
        XCTAssertEqual(ball, plain)
    }

    func testALassoReadOffAPreviewPictureMasksTheSame() throws {
        let plain = try Sculpt(SculptFixtures.ball(24))
        let view = InspectionView(yaw: 0.5, pitch: -0.4, target: .zero, size: 2, width: 960, height: 640)
        let outline = [V2(0.4, 0.3), V2(0.62, 0.35), V2(0.6, 0.6), V2(0.45, 0.65), V2(0.35, 0.5)]
        var seen = plain, lensed = plain
        try seen.apply(SculptMask(.lasso, outline: outline, view: view, frontOnly: true))
        try lensed.apply(SculptMask(.lasso, outline: outline, lens: SculptLens(view), frontOnly: true))
        XCTAssertEqual(seen, lensed)
        XCTAssertGreaterThan(seen.masks.filter { $0 == 1 }.count, 50)
        // What is masked is what the picture shows inside the outline.
        for v in 0..<seen.vertexCount where seen.mask(v) == 1 {
            let at = try XCTUnwrap(view.project(seen.position(v))).uv
            XCTAssertTrue(SculptLens.inside(at, outline))
        }
    }

    func testALassoWithoutWhatItNeedsIsRefused() throws {
        var ball = try Sculpt(SculptFixtures.ball(8))
        let before = ball, box = [V2(0.2, 0.2), V2(0.8, 0.2), V2(0.8, 0.8)]
        let view = InspectionView(target: .zero, size: 2)
        let needsOutline = "A lasso mask needs an outline of 3...4096 corners, each within ±16 pictures"
        let needsEye = "A lasso mask needs either the lens or the view its outline was drawn in"
        XCTAssertThrowsError(try ball.apply(SculptMask(.lasso, lens: front))) { XCTAssertEqual("\($0)", needsOutline) }
        XCTAssertThrowsError(try ball.apply(SculptMask(.lasso, outline: Array(box.prefix(2)), lens: front))) { XCTAssertEqual("\($0)", needsOutline) }
        XCTAssertThrowsError(try ball.apply(SculptMask(.lasso, outline: box + [V2(40, 0)], lens: front))) { XCTAssertEqual("\($0)", needsOutline) }
        XCTAssertThrowsError(try ball.apply(SculptMask(.lasso, outline: box))) { XCTAssertEqual("\($0)", needsEye) }
        XCTAssertThrowsError(try ball.apply(SculptMask(.lasso, outline: box, lens: front, view: view))) { XCTAssertEqual("\($0)", needsEye) }
        XCTAssertThrowsError(try ball.apply(SculptMask(.lasso, outline: box, lens: SculptLens(eye: .zero, forward: .zero, fovY: 1, aspect: 1))))
        XCTAssertEqual(ball, before)
        // The other kinds save as they did: no lasso fields.
        XCTAssertEqual(try encoded(SculptMask(.clear)), try encoded(SculptMask(.clear)).replacingOccurrences(of: "outline", with: ""))
    }

    // MARK: What a viewer uploads

    func testTheDifferenceBetweenTwoStatesIsThePagesTheyDoNotShare() throws {
        let ball = try halves(32)
        var worked = ball
        let samples = SculptFixtures.arc(V3(0, 1, 0), V3(1, 0, 0), from: 0, to: 0.6)
        let change = try worked.apply(SculptStroke(.draw, BrushStroke(samples: samples, radius: 0.25, strength: 1)))
        let update = try XCTUnwrap(worked.update(since: ball))
        XCTAssertEqual(update.vertexPages, change.update.vertexPages)
        XCTAssertEqual(update.facePages, change.update.facePages)
        XCTAssertTrue(update.moved)
        XCTAssertLessThan(update.vertexPages.count, worked.pageCount)
        let none = try XCTUnwrap(worked.update(since: worked))
        XCTAssertTrue(none.vertexPages.isEmpty && none.facePages.isEmpty && !none.moved)
        // Going back gives the same pages; a group edit lists face pages.
        XCTAssertEqual(try XCTUnwrap(ball.update(since: worked)).vertexPages, update.vertexPages)
        var grouped = worked
        try grouped.apply(SculptGroups(.set, group: 5, from: [1]))
        let faces = try XCTUnwrap(grouped.update(since: worked))
        XCTAssertTrue(faces.vertexPages.isEmpty)
        XCTAssertFalse(faces.facePages.isEmpty)
        // Another surface is taken whole.
        XCTAssertNil(try worked.update(since: Sculpt(SculptFixtures.ball(32))))
        XCTAssertEqual(ball.edgeLength, ball.topology.edgeLength)
    }

    func testPaintAndTrianglesFollowTheMesh() throws {
        var ball = try halves(16)
        try ball.apply(SculptMask(.gradient, from: V3(-1, 0, 0), to: V3(1, 0, 0)))
        let mesh = ball.mesh(), count = mesh.vertexCount
        XCTAssertEqual(count, ball.vertexCount)
        let paint = ball.meshPaint(0..<count)
        XCTAssertEqual(paint.masks, ball.masks)
        for v in 0..<count { XCTAssertEqual(paint.groups[v], ball.faces(around: v).map { ball.group($0) }.max()) }
        let part = ball.meshPaint(100..<400)
        XCTAssertEqual(part.masks, Array(paint.masks[100..<400]))
        XCTAssertEqual(part.groups, Array(paint.groups[100..<400]))
        // Every triangle, with its quad's diagonal left out of the polygon edges.
        let total = ball.triangleCount
        let all = ball.meshTriangles(0..<total)
        XCTAssertEqual(all.indices, mesh.indices)
        XCTAssertEqual(all.polygonEdges, mesh.topology.polygonEdges)
        XCTAssertEqual(Set(all.polygonEdges), [3, 6])
        for f in [0, 1, 77, ball.faceCount - 1] {
            XCTAssertEqual(ball.meshFace(ofTriangle: 2 * f), f)
            XCTAssertEqual(ball.meshFace(ofTriangle: 2 * f + 1), f)
        }
        // Hiding a group folds its triangles to nothing and leaves the others.
        let hidden = ball.meshTriangles(0..<total, hiding: [1])
        var folded = 0
        for t in 0..<total {
            let f = ball.meshFace(ofTriangle: t), corner = Array(hidden.indices[(3 * t)..<(3 * t + 3)])
            if ball.group(f) == 1 {
                XCTAssertEqual(Set(corner).count, 1)
                folded += 1
            } else {
                XCTAssertEqual(corner, Array(all.indices[(3 * t)..<(3 * t + 3)]))
            }
        }
        XCTAssertGreaterThan(folded, total / 4)
        XCTAssertLessThan(folded, total)
        let slice = ball.meshTriangles(301..<1203, hiding: [1])
        XCTAssertEqual(slice.indices, Array(hidden.indices[(3 * 301)..<(3 * 1203)]))
        XCTAssertEqual(slice.polygonEdges, Array(all.polygonEdges[301..<1203]))
        // A group edit names the triangles to send again and the vertices whose colour changed.
        var regrouped = ball
        let change = try regrouped.apply(SculptGroups(.set, group: 9, from: [1]))
        let ranges = change.update.triangleRanges(in: regrouped)
        for f in 0..<ball.faceCount where ball.group(f) == 1 {
            XCTAssertTrue(ranges.contains { $0.contains(2 * f) && $0.contains(2 * f + 1) })
        }
        let painted = change.update.paintRanges(in: regrouped)
        for f in 0..<ball.faceCount where ball.group(f) == 1 {
            for v in ball.corners(f) { XCTAssertTrue(painted.contains { $0.contains(v) }) }
        }
        XCTAssertTrue(change.update.meshRanges(in: regrouped).isEmpty)
    }

    func testPaintCoversTheCopiesASeamNeeds() throws {
        // A sheet with UVs split down the middle has extra render vertices after the sculpt's own.
        let n = 8
        var positions: [V3] = [], faces: [[Int]] = [], uvs: [[V2]] = []
        for j in 0...n { for i in 0...n { positions.append(V3(Float(i), 0, Float(j)) / Float(n)) } }
        for j in 0..<n {
            for i in 0..<n {
                let a = j * (n + 1) + i, shift: Float = i < n / 2 ? 0 : 0.5
                faces.append([a, a + n + 1, a + n + 2, a + 1])
                uvs.append([V2(Float(i), Float(j)), V2(Float(i), Float(j + 1)), V2(Float(i + 1), Float(j + 1)), V2(Float(i + 1), Float(j))]
                    .map { $0 / Float(2 * n) + V2(shift, 0) })
            }
        }
        var sheet = try Sculpt(PolyMesh(positions: positions, faces: faces, uvs: uvs))
        try sheet.apply(SculptMask(.gradient, from: V3(0, 0, 0), to: V3(1, 0, 0)))
        let mesh = sheet.mesh()
        XCTAssertGreaterThan(mesh.vertexCount, sheet.vertexCount)
        let paint = sheet.meshPaint(0..<mesh.vertexCount)
        for (i, vertex) in mesh.vertices.enumerated() {
            XCTAssertEqual(paint.masks[i], vertex.position.x, accuracy: 1e-5)
        }
        let tail = sheet.meshPaint(sheet.vertexCount..<mesh.vertexCount)
        XCTAssertEqual(tail.masks, Array(paint.masks[sheet.vertexCount...]))
    }

    // MARK: Symmetrize

    func testSymmetrizeCopiesTheKeptHalfExactly() throws {
        let ball = try Sculpt(SculptFixtures.ball(24)), pairs = SculptFixtures.mirrorPairs(ball)
        XCTAssertFalse(pairs.contains(-1))
        var worked = ball
        let samples = SculptFixtures.arc(V3(1, 0, 0), V3(0, 1, 0), from: 0.2, to: 1.1)
        try worked.apply(SculptStroke(.draw, BrushStroke(samples: samples, radius: 0.3, strength: 1)))
        try worked.apply(SculptMask(.lasso, outline: [V2(0.55, 0.3), V2(0.8, 0.3), V2(0.8, 0.6), V2(0.55, 0.6)], lens: front))
        var kept = worked
        let change = try kept.apply(SculptSymmetrize(axis: "x", keep: .positive))
        var copied = 0
        for v in 0..<ball.vertexCount {
            let p = kept.position(v), q = kept.position(pairs[v])
            XCTAssertEqual(p, V3(-q.x, q.y, q.z))
            XCTAssertEqual(kept.mask(v), kept.mask(pairs[v]))
            if ball.position(v).x > 0 {
                XCTAssertEqual(p, worked.position(v))
                XCTAssertEqual(kept.mask(v), worked.mask(v))
            } else if ball.position(v).x == 0 {
                XCTAssertEqual(p.x, 0)
            } else if p != worked.position(v) {
                copied += 1
            }
        }
        XCTAssertGreaterThan(copied, 30)
        XCTAssertTrue(kept.masks.contains { $0 == 1 })
        SculptFixtures.assertSound(kept)
        // Keeping the untouched half brings the ball back, mask and all.
        var other = worked
        try other.apply(SculptSymmetrize(axis: "x", keep: .negative))
        XCTAssertEqual(other.positions, ball.positions)
        XCTAssertEqual(other.masks, ball.masks)
        // The same on one thread; undo takes it back; a second time changes nothing.
        var single = worked
        try SculptThreads.$limit.withValue(1) { _ = try single.apply(SculptSymmetrize(axis: "x")) }
        XCTAssertEqual(single, kept)
        XCTAssertEqual(single.key, kept.key)
        var twice = kept
        let nothing = try twice.apply(SculptSymmetrize(axis: "x"))
        XCTAssertEqual(twice, kept)
        XCTAssertTrue(nothing.update.vertexPages.isEmpty)
        try kept.undo(change)
        XCTAssertEqual(kept, worked)
    }

    func testSymmetrizeAboutAnotherPlaneAndPivot() throws {
        let center = V3(0.5, 2, -1)
        var ball = try Sculpt(SculptFixtures.ball(16, center: center))
        let top = BrushSample(center + normalized(V3(0.2, 1, 0.3)), normal: normalized(V3(0.2, 1, 0.3)))
        try ball.apply(SculptStroke(.draw, BrushStroke(samples: [top], radius: 0.4, strength: 1)))
        let before = ball
        try ball.apply(SculptSymmetrize(axis: "y", keep: .positive, pivot: center))
        // The bump on top now has a twin underneath.
        let under = try XCTUnwrap(ball.raycast(from: center + V3(0.2, -3, 0.3), direction: V3(0, 1, 0)))
        let over = try XCTUnwrap(ball.raycast(from: center + V3(0.2, 3, 0.3), direction: V3(0, -1, 0)))
        XCTAssertEqual(over.position.y - center.y, center.y - under.position.y, accuracy: 2e-3)
        let was = try XCTUnwrap(before.raycast(from: center + V3(0.2, -3, 0.3), direction: V3(0, 1, 0)))
        XCTAssertEqual(over, try XCTUnwrap(before.raycast(from: center + V3(0.2, 3, 0.3), direction: V3(0, -1, 0))))
        XCTAssertGreaterThan(was.position.y - under.position.y, 0.02)
        XCTAssertThrowsError(try ball.apply(SculptSymmetrize(axis: "w"))) { XCTAssertEqual("\($0)", "Unknown symmetrize axis w. Use one of: x, y, z") }
        XCTAssertThrowsError(try ball.apply(SculptSymmetrize(pivot: V3(.infinity, 0, 0))))
        let edit = SculptSymmetrize(axis: "y", keep: .negative, pivot: V3(0, 1, 0))
        XCTAssertEqual(try JSONDecoder().decode(SculptSymmetrize.self, from: Data(try encoded(edit).utf8)), edit)
        XCTAssertEqual(try JSONDecoder().decode(SculptSymmetrize.self, from: Data("{}".utf8)), SculptSymmetrize())
    }

    func testSymmetrizeOfASurfaceThatWasNeverSymmetric() throws {
        // An icosphere-like ball turned so that no vertex has a partner across x = 0.
        let round = try SculptFixtures.ball(20), axis = normalized(V3(0.3, 1, 0.2))
        var sculpt = try Sculpt(round.moving(round.positions.map { SculptMath.turn($0, about: axis, by: 0.37) }))
        let bump = BrushSample(V3(1, 0, 0), normal: V3(1, 0, 0))
        try sculpt.apply(SculptStroke(.draw, BrushStroke(samples: [bump], radius: 0.5, strength: 1)))
        let before = sculpt
        XCTAssertEqual(try XCTUnwrap(before.raycast(from: V3(-3, 0, 0), direction: V3(1, 0, 0))).position.x, -1, accuracy: 0.01)
        try sculpt.apply(SculptSymmetrize(axis: "x"))
        // The kept half did not move, and the other half now carries the bump's mirror image.
        for v in 0..<sculpt.vertexCount where before.position(v).x > 0.01 { XCTAssertEqual(sculpt.position(v), before.position(v)) }
        let left = try XCTUnwrap(sculpt.raycast(from: V3(-3, 0, 0), direction: V3(1, 0, 0)))
        let right = try XCTUnwrap(sculpt.raycast(from: V3(3, 0, 0), direction: V3(-1, 0, 0)))
        XCTAssertGreaterThan(right.position.x, 1.03)
        XCTAssertEqual(left.position.x, -right.position.x, accuracy: 0.01)
        // Every moved vertex lies on the mirror image of the kept surface.
        var worst: Float = 0
        for v in 0..<sculpt.vertexCount where sculpt.position(v).x < -0.01 {
            let p = sculpt.position(v), there = try XCTUnwrap(before.closest(to: V3(-p.x, p.y, p.z)))
            worst = max(worst, there.distance)
        }
        XCTAssertLessThan(worst, 1e-4)
        SculptFixtures.assertSound(sculpt)
        var again = before
        try again.apply(SculptSymmetrize(axis: "x"))
        XCTAssertEqual(again.key, sculpt.key)
    }

    // MARK: Remesh

    func testRemeshingKeepsTheMaskAndTheGroups() throws {
        var ball = try halves(24)
        // Stretch one side the way a long grab does, and hold the right half.
        try ball.apply(SculptTransform(scale: V3(2.5, 1, 1)))
        try ball.apply(SculptMask(.lasso, outline: [V2(0.5, -8), V2(16, -8), V2(16, 8), V2(0.5, 8)], lens: front))
        var options = VoxelRemeshOptions()
        options.resolution = 48
        let plan = try ball.voxelRemeshPlan(options)
        let rebuilt = try ball.voxelRemeshed(options)
        let made = rebuilt.sculpt, size = try XCTUnwrap(rebuilt.size)
        XCTAssertEqual(size, plan.size)
        XCTAssertEqual(size, 5 / 48, accuracy: 0.02)
        XCTAssertEqual(Double(made.faceCount), Double(plan.faces), accuracy: Double(plan.faces) * 0.4)
        XCTAssertEqual(made.volume, ball.volume, accuracy: ball.volume * 0.06)
        SculptFixtures.assertSound(made)
        // The new faces are even: none is stretched the way the old ones were.
        var longest: Float = 0
        for f in 0..<made.faceCount {
            let c = made.corners(f)
            XCTAssertEqual(c.count, 4)
            for k in 0..<4 { longest = max(longest, length(made.position(c[k]) - made.position(c[(k + 1) % 4]))) }
        }
        XCTAssertLessThan(longest, 3 * size)
        // The mask and the groups are where they were.
        var held = 0, free = 0, upper = 0, lower = 0
        for v in 0..<made.vertexCount {
            let p = made.position(v)
            if p.x > 0.05 { XCTAssertEqual(made.mask(v), 1, accuracy: 0.01); held += 1 }
            if p.x < -0.3 { XCTAssertEqual(made.mask(v), 0, accuracy: 0.01); free += 1 }
        }
        for f in 0..<made.faceCount {
            let y = made.corners(f).map { made.position($0).y }.reduce(0, +) / 4
            if y > 0.1 { XCTAssertEqual(made.group(f), 1); upper += 1 }
            if y < -0.1 { XCTAssertEqual(made.group(f), 0); lower += 1 }
        }
        XCTAssertGreaterThan(min(held, free), 500)
        XCTAssertGreaterThan(min(upper, lower), 500)
        // The same bytes again and on one thread.
        let again = try ball.voxelRemeshed(options).sculpt
        XCTAssertEqual(again.key, made.key)
        let single = try SculptThreads.$limit.withValue(1) { try ball.voxelRemeshed(options).sculpt }
        XCTAssertEqual(single.key, made.key)
        // Options out of range are refused with the remesher's own message.
        options.resolution = 1
        XCTAssertThrowsError(try ball.voxelRemeshed(options))
    }

    // MARK: Retopology and size

    func testRetopologyLaysACageOverTheSculpt() throws {
        var ball = try Sculpt(SculptFixtures.ball(32))
        try ball.apply(SculptStroke(.draw, BrushStroke(samples: [BrushSample(V3(0, 1, 0))], radius: 0.5, strength: 1)))
        let (cage, report) = try ball.retopologized(QuadRemeshOptions(quads: 300))
        XCTAssertEqual(Double(report.quads), 300, accuracy: 60)
        XCTAssertTrue(cage.isClosed)
        XCTAssertLessThan(report.distance, 0.06)
        // A sculpt over the polygon limit goes through a voxel skin first and lands on the same form.
        let skinned = try ball.retopologized(QuadRemeshOptions(quads: 300), threads: 4, polygonLimit: 100)
        XCTAssertTrue(skinned.mesh.isClosed)
        XCTAssertEqual(Double(skinned.report.quads), 300, accuracy: 60)
        let (low, high) = skinned.mesh.bounds, (sourceLow, sourceHigh) = ball.bounds
        XCTAssertLessThan(max(length(low - sourceLow), length(high - sourceHigh)), 0.05)
        XCTAssertEqual(try ball.retopologized(QuadRemeshOptions(quads: 300)).mesh.positions, cage.positions)
        XCTAssertThrowsError(try ball.retopologized(QuadRemeshOptions(quads: 2)))
    }

    func testSizeIsWhatCreatingTheSculptMakes() throws {
        let game = Game(terrain: false)
        var sheet = try SculptFixtures.ball(6)
        sheet = try sheet.applying(PolyEdit(kind: "delete", select: PolySelector(kind: "normal", element: .face, direction: V3(0, 1, 0))))
        for (name, mesh) in [("ball", try SculptFixtures.ball(6)), ("open", sheet)] {
            for levels in 0...2 {
                let size = try game.sculptSize(from: .polygons(mesh), subdivide: levels)
                let made = try game.createSculpt("\(name)\(levels)", from: .polygons(mesh), subdivide: levels, path: "\(name)\(levels).sculpt")
                XCTAssertEqual(size.vertices, made.vertexCount, "\(name) at \(levels) levels")
                XCTAssertEqual(size.faces, made.faceCount, "\(name) at \(levels) levels")
            }
        }
        XCTAssertThrowsError(try game.sculptSize(from: .polygons(sheet), subdivide: 7))
        XCTAssertThrowsError(try game.sculptSize(from: .shape("nothing")))
    }
}
