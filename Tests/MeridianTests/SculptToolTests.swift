import XCTest
@testable import Meridian

/// Filters, mask edits, face groups, extraction and the masked transform.
final class SculptToolTests: XCTestCase {
    private func noisy(_ n: Int = 32) throws -> Sculpt {
        var sculpt = try Sculpt(SculptFixtures.ball(n))
        try sculpt.apply(SculptFilter(.noise, distance: 0.04, size: 0.12, octaves: 2, seed: 5))
        return sculpt
    }

    // MARK: Filters

    func testSmoothingCalmsNoiseAndOnlyThePlainKindShrinks() throws {
        let ball = try Sculpt(SculptFixtures.ball(32)), rough = try noisy()
        XCTAssertLessThan(SculptFixtures.unevenness(ball), 1e-6)
        XCTAssertGreaterThan(SculptFixtures.unevenness(rough), 0.008)
        var plain = rough, kept = rough
        let change = try plain.apply(SculptFilter(.smooth, count: 12))
        try kept.apply(SculptFilter(.volumeSmooth, count: 12))
        XCTAssertTrue(change.update.moved)
        XCTAssertLessThan(SculptFixtures.unevenness(plain), 0.5 * SculptFixtures.unevenness(rough))
        // The kind that keeps volume leaves the broad swells and takes the fine grain.
        XCTAssertLessThan(SculptFixtures.unevenness(kept), 0.9 * SculptFixtures.unevenness(rough))
        XCTAssertLessThan(SculptFixtures.roughness(plain), 0.5 * SculptFixtures.roughness(rough))
        XCTAssertLessThan(SculptFixtures.roughness(kept), 0.5 * SculptFixtures.roughness(rough))
        // Plain smoothing eats into the ball; the other kind gives the volume back.
        XCTAssertLessThan(plain.volume, rough.volume * 0.985)
        XCTAssertEqual(kept.volume, rough.volume, accuracy: rough.volume * 0.004)
        SculptFixtures.assertSound(plain)
        SculptFixtures.assertSound(kept)
        // Half strength does less; undo takes the whole filter back.
        var gentle = rough
        try gentle.apply(SculptFilter(.smooth, strength: 0.5, count: 12))
        XCTAssertGreaterThan(SculptFixtures.unevenness(gentle), SculptFixtures.unevenness(plain))
        try plain.undo(change)
        XCTAssertEqual(plain, rough)
        // The same on one thread, and the same again.
        var single = rough, again = rough
        try SculptThreads.$limit.withValue(1) { _ = try single.apply(SculptFilter(.volumeSmooth, count: 12)) }
        try again.apply(SculptFilter(.volumeSmooth, count: 12))
        XCTAssertEqual(single, kept)
        XCTAssertEqual(again, kept)
    }

    func testSmoothingLeavesAnOpenBorderWhereItIs() throws {
        var sheet = try Sculpt(SculptFixtures.sheet(16))
        try sheet.apply(SculptFilter(.noise, distance: 0.1, size: 0.4, seed: 2))
        // Noise moves along the normal, so the border's outline in the plane is still the square.
        let before = sheet
        try sheet.apply(SculptFilter(.smooth, count: 30))
        for v in 0..<sheet.vertexCount where sheet.isBorder(v) {
            let p = sheet.position(v)
            XCTAssertEqual(max(abs(p.x), abs(p.z)), 1, accuracy: 1e-5, "the border was pulled inward")
        }
        // The four corners do not move at all.
        for v in 0..<sheet.vertexCount where sheet.neighbors(v).count == 2 { XCTAssertEqual(sheet.position(v), before.position(v)) }
        XCTAssertLessThan(SculptFixtures.roughness(sheet), 0.2 * SculptFixtures.roughness(before))
    }

    func testRelaxEvensSpacingWithoutChangingTheForm() throws {
        // Slide every vertex of a ball along the surface so that the quads are uneven.
        var ball = try Sculpt(SculptFixtures.ball(24))
        let slid = ball.positions.map { p -> V3 in normalized(p + V3(sinf(p.y * 9), cosf(p.z * 7), sinf(p.x * 11)) * 0.018) }
        try ball.move(to: slid)
        func spread(_ s: Sculpt) -> Float {
            var lengths: [Float] = []
            for v in 0..<s.vertexCount { for u in s.neighbors(v) where u > v { lengths.append(length(s.position(u) - s.position(v))) } }
            let mean = lengths.reduce(0, +) / Float(lengths.count)
            return (lengths.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / Float(lengths.count)).squareRoot() / mean
        }
        // The ball's own quads are not all one size; relaxing takes back what the slide added and some of that too.
        let clean = spread(try Sculpt(SculptFixtures.ball(24)))
        var relaxed = ball
        try relaxed.apply(SculptFilter(.relax, count: 20))
        XCTAssertGreaterThan(spread(ball), clean)
        XCTAssertLessThan(spread(relaxed), clean)
        for v in 0..<relaxed.vertexCount { XCTAssertEqual(length(relaxed.position(v)), 1, accuracy: 0.004) }
    }

    func testInflateNoiseSharpenAndSphere() throws {
        let ball = try Sculpt(SculptFixtures.ball(24))
        var grown = ball
        try grown.apply(SculptFilter(.inflate, strength: 0.5, count: 4, distance: 0.05))
        for v in 0..<grown.vertexCount { XCTAssertEqual(length(grown.position(v)), 1.1, accuracy: 2e-3) }
        var shrunk = ball
        try shrunk.apply(SculptFilter(.inflate, distance: -0.1))
        XCTAssertEqual(shrunk.volume, ball.volume * 0.729, accuracy: 0.02)

        // Noise is the same for the same seed, different for another, and stays within its height.
        var a = ball, b = ball, c = ball, fine = ball
        try a.apply(SculptFilter(.noise, distance: 0.05, size: 0.3, octaves: 1, seed: 1))
        try b.apply(SculptFilter(.noise, distance: 0.05, size: 0.3, octaves: 1, seed: 1))
        try c.apply(SculptFilter(.noise, distance: 0.05, size: 0.3, octaves: 1, seed: 2))
        try fine.apply(SculptFilter(.noise, distance: 0.05, size: 0.3, octaves: 5, seed: 1))
        XCTAssertEqual(a, b)
        XCTAssertNotEqual(a, c)
        XCTAssertNotEqual(a, fine)
        let heights = (0..<a.vertexCount).map { length(a.position($0)) - 1 }
        XCTAssertLessThanOrEqual(heights.map(abs).max()!, 0.0501)
        XCTAssertGreaterThan(heights.max()!, 0.02)
        XCTAssertLessThan(heights.min()!, -0.02)
        // More layers put more of the same height into small features.
        XCTAssertGreaterThan(SculptFixtures.roughness(fine) / SculptFixtures.unevenness(fine), 1.2 * SculptFixtures.roughness(a) / SculptFixtures.unevenness(a))

        var sharp = a
        try sharp.apply(SculptFilter(.sharpen, count: 3))
        XCTAssertGreaterThan(SculptFixtures.roughness(sharp), 1.2 * SculptFixtures.roughness(a))
        XCTAssertGreaterThan(SculptFixtures.unevenness(sharp), 1.1 * SculptFixtures.unevenness(a))
        SculptFixtures.assertSound(sharp)

        var round = a
        try round.apply(SculptFilter(.sphere))
        // The sphere is fitted to the vertices, so its middle is theirs, not quite the origin.
        let middle = round.positions.reduce(V3.zero, +) / Float(round.vertexCount)
        let radii = (0..<round.vertexCount).map { length(round.position($0) - middle) }
        XCTAssertEqual(radii.max()!, radii.min()!, accuracy: 1e-3)
        XCTAssertEqual(radii[0], 1, accuracy: 0.01)
        XCTAssertLessThan(length(middle), 0.01)
        var halfway = a
        try halfway.apply(SculptFilter(.sphere, strength: 0.5))
        XCTAssertEqual(SculptFixtures.largestMove(halfway, a), 0.5 * SculptFixtures.largestMove(round, a), accuracy: 1e-4)
    }

    func testFiltersRespectTheMaskAndTheirGroups() throws {
        var sculpt = try noisy(24)
        try sculpt.apply(SculptMask(.gradient, from: V3(0, -0.2, 0), to: V3(0, 0.2, 0)))
        try sculpt.apply(SculptGroups(.mask, group: 3))
        let start = sculpt
        for kind in SculptFilter.Kind.allCases {
            var held = start
            try held.apply(SculptFilter(kind, count: 2, distance: 0.03))
            var moved = 0
            for v in 0..<held.vertexCount {
                let step = length(held.position(v) - start.position(v))
                if start.mask(v) == 1 { XCTAssertEqual(step, 0, "\(kind) moved a masked vertex") }
                if step > 0 { moved += 1 }
            }
            XCTAssertGreaterThan(moved, 100, "\(kind)")
            XCTAssertEqual(held.masks, start.masks)
            SculptFixtures.assertSound(held, "\(kind)")
        }
        // Limited to a group, a filter moves only vertices that have no face outside it.
        var open = start
        try open.apply(SculptMask(.clear))
        let clear = open
        try open.apply(SculptFilter(.inflate, groups: [3], distance: 0.05))
        var inside = 0
        for v in 0..<open.vertexCount {
            let whole = open.faces(around: v).allSatisfy { open.group($0) == 3 }
            XCTAssertEqual(open.position(v) != clear.position(v), whole)
            if whole { inside += 1 }
        }
        XCTAssertGreaterThan(inside, 500)
        XCTAssertLessThan(inside, open.vertexCount - 500)
    }

    func testFilterFieldsAreChecked() throws {
        var sculpt = try Sculpt(SculptFixtures.ball(4))
        let before = sculpt
        func refuse(_ message: String, _ filter: SculptFilter) {
            XCTAssertThrowsError(try sculpt.apply(filter)) { XCTAssertTrue("\($0)".contains(message), "\($0)") }
            XCTAssertEqual(sculpt, before)
        }
        refuse("strength must be 0...1", SculptFilter(.smooth, strength: 1.5))
        refuse("count must be 1...200", SculptFilter(.smooth, count: 0))
        refuse("count must be 1...200", SculptFilter(.smooth, count: 201))
        refuse("distance must be within", SculptFilter(.inflate, distance: .infinity))
        refuse("size must be", SculptFilter(.noise, size: 0))
        refuse("octaves must be 1...8", SculptFilter(.noise, octaves: 9))
        refuse("groups must name", SculptFilter(.smooth, groups: []))
        func decode(_ json: String) throws -> SculptFilter { try JSONDecoder().decode(SculptFilter.self, from: Data(json.utf8)) }
        XCTAssertEqual(try decode(#"{"kind":"noise","seed":4,"octaves":2}"#), SculptFilter(.noise, octaves: 2, seed: 4))
        XCTAssertThrowsError(try decode(#"{"kind":"noise","sede":4}"#)) { XCTAssertTrue("\($0)".contains("sede"), "\($0)") }
        XCTAssertThrowsError(try decode(#"{"kind":"polish"}"#))
        let filter = SculptFilter(.noise, strength: 0.5, count: 3, groups: [1], distance: 0.1, size: 2, octaves: 4, seed: 9)
        XCTAssertEqual(try JSONDecoder().decode(SculptFilter.self, from: JSONEncoder().encode(filter)), filter)
        XCTAssertEqual(String(decoding: try JSONEncoder().encode(SculptFilter(.smooth)), as: UTF8.self), #"{"kind":"smooth"}"#)
    }

    // MARK: Mask

    func testMaskEdits() throws {
        var sculpt = try Sculpt(SculptFixtures.ball(24))
        let count = sculpt.vertexCount
        try sculpt.apply(SculptMask(.fill))
        XCTAssertEqual(sculpt.masks, [Float](repeating: 1, count: count))
        try sculpt.apply(SculptMask(.fill, value: 0.25))
        XCTAssertEqual(sculpt.masks, [Float](repeating: 0.25, count: count))
        try sculpt.apply(SculptMask(.invert))
        XCTAssertEqual(sculpt.masks, [Float](repeating: 0.75, count: count))
        XCTAssertFalse(try sculpt.apply(SculptMask(.clear)).update.moved)
        XCTAssertEqual(sculpt.masks, [Float](repeating: 0, count: count))
        XCTAssertTrue(try sculpt.apply(SculptMask(.clear)).isEmpty)

        // A gradient runs from 0 at one point to 1 at the other, by position along the line.
        try sculpt.apply(SculptMask(.gradient, from: V3(0, -0.5, 0), to: V3(0, 0.5, 0)))
        for v in 0..<count { XCTAssertEqual(sculpt.mask(v), saturate(sculpt.position(v).y + 0.5), accuracy: 1e-6) }
        try sculpt.apply(SculptMask(.gradient, invert: true, from: V3(0, -0.5, 0), to: V3(0, 0.5, 0)))
        for v in 0..<count { XCTAssertEqual(sculpt.mask(v), 1 - saturate(sculpt.position(v).y + 0.5), accuracy: 1e-6) }

        // By the way the surface faces.
        try sculpt.apply(SculptMask(.normal, direction: V3(0, 2, 0), angle: 0.6))
        for v in 0..<count {
            let tilt = acosf(min(1, sculpt.normal(v).y))
            if tilt < 0.5 { XCTAssertEqual(sculpt.mask(v), 1, "at \(tilt)") }
            if tilt > 0.7 { XCTAssertEqual(sculpt.mask(v), 0, "at \(tilt)") }
        }
        let cap = sculpt.masks.filter { $0 == 1 }.count
        XCTAssertGreaterThan(cap, 50)

        // Grow and shrink move the edge by a ring a time; shrinking undoes growing away from the edge of the ball.
        let soft = sculpt.masks.filter { $0 > 0.1 && $0 < 0.9 }.count
        try sculpt.apply(SculptMask(.sharpen, count: 6))
        let crisp = sculpt.masks
        XCTAssertGreaterThan(soft, 30)
        XCTAssertLessThan(crisp.filter { $0 > 0.1 && $0 < 0.9 }.count, soft / 3)
        try sculpt.apply(SculptMask(.grow, count: 3))
        let grown = sculpt.masks.filter { $0 > 0.5 }.count
        XCTAssertGreaterThan(grown, crisp.filter { $0 > 0.5 }.count + 100)
        try sculpt.apply(SculptMask(.shrink, count: 3))
        XCTAssertEqual(sculpt.masks.filter { $0 > 0.5 }.count, crisp.filter { $0 > 0.5 }.count, accuracy: 40)
        // Blur keeps the total about the same and softens the edge.
        let total = sculpt.masks.reduce(0, +)
        try sculpt.apply(SculptMask(.blur, count: 4))
        XCTAssertEqual(sculpt.masks.reduce(0, +), total, accuracy: 0.03 * total)
        XCTAssertGreaterThan(sculpt.masks.filter { $0 > 0.05 && $0 < 0.95 }.count, 150)
        XCTAssertTrue(sculpt.masks.allSatisfy { (0...1).contains($0) })

        // A selector, written for polygons, picks vertices of the sculpt; the ways of combining.
        let box = PolySelector(kind: "box", element: .vertex, low: V3(-2, -2, 0.5), high: V3(2, 2, 2))
        try sculpt.apply(SculptMask(.select, selector: box))
        for v in 0..<count { XCTAssertEqual(sculpt.mask(v), sculpt.position(v).z >= 0.5 ? 1 : 0) }
        let front = sculpt.masks.filter { $0 == 1 }.count
        try sculpt.apply(SculptMask(.select, combine: .add, selector: PolySelector.faces(facing: V3(0, 0, -1), within: 0.3)))
        let both = sculpt.masks.filter { $0 == 1 }.count
        XCTAssertGreaterThan(both, front + 20)
        try sculpt.apply(SculptMask(.select, combine: .subtract, selector: box))
        XCTAssertEqual(sculpt.masks.filter { $0 == 1 }.count, both - front)
        try sculpt.apply(SculptMask(.select, combine: .multiply, selector: box))
        XCTAssertEqual(sculpt.masks.max(), 0)
        SculptFixtures.assertSound(sculpt)
    }

    func testCavityMaskFindsHollowsAndRidges() throws {
        var sculpt = try Sculpt(SculptFixtures.ball(48))
        let path = SculptFixtures.arc(V3(0, 0, 1), V3(0, 1, 0), from: -0.5, to: 0.5)
        try sculpt.apply(SculptStroke(.draw, BrushStroke(samples: path, radius: 0.12, strength: 1), invert: true))
        var hollows = sculpt, ridges = sculpt
        try hollows.apply(SculptMask(.cavity, strength: 2))
        try ridges.apply(SculptMask(.cavity, strength: -2))
        // The bottom of the groove is a hollow; its shoulders are not.
        let bottom = sculpt.vertices(within: 0.03, of: try XCTUnwrap(sculpt.raycast(from: V3(0, 0, 5), direction: V3(0, 0, -1))).position)
        XCTAssertFalse(bottom.isEmpty)
        for v in bottom {
            XCTAssertGreaterThan(hollows.mask(v), 0.3)
            XCTAssertEqual(ridges.mask(v), 0)
        }
        // The lip where the groove meets the ball stands above its neighbors.
        XCTAssertGreaterThan(ridges.masks.filter { $0 > 0.3 }.count, 20)
        for v in 0..<sculpt.vertexCount where ridges.mask(v) > 0.3 { XCTAssertEqual(hollows.mask(v), 0) }
        let far = sculpt.vertices(within: 0.2, of: V3(0, 0, -1))
        for v in far { XCTAssertEqual(hollows.mask(v), 0) }
        XCTAssertLessThan(hollows.masks.filter { $0 > 0.3 }.count, sculpt.vertexCount / 20)
    }

    func testMaskFieldsAreChecked() throws {
        var sculpt = try Sculpt(SculptFixtures.ball(4))
        let before = sculpt
        func refuse(_ message: String, _ mask: SculptMask) {
            XCTAssertThrowsError(try sculpt.apply(mask)) { XCTAssertTrue("\($0)".contains(message), "\($0)") }
            XCTAssertEqual(sculpt, before)
        }
        refuse("value must be 0...1", SculptMask(.fill, value: 2))
        refuse("count must be 1...200", SculptMask(.blur, count: 0))
        refuse("needs a selector", SculptMask(.select))
        refuse("two different points", SculptMask(.gradient, from: .zero, to: .zero))
        refuse("needs a direction", SculptMask(.normal, direction: .zero))
        refuse("angle must be", SculptMask(.normal, direction: V3(0, 1, 0), angle: 4))
        refuse("strength must be", SculptMask(.cavity, strength: 0))
        refuse("strength must be", SculptMask(.cavity, strength: -200))
        refuse("needs groups", SculptMask(.group))
        refuse("vertex 999999 does not exist", SculptMask(.select, selector: PolySelector(kind: "index", element: .vertex, indices: [999_999])))
        func decode(_ json: String) throws -> SculptMask { try JSONDecoder().decode(SculptMask.self, from: Data(json.utf8)) }
        XCTAssertEqual(try decode(#"{"kind":"grow","count":2}"#), SculptMask(.grow, count: 2))
        XCTAssertThrowsError(try decode(#"{"kind":"grow","steps":2}"#)) { XCTAssertTrue("\($0)".contains("steps"), "\($0)") }
        let mask = SculptMask(.select, combine: .add, invert: true, selector: PolySelector.all(.face))
        XCTAssertEqual(try JSONDecoder().decode(SculptMask.self, from: JSONEncoder().encode(mask)), mask)
    }

    // MARK: Face groups

    func testFaceGroupEdits() throws {
        // A cube of quads: flat sides meeting at right angles.
        var cube = try Sculpt(SculptFixtures.ball(8, round: false))
        XCTAssertEqual(Set(cube.faceGroups), [0])
        try cube.apply(SculptGroups(.flood, angle: 0.3))
        XCTAssertEqual(Set(cube.faceGroups).count, 6)
        for g in 0..<6 { XCTAssertEqual(cube.faceGroups.filter { $0 == Int32(g) }.count, 64) }
        for f in 0..<cube.faceCount {
            let corners = cube.corners(f), n = normalized(cross(cube.position(corners[1]) - cube.position(corners[0]), cube.position(corners[2]) - cube.position(corners[0])))
            let twin = try XCTUnwrap((0..<cube.faceCount).first { cube.group($0) == cube.group(f) })
            let c = cube.corners(twin), m = normalized(cross(cube.position(c[1]) - cube.position(c[0]), cube.position(c[2]) - cube.position(c[0])))
            XCTAssertEqual(dot(n, m), 1, accuracy: 1e-5)
        }
        // A wide angle joins everything.
        var whole = cube
        try whole.apply(SculptGroups(.flood, angle: 2))
        XCTAssertEqual(Set(whole.faceGroups), [0])

        // Growing takes one row of faces all round; shrinking gives a row away to the lowest neighbor.
        let side = cube.group(0)
        try cube.apply(SculptGroups(.grow, group: side))
        XCTAssertEqual(cube.faceGroups.filter { $0 == side }.count, 64 + 4 * 8)
        try cube.apply(SculptGroups(.shrink, group: side, count: 2))
        XCTAssertEqual(cube.faceGroups.filter { $0 == side }.count, 36)
        try cube.apply(SculptGroups(.grow, group: side, count: 1000))
        XCTAssertEqual(Set(cube.faceGroups), [side])

        // From the mask, with a number given or the next free one.
        try cube.apply(SculptMask(.gradient, from: V3(0, 0.49, 0), to: V3(0, 0.51, 0)))
        try cube.apply(SculptGroups(.mask))
        XCTAssertEqual(Set(cube.faceGroups), [side, side + 1])
        try cube.apply(SculptGroups(.mask, group: 40))
        XCTAssertEqual(Set(cube.faceGroups), [side, 40])
        XCTAssertGreaterThan(cube.faceGroups.filter { $0 == 40 }.count, 64)
        try cube.apply(SculptGroups(.set, group: 7, from: [40]))
        XCTAssertEqual(Set(cube.faceGroups), [side, 7])
        // The group brush and the mask can then be driven by it.
        try cube.apply(SculptMask(.group, groups: [7]))
        for v in 0..<cube.vertexCount { XCTAssertEqual(cube.mask(v) == 1, cube.faces(around: v).contains { cube.group($0) == 7 }) }

        // Parts and loose shells.
        let sheet = try SculptFixtures.sheet(4).mesh()
        var far = sheet.vertices
        for i in far.indices { far[i].position.y += 3 }
        var pair = try Sculpt.build([(sheet, 5), (Mesh(vertices: far, indices: sheet.indices), 2)])
        try pair.apply(SculptGroups(.parts))
        XCTAssertEqual(Set(pair.faceGroups), [5, 2])
        try pair.apply(SculptGroups(.shells))
        XCTAssertEqual(Set(pair.faceGroups), [0, 1])
        for f in 0..<pair.faceCount { XCTAssertEqual(pair.group(f) == pair.group(0), pair.part(f) == pair.part(0)) }

        XCTAssertThrowsError(try pair.apply(SculptGroups(.grow))) { XCTAssertTrue("\($0)".contains("needs the group"), "\($0)") }
        XCTAssertThrowsError(try pair.apply(SculptGroups(.flood, angle: 9)))
        XCTAssertThrowsError(try JSONDecoder().decode(SculptGroups.self, from: Data(#"{"kind":"flood","angel":1}"#.utf8)))
    }

    func testBrushesCanPaintAndKeepToAGroup() throws {
        var sculpt = try Sculpt(SculptFixtures.ball(32))
        let path = SculptFixtures.arc(V3(0, 0, 1), V3(0, 1, 0), from: -0.4, to: 0.4)
        var paint = SculptStroke(.group, BrushStroke(samples: path, radius: 0.2))
        let change = try sculpt.apply(paint)
        XCTAssertFalse(change.update.facePages.isEmpty)
        XCTAssertFalse(change.update.moved)
        XCTAssertEqual(Set(sculpt.faceGroups), [0, 1])
        // Faces are in or out by their middle.
        for f in 0..<sculpt.faceCount {
            let c = sculpt.corners(f), middle = c.map(sculpt.position).reduce(V3.zero, +) / Float(c.count)
            let gap = path.map { length($0.position - middle) }.min()!
            if gap < 0.15 { XCTAssertEqual(sculpt.group(f), 1) }
            if gap > 0.21 { XCTAssertEqual(sculpt.group(f), 0) }
        }
        paint.group = 9
        paint.stroke.samples = SculptFixtures.arc(V3(1, 0, 0), V3(0, 1, 0), from: -0.2, to: 0.2)
        try sculpt.apply(paint)
        XCTAssertEqual(Set(sculpt.faceGroups), [0, 1, 9])
        paint.invert = true
        try sculpt.apply(paint)
        XCTAssertEqual(Set(sculpt.faceGroups), [0, 1])

        // A brush kept to the group under its first dab moves nothing else, and not the group's outline.
        let start = sculpt
        var draw = SculptStroke(.draw, BrushStroke(samples: path, radius: 0.35, strength: 1))
        draw.sameGroup = true
        try sculpt.apply(draw)
        var moved = 0
        for v in 0..<sculpt.vertexCount where sculpt.position(v) != start.position(v) {
            XCTAssertTrue(sculpt.faces(around: v).allSatisfy { sculpt.group($0) == 1 })
            moved += 1
        }
        XCTAssertGreaterThan(moved, 50)
        var free = start
        draw.sameGroup = false
        try free.apply(draw)
        XCTAssertGreaterThan((0..<free.vertexCount).filter { free.position($0) != start.position($0) }.count, 2 * moved)
    }

    // MARK: Extract and transform

    func testExtractingTheMaskMakesASheetOrAShell() throws {
        var sculpt = try Sculpt(SculptFixtures.ball(24))
        XCTAssertThrowsError(try sculpt.extractMask()) { XCTAssertTrue("\($0)".contains("No face is fully masked"), "\($0)") }
        try sculpt.apply(SculptMask(.gradient, from: V3(0, 0.59, 0), to: V3(0, 0.61, 0)))
        let held = (0..<sculpt.faceCount).filter { sculpt.corners($0).allSatisfy { sculpt.mask($0) >= 0.5 } }
        let sheet = try sculpt.extractMask()
        XCTAssertEqual(sheet.faceCount, held.count)
        XCTAssertGreaterThan((0..<sheet.edgeCount).filter { sheet.isBoundary(edge: $0) }.count, 20)
        XCTAssertTrue(sheet.positions.allSatisfy { abs(length($0) - 1) < 1e-5 && $0.y > 0.58 })

        let shell = try sculpt.extractMask(thickness: 0.1)
        XCTAssertEqual((0..<shell.edgeCount).filter { shell.isBoundary(edge: $0) }.count, 0)
        XCTAssertEqual(shell.vertexCount, 2 * sheet.vertexCount)
        XCTAssertEqual(shell.faceCount, 2 * held.count + (0..<sheet.edgeCount).filter { sheet.isBoundary(edge: $0) }.count)
        let solid = try Sculpt(shell)
        // A cap of a unit ball above y = 0.6 has area 2π(1 − 0.6); the shell is that much times its thickness, a little more as it flares.
        XCTAssertEqual(solid.volume, 2 * .pi * 0.4 * 0.1 * 1.1, accuracy: 0.03)
        XCTAssertEqual(solid.bounds.high.y, 1.1, accuracy: 1e-4)
        let inward = try Sculpt(sculpt.extractMask(thickness: -0.1))
        XCTAssertGreaterThan(inward.volume, 0.15)
        XCTAssertEqual(inward.bounds.high.y, 1, accuracy: 1e-5)

        // Two patches that touch at one vertex still make a mesh.
        var cube = try Sculpt(SculptFixtures.ball(2, round: false))
        let corner = try XCTUnwrap((0..<cube.vertexCount).first { cube.position($0) == V3(0, 1, 0) })
        let around = cube.faces(around: corner)
        var mask = [Float](repeating: 0, count: cube.vertexCount)
        for f in [around[0], around[2]] { for v in cube.corners(f) { mask[v] = 1 } }
        try cube.setMasks(mask)
        let touching = try cube.extractMask(thickness: 0.2)
        XCTAssertEqual(try Sculpt(touching).topology.shells.max(), 1)
        XCTAssertThrowsError(try sculpt.extractMask(thickness: .nan))
    }

    func testTransformMovesWhatTheMaskLeavesFree() throws {
        var sculpt = try Sculpt(SculptFixtures.ball(16))
        try sculpt.apply(SculptMask(.gradient, from: V3(0, -0.25, 0), to: V3(0, 0.25, 0)))
        let start = sculpt
        let change = try sculpt.apply(SculptTransform(move: V3(0, -0.5, 0)))
        for v in 0..<sculpt.vertexCount {
            XCTAssertEqual(sculpt.position(v).y, start.position(v).y - 0.5 * (1 - start.mask(v)), accuracy: 1e-6)
            XCTAssertEqual(sculpt.position(v).x, start.position(v).x)
        }
        XCTAssertEqual(sculpt.masks, start.masks)
        SculptFixtures.assertSound(sculpt)
        try sculpt.undo(change)
        XCTAssertEqual(sculpt, start)

        // A quarter turn about a point, for the free vertices; half masked ones turn half as far.
        let pivot = V3(0, 0, 0.5)
        try sculpt.apply(SculptTransform(axis: V3(0, 3, 0), angle: .pi / 2, pivot: pivot))
        for v in 0..<sculpt.vertexCount {
            let p = start.position(v) - pivot, angle = Float.pi / 2 * (1 - start.mask(v))
            let turned = V3(p.x * cosf(angle) + p.z * sinf(angle), p.y, -p.x * sinf(angle) + p.z * cosf(angle)) + pivot
            XCTAssertEqual(length(sculpt.position(v) - turned), 0, accuracy: 2e-6)
        }
        var sized = start
        try sized.apply(SculptTransform(scale: V3(2, 1, 0.5), pivot: V3(1, 0, 0)))
        for v in 0..<sized.vertexCount where start.mask(v) == 0 {
            XCTAssertEqual(sized.position(v).x, 1 + (start.position(v).x - 1) * 2, accuracy: 1e-6)
            XCTAssertEqual(sized.position(v).z, start.position(v).z * 0.5, accuracy: 1e-6)
        }
        for v in 0..<sized.vertexCount where start.mask(v) == 1 { XCTAssertEqual(sized.position(v), start.position(v)) }

        let before = sculpt
        func refuse(_ message: String, _ t: SculptTransform) {
            XCTAssertThrowsError(try sculpt.apply(t)) { XCTAssertTrue("\($0)".contains(message), "\($0)") }
            XCTAssertEqual(sculpt, before)
        }
        refuse("axis must be a direction", SculptTransform(axis: .zero, angle: 1))
        refuse("angle must be within", SculptTransform(angle: 200))
        refuse("scale must be", SculptTransform(scale: V3(1, 0, 1)))
        try sculpt.apply(SculptMask(.clear))
        let free = sculpt
        XCTAssertThrowsError(try sculpt.apply(SculptTransform(move: V3(999_999.5, 0, 0)))) { XCTAssertTrue("\($0)".contains("beyond"), "\($0)") }
        XCTAssertEqual(sculpt, free)
        XCTAssertThrowsError(try JSONDecoder().decode(SculptTransform.self, from: Data(#"{"turn":1}"#.utf8)))
        XCTAssertEqual(try JSONDecoder().decode(SculptTransform.self, from: Data(#"{"angle":1}"#.utf8)), SculptTransform(angle: 1))
    }
}
