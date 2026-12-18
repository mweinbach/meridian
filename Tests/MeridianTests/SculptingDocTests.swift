import XCTest
@testable import Meridian

/// Runs every JSON block of Docs/Sculpting.md in order on the ball the page names and checks what the prose claims.
final class SculptingDocTests: XCTestCase {
    private struct Block: Decodable {
        var stroke: SculptStroke?
        var mask: SculptMask?
        var groups: SculptGroups?
        var filter: SculptFilter?
        var transform: SculptTransform?
    }

    func testWorkedExampleRunsAsDocumented() throws {
        let repository = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let text = try String(contentsOf: repository.appendingPathComponent("Docs/Sculpting.md"), encoding: .utf8)
        let ball = try Sculpt(SculptFixtures.ball(48))
        XCTAssertEqual(ball.vertexCount, 13_826)
        XCTAssertTrue(text.contains("13,826 vertices"))

        // The surface after each block, the ball first.
        var states = [ball], blocks: [Block] = [], inBlock = false
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("```") { inBlock = line == "```json"; continue }
            guard inBlock else { continue }
            let block = try JSONDecoder().decode(Block.self, from: Data(line.utf8))
            var sculpt = states[states.count - 1]
            let change: SculptChange
            if let stroke = block.stroke { change = try sculpt.apply(stroke) }
            else if let mask = block.mask { change = try sculpt.apply(mask) }
            else if let groups = block.groups { change = try sculpt.apply(groups) }
            else if let filter = block.filter { change = try sculpt.apply(filter) }
            else if let transform = block.transform { change = try sculpt.apply(transform) }
            else { XCTFail("A block that is none of stroke, mask, groups, filter, transform: \(line)"); continue }
            XCTAssertFalse(change.isEmpty, "block \(blocks.count + 1) changed nothing")
            SculptFixtures.assertSound(sculpt, "after block \(blocks.count + 1)")
            blocks.append(block)
            states.append(sculpt)
        }
        XCTAssertEqual(blocks.count, 9)

        // The ridge: 6 cm high in the middle of its run, and its mirror image on the other side.
        let ridge = states[1], middle = V3(0.35, 0.45, 0.82)
        XCTAssertEqual(try reach(ridge, toward: middle) - 1, 0.06, accuracy: 0.006)
        let pairs = SculptFixtures.mirrorPairs(ball)
        for (v, w) in pairs.enumerated() {
            let p = ridge.position(v), q = ridge.position(w)
            XCTAssertEqual(p, V3(-q.x, q.y, q.z))
        }
        XCTAssertEqual(try reach(ridge, toward: V3(-middle.x, middle.y, middle.z)) - 1, 0.06, accuracy: 0.006)
        XCTAssertEqual(try reach(ridge, toward: V3(0, -1, 0)), 1, accuracy: 1e-4)

        // The valley: as deep on the mirror plane as beside it, and no deeper than the stroke makes it with no symmetry.
        let valley = states[2]
        var plain = ridge, alone = try XCTUnwrap(blocks[1].stroke)
        alone.stroke.symmetry = .none
        try plain.apply(alone)
        let onPlane = V3(0, -0.28, 0.96), beside = V3(0.2, -0.24, 0.925)
        // The ball's faces are half as wide as the brush, so read the bottom of the valley off its vertices.
        func bottom(_ s: Sculpt, near p: V3) -> Float {
            1 - (0..<s.vertexCount).filter { length(ball.position($0) - normalized(p)) < 0.06 }.map { length(s.position($0)) }.min()!
        }
        let deep = bottom(valley, near: onPlane)
        XCTAssertEqual(deep, 0.4 * 0.06, accuracy: 0.003)
        XCTAssertEqual(deep, bottom(valley, near: beside), accuracy: 0.2 * deep)
        XCTAssertEqual(deep, bottom(plain, near: onPlane), accuracy: 0.03 * deep)

        // The mask holds what faces up, those faces are group 1, and the noise moves the rest by up to 2 cm.
        let masked = states[3], grouped = states[4], rough = states[5]
        for v in 0..<masked.vertexCount {
            let lean = masked.normal(v).y
            if lean > cosf(1.1) { XCTAssertEqual(masked.mask(v), 1, accuracy: 0.02) }
            if lean < cosf(1.3) { XCTAssertEqual(masked.mask(v), 0, accuracy: 0.02) }
            let moved = length(rough.position(v) - grouped.position(v))
            XCTAssertLessThanOrEqual(moved, 0.02 * (1 - masked.mask(v)) + 1e-6)
        }
        XCTAssertGreaterThan(SculptFixtures.largestMove(grouped, rough), 0.012)
        XCTAssertEqual(Set(grouped.faceGroups), [0, 1])
        XCTAssertEqual(grouped.positions, masked.positions)

        // Smoothing with `sameGroup` calms the side it started on and leaves the cap alone.
        let cleared = states[6], smoothed = states[7]
        XCTAssertEqual(cleared.masks.max(), 0)
        var capMoved: Float = 0, worked = 0, bumpsBefore: Float = 0, bumpsAfter: Float = 0
        let view = smoothed.view, old = cleared.view
        for v in 0..<smoothed.vertexCount {
            let d = length(smoothed.position(v) - cleared.position(v))
            if view.belongs(v, to: 1, smoothed.groups) { capMoved = max(capMoved, d) }
            guard d > 0.0005 else { continue }
            worked += 1
            bumpsBefore += abs(dot(old.average(v) - cleared.position(v), cleared.normal(v)))
            bumpsAfter += abs(dot(view.average(v) - smoothed.position(v), smoothed.normal(v)))
        }
        XCTAssertEqual(capMoved, 0)
        XCTAssertGreaterThan(worked, 100)
        XCTAssertLessThan(bumpsAfter, 0.6 * bumpsBefore)

        // The gradient and the transform: the base spreads and sinks, the top stays.
        let graded = states[8], spread = states[9]
        let lowest = (0..<graded.vertexCount).min { graded.position($0).y < graded.position($1).y }!
        let highest = (0..<graded.vertexCount).max { graded.position($0).y < graded.position($1).y }!
        XCTAssertEqual(graded.mask(lowest), 0, accuracy: 0.03)
        XCTAssertEqual(graded.mask(highest), 1, accuracy: 0.03)
        XCTAssertEqual(spread.position(lowest).y, graded.position(lowest).y - 0.2, accuracy: 0.01)
        XCTAssertEqual(spread.position(highest).y, graded.position(highest).y, accuracy: 0.01)
        let waist = (0..<graded.vertexCount).filter { abs(graded.position($0).y + 0.5) < 0.03 }
        for v in waist {
            let before = graded.position(v), after = spread.position(v), free = 1 - graded.mask(v)
            XCTAssertEqual(after.x, before.x * (1 + 0.3 * free), accuracy: 1e-4)
            XCTAssertEqual(after.y, before.y - 0.2 * free, accuracy: 1e-4)
        }
        XCTAssertFalse(waist.isEmpty)
    }

    /// How far the surface reaches from the origin in the direction of `p`.
    private func reach(_ s: Sculpt, toward p: V3) throws -> Float {
        let d = normalized(p)
        return 5 - (try XCTUnwrap(s.raycast(from: d * 5, direction: -d))).distance
    }

    /// The Swift block of the page, line for line.
    func testTheSwiftBlockCompilesAndRuns() throws {
        let mesh = try SculptFixtures.ball(8)
        let stroke = SculptStroke(.draw, BrushStroke(samples: [BrushSample(V3(0, 0, 1)), BrushSample(V3(0.3, 0, 0.95))], radius: 0.3))

        var sculpt = try Sculpt(mesh, subdivide: 2)                  // from a PolyMesh
        let before = sculpt                                          // free: no storage is copied
        let change = try sculpt.apply(stroke)                        // one SculptStroke
        try sculpt.apply(SculptFilter(.smooth, strength: 0.5, count: 2))
        XCTAssertThrowsError(try sculpt.undo(change))                // only if nothing came after it
        let drawn = sculpt.mesh()                                    // to draw
        let polygons = try sculpt.polyMesh()                         // to go on editing as polygons

        XCTAssertEqual(sculpt.vertexCount, 16 * (mesh.faceCount) + 2)
        XCTAssertNotEqual(sculpt, before)
        XCTAssertEqual(before.vertexCount, sculpt.vertexCount)
        XCTAssertFalse(change.isEmpty)
        XCTAssertGreaterThanOrEqual(drawn.vertices.count, sculpt.vertexCount)
        XCTAssertEqual(polygons.faceCount, 16 * mesh.faceCount)
    }
}
